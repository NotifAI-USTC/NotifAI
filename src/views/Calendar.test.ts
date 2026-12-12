import { enableAutoUnmount, flushPromises, shallowMount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { CalendarItem } from '../types/notice'
import { getLocalToday } from '../utils/date'

const mocks = vi.hoisted(() => ({
  fetchCalendarNotices: vi.fn(),
  downloadIcs: vi.fn(),
  push: vi.fn(),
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

const slot = { template: '<div><slot /><slot name="append" /></div>' }
function mountCalendar() {
  return shallowMount(Calendar, {
    global: {
      stubs: {
        AppBanner: slot,
        VAppBar: slot,
        VAppBarTitle: true,
        VSpacer: true,
        VBtn: { template: '<button><slot /></button>' },
        VBtnToggle: { name: 'Toggle', emits: ['update:modelValue'], ...slot },
        VProgressCircular: true,
        VProgressLinear: true,
        VCard: true,
        VCardTitle: true,
        VCardSubtitle: true,
        VIcon: true,
        VChip: true,
        VList: true,
        VListSubheader: true,
        VListItem: true,
        VListItemTitle: true,
        VListItemSubtitle: true,
        VExpandTransition: true,
      },
    },
  })
}

describe('Calendar events', () => {
  beforeEach(() => {
    window.innerWidth = 1280
    vi.useFakeTimers()
    vi.setSystemTime(new Date(2026, 9, 31, 23, 59, 59))
    mocks.fetchCalendarNotices.mockReset()
    mocks.downloadIcs.mockReset()
    mocks.push.mockReset()
  })

  afterEach(() => {
    window.innerWidth = 1024
    vi.useRealTimers()
  })

  it('skips missing publication dates and prioritizes deadlines in cells and exports', async () => {
    const today = getLocalToday()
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
    const events = wrapper.findAll('.event-chip')
    expect(events.slice(0, 2).map((e) => e.text()).sort()).toEqual(['同日截止', '无发布日期但有截止'])
    expect(events[2].text()).toBe('有发布日期但无截止')
    expect(wrapper.text()).not.toContain('日期均未知')
    await wrapper.get('[aria-label="导出当月日历"]').trigger('click')
    const [name, data] = mocks.downloadIcs.mock.calls[0]
    expect(name).toBe('notifai-calendar-2026-10-01.ics')
    expect(data.match(/^UID:.+$/gm).sort()).toEqual([
      'UID:no-deadline-publish@notifai', 'UID:no-publish-deadline@notifai', 'UID:same-deadline@notifai',
    ])
    expect(data).toContain('SUMMARY:截止 · 同日截止')
  })

  it('blocks export until the matching week loads and ignores a superseded response', async () => {
    const snapshot = { items: [makeItem({ deadline: getLocalToday() })], total: 1000, truncated: true }
    const pending = Promise.withResolvers<typeof snapshot>()
    mocks.fetchCalendarNotices.mockResolvedValueOnce(snapshot)
      .mockReturnValueOnce(pending.promise)
      .mockResolvedValueOnce({
        items: [makeItem({ title: '下周', deadline: '2026-11-06' })], total: 1, truncated: false,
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
      'notifai-calendar-2026-11-02.ics', expect.stringContaining('SUMMARY:截止 · 下周'),
    )
    expect(wrapper.text()).not.toContain('仅包含已加载')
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
