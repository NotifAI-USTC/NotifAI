import type { CalendarItem, DeadlineItem, DeadlineOccurrence } from '../types/notice'
import { parseLocalDate } from './date'

export type DeadlinePoint = Omit<DeadlineOccurrence, 'occurrenceId'> & {
  occurrenceId: string | null
}

export function isOccurrenceId(value: unknown): value is string {
  return typeof value === 'string' && /^[0-9a-f]{32}$/.test(value)
}

export function isDeadlineTime(value: unknown): value is string {
  return typeof value === 'string' && /^(?:(?:[01]\d|2[0-3]):[0-5]\d|24:00)$/.test(value)
}

// Unknown time is an all-day deadline, not midnight. Keep ties deterministic across pages.
export function comparePoints(a: DeadlinePoint, b: DeadlinePoint): number {
  return (
    a.date.localeCompare(b.date) ||
    (a.time || '24:00').localeCompare(b.time || '24:00') ||
    a.label.localeCompare(b.label) ||
    (a.occurrenceId ?? '').localeCompare(b.occurrenceId ?? '')
  )
}

/** The compatibility date is a projection, never an extra event. */
export function deadlinePoints(
  notice: Pick<CalendarItem, 'deadline' | 'deadlineOccurrences'>,
): DeadlinePoint[] {
  if (notice.deadlineOccurrences?.length)
    return notice.deadlineOccurrences.slice().sort(comparePoints)
  return notice.deadline && parseLocalDate(notice.deadline)
    ? [{ date: notice.deadline, occurrenceId: null, label: '', time: null, audience: null }]
    : []
}

export function deadlineUid(id: string, occurrenceId: string | null) {
  return occurrenceId ? `${id}-deadline-${occurrenceId}` : `${id}-deadline`
}

export function deadlineText(point: Omit<DeadlinePoint, 'occurrenceId'>) {
  return [
    point.label,
    point.date + (point.before && !point.time ? '前' : ''),
    point.time && `${point.time}${point.before ? '前' : ''}（北京时间）`,
    point.audience,
  ]
    .filter(Boolean)
    .join(' ')
}

export function deadlineItemKey(item: DeadlineItem) {
  return item.occurrenceId ? `${item.id}:${item.occurrenceId}` : item.id
}

export function compareDeadlineItems(a: DeadlineItem, b: DeadlineItem) {
  return (
    a.deadline.localeCompare(b.deadline) ||
    (a.deadlineTime ?? '24:00').localeCompare(b.deadlineTime ?? '24:00') ||
    (a.deadlineLabel ?? '').localeCompare(b.deadlineLabel ?? '') ||
    deadlineItemKey(a).localeCompare(deadlineItemKey(b))
  )
}

export function deadlineItemTitle(item: DeadlineItem) {
  return [
    item.deadlineTime,
    item.deadlineLabel,
    item.occurrenceId && item.targetAudience,
    item.title,
  ]
    .filter(Boolean)
    .join(' · ')
}
