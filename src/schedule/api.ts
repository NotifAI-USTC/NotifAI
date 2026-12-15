import {
  apiBase,
  check,
  day,
  flag,
  integer,
  list,
  record,
  request,
  sourceId,
  text,
  timestamp,
} from '../discovery/boundary'
import { assertNoticeId, normalizeTrustedNoticeUrl } from '../utils/validation'
import { isDeadlineTime, isOccurrenceId } from '../utils/deadlines'

const kinds = [
  'registration',
  'submission',
  'event',
  'window',
  'result',
  'publication',
  'other',
] as const
const states = ['active', 'cancelled', 'withdrawn', 'superseded'] as const
const checks = ['explicit', 'verified', 'inferred', 'conflict', 'legacy', 'unknown'] as const
export interface Action {
  id: string
  sessionId: string
  noticeId: string
  kind: (typeof kinds)[number]
  label: string
  audience: string
  date: string
  time: string
  startDate: string
  startTime: string
  endDate: string
  endTime: string
  verification: (typeof checks)[number]
  status: (typeof states)[number]
  evidence: string
  reason: string
  previousDate: string
  previousTime: string
  version: number
  capacityLimited: boolean
  before: boolean
}
interface Origin {
  noticeId: string
  source: string
  sourceId: string
  originUrl: string
}
export interface Session extends Origin {
  id: string
  title: string
  publishDate: string
  category: string
  campus: string
  location: string
  mode: string
  organizer: string
  speaker: string
  cover: string
  registration: string
  audience: string
  status: Action['status']
  actions: Action[]
  sources: Origin[]
  updatedAt: string
}
export function actionable(a: Action): boolean {
  return (
    a.status === 'active' &&
    (a.verification === 'explicit' || a.verification === 'verified') &&
    !!a.date
  )
}
const beijing = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Asia/Shanghai',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
})
export function beijingMinute(now = new Date()) {
  return beijing.format(now).replace(' ', 'T')
}
export function beijingDay(now = new Date()) {
  return beijingMinute(now).slice(0, 10)
}
function field(v: unknown) {
  return text(v, 4096, true)
}
function link(v: unknown) {
  return normalizeTrustedNoticeUrl(field(v)) ?? ''
}
function date(v: unknown) {
  return v === '' ? '' : day(v)
}
function time(v: unknown) {
  check(v === '' || isDeadlineTime(v))
  return v
}
function id(v: unknown) {
  check(isOccurrenceId(v))
  return v
}
function member<T extends string>(v: unknown, choices: readonly T[]) {
  const option = choices.find((x) => x === v)
  check(option)
  return option
}
function origin(v: unknown): Origin {
  const r = record(v)
  return {
    noticeId: assertNoticeId(r.noticeId),
    sourceId: sourceId(r.sourceId),
    source: text(r.source, 240),
    originUrl: link(r.originUrl),
  }
}
function parseAction(v: unknown): Action {
  const r = record(v)
  const a: Action = {
    id: id(r.id),
    sessionId: id(r.sessionId),
    noticeId: assertNoticeId(r.noticeId),
    kind: member(r.kind, kinds),
    label: text(r.label, 500),
    audience: field(r.audience),
    date: date(r.date),
    time: time(r.time),
    startDate: date(r.startDate),
    startTime: time(r.startTime),
    endDate: date(r.endDate),
    endTime: time(r.endTime),
    verification: member(r.verification, checks),
    status: member(r.status, states),
    evidence: field(r.evidence),
    reason: field(r.reason),
    previousDate: date(r.previousDate),
    previousTime: time(r.previousTime),
    version: integer(r.version, 1),
    capacityLimited: flag(r.capacityLimited),
    before: flag(r.before),
  }
  check(!actionable(a) || a.evidence.trim())
  return a
}
export function parseSession(v: unknown): Session {
  const r = record(v)
  const s: Session = {
    ...origin(v),
    id: id(r.id),
    title: text(r.title, 800),
    publishDate: date(r.publishDate),
    category: field(r.category),
    campus: field(r.campus),
    location: field(r.location),
    mode: field(r.mode),
    organizer: field(r.organizer),
    speaker: field(r.speaker),
    cover: link(r.cover),
    registration: field(r.registration),
    audience: field(r.audience),
    status: member(r.status, states),
    actions: list(r.actions, 128, parseAction, (a) => a.id),
    sources: list(r.sources, 500, origin, (o) => o.noticeId),
    updatedAt: timestamp(r.updatedAt),
  }
  check(
    s.actions.every(
      (a) =>
        a.sessionId === s.id &&
        a.noticeId === s.noticeId &&
        (s.status === 'active' || !actionable(a)),
    ),
  )
  return s
}
export async function fetchSchedule(noticeId: string, signal?: AbortSignal): Promise<Session[]> {
  const data = record(
    await request(
      `/schedule/notice/${assertNoticeId(noticeId)}`,
      signal ?? new AbortController().signal,
    ),
  )
  return list(data.items, 128, parseSession, (s) => s.id)
}
interface Filters {
  from?: string
  to?: string
  campus?: string
  category?: string
  id?: string
  limit?: number
  offset?: number
}
export async function fetchSessions(filters: Filters, signal?: AbortSignal) {
  const params = new URLSearchParams()
  for (const [k, v] of Object.entries(filters))
    if (v !== undefined && v !== '') params.set(k, String(v))
  const data = record(
    await request('/schedule/sessions', signal ?? new AbortController().signal, { params }),
  )
  const items = list(data.items, 500, parseSession, (s) => s.id)
  return { items, total: integer(data.total, items.length) }
}
export function sessionFeedUrl(sessionId?: string) {
  return `${apiBase()}/schedule/events.ics${sessionId === undefined ? '' : '?id=' + id(sessionId)}`
}
