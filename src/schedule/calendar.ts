import type { CalendarItem } from '../types/notice'
import { activeDates, reminderTime, type AgendaTask, type Milestone } from '../utils/agenda'
import { deadlinePoints, deadlineText, deadlineUid, type DeadlinePoint } from '../utils/deadlines'
import type { IcsEvent } from '../utils/ics'
import { actionable, beijingMinute, type Action, type Session } from './api'

export const layerLabels = {
  event: '活动',
  deadline: '截止',
  personal: '我的安排',
  publish: '发布记录',
}
export type Layers = Record<keyof typeof layerLabels, boolean>
export interface CalendarEvent {
  uid: string
  start: string
  time: string
  name: string
  source: string
  noticeId: string | null
  type: keyof Layers | 'reminder'
  notice?: CalendarItem
  point?: DeadlinePoint
  session?: Session
  action?: Action
  task?: AgendaTask
  milestone?: Milestone
  personalDate?: boolean
  reminder?: boolean
  cancelled?: boolean
  conflict?: boolean
  starred?: boolean
}
interface CalendarInput {
  start: string
  end: string
  notices: CalendarItem[]
  sessions: Session[]
  tasks: AgendaTask[]
  layers: Layers
  role: string
  sources?: string[]
  starred: string[]
  blocked: string[]
}

export function eventLabel(event: CalendarEvent) {
  if (event.type === 'reminder') return '个人提醒'
  if (event.type === 'personal') return '个人截止'
  if (event.type === 'publish') return '发布'
  return layerLabels[event.type]
}

/** 取消只能落回已经确认过的日期；订阅预览与日历共用同一条开场记录。 */
export function sessionOpening(session: Session) {
  if (!session.category || (session.status !== 'active' && session.status !== 'cancelled')) return
  return (
    session.actions.find((a) => a.kind === 'event' && actionable(a)) ??
    session.actions.find(
      (a) =>
        a.kind === 'event' &&
        a.status === 'cancelled' &&
        a.date &&
        (a.verification === 'explicit' || a.verification === 'verified'),
    )
  )
}

export function eventLocation(session: Session) {
  return [
    !session.location.includes(session.campus) && session.campus,
    session.location,
    session.mode,
  ]
    .filter(Boolean)
    .join(' · ')
}

export function eventSlot(event: CalendarEvent) {
  if (!event.time) return event.type === 'event' ? '具体时段待定' : ''
  const { endDate, endTime } = event.action ?? event.milestone ?? {}
  if (!endTime || event.type !== 'event') return event.time
  const date = endDate && endDate !== event.start ? endDate + ' ' : ''
  return `${event.time} – ${date}${endTime}`
}

function dateOrder(a: CalendarEvent, b: CalendarEvent) {
  return (
    a.start.localeCompare(b.start) ||
    Number(a.type === 'publish') - Number(b.type === 'publish') ||
    (a.time || '99:99').localeCompare(b.time || '99:99') ||
    Number(!!b.task) - Number(!!a.task) ||
    Number(!!b.starred) - Number(!!a.starred) ||
    a.name.localeCompare(b.name) ||
    a.uid.localeCompare(b.uid)
  )
}

/** 半开区间：前一场刚结束不冲突；只知开场时，只能判断同刻或落在已知区间内。 */
function markConflicts(ordered: CalendarEvent[]) {
  let previous: CalendarEvent | undefined
  let latestEnd = 0
  let lastStart = 0
  for (const event of ordered) {
    if (event.type !== 'event' || event.cancelled || !event.time) continue
    const start = Date.parse(`${event.start}T${event.time}:00+08:00`)
    const { endDate, endTime } = event.action ?? event.milestone ?? {}
    const end = endTime ? Date.parse(`${endDate || event.start}T${endTime}:00+08:00`) : start
    if (previous && (start < latestEnd || start === lastStart)) {
      previous.conflict = true
      event.conflict = true
    }
    if (end >= latestEnd || start >= latestEnd) {
      previous = event
      latestEnd = Math.max(start, end)
    }
    lastStart = start
  }
}

/** 先按公开动作标识合并，再叠加个人字段。名称相近、同日、同一通知都不足以合并。 */
export function calendarEventsFor(input: CalendarInput) {
  const { layers, role, sources, notices, sessions, tasks } = input
  const inRange = (day: string) => day >= input.start && day <= input.end
  const hidden = (title: string) => input.blocked.some((word) => title.includes(word))
  const byId = new Map<string, CalendarEvent>()
  const bySession = new Map(sessions.map((s) => [s.id, s]))
  const openings = new Map<string, CalendarEvent>()
  const secondary = new Map<string, CalendarEvent | null>()
  for (const session of sessions) {
    const action = sessionOpening(session)
    if (!action || !inRange(action.date)) continue
    const event: CalendarEvent = {
      type: 'event',
      uid: `session-${session.id}`,
      start: action.date,
      time: action.time,
      name: session.title,
      source: session.source,
      noticeId: session.noticeId,
      session,
      action,
      cancelled: session.status === 'cancelled' || action.status === 'cancelled',
      starred:
        input.starred.includes(session.sourceId) ||
        session.sources.some((s) => input.starred.includes(s.sourceId)),
    }
    openings.set(action.id, event)
    // 已从转载原文加入的安排沿用其本机标识，只在服务端明确合并且场次唯一时共用一行。
    for (const source of session.sources) {
      if (source.noticeId === session.noticeId) continue
      const key = `${source.noticeId}:${action.date}:${action.time}`
      secondary.set(key, secondary.has(key) ? null : event)
    }
    if (
      layers.event &&
      !hidden(session.title) &&
      (!sources ||
        sources.includes(session.source) ||
        session.sources.some((s) => sources.includes(s.source)))
    )
      byId.set(event.uid, event)
  }
  if (layers.deadline || layers.publish) {
    for (const notice of notices) {
      if ((sources && !sources.includes(notice.source)) || hidden(notice.title)) continue
      const common = {
        notice,
        source: notice.source,
        noticeId: notice.id,
        starred: !!notice.sourceId && input.starred.includes(notice.sourceId),
      }
      let sameDay = false
      if (layers.deadline) {
        for (const point of deadlinePoints(notice)) {
          if (!inRange(point.date) || (role && (point.audience || '对象未注明') !== role)) continue
          const uid = deadlineUid(notice.id, point.occurrenceId)
          const time = point.before ? `${point.time || point.date}前` : point.time
          const related = point.sessionId ? bySession.get(point.sessionId) : undefined
          const opening = related && sessionOpening(related)
          const context =
            opening && [opening.date + ' 场', related?.campus].filter(Boolean).join(' · ')
          const name = [time, point.label, point.audience, notice.title, context]
            .filter(Boolean)
            .join(' · ')
          byId.set(uid, {
            ...common,
            uid,
            name,
            start: point.date,
            time: point.time || '',
            type: 'deadline',
            point,
          })
          if (point.date === notice.publishDate) sameDay = true
        }
      }
      if (layers.publish && notice.publishDate && inRange(notice.publishDate) && !sameDay) {
        const uid = `${notice.id}-publish`
        byId.set(uid, {
          ...common,
          uid,
          name: notice.title,
          start: notice.publishDate,
          time: '',
          type: 'publish',
        })
      }
    }
  }
  if (layers.personal) {
    for (const task of tasks) {
      if (task.hidden || task.completedAt || task.cancelled) continue
      const common = { task, name: task.title, source: task.source, noticeId: task.noticeId }
      const reminder = reminderTime(task)
      const minute = reminder && beijingMinute(new Date(reminder))
      let personalMerged = false
      let reminderMerged = false
      const dates = activeDates(task)
      for (const [index, date] of dates.entries()) {
        const id = date.occurrenceId ?? task.actionId
        const opening = task.actionKind === 'event'
        const uid =
          opening && task.sessionId
            ? `session-${task.sessionId}`
            : task.noticeId && (id || dates.length === 1)
              ? deadlineUid(task.noticeId, id ?? null)
              : `task-${task.id}-due-${index}`
        const current =
          byId.get(uid) ??
          (opening && id
            ? (openings.get(id) ?? secondary.get(`${task.noticeId}:${date.date}:${date.time}`))
            : undefined)
        if (!current && !inRange(date.date)) continue
        const event: CalendarEvent = current ?? {
          ...common,
          uid,
          start: date.date,
          time: date.time,
          type: opening ? 'event' : 'deadline',
          point: { ...date, occurrenceId: id ?? null },
        }
        event.task = task
        event.milestone = date
        if (task.personalDate === event.start && !personalMerged)
          event.personalDate = personalMerged = true
        if (minute && `${event.start}T${event.time}` === minute)
          event.reminder = reminderMerged = true
        byId.set(event.uid, event)
      }
      if (!personalMerged && inRange(task.personalDate)) {
        const uid = `task-${task.id}-personal`
        byId.set(uid, { ...common, uid, start: task.personalDate, time: '', type: 'personal' })
      }
      if (!reminderMerged && minute && inRange(minute.slice(0, 10))) {
        const uid = `task-${task.id}-reminder`
        byId.set(uid, {
          ...common,
          uid,
          start: minute.slice(0, 10),
          time: minute.slice(11),
          type: 'reminder',
        })
      }
    }
  }
  const ordered = Array.from(byId.values()).sort(dateOrder)
  markConflicts(ordered)
  return ordered
}

export function calendarExport(event: CalendarEvent): IcsEvent {
  const { action, session, point, notice, task } = event
  const location = session
    ? eventLocation(session)
    : event.type === 'event'
      ? task?.location
      : undefined
  let detail = event.start
  if (event.type === 'deadline' && point) detail = `截止日期: ${deadlineText(point)}`
  if (event.type === 'publish') detail = `发布日期: ${event.start}`
  if (event.type === 'event') detail = `开场: ${event.start} ${eventSlot(event)}`
  return {
    uid: event.uid,
    start: event.start,
    beijingTime: event.time || null,
    endDate: event.type === 'event' ? (action ?? event.milestone)?.endDate : undefined,
    endTime: event.type === 'event' ? (action ?? event.milestone)?.endTime : undefined,
    location,
    cancelled: event.cancelled,
    revision: action?.version ?? notice?.revision,
    updatedAt: session?.updatedAt ?? notice?.updatedAt ?? task?.updatedAt,
    title: `${event.cancelled ? '已取消 · ' : ''}${eventLabel(event)} · ${event.name}`,
    description: `来源: ${event.source}\n${detail}`,
  }
}
