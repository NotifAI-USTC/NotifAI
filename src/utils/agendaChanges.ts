import { isRecord } from '../stores/settingsPersistence'
import { isDay } from './agenda'
import { isValidApiBaseUrl } from './apiBaseUrl'
import request, { ApiConfigurationError } from './request'
import { DataValidationError, isValidIsoTimestamp, isValidNoticeId } from './validation'

const limit = 200
const kinds = ['created', 'metadata', 'content', 'markdown', 'ai', 'withdrawn']
export interface AgendaChange {
  noticeId: string
  changedAt: string | null
  previousDeadline: string | null
  deadline: string | null
  kind: string
}

/** Consume pages atomically: skipping even one malformed event would lose its cursor forever. */
export async function getAgendaChanges(cursor: number, signal: AbortSignal) {
  const url = import.meta.env.VITE_API_BASE_URL?.trim()
  if (import.meta.env.VITE_USE_MOCK === 'true' || !isValidApiBaseUrl(url, window.location.origin)) {
    throw new ApiConfigurationError('当前环境无法检查通知变更')
  }
  const { data } = await request.get<unknown>('/notices/changes', {
    params: { cursor, limit },
    signal,
    suppressGlobalError: true,
    maxContentLength: 1024 * 1024,
  })
  if (
    !isRecord(data) ||
    !Array.isArray(data.items) ||
    data.items.length > limit ||
    typeof data.hasMore !== 'boolean'
  ) {
    throw new DataValidationError('变更页无效')
  }
  const items: AgendaChange[] = []
  let next = cursor
  for (const item of data.items) {
    if (
      !isRecord(item) ||
      typeof item.cursor !== 'number' ||
      !Number.isSafeInteger(item.cursor) ||
      item.cursor <= next ||
      !isValidNoticeId(item.noticeId) ||
      typeof item.sourceId !== 'string' ||
      item.sourceId.length > 200 ||
      typeof item.revision !== 'number' ||
      !Number.isSafeInteger(item.revision) ||
      item.revision < 0 ||
      typeof item.kind !== 'string' ||
      !kinds.includes(item.kind) ||
      (item.changedAt !== null && !isValidIsoTimestamp(item.changedAt)) ||
      (item.previousDeadline !== null && !isDay(item.previousDeadline)) ||
      (item.deadline !== null && !isDay(item.deadline))
    ) {
      throw new DataValidationError('通知变更记录无效')
    }
    items.push({
      noticeId: item.noticeId,
      kind: item.kind,
      changedAt: item.changedAt,
      previousDeadline: item.previousDeadline,
      deadline: item.deadline,
    })
    next = item.cursor
  }
  if (next !== data.nextCursor || (data.hasMore && next === cursor))
    throw new DataValidationError('变更游标无效')
  return { items, nextCursor: next, hasMore: data.hasMore }
}
