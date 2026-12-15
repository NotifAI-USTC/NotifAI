import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { defineComponent, h, reactive } from 'vue'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { DeadlineItem } from '../types/notice'
import { useAccountStore } from '../stores/account'
import { useForegroundDdlReminder } from './useForegroundDdlReminder'

const mocks = vi.hoisted(() => ({ fetchDeadlineNotices: vi.fn(), push: vi.fn() }))
vi.mock('../utils/request', () => ({ fetchDeadlineNotices: mocks.fetchDeadlineNotices }))
vi.mock('vue-router', () => ({ useRouter: () => ({ push: mocks.push }) }))
vi.mock('../stores/userSettings', () => ({ useUserSettingsStore: () => store }))

const store = reactive({
  accountId: null as string | null,
  scopeReady: true,
  notificationEnabled: true,
  subscriptionMode: 'custom',
  subscribedDepts: [] as string[],
  effectiveSubscribedDepts: [] as string[],
  blacklistKeywords: ['屏蔽'],
})

class BrowserNotification {
  static permission: NotificationPermission = 'granted'
  static created: BrowserNotification[] = []
  static fail = false
  readonly title: string
  readonly options: NotificationOptions
  onclick?: () => void
  close = vi.fn()

  constructor(title: string, options: NotificationOptions) {
    if (BrowserNotification.fail) throw new Error('unsupported constructor')
    this.title = title
    this.options = options
    BrowserNotification.created.push(this)
  }
}

const Harness = defineComponent({
  setup() {
    useForegroundDdlReminder()
    return () => h('div')
  },
})

function deadline(overrides: Partial<DeadlineItem> = {}): DeadlineItem {
  return {
    id: 'notice-1',
    occurrenceId: 'f'.repeat(32),
    title: '明天截止',
    source: '教务处',
    contentType: null,
    publishDate: '2026-08-01',
    deadline: '2026-08-12',
    aiSummary: '请及时办理',
    targetAudience: '全体学生',
    ...overrides,
  }
}

const interval = 30 * 60 * 1000
const trackingKey = 'notifai-ddl-reminders'
enableAutoUnmount(afterEach)

describe('useForegroundDdlReminder', () => {
  beforeEach(() => {
    setActivePinia(createPinia())
    mocks.fetchDeadlineNotices.mockReset()
    mocks.push.mockReset()
    vi.useFakeTimers()
    vi.setSystemTime(new Date(2026, 7, 11))
    BrowserNotification.permission = 'granted'
    BrowserNotification.created = []
    BrowserNotification.fail = false
    vi.stubGlobal('Notification', BrowserNotification)
    store.accountId = null
    store.notificationEnabled = true
    store.subscriptionMode = 'custom'
    store.subscribedDepts = ['教务处', '计算机科学与技术学院', '已失效']
    store.effectiveSubscribedDepts = ['教务处', '计算机科学与技术学院']
    store.blacklistKeywords = ['屏蔽']
    mocks.fetchDeadlineNotices.mockResolvedValue({
      items: [
        deadline(),
        deadline({ id: 'blocked', aiSummary: '屏蔽内容' }),
        deadline({ id: 'foreign', source: '未订阅' }),
        deadline({ id: 'invalid', source: '已失效' }),
        deadline({ id: 'expired', deadline: '2026-08-10' }),
        deadline({ id: 'later', deadline: '2026-08-13' }),
      ],
      total: 6,
    })
  })

  afterEach(() => {
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })

  it('filters the response, deduplicates and opens the matching detail on click', async () => {
    vi.spyOn(window, 'focus').mockImplementation(() => {})
    mount(Harness)
    await flushPromises()
    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledWith(
      { days: 1, sources: ['教务处', '计算机学院'], page: 1, pageSize: 50 },
      expect.any(AbortSignal),
    )
    expect(BrowserNotification.created).toHaveLength(1)
    const notification = BrowserNotification.created[0]
    expect(notification.options.body).toContain('明天截止')
    expect(notification.options.tag).toContain(`notice-1:${'f'.repeat(32)}:2026-08-12`)
    notification.onclick?.()
    expect(mocks.push).toHaveBeenCalledWith({
      name: 'Detail',
      params: { id: 'notice-1' },
      query: { action: 'f'.repeat(32) },
    })
    expect(notification.close).toHaveBeenCalledOnce()
    await vi.advanceTimersByTimeAsync(interval)
    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledTimes(2)
    expect(BrowserNotification.created).toHaveLength(1)
  })

  it('notifies once per stage and time, including same-day rescheduling across reloads', async () => {
    vi.spyOn(window, 'focus').mockImplementation(() => {})
    const morning = deadline({
      occurrenceId: 'a'.repeat(32),
      deadlineLabel: '登记',
      deadlineTime: '09:30',
    })
    const afternoon = deadline({
      occurrenceId: 'b'.repeat(32),
      deadlineLabel: '交表',
      deadlineTime: '16:30',
    })
    mocks.fetchDeadlineNotices.mockResolvedValue({ items: [afternoon, morning], total: 2 })
    const wrapper = mount(Harness)
    await flushPromises()
    expect(BrowserNotification.created.map((n) => n.options.body)).toEqual([
      expect.stringContaining('09:30 · 登记'),
      expect.stringContaining('16:30 · 交表'),
    ])
    wrapper.unmount()
    mocks.fetchDeadlineNotices.mockResolvedValue({
      items: [morning, { ...afternoon, deadlineTime: '17:30' }],
      total: 2,
    })
    mount(Harness)
    await flushPromises()
    await vi.advanceTimersByTimeAsync(interval)
    expect(BrowserNotification.created).toHaveLength(3)
    const latest = BrowserNotification.created[2]
    expect(latest.options.body).toContain('17:30 · 交表')
    expect(new Set(BrowserNotification.created.map((n) => n.options.tag)).size).toBe(3)
    latest.onclick?.()
    expect(mocks.push).toHaveBeenCalledWith({
      name: 'Detail',
      params: { id: 'notice-1' },
      query: { action: afternoon.occurrenceId },
    })
  })
  it('never delivers unverified legacy dates or elapsed Beijing deadlines', async () => {
    vi.setSystemTime(new Date('2026-08-11T09:00:00+08:00'))
    mocks.fetchDeadlineNotices.mockResolvedValue({
      items: [
        deadline({ occurrenceId: null }),
        deadline({ id: 'before', deadline: '2026-08-11', before: true }),
        deadline({ id: 'elapsed', deadline: '2026-08-11', deadlineTime: '09:00' }),
        deadline({ id: 'open', deadline: '2026-08-11', deadlineTime: '24:00' }),
      ],
      total: 4,
    })
    mount(Harness)
    await flushPromises()
    expect(BrowserNotification.created.map((n) => n.options.body)).toEqual([
      expect.stringContaining('24:00'),
    ])
  })
  it('treats empty custom as all but never widens unavailable subscriptions', async () => {
    store.effectiveSubscribedDepts = []
    mount(Harness)
    await flushPromises()
    expect(mocks.fetchDeadlineNotices).not.toHaveBeenCalled()
    store.subscribedDepts = []
    await flushPromises()
    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledWith(
      { days: 1, sources: undefined, page: 1, pageSize: 50 },
      expect.any(AbortSignal),
    )
    expect(BrowserNotification.created).toHaveLength(3)
  })

  it('does not track a failed constructor and retries on the next poll', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    BrowserNotification.fail = true
    mount(Harness)
    await flushPromises()
    expect(localStorage.getItem(trackingKey)).toBeNull()
    BrowserNotification.fail = false
    await vi.advanceTimersByTimeAsync(interval)
    expect(BrowserNotification.created).toHaveLength(1)
    expect(JSON.parse(localStorage.getItem(trackingKey)!)).toEqual([
      `notice-1:${'f'.repeat(32)}:2026-08-12`,
    ])
  })

  it('rechecks permission even if the browser has no permission change event', async () => {
    mount(Harness)
    BrowserNotification.permission = 'denied'
    await flushPromises()
    expect(BrowserNotification.created).toHaveLength(0)
    expect(localStorage.getItem(trackingKey)).toBeNull()
  })

  it('cancels obsolete requests immediately and ignores late responses after account changes', async () => {
    const old = Promise.withResolvers<{ items: DeadlineItem[]; total: number }>()
    mocks.fetchDeadlineNotices.mockReturnValueOnce(old.promise)
    const account = useAccountStore()
    mount(Harness)
    const signal = mocks.fetchDeadlineNotices.mock.calls[0][1]
    store.notificationEnabled = false
    expect(signal.aborted).toBe(true)
    account.user = { id: 'new', displayName: 'new', username: null }
    store.notificationEnabled = true
    store.accountId = 'new'
    await flushPromises()
    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledOnce()
    account.cloudReady = true
    old.resolve({ items: [deadline({ id: 'stale' })], total: 1 })
    await flushPromises()
    expect(BrowserNotification.created).toHaveLength(1)
    expect(localStorage.getItem(trackingKey)).toBeNull()
    expect(JSON.parse(localStorage.getItem(`${trackingKey}:new`)!)).toEqual([
      `notice-1:${'f'.repeat(32)}:2026-08-12`,
    ])
  })

  it('aborts on source and keyword changes, and unmounts without late sends', async () => {
    const pending = Promise.withResolvers<{ items: DeadlineItem[]; total: number }>()
    mocks.fetchDeadlineNotices.mockReturnValue(pending.promise)
    const wrapper = mount(Harness)
    store.effectiveSubscribedDepts = ['计算机学院']
    expect(mocks.fetchDeadlineNotices.mock.calls[0][1].aborted).toBe(true)
    await flushPromises()
    store.blacklistKeywords.push('办理')
    expect(mocks.fetchDeadlineNotices.mock.calls[1][1].aborted).toBe(true)
    await flushPromises()
    const signal = mocks.fetchDeadlineNotices.mock.calls[2][1]
    expect(signal.aborted).toBe(false)
    wrapper.unmount()
    expect(signal.aborted).toBe(true)
    pending.resolve({ items: [deadline({ source: '计算机学院', aiSummary: '' })], total: 1 })
    await flushPromises()
    expect(BrowserNotification.created).toHaveLength(0)
  })

  it('scans bounded pages and keeps every successful key across full polls', async () => {
    mocks.fetchDeadlineNotices.mockImplementation(async ({ page, pageSize }) => ({
      items: Array.from({ length: pageSize }, (_, n) => deadline({ id: `page-${page}-${n}` })),
      total: 10000,
    }))
    mount(Harness)
    await flushPromises()
    expect(BrowserNotification.created).toHaveLength(500)
    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledTimes(10)
    await vi.advanceTimersByTimeAsync(interval)
    expect(BrowserNotification.created).toHaveLength(500)
    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledTimes(20)
  })

  it('aborts the current request when browser permission is revoked', async () => {
    const status = new EventTarget()
    vi.stubGlobal('navigator', { permissions: { query: async () => status } })
    const pending = Promise.withResolvers<{ items: DeadlineItem[]; total: number }>()
    mocks.fetchDeadlineNotices.mockReturnValue(pending.promise)
    mount(Harness)
    await flushPromises()
    BrowserNotification.permission = 'denied'
    status.dispatchEvent(new Event('change'))
    expect(mocks.fetchDeadlineNotices.mock.calls[0][1].aborted).toBe(true)
    pending.resolve({ items: [deadline()], total: 1 })
    await flushPromises()
    expect(BrowserNotification.created).toHaveLength(0)
  })

  it('remembers successful delivery when storage is full and allows a changed deadline', async () => {
    vi.spyOn(localStorage, 'setItem').mockImplementation(() => {
      throw new DOMException('full', 'QuotaExceededError')
    })
    mount(Harness)
    await flushPromises()
    await vi.advanceTimersByTimeAsync(interval)
    expect(BrowserNotification.created).toHaveLength(1)
    mocks.fetchDeadlineNotices.mockResolvedValue({
      items: [deadline({ deadline: '2026-08-11' })],
      total: 1,
    })
    await vi.advanceTimersByTimeAsync(interval)
    expect(BrowserNotification.created).toHaveLength(2)
  })

  it('serializes simultaneous tabs, re-reading successful keys after acquiring the lock', async () => {
    const gate = Promise.withResolvers<void>()
    const request = vi.fn(async (_name, _options, send) => {
      await gate.promise
      send()
    })
    vi.stubGlobal('navigator', { locks: { request } })
    mount(Harness)
    mount(Harness)
    await flushPromises()
    expect(request).toHaveBeenCalledTimes(2)
    expect(BrowserNotification.created).toHaveLength(0)
    gate.resolve()
    await flushPromises()
    expect(BrowserNotification.created).toHaveLength(1)
  })
})
