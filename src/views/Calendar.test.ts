import { enableAutoUnmount, flushPromises, shallowMount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { CalendarItem } from '../types/notice'
import { createPinia } from 'pinia'
import { beijingDay, type Session } from '../schedule/api'
import { actionTask, newTask, type AgendaTask } from '../utils/agenda'
import EventSubscriptions from '../components/EventSubscriptions.vue'

const mocks = vi.hoisted(() => ({
  fetchCalendarNotices: vi.fn(),
  fetchSessions: vi.fn(),
  fetchSchedule: vi.fn(),
  addAction: vi.fn(),
  tasks: [] as AgendaTask[],
  downloadIcs: vi.fn(),
  push: vi.fn(),
}))

vi.mock(import('../schedule/api'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchSessions: mocks.fetchSessions,
  fetchSchedule: mocks.fetchSchedule,
}))
vi.mock('../composables/useAgenda', () => ({
  useAgenda: () => ({ snapshot: { tasks: mocks.tasks }, addAction: mocks.addAction }),
}))
vi.mock('../composables/useCampusPreferences', () => ({
  useCampusPreferences: () => ({ starredSources: { value: [] } }),
}))

vi.mock('../stores/userSettings', () => ({
  useUserSettingsStore: () => ({
    subscriptionMode: 'custom',
    effectiveSubscribedDepts: ['教务处'],
    blacklistKeywords: [],
  }),
}))

vi.mock('../utils/request', () => ({
  ApiConfigurationError: class ApiConfigurationError extends Error {},
  fetchCalendarNotices: mocks.fetchCalendarNotices,
}))

vi.mock(import('../utils/ics'), async (importOriginal) => ({
  ...(await importOriginal()),
  downloadIcs: mocks.downloadIcs,
}))

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: mocks.push }),
}))

import Calendar from './Calendar.vue'

enableAutoUnmount(afterEach)

function makeItem(overrides: Partial<CalendarItem>): CalendarItem {
  return {
    id: 'notice-1',
    title: '测试通知',
    source: '教务处',
    contentType: null,
    publishDate: null,
    deadline: null,
    ...overrides,
  }
}

function lecture(key: string, time: string, endTime = ''): Session {
  const date = beijingDay()
  const noticeId = `talk-${key}`
  const id = key.repeat(32)
  return {
    id,
    noticeId,
    sourceId: 'teach',
    title: `讲座 ${key}`,
    source: '教务处',
    originUrl: '',
    publishDate: '2026-10-05',
    category: '讲座',
    campus: '东校区',
    location: '报告厅',
    mode: '线下',
    organizer: '',
    speaker: '',
    cover: '',
    registration: '',
    audience: '',
    status: 'active',
    sources: [],
    updatedAt: '2026-10-30T01:00:00Z',
    actions: [
      {
        id: `1${id.slice(1)}`,
        sessionId: id,
        noticeId,
        kind: 'event',
        label: '开场',
        date,
        time,
        startDate: date,
        startTime: time,
        endDate: endTime ? date : '',
        endTime,
        audience: '',
        verification: 'explicit',
        status: 'active',
        evidence: `讲座将于${date}举办`,
        reason: '',
        previousDate: '',
        previousTime: '',
        version: 1,
        capacityLimited: false,
        before: false,
      },
    ],
  }
}

const slot = { template: '<div><slot /><slot name="append" /></div>' }
function mountCalendar() {
  return shallowMount(Calendar, {
    global: {
      plugins: [createPinia()],
      stubs: {
        AppBanner: slot,
        VAppBar: slot,
        VAppBarTitle: true,
        VSpacer: true,
        VBtn: { template: '<button><slot /></button>' },
        VBtnToggle: { name: 'Toggle', emits: ['update:modelValue'], ...slot },
        VProgressLinear: true,
        VCard: slot,
        VDivider: true,
        VSelect: {
          props: ['modelValue', 'items', 'label'],
          emits: ['update:modelValue'],
          template: `
            <select :aria-label="label" :value="modelValue" @change="$emit('update:modelValue', $event.target.value)">
              <option v-for="option in items" :key="option.value" :value="option.value">{{ option.title }}</option>
            </select>`,
        },
        VIcon: true,
        VChip: slot,
        VList: true,
        VListSubheader: true,
        VListItem: true,
        VListItemTitle: true,
        VListItemSubtitle: true,
        VExpandTransition: slot,
      },
    },
  })
}

describe('Calendar events', () => {
  beforeEach(() => {
    window.innerWidth = 1280
    vi.useFakeTimers()
    vi.setSystemTime(new Date('2026-10-31T23:59:59+08:00'))
    mocks.fetchSessions.mockReset().mockResolvedValue({ items: [], total: 0 })
    mocks.fetchSchedule.mockReset()
    mocks.addAction.mockReset()
    mocks.tasks = []
    mocks.fetchCalendarNotices.mockReset()
    mocks.downloadIcs.mockReset()
    mocks.push.mockReset()
  })

  afterEach(() => {
    window.innerWidth = 1024
    vi.useRealTimers()
    vi.unstubAllEnvs()
    vi.unstubAllGlobals()
  })

  it('skips missing publication dates and prioritizes deadlines in cells and exports', async () => {
    const today = beijingDay()
    mocks.fetchCalendarNotices.mockResolvedValue({
      items: [
        makeItem({ id: 'no-deadline', title: '有发布日期但无截止', publishDate: today }),
        makeItem({ id: 'no-publish', title: '无发布日期但有截止', deadline: today }),
        makeItem({ id: 'same', title: '同日截止', publishDate: today, deadline: today }),
        makeItem({ id: 'no-dates', title: '日期均未知' }),
      ],
      total: 4,
      truncated: false,
    })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(wrapper.text()).not.toContain('有发布日期但无截止')
    await wrapper
      .findAll('button')
      .find((b) => b.text() === '发布记录')!
      .trigger('click')
    await flushPromises()
    const events = wrapper.findAll('.event-chip')
    expect(
      events
        .slice(0, 2)
        .map((e) => e.text())
        .sort(),
    ).toEqual(['同日截止', '无发布日期但有截止'])
    expect(events[2].text()).toBe('有发布日期但无截止')
    expect(wrapper.text()).not.toContain('日期均未知')
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    const [name, data] = mocks.downloadIcs.mock.calls[0]
    expect(name).toBe('notifai-calendar-2026-10-01.ics')
    expect(data.match(/^UID:.+$/gm).sort()).toEqual([
      'UID:no-deadline-publish@notifai',
      'UID:no-publish-deadline@notifai',
      'UID:same-deadline@notifai',
    ])
    expect(data).toContain('SUMMARY:截止 · 同日截止')
  })

  it('keeps same-day phases in range, suppresses publication and opens the notice, not the phase', async () => {
    const date = beijingDay()
    const point = {
      occurrenceId: 'a'.repeat(32),
      label: '登记',
      date,
      time: '09:00',
      audience: '本科生',
    }
    const later = { ...point, occurrenceId: 'b'.repeat(32), time: '16:00', label: '确认' }
    const outside = { ...point, occurrenceId: 'c'.repeat(32), date: '2026-11-01', label: '补交' }
    const item = makeItem({
      deadline: outside.date,
      publishDate: date,
      deadlineOccurrences: [outside, later, point],
    })
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [item], total: 1, truncated: false })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(wrapper.findAll('.event-chip').map((chip) => chip.text())).toEqual([
      '09:00 · 登记 · 本科生 · 测试通知',
      '16:00 · 确认 · 本科生 · 测试通知',
    ])
    await wrapper.get('[aria-current="date"]').trigger('click')
    expect(wrapper.get('.selected-panel').text()).toContain('1 条通知 · 2 项截止')
    await wrapper.findAll('.event-chip')[1].trigger('click')
    expect(mocks.push).toHaveBeenCalledWith({ name: 'Detail', params: { id: item.id } })
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    const data = mocks.downloadIcs.mock.calls[0][1].replaceAll('\r\n ', '')
    expect(data.match(/^UID:.+$/gm)).toEqual(
      [point, later].map((p) => `UID:notice-1-deadline-${p.occurrenceId}@notifai`),
    )
    expect(data).toContain('DTSTART:20261031T010000Z\r\nDTEND:20261031T010100Z')
    expect(data).toContain('确认 2026-10-31 16:00（北京时间）')
    expect(data).not.toContain('补交')
    wrapper.getComponent({ name: 'Toggle' }).vm.$emit('update:modelValue', 'week')
    await flushPromises()
    expect(wrapper.text()).toContain('补交')
  })
  it('blocks export until the matching week loads and ignores a superseded response', async () => {
    const snapshot = {
      items: [makeItem({ deadline: beijingDay() })],
      total: 1000,
      truncated: true,
    }
    const pending = Promise.withResolvers<typeof snapshot>()
    mocks.fetchCalendarNotices
      .mockResolvedValueOnce(snapshot)
      .mockReturnValueOnce(pending.promise)
      .mockResolvedValueOnce({
        items: [makeItem({ title: '下周', deadline: '2026-11-06' })],
        total: 1,
        truncated: false,
      })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(wrapper.text()).toContain('导出的 ICS 仅包含已加载的 1 条通知')
    wrapper.getComponent({ name: 'Toggle' }).vm.$emit('update:modelValue', 'week')
    await flushPromises()
    expect(wrapper.text()).not.toContain('测试通知')
    expect(wrapper.text()).not.toContain('仅包含已加载')
    expect(wrapper.get('[value="week"]').attributes('aria-pressed')).toBe('true')
    const button = wrapper.get('[aria-label="导出当周日历"]')
    expect(button.attributes('disabled')).toBeDefined()
    await button.trigger('click')
    expect(mocks.downloadIcs).not.toHaveBeenCalled()
    await wrapper.get('[aria-label="下一周"]').trigger('click')
    expect(mocks.fetchCalendarNotices.mock.calls[1][1].aborted).toBe(true)
    pending.resolve(snapshot)
    await flushPromises()
    await wrapper.get('[aria-label="导出当周日历"]').trigger('click')
    expect(mocks.downloadIcs).toHaveBeenCalledWith(
      'notifai-calendar-2026-11-02.ics',
      expect.stringContaining('SUMMARY:截止 · 下周'),
    )
    expect(wrapper.text()).not.toContain('仅包含已加载')
  })

  it('loads one range page, requests a day only on selection and exports all remaining pages', async () => {
    const today = beijingDay()
    const first = makeItem({ id: 'one', deadline: today })
    const second = makeItem({ id: 'two', deadline: today, updatedAt: '2026-09-01T10:00:00Z' })
    const last = makeItem({ id: 'three', deadline: '2026-10-02' })
    mocks.fetchCalendarNotices
      .mockResolvedValueOnce({ items: [first], total: 3, truncated: true, nextCursor: 'one' })
      .mockResolvedValueOnce({
        items: [first, second],
        total: 2,
        truncated: false,
        nextCursor: null,
      })
      .mockResolvedValueOnce({ items: [second], total: 3, truncated: true, nextCursor: 'two' })
      .mockResolvedValueOnce({ items: [last], total: 3, truncated: false, nextCursor: null })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(mocks.fetchCalendarNotices).toHaveBeenCalledOnce()
    expect(wrapper.text()).toContain('已加载 1 / 3')
    await wrapper.get('[aria-current="date"]').trigger('click')
    await flushPromises()
    expect(mocks.fetchCalendarNotices.mock.calls[1][0]).toMatchObject({ day: today })
    expect(wrapper.get('.selected-panel').text()).toContain('2 条通知 · 2 项截止')
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    await flushPromises()
    expect(mocks.fetchCalendarNotices.mock.calls.slice(2).map(([arg]) => arg.cursor)).toEqual([
      'one',
      'two',
    ])
    const data = mocks.downloadIcs.mock.calls[0][1]
    expect(data.match(/^UID:.+$/gm).sort()).toEqual([
      'UID:one-deadline@notifai',
      'UID:three-deadline@notifai',
      'UID:two-deadline@notifai',
    ])
    expect(data).toContain('LAST-MODIFIED:20260901T100000Z')
  })

  it('does not export partial results on transport failure or a repeated cursor and resumes on retry', async () => {
    const first = makeItem({ deadline: beijingDay() })
    const second = makeItem({ id: 'other', deadline: beijingDay() })
    mocks.fetchCalendarNotices
      .mockResolvedValueOnce({ items: [first], total: 2, truncated: true, nextCursor: 'more' })
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce({ items: [second], total: 2, truncated: true, nextCursor: 'more' })
      .mockResolvedValueOnce({ items: [second], total: 2, truncated: false, nextCursor: null })
    const wrapper = mountCalendar()
    await flushPromises()
    for (let attempt = 0; attempt < 2; attempt++) {
      await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
      await flushPromises()
      expect(wrapper.text()).toContain('未导出 ICS')
      expect(wrapper.findAll('.event-chip')).toHaveLength(1)
      expect(mocks.downloadIcs).not.toHaveBeenCalled()
    }
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    await flushPromises()
    expect(mocks.downloadIcs).toHaveBeenCalledOnce()
    expect(wrapper.findAll('.event-chip')).toHaveLength(2)
    expect(
      mocks.fetchCalendarNotices.mock.calls.slice(1).every(([arg]) => arg.cursor === 'more'),
    ).toBe(true)
  })

  it('limits subscribed deadlines to their deadline event without extra per-day requests', async () => {
    const today = beijingDay()
    mocks.fetchCalendarNotices.mockResolvedValue({
      items: [makeItem({ deadline: today, publishDate: '2026-10-01' })],
      total: 1,
      truncated: false,
    })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(mocks.fetchCalendarNotices.mock.calls[0][0]).toMatchObject({ sources: ['教务处'] })
    for (const label of ['仅看截止', '仅看订阅', '仅看订阅']) {
      await wrapper
        .findAll('button')
        .find((button) => button.text() === label)!
        .trigger('click')
      await flushPromises()
    }
    expect(mocks.fetchCalendarNotices.mock.calls.at(-1)?.[0]).toMatchObject({
      sources: ['教务处'],
      deadlineOnly: true,
    })
    expect(wrapper.findAll('.event-chip')).toHaveLength(1)
    await wrapper.get('[aria-current="date"]').trigger('click')
    await flushPromises()
    expect(mocks.fetchCalendarNotices).toHaveBeenCalledTimes(3)
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    expect(mocks.downloadIcs.mock.calls[0][1]).not.toContain('-publish@notifai')
  })

  it('orders paged openings, separates unknown times and detects overlaps but not adjacency or cancellations', async () => {
    const early = lecture('a', '08:00', '10:00')
    const overlap = lecture('b', '09:00', '09:30')
    const adjacent = lecture('c', '10:00', '11:00')
    const pending = lecture('d', '')
    const cancelled = lecture('e', '10:10')
    cancelled.status = cancelled.actions[0].status = 'cancelled'
    const unverified = lecture('f', '10:20')
    unverified.actions[0].verification = 'inferred'
    mocks.fetchSessions
      .mockResolvedValueOnce({ items: [adjacent, overlap], total: 6 })
      .mockResolvedValueOnce({ items: [early, pending, cancelled, unverified], total: 6 })
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [], total: 0 })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(mocks.fetchSessions.mock.calls[1][0]).toMatchObject({
      from: '2026-10-01',
      to: '2026-10-31',
      offset: 2,
    })
    const rows = wrapper.findAll('.timeline-item')
    expect(rows.map((item) => item.get('.entry-title').text())).toEqual([
      '讲座 a',
      '讲座 b',
      '讲座 c',
      '讲座 e',
      '讲座 d',
    ])
    expect(rows.filter((r) => r.text().includes('时间冲突'))).toEqual(rows.slice(0, 2))
    expect(rows[0].text()).toContain('08:00 – 10:00')
    expect(rows[0].text()).toContain('东校区 · 报告厅')
    expect(rows[3].text()).toContain('已取消')
    expect(rows[3].text()).not.toContain('加入日历')
    expect(wrapper.text()).toContain('具体时段待定')
    await rows[0].get('.entry-title').trigger('click')
    expect(mocks.push).toHaveBeenCalledWith({
      name: 'Detail',
      params: { id: early.noticeId },
      query: { session: early.id, action: early.actions[0].id },
    })
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    const data = mocks.downloadIcs.mock.calls[0][1]
    expect(data).toContain(`UID:session-${early.id}@notifai`)
    expect(data).toContain('DTSTART:20261031T000000Z\r\nDTEND:20261031T020000Z')
    expect(data).toContain('STATUS:CANCELLED')
    expect(data).toContain('LOCATION:东校区 · 报告厅')
    expect(data).toContain('DTSTART;VALUE=DATE:20261031')
    expect(data).not.toContain(unverified.id)
  })

  it('merges public and personal dates by identity and retains an independent reminder and local task under filters', async () => {
    const talk = lecture('a', '14:00', '15:00')
    const task = actionTask(talk, talk.actions[0], false)
    task.personalDate = beijingDay()
    task.notes = '不应导出私人备注'
    mocks.tasks = [task, { ...newTask(), title: '单独的行程', personalDate: beijingDay() }]
    mocks.fetchSessions.mockResolvedValue({ items: [talk], total: 1 })
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [], total: 0 })
    const wrapper = mountCalendar()
    await flushPromises()
    const rows = wrapper.findAll('.timeline-item')
    expect(rows).toHaveLength(3)
    expect(rows[0].text()).toContain('13:00')
    expect(rows[0].text()).toContain('个人提醒')
    expect(rows[1].text()).toContain('我的安排 · 个人截止')
    expect(rows[2].text()).toContain('单独的行程')
    await rows[1]
      .findAll('button')
      .find((b) => b.text() === '编辑个人安排')!
      .trigger('click')
    expect(mocks.push).toHaveBeenCalledWith({ path: '/agenda', query: { task: task.id } })
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    const data = mocks.downloadIcs.mock.calls[0][1]
    expect(data).not.toContain(task.notes)
    expect(data.match(/^UID:.+$/gm)).toHaveLength(3)
    await wrapper
      .findAll('button')
      .find((b) => b.text() === '活动')!
      .trigger('click')
    expect(wrapper.findAll('.timeline-item')).toHaveLength(3)
    await wrapper
      .findAll('button')
      .find((b) => b.text() === '我的安排')!
      .trigger('click')
    expect(wrapper.findAll('.timeline-item')).toHaveLength(0)
  })

  it('keeps 24:00 on the original day and exports a window as a deadline, not a zero-duration event', async () => {
    const item = lecture('d', '24:00', '24:00')
    const action = item.actions[0]
    Object.assign(action, { kind: 'window', startDate: '2026-10-15', startTime: '', label: '办理' })
    const task = actionTask(item, action, false)
    task.autoRemind = false
    mocks.tasks = [task]
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [], total: 0 })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(wrapper.get('.timeline-item').text()).toContain('24:00')
    expect(wrapper.get('.timeline-item').text()).toContain('办理开始：2026-10-15')
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    const data = mocks.downloadIcs.mock.calls[0][1]
    expect(data).toContain('DTSTART:20261031T160000Z')
    expect(data).not.toContain('DTEND:20261031T160000Z')
  })

  it('merges a reposted opening only when the organizer and original agree on the session and time', async () => {
    const original = lecture('a', '19:00', '20:00')
    const repost = lecture('b', '19:00', '20:00')
    original.sources = [original, repost].map(({ noticeId, source, sourceId, originUrl }) => ({
      noticeId,
      source,
      sourceId,
      originUrl,
    }))
    const extra = { ...lecture('c', '21:00'), sources: original.sources }
    const task = actionTask(repost, repost.actions[0], false)
    task.autoRemind = false
    mocks.tasks = [task]
    mocks.fetchSessions.mockResolvedValue({ items: [original, extra], total: 2 })
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [], total: 0 })
    const wrapper = mountCalendar()
    await flushPromises()
    const rows = wrapper.findAll('.timeline-item')
    expect(rows).toHaveLength(2)
    expect(rows[0].text()).toContain('我的安排')
    expect(rows[0].text()).toContain('2 个来源')
    expect(rows[1].text()).not.toContain('我的安排')
    expect(wrapper.text()).not.toContain('时间冲突')
  })

  it('retains local tasks when activity loading fails and allows retry without replacing the view', async () => {
    const talk = lecture('a', '19:00')
    mocks.tasks = [{ ...newTask(), personalDate: beijingDay(), title: '自定义事项' }]
    mocks.fetchSessions
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce({ items: [talk], total: 1 })
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [], total: 0 })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(wrapper.text()).toContain('活动暂未加载')
    expect(wrapper.text()).toContain('自定义事项')
    await wrapper
      .findAll('button')
      .find((b) => b.text() === '重试活动')!
      .trigger('click')
    await flushPromises()
    expect(wrapper.text()).toContain('自定义事项')
    expect(wrapper.text()).toContain(talk.title)
    expect(wrapper.text()).not.toContain('活动暂未加载')
  })

  it('selects the role and adds only the revalidated deadline, not another phase or a stale time', async () => {
    const item = lecture('b', '17:00')
    const action = item.actions[0]
    action.kind = 'submission'
    action.label = '提交申请'
    action.audience = '项目学生'
    const point = {
      occurrenceId: action.id,
      date: action.date,
      time: action.time,
      label: action.label,
      audience: action.audience,
    }
    const other = { ...point, occurrenceId: '2'.repeat(32), audience: '学院', label: '录入' }
    mocks.fetchCalendarNotices.mockResolvedValue({
      items: [makeItem({ id: item.noticeId, deadlineOccurrences: [point, other] })],
      total: 1,
    })
    mocks.fetchSchedule
      .mockResolvedValueOnce([{ ...item, actions: [{ ...action, time: '16:00' }] }])
      .mockResolvedValueOnce([item])
    mocks.addAction.mockReturnValue('task-id')
    const wrapper = mountCalendar()
    await flushPromises()
    await wrapper.get('[aria-label="办理角色"]').setValue('项目学生')
    expect(wrapper.findAll('.timeline-item')).toHaveLength(1)
    expect(wrapper.get('.timeline-item').text()).not.toContain('录入')
    const add = wrapper.findAll('button').find((b) => b.text() === '加入待办')!
    await add.trigger('click')
    await flushPromises()
    expect(mocks.addAction).not.toHaveBeenCalled()
    expect(wrapper.text()).toContain('日期或场次有变')
    await add.trigger('click')
    await flushPromises()
    expect(mocks.addAction).toHaveBeenCalledWith(item, action)
    expect(mocks.push).toHaveBeenCalledWith({ path: '/agenda', query: { task: 'task-id' } })
  })

  it('previews and copies only the specified session and never silently broadens a malformed subscription', async () => {
    vi.stubEnv('VITE_API_BASE_URL', 'https://api.example.org/api')
    const clipboard = { writeText: vi.fn().mockResolvedValue(undefined) }
    vi.stubGlobal('navigator', { clipboard })
    const talk = lecture('c', '19:00', '20:00')
    mocks.fetchSessions.mockResolvedValue({ items: [talk], total: 1 })
    const wrapper = shallowMount(EventSubscriptions, {
      props: { session: talk.id },
      global: {
        stubs: {
          VCard: slot,
          VCardTitle: slot,
          VCardText: slot,
          RouterLink: slot,
          VBtn: { template: '<button><slot /></button>' },
        },
      },
    })
    await flushPromises()
    expect(wrapper.text()).toContain(talk.title)
    expect(wrapper.text()).toContain('19:00')
    expect(wrapper.text()).toContain('报告厅')
    const url = `https://api.example.org/api/schedule/events.ics?id=${talk.id}`
    expect(wrapper.get('a').attributes('href')).toBe(url)
    await wrapper
      .findAll('button')
      .find((b) => b.text() === '复制活动订阅链接')!
      .trigger('click')
    expect(clipboard.writeText).toHaveBeenCalledWith(url)
    await wrapper.setProps({ session: [talk.id, talk.id] })
    expect(wrapper.text()).toContain('场次链接无效')
    expect(wrapper.find('a').exists()).toBe(false)
  })

  it('rolls over at midnight but does not replace a manually navigated month on resume', async () => {
    mocks.fetchCalendarNotices.mockResolvedValue({ items: [], total: 0, truncated: false })
    const wrapper = mountCalendar()
    await flushPromises()
    expect(wrapper.get('[aria-current="date"]').attributes('aria-label')).toContain('10月31日')
    await vi.advanceTimersByTimeAsync(1000)
    await flushPromises()
    expect(wrapper.get('.header-title').text()).toBe('2026年11月')
    expect(wrapper.get('[aria-current="date"]').attributes('aria-label')).toContain('11月01日')
    await wrapper.get('[aria-label="上一个月"]').trigger('click')
    await flushPromises()
    vi.setSystemTime(new Date(2026, 11, 3))
    window.dispatchEvent(new Event('pageshow'))
    await flushPromises()
    expect(wrapper.get('.header-title').text()).toBe('2026年10月')
    expect(wrapper.find('[aria-current="date"]').exists()).toBe(false)
  })
})
