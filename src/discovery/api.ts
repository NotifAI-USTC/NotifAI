import { assertNoticeId, normalizeTrustedNoticeUrl } from '../utils/validation'
import { isNoticeCategoryKey, isNoticeContentType } from '../types/notice'
import {
  check,
  day,
  filterText,
  flag,
  integer,
  list,
  numberValue,
  record,
  request,
  sourceId,
  text,
} from './boundary'

import type { NoticeCategoryKey, NoticeContentType } from '../types/notice'

export interface Search {
  q: string
  sourceId: string
  category: NoticeCategoryKey | ''
  contentType: NoticeContentType | ''
  audience: string
  dateFrom: string
  dateTo: string
  deadlineFrom: string
  deadlineTo: string
  openOnly: boolean
  limit: number
}

export interface Hit {
  id: string
  title: string
  source: string
  sourceId: string
  publishDate: string | null
  deadline: string | null
  originUrl: string
  targetAudience: string
  categories: NoticeCategoryKey[]
  contentType: NoticeContentType | null
  score: number
  reasons: string[]
  matchField: string
  matchSnippet: string
  places: string[]
}

export interface SearchResult {
  search: Search
  items: Hit[]
  interpretation: string[]
  truncated: boolean
}
export interface Related {
  notice: Hit
  timeline: Hit[]
  history: Hit[]
  differences: string[]
  patterns: string[]
  truncated: boolean
}
interface Place {
  name: string
  campus: string
  aliases: string[]
  x: number
  y: number
  notices: Hit[]
}
interface Service {
  sourceId: string
  name: string
  group: string
  originUrl: string
  keywords: string[]
  notices: Hit[]
}
export type Directory =
  { kind: 'places'; q: string; items: Place[] } | { kind: 'services'; q: string; items: Service[] }

export function emptySearch(): Search {
  return {
    q: '',
    sourceId: '',
    category: '',
    audience: '',
    contentType: '',
    dateFrom: '',
    dateTo: '',
    deadlineFrom: '',
    deadlineTo: '',
    openOnly: false,
    limit: 20,
  }
}

export function parseSearch(value: unknown): Search {
  const data = record(value)
  const q = filterText(data.q, 160)
  check(q, '请输入关键词。')
  check(data.category === '' || isNoticeCategoryKey(data.category))
  check(data.contentType === '' || isNoticeContentType(data.contentType))
  const search: Search = {
    q,
    sourceId: data.sourceId === '' ? '' : sourceId(data.sourceId),
    category: data.category,
    audience: filterText(data.audience, 48),
    contentType: data.contentType,
    dateFrom: data.dateFrom === '' ? '' : day(data.dateFrom),
    dateTo: data.dateTo === '' ? '' : day(data.dateTo),
    deadlineFrom: data.deadlineFrom === '' ? '' : day(data.deadlineFrom),
    deadlineTo: data.deadlineTo === '' ? '' : day(data.deadlineTo),
    openOnly: flag(data.openOnly),
    limit: integer(data.limit, 1, 50),
  }
  check(!search.dateTo || search.dateFrom <= search.dateTo, '发布起始日不能晚于结束日。')
  check(
    !search.deadlineTo || search.deadlineFrom <= search.deadlineTo,
    '截止起始日不能晚于结束日。',
  )
  return search
}

function strings(value: unknown) {
  return list(value, 100, (v) => text(v, 2048))
}

function origin(value: unknown) {
  return normalizeTrustedNoticeUrl(text(value, 4096, true)) ?? ''
}

export function parseHit(value: unknown) {
  const row = record(value)
  check(row.contentType === null || isNoticeContentType(row.contentType))
  return {
    id: assertNoticeId(row.id),
    title: text(row.title, 800),
    source: text(row.source, 240),
    sourceId: sourceId(row.sourceId),
    publishDate: row.publishDate === null || row.publishDate === '' ? null : day(row.publishDate),
    deadline: row.deadline === null ? null : day(row.deadline),
    originUrl: origin(row.originUrl),
    targetAudience: text(row.targetAudience, 512, true),
    categories: list(row.categories, 20, (category) => {
      check(isNoticeCategoryKey(category))
      return category
    }),
    contentType: row.contentType,
    score: numberValue(row.score),
    reasons: strings(row.reasons),
    matchField: text(row.matchField, 80, true),
    matchSnippet: text(row.matchSnippet, 2048, true),
    places: strings(row.places),
  }
}

function hits(value: unknown, max = 50) {
  return list(value, max, parseHit, (row) => row.id)
}

export async function searchNotices(value: Search, signal: AbortSignal) {
  const search = parseSearch(value)
  const params = new URLSearchParams()
  for (const [key, field] of Object.entries(search)) {
    if (field !== '') params.set(key, String(field))
  }
  const data = record(await request('/discovery/search', signal, { params }))
  check(data.query === search.q)
  return {
    search,
    items: hits(data.items, search.limit),
    interpretation: strings(data.interpretation),
    truncated: flag(data.truncated),
  }
}

export async function relatedNotices(id: string, signal: AbortSignal) {
  const data = record(await request('/discovery/related/' + assertNoticeId(id), signal))
  const notice = parseHit(data.notice)
  const timeline = hits(data.timeline)
  const history = hits(data.history)
  // A historical notice id may resolve to a new canonical id.
  check(
    timeline.some((row) => row.id === notice.id) && history.every((row) => row.id !== notice.id),
  )
  return {
    notice,
    timeline,
    history,
    differences: strings(data.differences),
    patterns: strings(data.patterns),
    truncated: flag(data.truncated),
  }
}

function parsePlace(value: unknown) {
  const row = record(value)
  return {
    name: text(row.name),
    campus: text(row.campus),
    aliases: strings(row.aliases),
    x: integer(row.x, 0, 100),
    y: integer(row.y, 0, 100),
    notices: hits(row.notices),
  }
}

function parseService(value: unknown) {
  const row = record(value)
  return {
    sourceId: sourceId(row.sourceId),
    name: text(row.name),
    group: text(row.group),
    originUrl: origin(row.originUrl),
    keywords: strings(row.keywords),
    notices: hits(row.notices),
  }
}

export async function directory(
  kind: 'places' | 'services',
  value: string,
  signal: AbortSignal,
): Promise<Directory> {
  const q = filterText(value, 80)
  const params = new URLSearchParams({ q })
  const data = record(await request('/discovery/' + kind, signal, { params }))
  if (kind === 'places')
    return { kind, q, items: list(data.items, 200, parsePlace, (item) => item.name) }
  return { kind, q, items: list(data.items, 200, parseService, (item) => item.sourceId) }
}
