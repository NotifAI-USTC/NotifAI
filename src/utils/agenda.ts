import type { NoticeItem } from '../types/notice'
import { beijingMinute, type Action, type Session } from '../schedule/api'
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
import { isValidIsoTimestamp, isValidNoticeId, normalizeTrustedNoticeUrl } from './validation'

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
  verification?: Action['verification']
  reason?: string
  startDate?: string
  startTime?: string
  endDate?: string
  endTime?: string
  before?: boolean
  capacityLimited?: boolean
}
export interface AgendaTask {
  actionId?: string
  actionKind?: Action['kind']
  sessionId?: string
  originUrl?: string
  location?: string
  version?: number
  cancelled?: boolean
  changeReason?: string
  personalConfirm?: boolean
  autoRemind?: boolean
  manualOnly?: boolean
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
  // The last reviewed extraction is independent of personal additions and removals.
  materialBase?: string[]
  materialProposal?: string[]
  materialRevision?: number
  materialAnalyzedAt?: string
  keptDates?: boolean
  reviewLater?: boolean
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
function optionalText(value: unknown, max = 4096) {
  return value === undefined || (typeof value === 'string' && value.length <= max)
}
function optionalFlag(value: unknown) {
  return value === undefined || typeof value === 'boolean'
}
const verificationStates = ['explicit', 'verified', 'inferred', 'conflict', 'legacy', 'unknown']
const actionKinds = [
  'registration',
  'submission',
  'event',
  'window',
  'result',
  'publication',
  'other',
]
function isMilestone(value: unknown): value is Milestone {
  return (
    isRecord(value) &&
    isDay(value.date) &&
    (value.occurrenceId === undefined || isOccurrenceId(value.occurrenceId)) &&
    (value.time === '' || isDeadlineTime(value.time)) &&
    text(value.label) &&
    (value.audience === '' || text(value.audience, 4096)) &&
    (value.evidence === '' || text(value.evidence, 4096)) &&
    (value.verification === undefined ||
      verificationStates.some((state) => value.verification === state)) &&
    optionalText(value.reason) &&
    optionalFlag(value.before) &&
    optionalFlag(value.capacityLimited) &&
    (value.startDate === undefined || value.startDate === '' || isDay(value.startDate)) &&
    (value.endDate === undefined || value.endDate === '' || isDay(value.endDate)) &&
    (value.startTime === undefined || value.startTime === '' || isDeadlineTime(value.startTime)) &&
    (value.endTime === undefined || value.endTime === '' || isDeadlineTime(value.endTime))
  )
}
function materialList(value: unknown): value is string[] {
  return Array.isArray(value) && value.length <= 100 && value.every((item) => text(item))
}
export function isTask(value: unknown): value is AgendaTask {
  return (
    isRecord(value) &&
    isValidNoticeId(value.id) &&
    (value.noticeId === null || isValidNoticeId(value.noticeId)) &&
    (value.originUrl === undefined ||
      value.originUrl === '' ||
      !!normalizeTrustedNoticeUrl(value.originUrl)) &&
    optionalText(value.location, 8195) &&
    optionalText(value.changeReason) &&
    optionalFlag(value.cancelled) &&
    optionalFlag(value.personalConfirm) &&
    optionalFlag(value.autoRemind) &&
    optionalFlag(value.manualOnly) &&
    optionalFlag(value.keptDates) &&
    optionalFlag(value.reviewLater) &&
    (value.materialBase === undefined || materialList(value.materialBase)) &&
    (value.materialProposal === undefined || materialList(value.materialProposal)) &&
    (value.materialAnalyzedAt === undefined || isValidIsoTimestamp(value.materialAnalyzedAt)) &&
    (value.materialRevision === undefined ||
      (typeof value.materialRevision === 'number' &&
        Number.isSafeInteger(value.materialRevision) &&
        value.materialRevision >= 0)) &&
    (value.actionId === undefined
      ? value.actionKind === undefined &&
        value.sessionId === undefined &&
        value.version === undefined
      : !!value.noticeId &&
        !value.manualOnly &&
        isOccurrenceId(value.actionId) &&
        isOccurrenceId(value.sessionId) &&
        actionKinds.some((kind) => value.actionKind === kind) &&
        typeof value.version === 'number' &&
        Number.isSafeInteger(value.version) &&
        value.version >= 0) &&
    text(value.source, 240) &&
    text(value.title, 800) &&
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
    (!value.actionId ||
      (value.deadlines.length === 1 &&
        value.deadlines[0].occurrenceId === value.actionId &&
        (value.proposed === null ||
          value.proposed.length === 0 ||
          (value.proposed.length === 1 && value.proposed[0].occurrenceId === value.actionId)))) &&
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

export function materialKey(name: string) {
  return name.normalize('NFKC').trim().replace(/\s+/g, ' ')
}

export function noticeMaterials(notice: NoticeItem) {
  const raw = notice.analysisDetails?.materials
  const names = new Map<string, string>()
  if (Array.isArray(raw)) {
    for (const item of raw) {
      if (names.size === 100) break
      if (!text(item)) continue
      const key = materialKey(item)
      if (!names.has(key)) names.set(key, item.trim())
    }
  }
  return {
    names: [...names.values()],
    complete:
      materialList(raw) &&
      (notice.analysisStatus === 'completed' || (!notice.analysisStatus && raw.length > 0)),
  }
}

export function missingMaterials(names: string[], existing: string[]) {
  const known = new Set(existing.map(materialKey))
  return names.filter((name) => !known.has(materialKey(name)))
}

export function appendMaterials(task: AgendaTask, names: string[]) {
  const additions = missingMaterials(
    names,
    task.materials.map((item) => item.text),
  )
  if (task.materials.length + additions.length > 100) return null
  return task.materials.concat(additions.map((text) => ({ text, checked: false })))
}

function materialVersion(notice: NoticeItem) {
  return {
    materialRevision: notice.revision ?? undefined,
    materialAnalyzedAt: notice.analysisUpdatedAt ?? undefined,
  }
}

function initialMaterials(notice?: NoticeItem) {
  if (!notice) return { materials: [] }
  const { names, complete } = noticeMaterials(notice)
  return {
    materials: names.map((text) => ({ text, checked: false })),
    ...(complete && { materialBase: names, ...materialVersion(notice) }),
  }
}

export function olderMaterials(task: AgendaTask, notice: NoticeItem) {
  if (task.materialRevision !== undefined && notice.revision !== task.materialRevision)
    return notice.revision == null || notice.revision < task.materialRevision
  return (
    !!task.materialAnalyzedAt &&
    (!notice.analysisUpdatedAt ||
      Date.parse(notice.analysisUpdatedAt) < Date.parse(task.materialAnalyzedAt))
  )
}

function sameMaterials(a: string[], b: string[]) {
  return a.length === b.length && missingMaterials(a, b).length === 0
}

/** Only complete analyses can supersede an outstanding proposal, including an explicit empty list. */
export function reconcileMaterials(task: AgendaTask, notice: NoticeItem): AgendaTask {
  if (task.noticeId !== notice.id || olderMaterials(task, notice)) return task
  const { names, complete } = noticeMaterials(notice)
  if (!complete) return task
  // Old snapshots have no reliable history. Never label a personal item as removed.
  let base = task.materialBase
  if (!base) {
    const personal = new Set(task.materials.map((item) => materialKey(item.text)))
    base = names.filter((name) => personal.has(materialKey(name)))
  }
  const unchanged = sameMaterials(base, names)
  const sameProposal = task.materialProposal
    ? !unchanged && sameMaterials(task.materialProposal, names)
    : unchanged
  const version = materialVersion(notice)
  if (
    task.materialBase &&
    sameProposal &&
    task.materialRevision === version.materialRevision &&
    task.materialAnalyzedAt === version.materialAnalyzedAt
  )
    return task
  return {
    ...task,
    ...version,
    materialBase: base,
    materialProposal: unchanged ? undefined : names,
    reviewLater: sameProposal ? task.reviewLater : undefined,
  }
}

export function hasDateChange(task: AgendaTask) {
  return !!(task.cancelled || task.proposed)
}

export function needsReview(task: AgendaTask) {
  return (hasDateChange(task) && !task.keptDates) || !!task.materialProposal
}

export function canAdoptDates(task: AgendaTask) {
  return (
    !task.cancelled &&
    !!task.proposed &&
    (!task.actionId || task.proposed.length > 0) &&
    task.proposed.every(
      (item) => item.verification !== 'conflict' && item.verification !== 'unknown',
    )
  )
}

export function adoptDates(task: AgendaTask): Partial<AgendaTask> {
  return {
    deadlines: task.proposed!,
    proposed: null,
    personalConfirm: false,
    keptDates: undefined,
    reviewLater: undefined,
  }
}

/** A light/legacy response may only carry the primary deadline. Never interpret missing analysis as a deletion. */
export function noticeDates(notice: NoticeItem) {
  const raw = notice.analysisDetails?.deadlines
  const dates: Milestone[] = []
  let reliable = !notice.analysisStatus || notice.analysisStatus === 'completed'
  if (notice.deadlineOccurrences?.length === 0) return { dates, reliable }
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
        verification: reliable ? 'verified' : 'legacy',
        before: point.before,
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
    originUrl: normalizeTrustedNoticeUrl(notice?.originUrl) ?? '',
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
    ...initialMaterials(notice),
    deadlines: notice ? noticeDates(notice).dates : [],
    proposed: null,
    personalDate: '',
    remindAt: '',
    snoozedUntil: '',
    notifiedAt: '',
    updatedAt: new Date().toISOString(),
  }
}

function actionDate(action: Action): Milestone {
  const {
    date,
    time,
    label,
    audience,
    evidence,
    verification,
    reason,
    startDate,
    startTime,
    endDate,
    endTime,
    capacityLimited,
    before,
  } = action
  return {
    occurrenceId: action.id,
    date,
    time,
    label,
    audience,
    evidence,
    verification,
    reason,
    startDate,
    startTime,
    endDate,
    endTime,
    capacityLimited,
    before,
  }
}

export function taskLink(task: AgendaTask) {
  return task.actionId
    ? `action:${task.actionId}`
    : task.noticeId
      ? `notice:${task.noticeId}`
      : null
}

function sessionLocation(session: Session) {
  return session.location.includes(session.campus)
    ? session.location
    : [session.campus, session.location].filter(Boolean).join(' · ')
}

export function actionTask(
  session: Session,
  action: Action,
  confirmed: boolean,
  notice?: NoticeItem,
): AgendaTask {
  const task = newTask()
  const kind = action.kind
  return {
    ...task,
    title: session.title,
    source: session.source,
    type: kind === 'event' ? '活动' : kind === 'registration' ? '报名与申请' : '学业',
    noticeId: session.noticeId,
    originUrl: normalizeTrustedNoticeUrl(session.originUrl) ?? '',
    location: sessionLocation(session),
    actionId: action.id,
    sessionId: session.id,
    actionKind: kind,
    version: action.version,
    personalConfirm: action.verification === 'inferred' && confirmed,
    autoRemind: action.verification === 'explicit' || action.verification === 'verified',
    cancelled: false,
    changeReason: '',
    deadlines: [actionDate(action)],
    ...initialMaterials(notice),
  }
}

/** Compare with the last accepted arrangement, not the intermediate version returned by a poll. */
export function reconcileAction(task: AgendaTask, sessions: Session[]): AgendaTask {
  const session = sessions.find((s) => s.id === task.sessionId && s.noticeId === task.noticeId)
  const action = session?.actions.find((a) => a.id === task.actionId)
  if (action && action.version < task.version!) return task
  const status = session?.status === 'active' ? action?.status : session?.status
  const cancelled = status !== 'active'
  const reason =
    status === 'cancelled'
      ? '已取消'
      : status === 'withdrawn'
        ? '原文已撤回'
        : status === 'superseded'
          ? '该版本已被替代'
          : !status
            ? '原文或该动作已移除'
            : ''
  const dates = action && isDay(action.date) ? [actionDate(action)] : []
  const accepted = sameDates(task.deadlines, dates)
  const proposed = accepted ? null : dates
  const version = action?.version ?? task.version
  const location = session ? sessionLocation(session) : task.location
  const originUrl = normalizeTrustedNoticeUrl(session?.originUrl) || task.originUrl
  if (
    task.version === version &&
    task.cancelled === cancelled &&
    task.changeReason === reason &&
    task.location === location &&
    task.originUrl === originUrl &&
    (task.proposed === proposed ||
      (task.proposed && proposed && sameDates(task.proposed, proposed)))
  )
    return task
  return {
    ...task,
    proposed,
    version,
    location,
    originUrl,
    cancelled,
    changeReason: reason,
    keptDates: undefined,
    reviewLater: undefined,
    personalConfirm: !!task.personalConfirm && accepted && task.version === version && !cancelled,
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
        item.audience === b[i].audience &&
        item.verification === b[i].verification &&
        item.evidence === b[i].evidence &&
        item.reason === b[i].reason &&
        item.before === b[i].before &&
        item.capacityLimited === b[i].capacityLimited &&
        item.startDate === b[i].startDate &&
        item.startTime === b[i].startTime &&
        item.endDate === b[i].endDate &&
        item.endTime === b[i].endTime,
    )
  )
}
export function dateSummary(dates: Milestone[]): string {
  return (
    dates
      .map((point) => {
        const from =
          point.startDate &&
          (point.startDate !== point.date || (point.startTime && point.startTime !== point.time))
            ? `${[point.startDate, point.startTime].filter(Boolean).join(' ')} 至 `
            : ''
        const end = point.endDate || point.date
        const until =
          end !== point.date || (point.endTime && point.endTime !== point.time)
            ? ` 至 ${[end, point.endTime].filter(Boolean).join(' ')}`
            : ''
        return `${from}${deadlineText(point)}${until}`
      })
      .join('、') || '未注明'
  )
}

function trusted(point: Milestone) {
  return point.verification === 'explicit' || point.verification === 'verified'
}

export function activeDates(task: AgendaTask): Milestone[] {
  if (task.cancelled || task.manualOnly) return []
  const dates = task.proposed ?? task.deadlines
  if (dates.every(trusted)) return dates
  if (task.proposed || !task.personalConfirm) return dates.filter(trusted)
  return dates.filter(
    (point) => point.verification !== 'conflict' && point.verification !== 'unknown',
  )
}

/** Official times are Beijing civil times. Manual inputs and previously saved alarms stay device-local. */
export function automaticReminder(task: AgendaTask): string {
  if (!task.actionId || !task.autoRemind || task.cancelled) return ''
  const point = (task.proposed ?? task.deadlines)[0]
  if (!point || !trusted(point)) return ''
  const start = Date.parse(`${point.date}T${point.time || '09:00'}:00+08:00`)
  const minutes = task.actionKind === 'event' && point.time ? 60 : 1440
  return localMinute(new Date(start - minutes * 60_000))
}
export function reminderTime(task: AgendaTask) {
  if (task.cancelled || (task.actionId && !activeDates(task).length)) return ''
  return task.snoozedUntil || task.remindAt || automaticReminder(task)
}
export function lateReminder(task: AgendaTask) {
  if (!task.snoozedUntil && !task.remindAt) return false
  const dates = activeDates(task)
  return [task.snoozedUntil, task.remindAt].some((manual) => {
    if (!manual || !optionalMinute(manual)) return false
    const when = beijingMinute(new Date(manual))
    return dates.some((point) => expired(point, when))
  })
}
export function expired(point: Milestone, now: string) {
  return (
    point.date < now.slice(0, 10) ||
    (point.date === now.slice(0, 10) && (point.time ? point.time <= now.slice(11) : !!point.before))
  )
}
export function matchesView(task: AgendaTask, view: TaskView, now: string): boolean {
  if (task.hidden || view === '已隐藏') return task.hidden && view === '已隐藏'
  if (task.completedAt || view === '已完成') return !!task.completedAt && view === '已完成'
  if (view === '全部待办') return true
  if (task.cancelled) return false
  const later = task.snoozedUntil > now
  if (view === '稍后') return later
  const beijing = beijingMinute(new Date(now))
  const today = beijing.slice(0, 10)
  const dates = activeDates(task)
  if (view === '逾期') {
    return (
      (!!task.personalDate && task.personalDate < today) ||
      dates.some((point) => expired(point, beijing))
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
  const reminder = reminderTime(task)
  return !!(
    inRange(task.personalDate) ||
    dates.some((point) => inRange(point.date)) ||
    (reminder && inRange(beijingMinute(new Date(reminder)).slice(0, 10)))
  )
}

export function agendaIcs(tasks: AgendaTask[]): string | null {
  const events: IcsEvent[] = []
  for (const task of tasks) {
    const dates = task.cancelled ? task.deadlines.filter(trusted) : activeDates(task)
    for (const [index, point] of dates.entries()) {
      const uid =
        task.actionKind === 'event' && task.sessionId
          ? `session-${task.sessionId}`
          : task.noticeId && (point.occurrenceId || task.deadlines.length === 1)
            ? deadlineUid(task.noticeId, point.occurrenceId ?? null)
            : `task-${task.id}-due-${index}`
      events.push({
        uid,
        start: point.date,
        beijingTime: point.time || null,
        title: `${task.cancelled ? '已取消 · ' : ''}${task.title} · ${point.label}`,
        description: [task.source, dateSummary([point]), task.originUrl].filter(Boolean).join('\n'),
        cancelled: task.cancelled,
        location: task.location,
        endDate: task.actionKind === 'event' ? point.endDate : undefined,
        endTime: task.actionKind === 'event' ? point.endTime : undefined,
        updatedAt: task.updatedAt,
      })
    }
    if (task.cancelled) continue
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
    return '已下载一次性日历文件。'
  } catch {
    return '无法导出日历，请检查浏览器下载权限后重试'
  }
}
