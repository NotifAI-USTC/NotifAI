import type { LocationQuery } from 'vue-router'
import type { SavedRule } from '../composables/useCampusPreferences'
import { beijingDay } from '../schedule/api'
import { shiftLocalDays } from '../utils/date'
import { resolveAppAssetUrl } from '../utils/appUrl'
import { check, day, filterText } from './boundary'
import {
  feedModes,
  keys,
  labels,
  parseFilters,
  personal,
  type FeedMode,
  type FeedQuery,
  type Filters,
} from './campus'

export const weekdays = ['日', '一', '二', '三', '四', '五', '六', '日']

// UTC is a calendar arithmetic aid here; the civil day already comes from Beijing.
function calendarDate(value: string) {
  return new Date(`${day(value)}T00:00:00Z`)
}
export function weekday(value: string) {
  return calendarDate(value).getUTCDay() || 7
}
export function nextWeekday(target: number, today = beijingDay()) {
  const date = calendarDate(today)
  date.setUTCDate(date.getUTCDate() + ((target - date.getUTCDay() + 7) % 7))
  return date.toISOString().slice(0, 10)
}

export function weekRange(range: string, today = beijingDay()) {
  const monday = 1 - weekday(today) + (range.startsWith('下') ? 7 : 0)
  return [
    shiftLocalDays(today, monday + (range.includes('末') ? 5 : 0))!,
    shiftLocalDays(today, monday + 6)!,
  ] as const
}

export function describe(filters: Filters, sourceName?: string) {
  return keys.flatMap((key) => {
    const raw = filters[key]
    if (!raw) return []
    const value = key === 'sourceId' ? sourceName || raw : raw
    return [
      {
        key,
        label: raw === '1' && personal.includes(key) ? labels[key] : `${labels[key]}：${value}`,
      },
    ]
  })
}

export function readQuery(query: LocationQuery, rules: SavedRule[]): FeedQuery {
  const rule = rules.find((item) => item.id === query.rule)
  check(query.rule === undefined || rule, '当前账号没有这条保存的搜索。')
  const params = rule?.query ?? query
  const mode = params.mode ?? 'all'
  check(
    mode === 'search' || mode === 'notices' || mode === 'activities' || mode === 'all',
    '未知的信息流。',
  )
  const filters = parseFilters(params)
  if (rule?.weekday) filters.date = nextWeekday(rule.weekday)
  const q = filterText(params.q ?? '', 160)
  return { mode, filters, q, literal: params.literal === '1', exact: params.exact === '1' }
}

function ruleQuery(mode: FeedMode, filters: Filters, exact: boolean, literal: boolean) {
  const query: Record<string, string> = { mode }
  for (const key of keys) {
    const value = filters[key]
    if (value) query[key] = value
  }
  if (exact) query.exact = '1'
  if (literal) query.literal = '1'
  return query
}

export function makeRule(
  mode: FeedMode,
  filters: Filters,
  exact: boolean,
  weekly: boolean,
  literal = false,
): SavedRule {
  const query = ruleQuery(mode, filters, exact, literal)
  const recurring = weekly && query.date ? weekday(query.date) : undefined
  if (recurring) delete query.date
  const label = [
    feedModes[mode],
    recurring && `每周${weekdays[recurring]}`,
    ...describe(query).map((row) => row.label),
    exact && '只看原词',
    literal && '整句匹配',
  ]
    .filter(Boolean)
    .join(' · ')
  const id = Array.from(crypto.getRandomValues(new Uint8Array(16)), (v) =>
    v.toString(16).padStart(2, '0'),
  ).join('')
  return {
    id,
    label: label
      .slice(0, 80)
      .replace(/\p{Cs}$/u, '')
      .trimEnd(),
    query,
    ...(recurring ? { weekday: recurring } : {}),
  }
}

/** Only resolved public filters, never the input sentence, account, history or owner-specific scope. */
export function publicSearch(
  mode: FeedMode,
  filters: Filters,
  exact: boolean,
  blocked: string[],
  literal = false,
) {
  const query = ruleQuery(mode, filters, exact, literal)
  for (const key of personal) delete query[key]
  for (const key of ['keyword', 'subject']) {
    const value = query[key]
    if (
      value &&
      (/(本科|研究生|硕士|博士|新生|毕业生|留学生|年级|\d{2}[级届]|[大研][一二三四]|教职工|辅导员)/.test(
        value,
      ) ||
        (filters.audience && value.includes(filters.audience)) ||
        blocked.some((word) => value.toLowerCase().includes(word.toLowerCase())))
    ) {
      delete query[key]
    }
  }
  const url = new URL(resolveAppAssetUrl(''))
  url.hash = `/discover?${new URLSearchParams(query)}`
  return { query, href: url.href }
}
