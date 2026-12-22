import { createPinia, disposePinia, setActivePinia, type Pinia } from 'pinia'
import { defineComponent, nextTick, ref } from 'vue'
import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useAccountStore } from '../stores/account'
import { ACCOUNT_STARTUP_READY, useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import {
  activeDates,
  agendaIcs,
  automaticReminder,
  isTask,
  lateReminder,
  localMinute,
  matchesView,
  newTask,
  needsReview,
  reminderTime,
} from '../utils/agenda'
import { fetchSchedule, type Action, type Session } from '../schedule/api'
import { getAgendaChanges } from '../utils/agendaChanges'
import { useAgenda, useAgendaReminders } from './useAgenda'
import { useAgendaBrief } from './useAgendaBrief'
import { useSnackbar } from './useSnackbar'
import TaskEditor from '../components/TaskEditor.vue'

const api = vi.hoisted(() => ({ get: vi.fn(), list: vi.fn(), batch: vi.fn(), notify: vi.fn() }))
vi.mock('../utils/request', () => ({
  default: { get: api.get },
  fetchNotices: api.list,
  fetchNoticesByIds: api.batch,
  ApiConfigurationError: class extends Error {},
}))
vi.mock('../utils/notification', () => ({ sendNotification: api.notify }))
vi.mock(import('../schedule/api'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchSchedule: vi.fn(),
}))

const day = '2026-12-31'
const timestamp = new Date(2026, 11, 31, 12, 0).toISOString()
function notice(patch: Partial<NoticeItem> = {}): NoticeItem {
  return {
    id: 'entry',
    title: '选课',
    source: '教务处',
    publishDate: day,
    deadline: day,
    categories: ['course_selection'],
    contentType: null,
    aiSummary: '',
    targetAudience: '',
    coreAction: '',
    originUrl: '',
    cleanContent: '',
    attachments: [],
    analysisStatus: 'completed',
    ...patch,
  }
}
const event = {
  cursor: 1,
  noticeId: 'entry',
  sourceId: 'source',
  revision: 2,
  kind: 'ai',
  changedAt: timestamp,
  previousDeadline: day,
  deadline: '2027-01-02',
}
const page = { data: { items: [event], nextCursor: 1, hasMore: false } }
let pinia: Pinia
enableAutoUnmount(afterEach)
beforeEach(() => {
  vi.useFakeTimers({
    toFake: ['Date', 'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval'],
  })
  vi.setSystemTime(new Date(2026, 11, 31, 12, 0))
  vi.stubEnv('VITE_API_BASE_URL', '/api')
  vi.stubEnv('VITE_USE_MOCK', 'false')
  pinia = createPinia()
  setActivePinia(pinia)
  api.list.mockResolvedValue({ items: [], invalidItemCount: 0 })
  api.batch.mockResolvedValue({ items: [notice({ deadline: '2027-01-02' })], missing: [] })
  api.get.mockResolvedValue(page)
})
afterEach(() => {
  disposePinia(pinia)
  vi.resetAllMocks()
  vi.unstubAllEnvs()
  vi.useRealTimers()
})

describe('local task lifecycle', () => {
  it('creates a single task from Detail only after startup, then archives it without dropping materials', async () => {
    const startup = ref(false)
    const wrapper = mount(TaskEditor, {
      props: {
        notice: notice({
          analysisDetails: { materials: ['成绩单', 42, '成绩单'], actions: ['在线提交'] },
        }),
      },
      global: {
        plugins: [pinia],
        provide: { [ACCOUNT_STARTUP_READY as symbol]: startup },
        stubs: {
          AgendaEditor: true,
          VCard: { template: '<div><slot /></div>' },
          VBtn: { template: '<button><slot /></button>' },
          VList: true,
          VMenu: true,
          VListItem: true,
        },
      },
    })
    expect(wrapper.get('button').attributes('disabled')).toBeDefined()
    const agenda = useAgenda()
    expect(agenda.save(newTask(notice()), 'notifai-agenda:v1:guest')).toBe(false)
    startup.value = true
    await nextTick()
    await wrapper.get('button').trigger('click')
    expect(agenda.snapshot.tasks).toMatchObject([
      {
        type: '学业',
        deadlines: [],
        materials: [{ text: '成绩单', checked: false }],
        actions: ['在线提交'],
      },
    ])
    expect(agenda.save(newTask(notice()), agenda.scope)).toBe(false)
    await wrapper
      .findAll('button')
      .find((button) => button.text() === '标记完成')!
      .trigger('click')
    agenda.reload()
    expect(agenda.snapshot.tasks[0]).toMatchObject({
      completedAt: timestamp,
      materials: [{ text: '成绩单' }],
    })
  })

  it('allows offline guest work only in a resolved guest scope and rejects unverified account access', () => {
    const agenda = useAgenda()
    const account = useAccountStore()
    const settings = useUserSettingsStore()
    const guest = agenda.scope
    const task = newTask(notice())
    expect(agenda.save(task, guest)).toBe(true)
    account.startupUnavailable = true
    expect(agenda.scope).toBe(guest)
    expect(agenda.update(agenda.snapshot.tasks[0], { important: true })).toBe(true)
    settings.scopeReady = false
    expect(agenda.scope).toBeNull()
    expect(agenda.snapshot.tasks).toEqual([])
    settings.scopeReady = true
    expect(agenda.snapshot.tasks[0].important).toBe(true)
    account.user = { id: 'guest', username: null, displayName: 'A' }
    expect(agenda.snapshot.tasks).toEqual([])
    settings.accountId = 'guest'
    expect(agenda.ready).toBe(false)
    account.cloudReady = true
    expect(agenda.scope).toBeNull()
    account.startupUnavailable = false
    expect(agenda.save(task, guest)).toBe(false)
    expect(agenda.save({ ...task, notes: '仅账号可读' }, agenda.scope)).toBe(true)
    account.loggingOut = true
    expect(agenda.ready).toBe(false)
    expect(agenda.snapshot.tasks).toEqual([])
    account.user = null
    settings.accountId = null
    account.loggingOut = false
    expect(agenda.snapshot.tasks[0].notes).toBe('')
  })

  it('reports quota and cross-tab failures from the detail action rail', async () => {
    const wrapper = mount(TaskEditor, {
      props: { notice: notice(), iconOnly: true },
      global: {
        plugins: [pinia],
        provide: { [ACCOUNT_STARTUP_READY as symbol]: ref(true) },
        stubs: {
          AgendaEditor: true,
          VCard: { template: '<div><slot /></div>' },
          VBtn: { template: '<button><slot /></button>' },
          VMenu: { template: '<div><slot /></div>' },
          VList: { template: '<div><slot /></div>' },
          VListItem: { template: '<button />' },
        },
      },
    })
    const agenda = useAgenda()
    const snackbar = useSnackbar()
    snackbar.hide()
    const storage = vi.spyOn(localStorage, 'setItem').mockImplementationOnce(() => {
      throw new Error('quota')
    })
    try {
      await wrapper.get('[aria-label="手动加入待办"]').trigger('click')
    } finally {
      storage.mockRestore()
    }
    expect(snackbar.show.value).toBe(true)
    expect(snackbar.text.value).toContain('存储空间')
    expect(agenda.snapshot.tasks).toHaveLength(0)
    await wrapper.get('[aria-label="手动加入待办"]').trigger('click')
    snackbar.hide()
    const tasks = agenda.snapshot.tasks.map((task) => ({ ...task, notes: '另一页的修改' }))
    localStorage.setItem(agenda.scope!, JSON.stringify({ ...agenda.snapshot, tasks }))
    await wrapper.get('[title="标记完成"]').trigger('click')
    expect(snackbar.show.value).toBe(true)
    expect(snackbar.color.value).toBe('error')
    expect(snackbar.text.value).toContain('其他页面已修改')
    expect(agenda.snapshot.tasks[0].notes).toBe('另一页的修改')
    expect(agenda.snapshot.tasks[0].completedAt).toBeNull()
    snackbar.hide()
  })

  it('keeps the last good state after quota, invalid snapshots or stale edits', () => {
    const agenda = useAgenda()
    agenda.save(newTask(notice()), agenda.scope)
    const saved = agenda.snapshot.tasks[0]
    const store = vi.spyOn(localStorage, 'setItem').mockImplementationOnce(() => {
      throw new Error('quota')
    })
    expect(agenda.update(saved, { notes: 'unpersisted' })).toBe(false)
    expect(agenda.snapshot.tasks[0].notes).toBe('')
    store.mockRestore()
    expect(agenda.update(saved, { notes: '保留' })).toBe(true)
    expect(agenda.update(saved, { notes: '过时' })).toBe(false)
    localStorage.setItem(
      agenda.scope!,
      JSON.stringify({ ...agenda.snapshot, tasks: [{ ...saved, personalDate: '2026-02-30' }] }),
    )
    agenda.reload()
    expect(agenda.ready).toBe(false)
    expect(agenda.snapshot.tasks[0].notes).toBe('保留')
    expect(agenda.remove(agenda.snapshot.tasks[0])).toBe(false)
    expect(localStorage.getItem(agenda.scope!)).toContain('2026-02-30')
  })

  it('respects snooze and completion, catching up only once without browser permission', async () => {
    const agenda = useAgenda()
    const task = { ...newTask(notice()), remindAt: `${day}T11:00`, snoozedUntil: `${day}T12:01` }
    agenda.save(task, agenda.scope)
    agenda.save(
      { ...newTask(), title: '归档', remindAt: `${day}T11:00`, completedAt: timestamp },
      agenda.scope,
    )
    const snackbar = useSnackbar()
    snackbar.hide()
    mount(
      {
        setup() {
          useAgendaReminders()
          return () => null
        },
      },
      { global: { plugins: [pinia] } },
    )
    expect(snackbar.show.value).toBe(false)
    await vi.advanceTimersByTimeAsync(60_000)
    expect(snackbar.text.value).toContain('选课')
    expect(api.notify).not.toHaveBeenCalled()
    snackbar.hide()
    agenda.reload()
    await vi.advanceTimersByTimeAsync(60_000)
    expect(snackbar.show.value).toBe(false)
  })
})

describe('calendar boundaries', () => {
  it('counts multiple local deadlines across month and year boundaries; malformed evidence and dates do not become deadlines', () => {
    const task = newTask(
      notice({
        analysisDetails: {
          deadlines: [
            { date: day, time: '10:30', label: '预登记', evidence: '提交预登记' },
            { date: '2027-01-01', label: '面试', audience: '本科生', evidence: '元旦面试' },
            { date: '2027-02-29', label: '无效日期', evidence: '无效' },
            { date: '2027-02-01', label: '无证据', evidence: 42 },
          ],
        },
      }),
    )
    expect(task.deadlines.map((point) => point.date)).toEqual([day, '2027-01-01'])
    expect(isTask(task)).toBe(true)
    expect(activeDates(task)).toEqual([])
    expect(agendaIcs([task])).toBeNull()
    task.personalConfirm = true
    const noon = localMinute(new Date('2026-12-31T12:00:00+08:00'))
    for (const view of ['逾期', '今天', '明天', '本月', '未来七天'] as const)
      expect(matchesView(task, view, noon)).toBe(true)
    task.completedAt = timestamp
    expect(matchesView(task, '逾期', `${day}T12:00`)).toBe(false)
    expect(matchesView(task, '已完成', `${day}T12:00`)).toBe(true)
  })
  it('exports stable separate events without injecting properties or leaking notes', () => {
    const task = {
      ...newTask(notice()),
      personalConfirm: true,
      personalDate: '2027-01-03',
      remindAt: '2027-01-01T08:00',
      notes: 'private',
      title: '事项\r\nEND:VEVENT',
    }
    const result = agendaIcs([task])!
    expect(result.match(/^END:VEVENT/gm)).toHaveLength(3)
    expect(result).toContain('DTSTART:20270101T080000\r\n')
    expect(result).toContain('DTEND;VALUE=DATE:20270101')
    expect(result).toContain('DTSTART;VALUE=DATE:20270103')
    expect(result).not.toContain('private')
    expect(result.match(/^UID:.+/gm)).toEqual(
      agendaIcs([{ ...task, title: '更新' }])!.match(/^UID:.+/gm),
    )
  })
})

const registration: Action = {
  id: '1'.repeat(32),
  noticeId: 'entry',
  sessionId: '2'.repeat(32),
  kind: 'registration',
  label: '第一场报名',
  audience: '本科生',
  date: day,
  time: '17:00',
  status: 'active',
  verification: 'explicit',
  version: 1,
  before: false,
  capacityLimited: true,
  startDate: '',
  startTime: '',
  endDate: '',
  endTime: '',
  previousDate: '',
  previousTime: '',
  evidence: '请于 12 月 31 日 17:00 报名',
  reason: '',
}
const opening: Action = {
  ...registration,
  id: '3'.repeat(32),
  kind: 'event',
  label: '开场',
  date: '2027-01-01',
  time: '19:00',
  endDate: '2027-01-01',
  endTime: '20:00',
  evidence: '1 月 1 日晚 7 点开场',
}
const session: Session = {
  id: registration.sessionId,
  noticeId: 'entry',
  title: '研究报告',
  source: '教务处',
  originUrl: 'https://www.ustc.edu.cn/notice',
  sourceId: 'jwc',
  campus: '东校区',
  location: '报告厅',
  category: '讲座',
  organizer: '',
  speaker: '',
  registration: '',
  audience: '',
  publishDate: day,
  updatedAt: timestamp,
  mode: '线下',
  cover: '',
  sources: [],
  actions: [registration, opening],
  status: 'active',
}
function reminders() {
  return mount(
    {
      setup() {
        useAgendaReminders()
        return () => null
      },
    },
    { global: { plugins: [pinia] } },
  )
}
describe('personal action revisions', () => {
  it('imports selected names into the correct task once without replacing personal work or re-opening it', () => {
    const agenda = useAgenda()
    const source = notice({
      revision: 4,
      analysisDetails: { materials: ['Ａ 表', 'A  表', '证明', '评审表'] },
    })
    const id = agenda.addAction(session, registration, false, source, ['证明'])
    expect(agenda.snapshot.tasks[0].materials).toEqual([{ text: '证明', checked: false }])
    const completedAt = new Date().toISOString()
    const personal = {
      notes: '双面打印',
      completedAt,
      hidden: true,
      important: true,
      personalDate: day,
      remindAt: '2026-12-31T13:10',
      materials: [
        { text: '证明', checked: true },
        { text: '手写封面', checked: false },
      ],
    }
    agenda.update(agenda.snapshot.tasks[0], personal)
    const original = agenda.snapshot.tasks[0]
    expect(agenda.importMaterials(source, ['证明', 'Ａ 表', 'A 表'], original)).toEqual({
      id,
      count: 1,
    })
    expect(agenda.importMaterials(source, ['评审表'], original)).toBeNull()
    expect(agenda.importMaterials(source, ['证明', 'A 表'], agenda.snapshot.tasks[0])).toEqual({
      id,
      count: 0,
    })
    agenda.reload()
    expect(agenda.snapshot.tasks[0]).toMatchObject({
      ...personal,
      materials: [...personal.materials, { text: 'Ａ 表', checked: false }],
      deadlines: [{ occurrenceId: registration.id }],
    })
    expect(agenda.importMaterials(source, ['证明'])).toMatchObject({ count: 1 })
    expect(agenda.snapshot.tasks[1]).toMatchObject({
      manualOnly: true,
      deadlines: [],
      materials: [{ text: '证明' }],
    })
    expect(agenda.importMaterials(source, ['证明'])).toBeNull()
  })

  it('does not drop checked items on a new extraction, an incomplete light record or a partial import', async () => {
    const agenda = useAgenda()
    const original = notice({ revision: 4, analysisDetails: { materials: ['证明', '申请表'] } })
    const newer = notice({
      revision: 5,
      analysisDetails: { materials: ['申请表', '照片', '推荐信'] },
    })
    const task = { ...newTask(original), manualOnly: true, deadlines: [] }
    task.materials[0].checked = true
    task.materials.push({ text: '个人封面', checked: false })
    agenda.save(task, agenda.scope)
    api.batch.mockResolvedValueOnce({ items: [newer], missing: [] })
    const wrapper = mountBrief()
    await flushPromises()
    expect(wrapper.vm.changed[0].materialProposal).toEqual(['申请表', '照片', '推荐信'])
    expect(agenda.importMaterials(newer, ['照片'], agenda.snapshot.tasks[0])).toMatchObject({
      count: 1,
    })
    agenda.checkMaterials(original)
    agenda.checkMaterials(notice({ revision: 6, analysisDetails: { materials: [42] } }))
    agenda.checkMaterials(
      notice({ revision: 6, analysisStatus: 'pending', analysisDetails: { materials: [] } }),
    )
    await wrapper.vm.refresh()
    agenda.reload()
    expect(agenda.snapshot.tasks[0]).toMatchObject({
      materials: [...task.materials, { text: '照片', checked: false }],
      materialBase: ['证明', '申请表', '照片'],
      materialProposal: ['申请表', '照片', '推荐信'],
    })
    agenda.checkMaterials(notice({ revision: 6, analysisDetails: { materials: [] } }))
    expect(agenda.snapshot.tasks[0].materialProposal).toEqual([])
    expect(agenda.snapshot.tasks[0].materials[0].checked).toBe(true)
    api.batch.mockResolvedValueOnce({ items: [notice({ revision: 7 })], missing: [] })
    await wrapper.vm.refresh()
    expect(wrapper.vm.materialChecks.has(task.id)).toBe(true)
    expect(agenda.snapshot.tasks[0].materialProposal).toEqual([])
    agenda.checkMaterials(notice({ revision: 7, analysisDetails: { materials: ['证明'] } }))
    expect(wrapper.vm.materialChecks.has(task.id)).toBe(false)
    expect(isTask({ ...task, materialProposal: [false] })).toBe(false)
    expect(isTask({ ...task, reviewLater: 'yes' })).toBe(false)
    expect(isTask({ ...task, materialRevision: -1 })).toBe(false)
  })

  it('acknowledges only this arrangement and never revives a withdrawn alarm', async () => {
    const agenda = useAgenda()
    agenda.addAction(session, registration)
    const moved = { ...registration, version: 2, date: '2027-01-02' }
    vi.mocked(fetchSchedule).mockResolvedValue([{ ...session, actions: [moved] }])
    await agenda.refreshActions()
    const alarm = automaticReminder(agenda.snapshot.tasks[0])
    agenda.update(agenda.snapshot.tasks[0], { keptDates: true, notes: '已安排' })
    await agenda.refreshActions()
    agenda.reload()
    expect(needsReview(agenda.snapshot.tasks[0])).toBe(false)
    expect(agenda.snapshot.tasks[0].deadlines[0].date).toBe(day)
    expect(automaticReminder(agenda.snapshot.tasks[0])).toBe(alarm)
    vi.mocked(fetchSchedule).mockResolvedValue([
      { ...session, status: 'withdrawn', actions: [{ ...moved, status: 'withdrawn', version: 3 }] },
    ])
    await agenda.refreshActions()
    expect(needsReview(agenda.snapshot.tasks[0])).toBe(true)
    expect(agenda.snapshot.tasks[0].changeReason).toBe('原文已撤回')
    agenda.update(agenda.snapshot.tasks[0], { keptDates: true })
    await agenda.refreshActions()
    expect(needsReview(agenda.snapshot.tasks[0])).toBe(false)
    expect(reminderTime(agenda.snapshot.tasks[0])).toBe('')
    expect(agenda.snapshot.tasks[0].notes).toBe('已安排')
  })
  it('exports midnight registration as a deadline, not an interval ending at its own start', () => {
    const agenda = useAgenda()
    const midnight = { ...registration, time: '24:00', endTime: '24:00', endDate: day }
    agenda.addAction({ ...session, actions: [midnight] }, midnight)
    const task = agenda.snapshot.tasks[0]
    expect(agendaIcs([task])).toContain('DTSTART:20261231T160000Z')
    expect(matchesView(task, '逾期', localMinute(new Date('2026-12-31T23:59:00+08:00')))).toBe(
      false,
    )
    expect(matchesView(task, '逾期', localMinute(new Date('2027-01-01T00:00:00+08:00')))).toBe(true)
  })
  it('does not remove a newly added opening when an older registration-only response finishes', async () => {
    const agenda = useAgenda()
    agenda.addAction(session, registration)
    const lookup = Promise.withResolvers<Session[]>()
    vi.mocked(fetchSchedule).mockReturnValueOnce(lookup.promise)
    const checking = agenda.refreshActions()
    agenda.addAction(session, opening)
    lookup.resolve([{ ...session, actions: [registration] }])
    await checking
    expect(agenda.snapshot.tasks[1].cancelled).toBe(false)
    expect(agenda.pendingActions.has(session.noticeId)).toBe(true)
    vi.mocked(fetchSchedule).mockResolvedValueOnce([session])
    await agenda.refreshActions()
    expect(agenda.pendingActions.size).toBe(0)
    expect(activeDates(agenda.snapshot.tasks[1])[0].date).toBe(opening.date)
  })
  it('suppresses the previous alarm when a newer schedule arrives at delivery time', async () => {
    const agenda = useAgenda()
    agenda.addAction(session, opening)
    const alarm = reminderTime(agenda.snapshot.tasks[0])
    vi.setSystemTime(new Date(alarm))
    const revised = { ...opening, version: 2, date: '2027-01-02', endDate: '2027-01-02' }
    vi.mocked(fetchSchedule).mockResolvedValue([{ ...session, actions: [revised] }])
    const snackbar = useSnackbar()
    snackbar.hide()
    reminders()
    await flushPromises()
    const updated = agenda.snapshot.tasks[0]
    expect(updated.notifiedAt).toBe('')
    expect(reminderTime(updated)).not.toBe(alarm)
    expect(snackbar.show.value).toBe(false)
    vi.setSystemTime(new Date(reminderTime(updated)))
    vi.mocked(fetchSchedule).mockResolvedValue([session])
    await vi.advanceTimersByTimeAsync(15_000)
    expect(snackbar.show.value).toBe(false)
    expect(agenda.pendingActions.has(session.noticeId)).toBe(true)
    expect(agenda.snapshot.tasks[0].version).toBe(2)
  })
  it('T08 replaces the old trigger on a date change and preserves a later personal reminder, notes, and materials', async () => {
    const agenda = useAgenda()
    const id = agenda.addAction(
      session,
      registration,
      false,
      notice({ analysisDetails: { materials: ['学生证'] } }),
    )
    const task = agenda.snapshot.tasks[0]
    expect(task.id).toBe(id)
    expect(task.materials).toEqual([{ text: '学生证', checked: false }])
    const original = automaticReminder(task)
    const remindAt = localMinute(new Date('2026-12-31T16:00:00+08:00'))
    agenda.update(task, {
      notes: '仅本机',
      remindAt,
      materials: [{ text: '学生证', checked: true }],
    })
    const moved = { ...registration, time: '15:30', version: 2, evidence: '改至下午三点半' }
    vi.mocked(fetchSchedule).mockResolvedValue([{ ...session, actions: [moved, opening] }])
    await agenda.refreshActions()
    await agenda.refreshActions()
    agenda.reload()
    const changed = agenda.snapshot.tasks[0]
    expect(changed).toMatchObject({
      id,
      version: 2,
      remindAt,
      notes: '仅本机',
      materials: [{ checked: true }],
      deadlines: [{ time: '17:00' }],
      proposed: [{ time: '15:30', evidence: moved.evidence }],
    })
    expect(lateReminder(changed)).toBe(true)
    expect(automaticReminder(changed)).not.toBe(original)
    expect(reminderTime(changed)).toBe(remindAt)
    const ics = agendaIcs([changed])!
    expect(ics).toContain('DTSTART:20261231T073000Z')
    expect(ics).not.toContain('DTSTART:20261231T090000Z')
    expect(ics).not.toContain('仅本机')
  })
  it('T09 isolates registration, archives duplicate joins, and stops the independent opening alarm after cancellation', async () => {
    const agenda = useAgenda()
    const id = agenda.addAction(session, registration)
    agenda.addAction(session, opening)
    agenda.update(agenda.snapshot.tasks[0], { completedAt: timestamp })
    agenda.reload()
    expect(agenda.addAction(session, registration)).toBe(id)
    expect(agenda.snapshot.tasks).toHaveLength(2)
    expect(reminderTime(agenda.snapshot.tasks[1])).toBe(
      localMinute(new Date('2027-01-01T18:00:00+08:00')),
    )
    vi.setSystemTime(new Date('2027-01-01T18:00:00+08:00'))
    const snackbar = useSnackbar()
    snackbar.hide()
    vi.mocked(fetchSchedule).mockResolvedValue([
      {
        ...session,
        status: 'cancelled',
        actions: [{ ...opening, version: 2, status: 'cancelled' }],
      },
    ])
    reminders()
    await flushPromises()
    await vi.advanceTimersByTimeAsync(30_000)
    const cancelled = agenda.snapshot.tasks[1]
    expect(cancelled.cancelled).toBe(true)
    expect(reminderTime(cancelled)).toBe('')
    expect(activeDates(cancelled)).toEqual([])
    expect(snackbar.show.value).toBe(false)
    expect(agendaIcs([cancelled])).toContain('STATUS:CANCELLED')
  })
  it('T10 rechecks before delivery, skips network failures, and reminds once in-page after recovery', async () => {
    const agenda = useAgenda()
    agenda.addAction(session, opening)
    vi.setSystemTime(new Date('2027-01-01T18:00:00+08:00'))
    const snackbar = useSnackbar()
    snackbar.hide()
    vi.mocked(fetchSchedule)
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValue([session])
    reminders()
    await flushPromises()
    expect(agenda.pendingActions.has('entry')).toBe(true)
    expect(snackbar.show.value).toBe(false)
    window.dispatchEvent(new Event('online'))
    await flushPromises()
    expect(snackbar.text.value).toContain('开场')
    expect(api.notify).not.toHaveBeenCalled()
    expect(agendaIcs(agenda.snapshot.tasks)).toContain(`UID:session-${session.id}@notifai`)
    expect(agendaIcs(agenda.snapshot.tasks)).toContain('DTEND:20270101T120000Z')
    snackbar.hide()
    agenda.reload()
    await vi.advanceTimersByTimeAsync(30_000)
    expect(snackbar.show.value).toBe(false)
  })
  it('only permits inferred dates after personal confirmation, expires confirmation upon revision, and never confirms conflicts', async () => {
    const agenda = useAgenda()
    const inferred: Action = { ...registration, verification: 'inferred' }
    const candidate = { ...session, actions: [inferred] }
    const conflict: Action = { ...registration, verification: 'conflict' }
    expect(agenda.addAction({ ...session, actions: [conflict] }, conflict, true)).toBeNull()
    expect(agenda.addAction(candidate, inferred)).toBeNull()
    expect(agenda.addAction(candidate, inferred, true)).toBeTruthy()
    const personal = agenda.snapshot.tasks[0]
    expect(activeDates(personal)[0].date).toBe(day)
    expect(reminderTime(personal)).toBe('')
    expect(inferred.verification).toBe('inferred')
    vi.mocked(fetchSchedule).mockResolvedValue([
      { ...candidate, actions: [{ ...inferred, version: 2, date: '2027-01-01' }] },
    ])
    await agenda.refreshActions()
    expect(activeDates(agenda.snapshot.tasks[0])).toEqual([])
    expect(agendaIcs(agenda.snapshot.tasks)).toBeNull()
  })
})

function mountBrief() {
  return mount(defineComponent({ setup: useAgendaBrief, render: () => null }), {
    global: { plugins: [pinia] },
  })
}
describe('current notice reconciliation', () => {
  const morning = {
    occurrenceId: '1'.repeat(32),
    date: day,
    time: '09:00',
    label: '登记',
    audience: null,
  }
  const evening = { ...morning, occurrenceId: '2'.repeat(32), time: '19:00', label: '确认' }
  const staged = notice({
    canonicalId: 'not-a-route',
    deadline: '2026-01-01',
    deadlineOccurrences: [evening, morning],
  })

  it('orders each followed phase, then counts only the linked task stages in the brief', async () => {
    api.list.mockResolvedValue({ items: [staged] })
    api.batch.mockResolvedValue({ items: [staged], missing: [] })
    const wrapper = mountBrief()
    await flushPromises()
    expect(wrapper.vm.upcoming.map((n) => [n.id, n.point.time])).toEqual([
      ['entry', '09:00'],
      ['entry', '19:00'],
    ])
    const agenda = useAgenda()
    const task = newTask(staged)
    agenda.save(task, agenda.scope)
    await wrapper.vm.refresh()
    expect(wrapper.vm.upcoming).toEqual([])
    expect(wrapper.vm.due.map((row) => [row.task.noticeId, row.point.time])).toEqual([
      ['entry', '09:00'],
      ['entry', '19:00'],
    ])
    expect(wrapper.vm.changed).toEqual([])
    expect(wrapper.vm.updates).toEqual([{ id: 'entry', title: '选课' }])
  })

  it('preserves the old arrangement until a same-day time change is accepted, even when the next response is legacy', async () => {
    const agenda = useAgenda()
    const task = newTask(staged)
    agenda.save(task, agenda.scope)
    const moved = { ...evening, time: '20:00' }
    api.batch.mockResolvedValueOnce({
      items: [{ ...staged, deadlineOccurrences: [morning, moved] }],
      missing: [],
    })
    const wrapper = mountBrief()
    await flushPromises()
    expect(wrapper.vm.changed[0]).toMatchObject({
      deadlines: [{ time: '09:00' }, { time: '19:00' }],
      proposed: [{ time: '09:00' }, { time: '20:00', occurrenceId: evening.occurrenceId }],
    })
    await wrapper.vm.refresh()
    expect(wrapper.vm.pendingChecks.has('entry')).toBe(true)
    expect(wrapper.vm.changed[0].proposed?.[1].time).toBe('20:00')
  })

  it('reports a single phase audience change with unchanged dates', async () => {
    const agenda = useAgenda()
    agenda.save(newTask(notice({ deadlineOccurrences: [morning] })), agenda.scope)
    api.batch.mockResolvedValue({
      items: [notice({ deadlineOccurrences: [{ ...morning, audience: '研究生' }] })],
      missing: [],
    })
    const wrapper = mountBrief()
    await flushPromises()
    expect(wrapper.vm.changed[0].proposed?.[0].audience).toBe('研究生')
  })
  it('follows numeric pages but proposes only the latest batch date, retaining edits made while in flight', async () => {
    const agenda = useAgenda()
    const task = newTask(notice())
    agenda.save(task, agenda.scope)
    api.get
      .mockResolvedValueOnce({ data: { ...page.data, hasMore: true } })
      .mockResolvedValueOnce({ data: { items: [], nextCursor: 1, hasMore: false } })
    api.batch.mockResolvedValue({ items: [notice({ deadline: '2027-01-09' })], missing: [] })
    const wrapper = mountBrief()
    agenda.update(agenda.snapshot.tasks[0], { notes: '本地保存', personalDate: '2027-01-05' })
    await flushPromises()
    expect(api.get).toHaveBeenNthCalledWith(
      2,
      '/notices/changes',
      expect.objectContaining({ params: { cursor: 1, limit: 200 } }),
    )
    expect(api.batch).toHaveBeenCalledWith(['entry'], expect.anything(), { light: true })
    expect(wrapper.vm.changed[0]).toMatchObject({
      notes: '本地保存',
      personalDate: '2027-01-05',
      deadlines: [{ date: day }],
      proposed: [{ date: '2027-01-09' }],
    })
    expect(wrapper.vm.updates).toEqual([{ id: 'entry', title: '选课' }])
    agenda.reload()
    expect(agenda.snapshot.cursor).toBe(1)
    expect(agenda.snapshot.tasks[0].proposed?.[0].date).toBe('2027-01-09')
  })
  it.each([
    { items: [], missing: ['entry'] },
    { items: [], missing: [] },
    { items: [notice({ analysisStatus: 'failed', deadline: null })], missing: [] },
    { items: [notice({ analysisDetails: { deadlines: [{ date: 'bogus' }] } })], missing: [] },
  ])(
    'keeps proposed dates and materials on unavailable, skipped or invalid records: %j',
    async (batch) => {
      const agenda = useAgenda()
      const task = {
        ...newTask(notice()),
        materials: [{ text: '表格', checked: true }],
        proposed: newTask(notice({ deadline: '2027-01-02' })).deadlines,
      }
      agenda.save(task, agenda.scope)
      api.batch.mockResolvedValue(batch)
      const wrapper = mountBrief()
      await flushPromises()
      expect(wrapper.vm.pendingChecks.has('entry')).toBe(true)
      expect(agenda.snapshot.tasks[0]).toEqual(task)
    },
  )
  it('rejects regressing cursors, invalid dates and empty looping pages', async () => {
    for (const items of [[], [{ ...event, cursor: 0 }], [{ ...event, deadline: '2026-02-30' }]]) {
      api.get.mockResolvedValueOnce({
        data: { items, nextCursor: items.length ? 1 : 0, hasMore: true },
      })
      await expect(getAgendaChanges(0, new AbortController().signal)).rejects.toThrow()
    }
  })
  it('retains offline content, filters blocked sources, and ignores late results after identity changes', async () => {
    const settings = useUserSettingsStore()
    const agenda = useAgenda()
    settings.blacklistKeywords = ['屏蔽']
    api.list.mockResolvedValue({
      items: [
        notice(),
        notice({ id: 'hidden', title: '屏蔽' }),
        notice({ id: 'past', publishDate: '2026-12-30' }),
      ],
    })
    const wrapper = mountBrief()
    await flushPromises()
    expect(wrapper.vm.news.map((n) => n.id)).toEqual(['entry'])
    api.list.mockRejectedValue(new Error('offline'))
    api.get.mockRejectedValue(new Error('offline'))
    await wrapper.vm.refresh()
    expect(wrapper.vm.news.map((n) => n.id)).toEqual(['entry'])
    expect(wrapper.vm.error).toContain('暂不可用')
    const refresh = wrapper.vm.refresh()
    useAccountStore().transitioning = true
    await refresh
    expect(agenda.snapshot.tasks).toEqual([])
    expect(wrapper.vm.news).toEqual([])
  })
})
