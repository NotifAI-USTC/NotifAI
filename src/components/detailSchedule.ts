import { actionable, type Action, type Session } from '../schedule/api'

export const statusLabels = {
  active: '',
  cancelled: '已取消',
  withdrawn: '已撤回',
  superseded: '已被新版替代',
}
export const verificationLabels = {
  explicit: '原文明确',
  verified: '已人工核验',
  inferred: '推断日期，待核对',
  conflict: '日期冲突，待核对',
  legacy: '旧版日期，待核对',
  unknown: '时间待核对',
}

export const UNKNOWN_AUDIENCE = '适用对象未注明'

function audienceFor(session: Session, action: Action) {
  return action.audience || session.audience || UNKNOWN_AUDIENCE
}

// Only collapse explicit role distinctions. A preference is not a qualification check.
function otherRole(audience: string, role: string) {
  if (/学生|本科生|研究生|新生|博士生|硕士生|申请人|同学/.test(audience)) {
    if (audience.includes(role)) return false
    if (role === '本科生') return /研究生|硕士生|博士生/.test(audience)
    if (role === '研究生') return audience.includes('本科生')
    return false
  }
  return /学院|院系|单位|秘书|教务|导师|教师|辅导员|管理员|教职工/.test(audience)
}

export function groupActions(session: Session, role: string, selected: string) {
  const groups = new Map<string, Action[]>()
  for (const action of session.actions) {
    const audience = audienceFor(session, action)
    const actions = groups.get(audience)
    if (actions) actions.push(action)
    else groups.set(audience, [action])
  }
  return Array.from(groups, ([audience, actions]) => {
    const index = actions.findIndex((a) => a.id === selected)
    if (index > 0) actions.unshift(...actions.splice(index, 1))
    const other = otherRole(audience, role)
    return {
      audience,
      actions,
      other,
      unknown: audience === UNKNOWN_AUDIENCE,
      priority: index >= 0 ? 0 : other ? 3 : role && audience.includes(role) ? 1 : 2,
    }
  }).sort((a, b) => a.priority - b.priority)
}

function moment(day: string, time: string) {
  return time ? `${day} ${time}` : day
}

export function actionTime(action: Action) {
  if (!action.date) return '时间待核对'
  const date = moment(action.date, action.time)
  if (action.kind === 'event') {
    const end = moment(action.endDate || action.date, action.endTime)
    return (action.endTime || (action.endDate && action.endDate !== action.date)) && end !== date
      ? `${date} 至 ${end}`
      : date
  }
  const start = moment(action.startDate, action.startTime)
  const range = action.startDate && start !== date ? `${start} 至 ` : ''
  return `${range}${date}${action.before ? '前' : ''}`
}

export function deadlineState(action: Action, now: string) {
  if (!actionable(action) || !['registration', 'submission', 'window'].includes(action.kind))
    return ''
  const today = now.slice(0, 10)
  const dated = action.date < today || (action.date === today && action.before && !action.time)
  if (dated || (action.time && `${action.date}T${action.time}` <= now)) return '已截止'
  if (action.date === today) return action.time ? '今日截止' : '今日截止，具体时刻未注明'
  if (action.startDate && action.startDate > today) return '尚未开放'
  if (action.startDate && action.startTime && `${action.startDate}T${action.startTime}` > now)
    return '尚未开放'
  return ''
}
