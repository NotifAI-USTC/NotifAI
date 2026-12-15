import { parseLocalDate } from '../utils/date'
import { isValidNoticeId } from '../utils/validation'
import { accountClient, AccountApiError } from '../utils/accountApi'
import { isRecord } from './settingsPersistence'
import { isSourceId } from './sourceSubscriptions'

export interface SavedRule {
  id: string
  label: string
  query: Record<string, string>
  weekday?: number
}

export interface CampusPreferences {
  role: string
  starredSources: string[]
  searches: SavedRule[]
}

export interface CampusSnapshot {
  revision: number
  preferences: CampusPreferences
}

export const CAMPUS_ROLES = ['本科生', '研究生', '新生', '暂不设置']
export const MAX_SEARCHES = 50
export const MAX_STARS = 500

export function emptyPreferences(): CampusPreferences {
  return { role: '', starredSources: [], searches: [] }
}

const textFilters = [
  'campus',
  'preferCampus',
  'category',
  'subject',
  'format',
  'registration',
  'audience',
  'stage',
  'channel',
  'keyword',
]

function text(value: unknown, limit: number): value is string {
  return (
    typeof value === 'string' &&
    value.length > 0 &&
    value.length <= limit &&
    value.trim() === value &&
    !/[\p{Cc}\p{Cs}]|calendar-feeds\/private\//iu.test(value)
  )
}

function validFilter(key: string, value: unknown): boolean {
  if (!text(value, 160)) return false
  if (key === 'mode') return ['all', 'activities', 'notices'].includes(value)
  if (key === 'sourceId') return isSourceId(value)
  if (key === 'year') return /^\d{4}$/.test(value)
  if (key === 'after' || key === 'before') return /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(value)
  if (['date', 'from', 'to', 'deadlineFrom', 'deadlineTo'].includes(key)) {
    return value >= '2000-01-01' && value <= '2100-12-31' && parseLocalDate(value) !== null
  }
  if (['exact', 'literal', 'followed', 'unread', 'starred'].includes(key)) return value === '1'
  return textFilters.includes(key)
}

/** Only explicitly saved filter fields are portable. Do not persist the raw
 * route, free-form search history, private lists, or reminder payloads. */
export function parseRule(input: unknown): SavedRule | null {
  if (
    !isRecord(input) ||
    !isValidNoticeId(input.id) ||
    !text(input.label, 80) ||
    !isRecord(input.query) ||
    !Object.hasOwn(input.query, 'mode') ||
    Object.keys(input).some((key) => !['id', 'label', 'query', 'weekday'].includes(key)) ||
    !Object.entries(input.query).every(([key, value]) => validFilter(key, value))
  )
    return null
  const query = input.query as Record<string, string>
  if (
    (query.from && query.to && query.from > query.to) ||
    (query.deadlineFrom && query.deadlineTo && query.deadlineFrom > query.deadlineTo) ||
    (query.after && query.before && query.after >= query.before)
  )
    return null
  const { weekday } = input
  if (
    weekday != null &&
    (typeof weekday !== 'number' || !Number.isInteger(weekday) || weekday < 1 || weekday > 7)
  )
    return null
  return {
    id: input.id,
    label: input.label,
    query: { ...query },
    ...(weekday == null ? {} : { weekday }),
  }
}

export function parsePreferences(input: unknown): CampusPreferences | null {
  if (
    !isRecord(input) ||
    Object.keys(input).length !== 3 ||
    typeof input.role !== 'string' ||
    (input.role !== '' && !CAMPUS_ROLES.includes(input.role)) ||
    !Array.isArray(input.starredSources) ||
    input.starredSources.length > MAX_STARS ||
    !input.starredSources.every(isSourceId) ||
    new Set(input.starredSources).size !== input.starredSources.length ||
    !Array.isArray(input.searches) ||
    input.searches.length > MAX_SEARCHES
  )
    return null
  const searches: SavedRule[] = []
  const seen = new Set<string>()
  for (const row of input.searches) {
    const rule = parseRule(row)
    if (!rule || seen.has(rule.id)) return null
    seen.add(rule.id)
    searches.push(rule)
  }
  return { role: input.role, starredSources: input.starredSources, searches }
}

export function validRevision(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
}

export async function requestCampusPreferences(
  id: string,
  signal: AbortSignal,
  update?: CampusSnapshot,
): Promise<CampusSnapshot> {
  const { data, status, headers } = await accountClient().request<unknown>({
    url: '/me/campus-preferences',
    method: update ? 'PUT' : 'GET',
    headers: {
      'X-NotifAI-Account': id,
      ...(update ? { 'If-Match': `"${update.revision}"` } : {}),
    },
    signal,
    ...(update ? { data: { schemaVersion: 1, preferences: update.preferences } } : {}),
  })
  if (status === 412) throw new AccountApiError('REVISION_CONFLICT')
  if (status === 401 || status === 409) throw new AccountApiError('ACCOUNT_CHANGED')
  if (
    status !== 200 ||
    !isRecord(data) ||
    Object.keys(data).length !== 3 ||
    data.schemaVersion !== 1 ||
    !validRevision(data.revision) ||
    (data.revision === 0) !== (data.preferences === null) ||
    headers.etag !== `"${data.revision}"`
  )
    throw new AccountApiError('INVALID_RESPONSE')
  const preferences =
    data.preferences === null ? emptyPreferences() : parsePreferences(data.preferences)
  if (
    !preferences ||
    (update &&
      (data.revision !== update.revision + 1 ||
        JSON.stringify(preferences) !== JSON.stringify(update.preferences)))
  ) {
    throw new AccountApiError('INVALID_RESPONSE')
  }
  return { revision: data.revision, preferences }
}
