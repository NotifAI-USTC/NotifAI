import { createPinia, disposePinia, setActivePinia, type Pinia } from 'pinia'
import { defineComponent, nextTick, ref } from 'vue'
import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useAccountStore } from '../stores/account'
import { ACCOUNT_STARTUP_READY, useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import { agendaIcs, isTask, matchesView, newTask } from '../utils/agenda'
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
          VBtn: { template: '<button><slot /></button>' },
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
      { type: '学业', materials: [{ text: '成绩单', checked: false }], actions: ['在线提交'] },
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

  it('isolates guest and account snapshots and rejects stale drafts, startup failures and logout writes', () => {
    const agenda = useAgenda()
    const account = useAccountStore()
    const settings = useUserSettingsStore()
    const guest = agenda.scope
    const task = newTask(notice())
    expect(agenda.save(task, guest)).toBe(true)
    account.startupUnavailable = true
    expect(agenda.scope).toBeNull()
    expect(agenda.save(task, guest)).toBe(false)
    account.startupUnavailable = false
    account.user = { id: 'guest', username: null, displayName: 'A' }
    expect(agenda.snapshot.tasks).toEqual([])
    settings.accountId = 'guest'
    expect(agenda.ready).toBe(false)
    account.cloudReady = true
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
    for (const view of ['逾期', '今天', '明天', '本月', '未来七天'] as const)
      expect(matchesView(task, view, `${day}T12:00`)).toBe(true)
    task.completedAt = timestamp
    expect(matchesView(task, '逾期', `${day}T12:00`)).toBe(false)
    expect(matchesView(task, '已完成', `${day}T12:00`)).toBe(true)
  })
  it('exports stable separate events without injecting properties or leaking notes', () => {
    const task = {
      ...newTask(notice()),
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
