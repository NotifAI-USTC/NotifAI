import { isNoticeCategoryKey, type NoticeCategoryKey } from '../types/notice'
import {
  apiBase,
  check,
  filterText,
  integer,
  list,
  record,
  request,
  sourceId,
  timestamp,
} from './boundary'

export const kinds = {
  all: '发布与截止',
  deadline: '仅截止日期',
  campus: '校园活动通知（发布与截止）',
} as const
export const scopes = { starred: '云端收藏', filtered: '云端订阅与屏蔽设置' } as const
export type Scope = keyof typeof scopes
export interface FeedOptions {
  kind: keyof typeof kinds
  days: number
  source: string
  category: NoticeCategoryKey | ''
  keyword: string
}
export interface Feed extends FeedOptions {
  id: string
  scope: Scope
  createdAt: string
  expiresAt: string
}

function selectors(raw: Record<string, unknown>, nullable: boolean) {
  const { kind, days, source, category, keyword } = raw
  check(kind === 'all' || kind === 'deadline' || kind === 'campus')
  check(isNoticeCategoryKey(category) || category === (nullable ? null : ''))
  check(
    keyword === (nullable ? null : '') || (typeof keyword === 'string' && filterText(keyword, 128)),
  )
  const fields: FeedOptions = {
    kind,
    days: integer(days, 1, 90),
    source: source === (nullable ? null : '') ? '' : sourceId(source),
    category: isNoticeCategoryKey(category) ? category : '',
    keyword: typeof keyword === 'string' ? keyword.trim() : '',
  }
  return fields
}

function feedParams(options: FeedOptions) {
  const { source, category, keyword, kind, days } = selectors(record(options), false)
  return {
    ...(source && { source }),
    ...(category && { category }),
    ...(keyword && { keyword }),
    kind,
    days,
  }
}

/** 只展示实际会出现在公开链接里的条件，不从账号或个人设置补全。 */
export function publicPreview(options: FeedOptions) {
  const { source, category, keyword, kind, days } = feedParams(options)
  return {
    source: source ?? '',
    category: category ?? ('' as const),
    keyword: keyword ?? '',
    calendar: `${kinds[kind]} · 前后各 ${days} 天`,
  }
}

export function publicLinks(options: FeedOptions) {
  const { kind, days, ...selectors } = feedParams(options)
  // Atom accepts the three shared filters only; calendar options are forbidden there.
  const params = new URLSearchParams(selectors)
  const base = apiBase()
  const atom = base + '/atom.xml' + (params.size ? '?' + params : '')
  params.set('kind', kind)
  params.set('days', String(days))
  return { atom, ics: base + '/calendar.ics?' + params }
}

function feedId(value: unknown) {
  check(typeof value === 'string' && /^[0-9a-f]{32}$/.test(value))
  return value
}

function parseFeed(value: unknown): Feed {
  const row = record(value)
  check(row.scope === 'starred' || row.scope === 'filtered')
  const createdAt = timestamp(row.createdAt)
  const expiresAt = timestamp(row.expiresAt)
  check(Date.parse(expiresAt) > Date.parse(createdAt))
  return { id: feedId(row.id), scope: row.scope, ...selectors(row, true), createdAt, expiresAt }
}

const manage = '/me/calendar-feeds'
export async function listFeeds(account: string, signal: AbortSignal) {
  const data = record(await request(manage, signal, { account }))
  return list(
    data.items,
    100,
    (v) => {
      check(!('path' in record(v)))
      return parseFeed(v)
    },
    (row) => row.id,
  )
}

export async function createFeed(
  account: string,
  scope: Scope,
  options: FeedOptions,
  signal: AbortSignal,
) {
  check(scope === 'starred' || scope === 'filtered')
  const data = { scope, ...feedParams(options) }
  const response = record(await request(manage, signal, { account, status: 201, data }))
  const item = parseFeed(response)
  check(
    item.scope === scope &&
      item.kind === data.kind &&
      item.days === data.days &&
      item.category === (data.category ?? '') &&
      item.keyword === (data.keyword ?? '') &&
      item.source === (data.source ?? ''),
  )
  check(
    typeof response.path === 'string' &&
      /^\/api\/me\/calendar-feeds\/private\/[A-Za-z0-9_-]{43}\.ics$/.test(response.path),
  )
  return { item, url: new URL(response.path, apiBase(true)).href }
}

export async function revokeFeed(account: string, id: string, signal: AbortSignal) {
  await request(manage + '/' + feedId(id) + '/revoke', signal, { account, status: 204 })
}
