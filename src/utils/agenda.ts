import type { NoticeItem } from '../types/notice'
import { isRecord } from '../stores/settingsPersistence'
import { formatLocalDate, parseLocalDate, shiftLocalDays } from './date'
import { buildMonthIcs, downloadIcs, type IcsEvent } from './ics'
import {
  deadlinePoints,
  deadlineText,
  deadlineUid,
  isOccurrenceId,
  isDeadlineTime,
} from './deadlines'
import { isValidIsoTimestamp, isValidNoticeId } from './validation'

export const taskTypes = ['报名与申请', '学业', '活动', '其他'] as const
export const taskViews = [
  '全部待办',
  '今天',
  '明天',
  '未来七天',
  '本月',
  '逾期',
  '稍后',
  '已完成',
  '已隐藏',
] as const
export type TaskView = (typeof taskViews)[number]
export interface Milestone {
  occurrenceId?: string
  date: string
  time: string
  label: string
  audience: string
  evidence: string
}
export interface AgendaTask {
  id: string
  noticeId: string | null
  source: string
  title: string
  type: (typeof taskTypes)[number]
  important: boolean
  hidden: boolean
  completedAt: string | null
  notes: string
  actions: string[]
  materials: { text: string; checked: boolean }[]
  deadlines: Milestone[]
  proposed: Milestone[] | null
  personalDate: string
  remindAt: string
  snoozedUntil: string
  notifiedAt: string
  updatedAt: string
}

export function isDay(value: unknown): value is string {
  return (
    typeof value === 'string' &&
    value >= '2000-01-01' &&
    value <= '2100-12-31' &&
    !!parseLocalDate(value)
  )
}
export function localMinute(date: Date): string {
  return `${formatLocalDate(date)}T${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`
}
function optionalMinute(value: unknown): boolean {
  return (
    value === '' ||
    (typeof value === 'string' &&
      value[10] === 'T' &&
      isDay(value.slice(0, 10)) &&
      isDeadlineTime(value.slice(11)) &&
      localMinute(new Date(value)) === value)
  )
}
function text(value: unknown, max = 2000): value is string {
  return typeof value === 'string' && value.length <= max && !!value.trim()
}
function isMilestone(value: unknown): value is Milestone {
  return (
    isRecord(value) &&
    isDay(value.date) &&
    (value.occurrenceId === undefined || isOccurrenceId(value.occurrenceId)) &&
    (value.time === '' || isDeadlineTime(value.time)) &&
    text(value.label) &&
    (value.audience === '' || text(value.audience)) &&
    (value.evidence === '' || text(value.evidence, 4000))
  )
}
export function isTask(value: unknown): value is AgendaTask {
  return (
    isRecord(value) &&
    isValidNoticeId(value.id) &&
    (value.noticeId === null || isValidNoticeId(value.noticeId)) &&
    text(value.source, 200) &&
    text(value.title, 500) &&
    taskTypes.some((type) => type === value.type) &&
    typeof value.important === 'boolean' &&
    typeof value.hidden === 'boolean' &&
    (value.completedAt === null || isValidIsoTimestamp(value.completedAt)) &&
    typeof value.notes === 'string' &&
    value.notes.length <= 10000 &&
    Array.isArray(value.actions) &&
    value.actions.length <= 100 &&
    value.actions.every((item) => text(item)) &&
    Array.isArray(value.materials) &&
    value.materials.length <= 100 &&
    value.materials.every(
      (item) => isRecord(item) && text(item.text) && typeof item.checked === 'boolean',
    ) &&
    Array.isArray(value.deadlines) &&
    value.deadlines.length <= 100 &&
    value.deadlines.every(isMilestone) &&
    (value.proposed === null ||
      (Array.isArray(value.proposed) &&
        value.proposed.length <= 100 &&
        value.proposed.every(isMilestone))) &&
    (value.personalDate === '' || isDay(value.personalDate)) &&
    optionalMinute(value.remindAt) &&
    optionalMinute(value.snoozedUntil) &&
    optionalMinute(value.notifiedAt) &&
    isValidIsoTimestamp(value.updatedAt)
  )
}

function strings(value: unknown): string[] {
  return Array.isArray(value)
    ? [...new Set(value.filter((item) => text(item)).map((item) => item.trim()))].slice(0, 100)
    : []
}

/** A light/legacy response may only carry the primary deadline. Never interpret missing analysis as a deletion. */
export function noticeDates(notice: NoticeItem) {
  const raw =
    notice.deadlineOccurrences?.length === 0 ? undefined : notice.analysisDetails?.deadlines
  const dates: Milestone[] = []
  let reliable = !notice.analysisStatus || notice.analysisStatus === 'completed'
  if (notice.deadlineOccurrences?.length) {
    for (const point of deadlinePoints(notice)) {
      // Evidence stays local and is only attached to an exact matching phase.
      const detail = Array.isArray(raw)
        ? raw.find(
            (row) =>
              isRecord(row) &&
              row.label === point.label &&
              row.date === point.date &&
              (row.time ?? null) === point.time &&
              (row.audience ?? null) === point.audience,
          )
        : undefined
      dates.push({
        occurrenceId: point.occurrenceId!,
        date: point.date,
        time: point.time ?? '',
        label: point.label,
        audience: point.audience ?? '',
        evidence: isRecord(detail) && text(detail.evidence, 4000) ? detail.evidence : '',
      })
    }
    return { dates, reliable }
  }
  if (raw != null && !Array.isArray(raw)) reliable = false
  if (Array.isArray(raw)) {
    for (const entry of raw) {
      if (!isRecord(entry)) {
        reliable = false
        continue
      }
      const point = {
        date: entry.date,
        time: entry.time ?? '',
        label: entry.label,
        audience: entry.audience ?? '',
        evidence: entry.evidence,
      }
      if (!isMilestone(point) || !point.evidence || dates.length >= 99) {
        reliable = false
        continue
      }
      dates.push(point)
    }
  }
  if (isDay(notice.deadline) && !dates.some((point) => point.date === notice.deadline)) {
    dates.push({ date: notice.deadline, time: '', label: '通知截止', audience: '', evidence: '' })
  }
  dates.sort(
    (a, b) =>
      a.date.localeCompare(b.date) ||
      a.time.localeCompare(b.time) ||
      a.label.localeCompare(b.label),
  )
  return { dates, reliable }
}

export function newTask(notice?: NoticeItem): AgendaTask {
  const details = notice?.analysisDetails
  const actions = strings(details?.actions)
  if (!actions.length && notice?.coreAction.trim()) actions.push(notice.coreAction)
  const academic = notice?.categories.some((key) =>
    ['course_selection', 'exam', 'course_info', 'graduation', 'research'].includes(key),
  )
  const application = notice && /报名|申请|申报/.test([notice.title, ...actions].join(' '))
  return {
    id: Array.from(crypto.getRandomValues(new Uint32Array(4)), (n) =>
      n.toString(16).padStart(8, '0'),
    ).join(''),
    noticeId: notice?.id ?? null,
    source: notice?.source ?? '个人',
    title: notice?.title ?? '',
    type: application
      ? '报名与申请'
      : academic
        ? '学业'
        : notice?.categories.includes('campus_event')
          ? '活动'
          : '其他',
    important: false,
    hidden: false,
    completedAt: null,
    notes: '',
    actions,
    materials: strings(details?.materials).map((text) => ({ text, checked: false })),
    deadlines: notice ? noticeDates(notice).dates : [],
    proposed: null,
    personalDate: '',
    remindAt: '',
    snoozedUntil: '',
    notifiedAt: '',
    updatedAt: new Date().toISOString(),
  }
}

export function sameDates(a: Milestone[], b: Milestone[]): boolean {
  return (
    a.length === b.length &&
    a.every(
      (item, i) =>
        item.date === b[i].date &&
        item.time === b[i].time &&
        item.occurrenceId === b[i].occurrenceId &&
        item.label === b[i].label &&
        item.audience === b[i].audience,
    )
  )
}
export function dateSummary(dates: Milestone[]): string {
  return dates.map(deadlineText).join('、') || '未注明'
}
export function reminderTime(task: AgendaTask) {
  return task.snoozedUntil || task.remindAt
}
export function matchesView(task: AgendaTask, view: TaskView, now: string): boolean {
  if (task.hidden || view === '已隐藏') return task.hidden && view === '已隐藏'
  if (task.completedAt || view === '已完成') return !!task.completedAt && view === '已完成'
  if (view === '全部待办') return true
  const later = task.snoozedUntil > now
  if (view === '稍后') return later
  const today = now.slice(0, 10)
  if (view === '逾期') {
    return (
      (!!task.personalDate && task.personalDate < today) ||
      task.deadlines.some(
        (point) =>
          point.date < today ||
          (point.date === today && !!point.time && point.time < now.slice(11)),
      )
    )
  }
  const inRange = (day: string) => {
    switch (view) {
      case '今天':
        return day === today
      case '明天':
        return day === shiftLocalDays(today, 1)
      case '未来七天':
        return day >= today && day <= shiftLocalDays(today, 6)!
      case '本月':
        return day.slice(0, 7) === today.slice(0, 7)
    }
  }
  // Snooze defers attention, not official deadlines. Keep the latter visible even while snoozed.
  return !!(
    inRange(task.personalDate) ||
    task.deadlines.some((point) => inRange(point.date)) ||
    inRange(reminderTime(task).slice(0, 10))
  )
}

export function agendaIcs(tasks: AgendaTask[]): string | null {
  const events: IcsEvent[] = []
  for (const task of tasks) {
    for (const [index, point] of task.deadlines.entries()) {
      const uid =
        task.noticeId && (point.occurrenceId || task.deadlines.length === 1)
          ? deadlineUid(task.noticeId, point.occurrenceId ?? null)
          : `task-${task.id}-due-${index}`
      events.push({
        uid,
        start: point.date,
        beijingTime: point.time || null,
        title: `${task.title} · ${point.label}`,
        description: `${task.source}\n截止: ${deadlineText(point)}`,
        updatedAt: task.updatedAt,
      })
    }
    const personal = { description: task.source, updatedAt: task.updatedAt }
    if (task.personalDate)
      events.push({
        ...personal,
        uid: `task-${task.id}-personal`,
        start: task.personalDate,
        title: `${task.title} · 个人截止`,
      })
    const reminder = reminderTime(task)
    if (reminder && !task.completedAt && !task.hidden)
      events.push({
        ...personal,
        uid: `task-${task.id}-reminder`,
        start: reminder.slice(0, 10),
        localTime: reminder.slice(11),
        title: `${task.title} · 个人提醒`,
      })
  }
  return events.length ? buildMonthIcs(events) : null
}
export function exportTasks(tasks: AgendaTask[]): string {
  try {
    const calendar = agendaIcs(tasks)
    if (!calendar) return '所选事项没有可导出的日期'
    downloadIcs('notifai-agenda.ics', calendar)
    return ''
  } catch {
    return '无法导出日历，请检查浏览器下载权限后重试'
  }
}
