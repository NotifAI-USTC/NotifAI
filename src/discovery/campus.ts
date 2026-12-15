import { parseSession, type Session } from '../schedule/api'
import { isDeadlineTime } from '../utils/deadlines'
import { parseHit, type Hit } from './api'
import {
  check,
  day,
  filterText,
  flag,
  integer,
  list,
  record,
  request,
  sourceId,
  text,
} from './boundary'

export const activityCategories = ['讲座', '文体', '社团', '学习', '就业', '交流']
export const noticeCategories = ['学业', '科研', '奖助', '院系', '生活', '服务']
export const feedModes = { all: '全部', activities: '活动', notices: '通知' } as const
export type FeedMode = keyof typeof feedModes
export const labels = {
  keyword: '关键词',
  category: '分类',
  date: '日期',
  from: '起始日期',
  to: '结束日期',
  after: '不早于',
  before: '早于',
  campus: '校区',
  preferCampus: '优先校区',
  subject: '学科',
  format: '参与方式',
  registration: '报名状态',
  audience: '适用对象',
  stage: '申请或公示',
  channel: '渠道',
  sourceId: '来源',
  unread: '仅未读',
  starred: '仅星标来源',
  followed: '仅关注来源',
  deadlineFrom: '截止起始日',
  deadlineTo: '截止结束日',
  year: '历史年份',
}
export type FilterKey = keyof typeof labels
export type Filters = Partial<Record<FilterKey, string>>
export const keys = Object.keys(labels) as FilterKey[]
export const personal = ['audience', 'unread', 'starred', 'followed']
export const dates = ['date', 'from', 'to', 'deadlineFrom', 'deadlineTo'] as const
export const limit = 12
export interface FeedQuery {
  mode: FeedMode | 'search'
  filters: Filters
  q: string
  literal: boolean
  exact: boolean
  offset?: number
  pendingOffset?: number
  expandedOffset?: number
}
export interface Scope {
  followed: string[]
  starred: string[]
  read: string[]
  blocked: string[]
}
export interface FeedHit extends Hit {
  session: Session | null
  kind: 'activity' | 'notice'
  actionId: string
  category: string
  missing: string[]
  updated: boolean
  summary: string
  stage: string
  channel: string
}
export interface FeedResult {
  submitted: FeedQuery
  literal: boolean
  mode: FeedMode
  filters: Filters
  items: FeedHit[]
  pending: FeedHit[]
  expanded: FeedHit[]
  total: number
  pendingTotal: number
  expandedTotal: number
  suggestions: FilterKey[]
  truncated: boolean
}

export function parseFilters(raw: Record<string, unknown>) {
  const filters: Filters = {}
  for (const key of keys) {
    if (!Object.hasOwn(raw, key)) continue
    const value = filterText(raw[key], 160)
    if (value) {
      if (key === 'sourceId') sourceId(value)
      if (dates.some((name) => name === key)) day(value)
      if (key === 'year') check(/^\d{4}$/.test(value), '请填写四位年份。')
      if (key === 'after' || key === 'before') {
        check(isDeadlineTime(value), '请填写有效的 24 小时时刻。')
      }
      if (key === 'starred' || key === 'unread' || key === 'followed') check(value === '1')
    }
    filters[key] = value
  }
  const { from, to, deadlineFrom, deadlineTo, after, before } = filters
  check(!from || !to || from <= to, '起始日期不能晚于结束日期。')
  check(!deadlineFrom || !deadlineTo || deadlineFrom <= deadlineTo, '截止起始日不能晚于结束日。')
  check(!after || after < (before || '24:00'), '开始时刻必须早于结束时刻。')
  return filters
}

export function hitKey(hit: FeedHit) {
  return hit.kind === 'activity' ? `activity-${hit.session!.id}` : `notice-${hit.id}`
}

function parseFeedHit(value: unknown): FeedHit {
  const raw = record(value)
  const hit = parseHit(raw)
  const session = raw.session === null ? null : parseSession(raw.session)
  const actionId = text(raw.actionId, 32, true)
  check(raw.kind === 'notice' || (raw.kind === 'activity' && session))
  check(!session || session.noticeId === hit.id)
  if (actionId) {
    const chosen = session?.actions.find((item) => item.id === actionId)
    check(
      chosen &&
        (raw.kind === 'activity'
          ? chosen.kind === 'event'
          : ['registration', 'submission', 'window'].includes(chosen.kind)),
    )
  }
  return {
    ...hit,
    kind: raw.kind,
    session,
    actionId,
    category: text(raw.category, 80, true),
    updated: flag(raw.updated),
    missing: list(raw.missing, 40, (reason) => text(reason, 512)),
    summary: text(raw.summary, 8192, true),
    stage: text(raw.stage, 80, true),
    channel: text(raw.channel, 80, true),
  }
}

export async function fetchFeed(
  submitted: FeedQuery,
  scope: Scope,
  signal: AbortSignal,
): Promise<FeedResult> {
  const data = {
    ...submitted,
    limit,
    followed: scope.followed,
    starred: scope.starred,
    blocked: scope.blocked,
    read: submitted.filters.unread ? scope.read : [],
  }
  const response = record(await request('/discovery/feed', signal, { method: 'POST', data }))
  check(response.query === submitted.q)
  const mode = response.mode
  check(mode === 'all' || mode === 'activities' || mode === 'notices')
  const seen = new Set<string>()
  function group(value: unknown, total: unknown) {
    const rows = list(value, limit, parseFeedHit)
    check(rows.length <= integer(total))
    for (const row of rows) {
      const key = hitKey(row)
      check(!seen.has(key))
      seen.add(key)
    }
    return rows
  }
  return {
    submitted,
    literal: flag(response.literal),
    mode,
    filters: parseFilters(record(response.filters)),
    items: group(response.items, response.total),
    pending: group(response.pending, response.pendingTotal),
    expanded: group(response.expanded, response.expandedTotal),
    total: integer(response.total),
    pendingTotal: integer(response.pendingTotal),
    expandedTotal: integer(response.expandedTotal),
    suggestions: list(response.suggestions, keys.length, (v) => {
      check(typeof v === 'string' && Object.hasOwn(labels, v))
      return v as FilterKey
    }),
    truncated: flag(response.truncated),
  }
}
