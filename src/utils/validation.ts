import type {
  CalendarItem,
  CalendarListResponse,
  DeadlineItem,
  DeadlineListResponse,
  DeadlineOccurrence,
  NoticeCategoryItem,
  NoticeBatchResponse,
  NoticeContentType,
  NoticeItem,
  NoticeListResponse,
  SourceItem,
  StatsResponse,
} from '../types/notice'
import {
  isNoticeCategoryKey,
  isNoticeContentType,
  normalizeNoticeSource,
  NOTICE_CATEGORY_DEFINITIONS,
} from '../types/notice'

import { deadlineItemKey, isDeadlineTime, isOccurrenceId } from './deadlines'

const LIMITS = {
  id: 128,
  title: 500,
  source: 200,
  summary: 10_000,
  detail: 2_000,
  html: 500_000,
  url: 4_096,
  attachmentName: 500,
  attachments: 50,
  categoriesPerNotice: 3,
  notices: 1_000,
  total: 10_000_000,
} as const

const NOTICE_ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$/
const DATE_PATTERN = /^(\d{4})-(\d{2})-(\d{2})$/
const ISO_TIMESTAMP_PATTERN =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?:Z|[+-]\d{2}:?\d{2})?$/
const MIN_DATE_YEAR = 2000
const MAX_DATE_YEAR = 2100

export class DataValidationError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'DataValidationError'
  }
}

/**
 * 通知列表通过运行时校验后的结果。
 *
 * invalidItemCount 是服务端原始 items 中未通过校验的条目数量。它不是后端
 * API 字段，用于向用户说明页面中被安全跳过的数据。
 */
export interface ValidatedNoticeListResponse extends NoticeListResponse {
  invalidItemCount: number
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function expectRecord(value: unknown, path: string): Record<string, unknown> {
  if (!isRecord(value)) {
    throw new DataValidationError(`${path} 必须是对象`)
  }
  return value
}

function expectString(value: unknown, path: string, maxLength: number, allowEmpty = false): string {
  if (typeof value !== 'string') {
    throw new DataValidationError(`${path} 必须是字符串`)
  }
  if ((!allowEmpty && value.length === 0) || value.length > maxLength) {
    throw new DataValidationError(`${path} 长度无效`)
  }
  return value
}

function optionalString(value: unknown, maxLength: number, defaultValue = ''): string {
  if (value === undefined || value === null) return defaultValue
  if (typeof value !== 'string') return defaultValue
  return value.length > maxLength ? value.slice(0, maxLength) : value
}

export function isValidIsoTimestamp(value: unknown): value is string {
  if (typeof value !== 'string' || value.length > 100) return false
  const match = ISO_TIMESTAMP_PATTERN.exec(value)
  if (!match) return false

  const year = Number(value.slice(0, 4))
  const month = Number(value.slice(5, 7))
  const day = Number(value.slice(8, 10))
  const hour = Number(value.slice(11, 13))
  const minute = Number(value.slice(14, 16))
  const seconds = value.length >= 19 && value[16] === ':' ? Number(value.slice(17, 19)) : 0
  const daysInMonth = [31, isLeapYear(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]

  if (
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > daysInMonth[month - 1]! ||
    hour > 23 ||
    minute > 59 ||
    seconds > 59
  ) {
    return false
  }

  const timezone = value.match(/(?:Z|[+-])(\d{2}):?(\d{2})$/)
  if (timezone && (Number(timezone[1]) > 23 || Number(timezone[2]) > 59)) return false
  return !Number.isNaN(Date.parse(value))
}

function isLeapYear(year: number): boolean {
  return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0)
}

function optionalIsoTimestamp(value: unknown, path: string): string | null {
  if (value === undefined || value === null) return null
  if (!isValidIsoTimestamp(value)) {
    throw new DataValidationError(`${path} 必须是 ISO8601 时间字符串或 null`)
  }
  return value
}

function parseNoticeContentType(value: unknown, path: string): NoticeContentType | null {
  if (value === undefined || value === null) return null
  if (!isNoticeContentType(value)) {
    throw new DataValidationError(`${path} 必须是支持的内容类型或 null`)
  }
  return value
}

function normalizeDateInput(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  if (!trimmed) return null
  // 接受 "YYYY-MM-DD" 或 ISO 日期时间（取日期部分）
  const match = DATE_PATTERN.exec(trimmed)
  if (match) return trimmed.slice(0, 10)
  // 尝试从 ISO 字符串中提取日期部分，如 2026-07-31T00:00:00.000Z
  const isoMatch = /^(\d{4})-(\d{2})-(\d{2})[T\s]/.exec(trimmed)
  if (isoMatch) return trimmed.slice(0, 10)
  return null
}

function expectDate(value: unknown, path: string): string {
  const date = normalizeDateInput(value)
  if (!date) {
    throw new DataValidationError(`${path} 必须使用 YYYY-MM-DD 格式`)
  }
  const match = DATE_PATTERN.exec(date)
  if (!match) {
    throw new DataValidationError(`${path} 必须使用 YYYY-MM-DD 格式`)
  }

  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  if (year < MIN_DATE_YEAR || year > MAX_DATE_YEAR) {
    throw new DataValidationError(`${path} 年份必须在 ${MIN_DATE_YEAR} 到 ${MAX_DATE_YEAR} 之间`)
  }
  const parsed = new Date(Date.UTC(year, month - 1, day))
  if (
    parsed.getUTCFullYear() !== year ||
    parsed.getUTCMonth() !== month - 1 ||
    parsed.getUTCDate() !== day
  ) {
    throw new DataValidationError(`${path} 不是有效日期`)
  }
  return date
}

export function assertDateOnly(value: unknown, path = '日期'): string {
  return expectDate(value, path)
}

/** 解析可为空的日期字段；null/undefined/空字符串归一化为 null。 */
export function optionalDate(value: unknown, path: string): string | null {
  if (value === undefined || value === null || value === '') return null
  return expectDate(value, path)
}

export function normalizeHttpUrl(value: unknown, baseUrl?: string): string | null {
  if (typeof value !== 'string' || value.length === 0 || value.length > LIMITS.url) {
    return null
  }

  try {
    const url = baseUrl ? new URL(value, baseUrl) : new URL(value)
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) {
      return null
    }
    return url.href
  } catch {
    return null
  }
}

/** 允许作为通知来源和正文图片来源的机构域名及其子域。 */
export function isTrustedNoticeHost(hostname: string): boolean {
  const host = hostname.toLowerCase()
  return (
    host === 'ustc.edu.cn' ||
    host.endsWith('.ustc.edu.cn') ||
    host === 'ustclug.org' ||
    host.endsWith('.ustclug.org')
  )
}

export function normalizeTrustedNoticeUrl(value: unknown): string | null {
  const href = normalizeHttpUrl(value)
  if (!href) return null

  const url = new URL(href)
  if (url.protocol !== 'https:' || !isTrustedNoticeHost(url.hostname)) {
    return null
  }
  return href
}

function expectHttpUrl(value: unknown, path: string): string {
  const url = normalizeHttpUrl(value)
  if (!url) {
    throw new DataValidationError(`${path} 必须是无凭据的 HTTP(S) URL`)
  }
  return url
}

/** 非空但不受信任的来源地址清空，避免一条坏字段丢弃整条通知。 */
function optionalTrustedNoticeUrl(value: unknown): string {
  if (value === undefined || value === null || value === '') return ''
  return normalizeTrustedNoticeUrl(value) ?? ''
}

export function assertNoticeId(value: unknown, path = '通知 ID'): string {
  if (!isValidNoticeId(value)) {
    throw new DataValidationError(`${path} 格式无效`)
  }
  return value
}

export function isValidNoticeId(value: unknown): value is string {
  return typeof value === 'string' && NOTICE_ID_PATTERN.test(value)
}

function parseSourceId(record: Record<string, unknown>, path: string) {
  return record.sourceId === undefined
    ? {}
    : { sourceId: expectString(record.sourceId, `${path}.sourceId`, LIMITS.source) }
}

function parseRevision(record: Record<string, unknown>, path: string) {
  const revision = record.revision
  if (revision === undefined) return {}
  if (
    revision !== null &&
    (typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision < 0)
  ) {
    throw new DataValidationError(`${path}.revision 必须是非负整数或 null`)
  }
  return { revision }
}

function parseNoticeMetadata(record: Record<string, unknown>, path: string): Partial<NoticeItem> {
  const fields: Partial<NoticeItem> = {
    ...parseSourceId(record, path),
    ...parseRevision(record, path),
  }
  const { canonicalId, analysisStatus, matchField, matchSnippet } = record
  if (record.activityPreview !== undefined) {
    if (typeof record.activityPreview !== 'boolean')
      throw new DataValidationError(`${path}.activityPreview 必须为布尔值`)
    fields.activityPreview = record.activityPreview
  }
  if (Array.isArray(record.attachmentAnalysis)) {
    fields.attachmentAnalysis = record.attachmentAnalysis
      .slice(0, 50)
      .flatMap((entry) => {
        if (typeof entry === 'string') return entry.length <= 800 ? [entry] : []
        if (!isRecord(entry) || typeof entry.name !== 'string' || !Array.isArray(entry.candidates))
          return []
        const name = entry.name.slice(0, 200)
        return entry.candidates.slice(0, 10).flatMap((candidate) => {
          if (
            !isRecord(candidate) ||
            typeof candidate.evidence !== 'string' ||
            typeof candidate.date !== 'string' ||
            typeof candidate.page !== 'number' ||
            !Number.isSafeInteger(candidate.page)
          )
            return []
          return [
            name +
              ' · 第 ' +
              candidate.page +
              ' 页 · ' +
              candidate.date.slice(0, 10) +
              '：' +
              candidate.evidence.slice(0, 320),
          ]
        })
      })
      .slice(0, 50)
  }
  if (record.analysisDetails !== undefined) {
    fields.analysisDetails =
      record.analysisDetails === null
        ? null
        : expectRecord(record.analysisDetails, `${path}.analysisDetails`)
  }
  if (canonicalId !== undefined) {
    fields.canonicalId =
      canonicalId === null ? null : assertNoticeId(canonicalId, `${path}.canonicalId`)
  }
  for (const field of ['metadataUpdatedAt', 'contentUpdatedAt', 'analysisUpdatedAt'] as const) {
    if (record[field] !== undefined)
      fields[field] = optionalIsoTimestamp(record[field], `${path}.${field}`)
  }
  // 旧后端的 unknown 表示无可靠分析状态，不能当作已完成或导致整条通知丢失。
  if (analysisStatus != null && analysisStatus !== 'unknown') {
    if (
      analysisStatus !== 'pending' &&
      analysisStatus !== 'failed' &&
      analysisStatus !== 'unavailable' &&
      analysisStatus !== 'completed' &&
      analysisStatus !== 'needs_review'
    ) {
      throw new DataValidationError(`${path}.analysisStatus 无效`)
    }
    fields.analysisStatus = analysisStatus
  }
  if (matchField !== undefined) {
    if (
      matchField !== null &&
      matchField !== 'title' &&
      matchField !== 'source' &&
      matchField !== 'aiSummary' &&
      matchField !== 'cleanContent'
    ) {
      throw new DataValidationError(`${path}.matchField 无效`)
    }
    fields.matchField = matchField
  }
  if (matchSnippet !== undefined) {
    fields.matchSnippet =
      matchSnippet === null ? null : expectString(matchSnippet, `${path}.matchSnippet`, 1200, true)
  }
  return fields
}

function occurrenceId(value: unknown, path: string): string {
  if (!isOccurrenceId(value)) throw new DataValidationError(`${path} 不是有效截止事项 ID`)
  return value
}

function deadlineTime(value: unknown, path: string): string | null {
  if (value === null) return null
  if (!isDeadlineTime(value)) throw new DataValidationError(`${path} 必须为 HH:MM 或 null`)
  return value
}

function deadlineLabel(value: unknown, path: string): string {
  const label = expectString(value, path, LIMITS.detail).trim()
  if (!label) throw new DataValidationError(`${path} 不能为空`)
  return label
}

function stageMetadata(item: Record<string, unknown>, path: string) {
  if (item.before !== undefined && typeof item.before !== 'boolean') {
    throw new DataValidationError(`${path}.before 必须是布尔值`)
  }
  return {
    ...(item.before !== undefined && { before: item.before }),
    ...(item.sessionId !== undefined && {
      sessionId: item.sessionId === null ? null : occurrenceId(item.sessionId, `${path}.sessionId`),
    }),
  }
}

function parseOccurrences(record: Record<string, unknown>, path: string) {
  const raw = record.deadlineOccurrences
  if (raw === undefined) return {}
  if (!Array.isArray(raw) || raw.length > 20) {
    throw new DataValidationError(`${path}.deadlineOccurrences 必须是至多 20 项的数组`)
  }
  const seen = new Set<string>()
  const deadlineOccurrences = raw.map((value, index): DeadlineOccurrence => {
    const key = `${path}.deadlineOccurrences[${index}]`
    const item = expectRecord(value, key)
    const id = occurrenceId(item.occurrenceId, `${key}.occurrenceId`)
    if (seen.has(id)) throw new DataValidationError(`${key} 存在重复截止事项 ID`)
    seen.add(id)
    const date = expectDate(item.date, `${key}.date`)
    if (date !== item.date) throw new DataValidationError(`${key}.date 必须为 YYYY-MM-DD`)
    return {
      occurrenceId: id,
      ...stageMetadata(item, key),
      date,
      label: deadlineLabel(item.label, `${key}.label`),
      time: deadlineTime(item.time, `${key}.time`),
      audience: item.audience === null ? null : deadlineLabel(item.audience, `${key}.audience`),
    }
  })
  return { deadlineOccurrences }
}

function parseNoticeFields(
  record: Record<string, unknown>,
  path: string,
  light: boolean,
): NoticeItem {
  return {
    ...parseNoticeMetadata(record, path),
    id: assertNoticeId(record.id, `${path}.id`),
    title: expectString(record.title, `${path}.title`, LIMITS.title),
    source: normalizeNoticeSource(expectString(record.source, `${path}.source`, LIMITS.source)),
    categories: parseNoticeCategories(record.categories, `${path}.categories`),
    contentType: parseNoticeContentType(record.contentType, `${path}.contentType`),
    publishDate: optionalDate(record.publishDate, `${path}.publishDate`),
    aiSummary: optionalString(record.aiSummary, LIMITS.summary),
    ...parseOccurrences(record, path),
    deadline: record.deadline == null ? null : expectDate(record.deadline, `${path}.deadline`),
    targetAudience: optionalString(record.targetAudience, LIMITS.detail),
    coreAction: optionalString(record.coreAction, LIMITS.detail),
    originUrl: optionalTrustedNoticeUrl(record.originUrl),
    cleanContent: light ? '' : optionalString(record.cleanContent, LIMITS.html),
    attachments: [],
    firstSeen: optionalIsoTimestamp(record.firstSeen, `${path}.firstSeen`),
    lastCrawl: optionalIsoTimestamp(record.lastCrawl, `${path}.lastCrawl`),
  }
}

function parseNoticeCategories(value: unknown, path: string): NoticeItem['categories'] {
  if (!Array.isArray(value) || value.length > LIMITS.categoriesPerNotice) {
    throw new DataValidationError(`${path} 必须是至多 ${LIMITS.categoriesPerNotice} 项的数组`)
  }

  const categories: NoticeItem['categories'] = []
  const seen = new Set<string>()
  value.forEach((key, index) => {
    if (!isNoticeCategoryKey(key)) {
      throw new DataValidationError(`${path}[${index}] 不是支持的分类 key`)
    }
    if (seen.has(key)) {
      throw new DataValidationError(`${path}[${index}] 存在重复分类`)
    }
    seen.add(key)
    categories.push(key)
  })
  return categories
}

function parseAttachments(
  record: Record<string, unknown>,
  path: string,
): NoticeItem['attachments'] {
  if (record.attachments === undefined || record.attachments === null) {
    return []
  }
  if (!Array.isArray(record.attachments) || record.attachments.length > LIMITS.attachments) {
    throw new DataValidationError(`${path}.attachments 必须是至多 ${LIMITS.attachments} 项的数组`)
  }

  return record.attachments.map((attachment, index) => {
    const item = expectRecord(attachment, `${path}.attachments[${index}]`)
    return {
      name: expectString(item.name, `${path}.attachments[${index}].name`, LIMITS.attachmentName),
      url: expectHttpUrl(item.url, `${path}.attachments[${index}].url`),
    }
  })
}

export function parseNoticeItem(value: unknown, path = 'notice', light = false): NoticeItem {
  const record = expectRecord(value, path)
  const notice = parseNoticeFields(record, path, light)
  notice.attachments = parseAttachments(record, path)
  return notice
}

/**
 * 校验服务端返回的不透明翻页标记，不解码或修改游标。
 */
function parseNextCursor(value: unknown): string | null {
  return value == null ? null : expectString(value, 'response.nextCursor', 4096)
}

/**
 * 解析列表响应。
 *
 * 对于单条非法记录，默认跳过并记录 console.warn，而不是让整页失败，
 * 这样后端个别脏数据不会阻塞整个通知流。
 */
export function parseNoticeListResponse(
  value: unknown,
  light = false,
): ValidatedNoticeListResponse {
  const record = expectRecord(value, 'response')

  if (!Array.isArray(record.items)) {
    throw new DataValidationError('response.items 必须是数组')
  }

  if (record.items.length > LIMITS.notices) {
    throw new DataValidationError(`response.items 长度不能超过 ${LIMITS.notices}`)
  }

  const items: NoticeItem[] = []
  const seenIds = new Set<string>()
  record.items.forEach((item, index) => {
    let parsed: NoticeItem
    try {
      parsed = parseNoticeItem(item, `response.items[${index}]`, light)
    } catch (error) {
      // 跳过单条非法记录，避免整页失败
      console.warn(
        `[NotifAI] 跳过第 ${index + 1} 条非法通知数据:`,
        error instanceof Error ? error.message : String(error),
      )
      return
    }
    // 重复 ID 属于结构性问题，拒绝整页
    if (seenIds.has(parsed.id)) {
      throw new DataValidationError(`response.items[${index}] 存在重复通知 ID: ${parsed.id}`)
    }
    seenIds.add(parsed.id)
    items.push(parsed)
  })

  const total = record.total
  if (total !== null) {
    if (
      typeof total !== 'number' ||
      !Number.isSafeInteger(total) ||
      total < 0 ||
      total > LIMITS.total
    ) {
      throw new DataValidationError('response.total 无效')
    }
    if (total < items.length) throw new DataValidationError('response.total 小于实际返回的通知数量')
  }
  return {
    items,
    total,
    invalidItemCount: record.items.length - items.length,
    nextCursor: parseNextCursor(record.nextCursor),
    ...(record.snapshot !== undefined && {
      snapshot: optionalIsoTimestamp(record.snapshot, 'response.snapshot'),
    }),
  }
}

/**
 * 解析日历轻量条目。
 *
 * 与完整 NoticeItem 不同，CalendarItem 只要求 id/title/source/publishDate/deadline，
 * 用于日历渲染（GET /notices/calendar）。
 */
export function parseCalendarItem(value: unknown, path = 'calendarItem'): CalendarItem {
  const record = expectRecord(value, path)
  const projection = parseOccurrences(record, path)
  const deadline = record.deadline == null ? null : expectDate(record.deadline, `${path}.deadline`)
  return {
    ...parseSourceId(record, path),
    ...parseRevision(record, path),
    ...(record.updatedAt !== undefined && {
      updatedAt: optionalIsoTimestamp(record.updatedAt, `${path}.updatedAt`),
    }),
    id: assertNoticeId(record.id, `${path}.id`),
    title: expectString(record.title, `${path}.title`, LIMITS.title),
    source: normalizeNoticeSource(expectString(record.source, `${path}.source`, LIMITS.source)),
    contentType: parseNoticeContentType(record.contentType, `${path}.contentType`),
    publishDate: optionalDate(record.publishDate, `${path}.publishDate`),
    ...projection,
    deadline: projection.deadlineOccurrences?.some((point) => point.date === deadline)
      ? deadline
      : null,
  }
}

/** 解析日历轻量列表响应，单条非法记录跳过并告警。 */
export function parseCalendarListResponse(value: unknown): CalendarListResponse {
  const record = expectRecord(value, 'response')
  if (!Array.isArray(record.items)) {
    throw new DataValidationError('response.items 必须是数组')
  }
  if (record.items.length > LIMITS.notices) {
    throw new DataValidationError(`response.items 长度不能超过 ${LIMITS.notices}`)
  }

  const items: CalendarItem[] = []
  const seenIds = new Set<string>()
  record.items.forEach((item, index) => {
    let parsed: CalendarItem
    try {
      parsed = parseCalendarItem(item, `response.items[${index}]`)
    } catch (error) {
      console.warn(
        `[NotifAI] 跳过第 ${index + 1} 条非法日历数据:`,
        error instanceof Error ? error.message : String(error),
      )
      return
    }
    if (seenIds.has(parsed.id)) {
      throw new DataValidationError(`response.items[${index}] 存在重复通知 ID: ${parsed.id}`)
    }
    seenIds.add(parsed.id)
    items.push(parsed)
  })

  const total =
    record.total === undefined || record.total === null
      ? items.length
      : typeof record.total === 'number' &&
          Number.isSafeInteger(record.total) &&
          record.total >= items.length &&
          record.total <= LIMITS.total
        ? record.total
        : null
  if (total === null) {
    throw new DataValidationError('response.total 无效')
  }
  if (record.truncated !== undefined && typeof record.truncated !== 'boolean') {
    throw new DataValidationError('response.truncated 必须是布尔值')
  }

  return {
    items,
    total,
    truncated: record.truncated === true,
    ...(record.nextCursor !== undefined && { nextCursor: parseNextCursor(record.nextCursor) }),
    ...(record.items.length !== items.length && {
      invalidItemCount: record.items.length - items.length,
    }),
  }
}

/** 解析即将截止轻量条目（GET /notices/deadlines）。 */
export function parseDeadlineItem(value: unknown, path = 'deadlineItem'): DeadlineItem {
  const record = expectRecord(value, path)
  return {
    ...parseSourceId(record, path),
    id: assertNoticeId(record.id, `${path}.id`),
    title: expectString(record.title, `${path}.title`, LIMITS.title),
    source: normalizeNoticeSource(expectString(record.source, `${path}.source`, LIMITS.source)),
    contentType: parseNoticeContentType(record.contentType, `${path}.contentType`),
    publishDate: optionalDate(record.publishDate, `${path}.publishDate`),
    deadline: expectDate(record.deadline, `${path}.deadline`),
    ...stageMetadata(record, path),
    ...(record.occurrenceId !== undefined && {
      occurrenceId:
        record.occurrenceId === null
          ? null
          : occurrenceId(record.occurrenceId, `${path}.occurrenceId`),
    }),
    ...(record.deadlineLabel !== undefined && {
      deadlineLabel:
        record.deadlineLabel === null
          ? null
          : deadlineLabel(record.deadlineLabel, `${path}.deadlineLabel`),
    }),
    ...(record.deadlineTime !== undefined && {
      deadlineTime: deadlineTime(record.deadlineTime, `${path}.deadlineTime`),
    }),
    aiSummary: optionalString(record.aiSummary, LIMITS.summary),
    targetAudience: optionalString(record.targetAudience, LIMITS.detail),
  }
}

/** 每个阶段独立一行；只有同一通知的同一阶段才重复。 */
export function parseDeadlineListResponse(value: unknown): DeadlineListResponse {
  const record = expectRecord(value, 'response')
  if (!Array.isArray(record.items)) {
    throw new DataValidationError('response.items 必须是数组')
  }
  if (record.items.length > 500) {
    throw new DataValidationError('response.items 长度不能超过 500')
  }

  const items: DeadlineItem[] = []
  const seenIds = new Set<string>()
  record.items.forEach((item, index) => {
    let parsed: DeadlineItem
    try {
      parsed = parseDeadlineItem(item, `response.items[${index}]`)
    } catch (error) {
      console.warn(
        `[NotifAI] 跳过第 ${index + 1} 条非法截止通知数据:`,
        error instanceof Error ? error.message : String(error),
      )
      return
    }
    const key = deadlineItemKey(parsed)
    if (seenIds.has(key)) {
      throw new DataValidationError(`response.items[${index}] 存在重复截止事项: ${key}`)
    }
    seenIds.add(key)
    items.push(parsed)
  })

  if (
    typeof record.total !== 'number' ||
    !Number.isSafeInteger(record.total) ||
    record.total < 0 ||
    record.total > LIMITS.total
  ) {
    throw new DataValidationError('response.total 无效')
  }
  if (record.total < items.length) {
    throw new DataValidationError('response.total 小于实际返回的通知数量')
  }

  return { items, total: record.total }
}

/** 解析批量详情响应（POST /notices/batch）。 */
export function parseNoticeBatchResponse(value: unknown, light = false): NoticeBatchResponse {
  const record = expectRecord(value, 'response')
  if (!Array.isArray(record.items)) {
    throw new DataValidationError('response.items 必须是数组')
  }
  if (record.items.length > LIMITS.notices) {
    throw new DataValidationError(`response.items 长度不能超过 ${LIMITS.notices}`)
  }

  const items: NoticeItem[] = []
  record.items.forEach((item, index) => {
    try {
      items.push(parseNoticeItem(item, `response.items[${index}]`, light))
    } catch (error) {
      console.warn(
        `[NotifAI] 批量详情跳过第 ${index + 1} 条非法通知数据:`,
        error instanceof Error ? error.message : String(error),
      )
    }
  })

  const missing: string[] = []
  if (record.missing !== undefined && record.missing !== null) {
    if (!Array.isArray(record.missing) || record.missing.length > LIMITS.notices) {
      throw new DataValidationError(`response.missing 必须是至多 ${LIMITS.notices} 项的数组`)
    }
    const seenMissing = new Set<string>()
    record.missing.forEach((id, index) => {
      const validId = assertNoticeId(id, `response.missing[${index}]`)
      if (seenMissing.has(validId)) {
        throw new DataValidationError(`response.missing[${index}] 存在重复 ID`)
      }
      seenMissing.add(validId)
    })
    missing.push(...seenMissing)
  }

  return { items, missing }
}

/** 解析来源列表响应（GET /sources）。 */
export function parseSourceListResponse(value: unknown): SourceItem[] {
  if (!Array.isArray(value) || value.length > 2000) {
    throw new DataValidationError('sources 必须是至多 2000 项的数组')
  }
  const names = new Set<string>()
  return value.map((item, index) => {
    const record = expectRecord(item, `sources[${index}]`)
    const id =
      record.id == null ? undefined : expectString(record.id, `sources[${index}].id`, LIMITS.source)
    const name = expectString(record.name, `sources[${index}].name`, LIMITS.source)
    const group = expectString(record.group, `sources[${index}].group`, LIMITS.source)
    if (names.has(name)) {
      throw new DataValidationError(`sources[${index}].name 存在重复来源`)
    }
    names.add(name)
    const noticeCount = record.noticeCount
    if (typeof noticeCount !== 'number' || !Number.isInteger(noticeCount) || noticeCount < 0) {
      throw new DataValidationError(`sources[${index}].noticeCount 必须是非负整数`)
    }
    return { id, name, group, noticeCount }
  })
}

/** 解析分类列表响应（GET /categories）。 */
export function parseCategoryListResponse(value: unknown): NoticeCategoryItem[] {
  if (!Array.isArray(value) || value.length !== NOTICE_CATEGORY_DEFINITIONS.length) {
    throw new DataValidationError(
      `categories 必须是包含 ${NOTICE_CATEGORY_DEFINITIONS.length} 项的数组`,
    )
  }

  const categories: NoticeCategoryItem[] = []
  const seen = new Set<string>()
  value.forEach((item, index) => {
    const record = expectRecord(item, `categories[${index}]`)
    if (!isNoticeCategoryKey(record.key)) {
      throw new DataValidationError(`categories[${index}].key 不是支持的分类 key`)
    }
    if (seen.has(record.key)) {
      throw new DataValidationError(`categories[${index}].key 存在重复分类`)
    }
    seen.add(record.key)

    const noticeCount = record.noticeCount
    if (typeof noticeCount !== 'number' || !Number.isInteger(noticeCount) || noticeCount < 0) {
      throw new DataValidationError(`categories[${index}].noticeCount 必须是非负整数`)
    }
    categories.push({
      key: record.key,
      name: expectString(record.name, `categories[${index}].name`, LIMITS.source),
      description: expectString(
        record.description,
        `categories[${index}].description`,
        LIMITS.detail,
      ),
      noticeCount,
    })
  })
  return categories
}

/** 解析聚合统计响应（GET /stats）。 */
export function parseStatsResponse(value: unknown): StatsResponse {
  const record = expectRecord(value, 'stats')
  const nonNegativeInt = (field: string, fallback: number): number => {
    const raw = record[field]
    if (typeof raw !== 'number' || !Number.isInteger(raw) || raw < 0) return fallback
    return raw
  }

  const total = nonNegativeInt('total', 0)
  const sourceCount = nonNegativeInt('sourceCount', 0)
  const last7DaysDdl = nonNegativeInt('last7DaysDdl', 0)
  const last24hNew = nonNegativeInt('last24hNew', 0)

  let lastCrawlAt: string | null = null
  if (record.lastCrawlAt != null) {
    if (typeof record.lastCrawlAt !== 'string' || record.lastCrawlAt.length > 100) {
      throw new DataValidationError('stats.lastCrawlAt 必须是字符串')
    }
    if (isValidIsoTimestamp(record.lastCrawlAt)) {
      lastCrawlAt = record.lastCrawlAt
    }
  }

  return { total, sourceCount, last7DaysDdl, last24hNew, lastCrawlAt }
}
