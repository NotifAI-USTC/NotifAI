import { flushPromises, mount } from '@vue/test-utils'
import { createPinia, disposePinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import { useUserSettingsStore } from '../stores/userSettings'
import { useAccountStore } from '../stores/account'
import type { NoticeItem } from '../types/notice'
import type { AlertState, Preferences, Report } from '../utils/alerts'
import { authorize, getAlerts, getReports, supportsPush, updateAlerts } from '../utils/alerts'
import AlertPreferences from './AlertPreferences.vue'
import NoticeCorrection from './NoticeCorrection.vue'

vi.mock('../utils/alerts', async (importOriginal) => ({
  ...(await importOriginal<object>()),
  getAlerts: vi.fn(),
  getReports: vi.fn(),
  authorize: vi.fn(),
  updateAlerts: vi.fn(),
  supportsPush: vi.fn(() => false),
  localDevice: vi.fn().mockResolvedValue(null),
}))
vi.mock('../composables/useSourceCatalog', () => ({
  useSourceCatalog: () => ({ sourceItems: [], loadSources: vi.fn() }),
}))

const stubs = {
  VBtn: { template: '<button><slot /></button>' },
  VCard: { template: '<section><slot /></section>' },
  VCardTitle: { template: '<h2><slot /></h2>' },
  VCardText: { template: '<div><slot /></div>' },
  VDivider: true,
  VAutocomplete: true,
  VSelect: true,
  VCheckbox: true,
  VTextField: true,
  VTextarea: true,
  VExpansionPanels: { template: '<div><slot /></div>' },
  VExpansionPanel: { template: '<div><slot /></div>' },
  VExpansionPanelText: { template: '<div><slot /></div>' },
}
const alice = { id: 'alice', username: null, displayName: 'Alice' }
const notice = { id: 'one', canonicalId: 'canonical', revision: 3 } as NoticeItem
const preferences: Preferences = {
  new: true,
  changes: true,
  deadlines: true,
  digest: false,
  digestAt: '18:00',
  quietStart: '22:00',
  quietEnd: '08:00',
  dailyLimit: 10,
  devicePolicy: 'latest',
  sources: [],
  categories: [],
  keywords: [],
  mutedIds: [],
}

beforeEach(() => {
  const pinia = createPinia()
  setActivePinia(pinia)
  onTestFinished(() => disposePinia(pinia))
})
afterEach(() => {
  vi.clearAllMocks()
  vi.unstubAllGlobals()
})

function notificationBrowser(initial: NotificationPermission) {
  const created = vi.fn()
  class BrowserNotification {
    static permission = initial
    static requestPermission = vi.fn(async () => (BrowserNotification.permission = 'granted'))
    onerror: (() => void) | null = null
    constructor() {
      created(this)
    }
  }
  vi.stubGlobal('Notification', BrowserNotification)
  return { browser: BrowserNotification, created }
}

function mountAlerts() {
  const view = mount(AlertPreferences, { global: { stubs } })
  onTestFinished(() => view.unmount())
  const button = (text: string) => view.findAll('button').find((item) => item.text() === text)!
  return { view, button }
}

it('requests permission on demand and tests a local notification without subscribing or claiming delivery', async () => {
  const { browser, created } = notificationBrowser('default')
  const { view, button } = mountAlerts()
  const settings = useUserSettingsStore()
  expect(browser.requestPermission).not.toHaveBeenCalled()
  await button('授权').trigger('click')
  await flushPromises()
  expect(settings.notificationEnabled).toBe(true)
  expect(created).not.toHaveBeenCalled()
  await button('关闭前台提醒').trigger('click')
  window.dispatchEvent(new Event('focus'))
  await button('发送测试通知').trigger('click')
  expect(settings.notificationEnabled).toBe(false)
  expect(created).toHaveBeenCalledTimes(1)
  expect(view.text()).toContain('已请求浏览器显示测试通知')
  created.mock.calls[0]![0].onerror()
  await flushPromises()
  expect(view.text()).toContain('未能显示测试通知')
  expect(view.text()).not.toContain('已请求浏览器显示测试通知')
  expect(getAlerts).not.toHaveBeenCalled()
  expect(authorize).not.toHaveBeenCalled()
  expect(updateAlerts).not.toHaveBeenCalled()
})

it('removes the test action after external revocation without prompting or enabling push', async () => {
  const { browser, created } = notificationBrowser('granted')
  const { view, button } = mountAlerts()
  browser.permission = 'denied'
  await button('发送测试通知').trigger('click')
  expect(view.text()).toContain('已阻止')
  expect(view.text()).not.toContain('发送测试通知')
  expect(created).not.toHaveBeenCalled()
  browser.permission = 'granted'
  window.dispatchEvent(new Event('focus'))
  await flushPromises()
  expect(view.text()).toContain('发送测试通知')
  expect(useUserSettingsStore().notificationEnabled).toBe(false)
  expect(browser.requestPermission).not.toHaveBeenCalled()
})

describe('account changes in alert forms', () => {
  it('separates another device’s active push subscription from this browser’s permission', async () => {
    const { browser } = notificationBrowser('denied')
    vi.mocked(supportsPush).mockReturnValueOnce(true)
    vi.mocked(getAlerts).mockResolvedValueOnce({
      version: 1,
      enabled: true,
      publicKey: 'B' + 'a'.repeat(86),
      preferences,
      devices: [{ id: 'x', label: '电脑', status: 'active', fingerprint: 'a'.repeat(64) }],
    })
    const account = useAccountStore()
    account.user = alice
    account.cloudReady = true
    const { view } = mountAlerts()
    await flushPromises()
    expect(view.text()).toContain('账号推送已开启')
    expect(view.text()).toContain('本机未绑定此账号')
    expect(view.text()).not.toContain('授权本机并开启推送')
    browser.permission = 'granted'
    window.dispatchEvent(new Event('focus'))
    await flushPromises()
    expect(view.text()).toContain('授权本机并开启推送')
    expect(authorize).not.toHaveBeenCalled()
    expect(updateAlerts).not.toHaveBeenCalled()
  })
  it('does not read private preferences anonymously or expose late device names after logout', async () => {
    const result = Promise.withResolvers<AlertState>()
    vi.mocked(getAlerts).mockReturnValueOnce(result.promise)
    const account = useAccountStore()
    const wrapper = mount(AlertPreferences, { global: { stubs } })
    expect(getAlerts).not.toHaveBeenCalled()
    account.user = alice
    expect(getAlerts).toHaveBeenCalledWith('alice')
    account.user = null
    result.resolve({
      version: 1,
      enabled: false,
      publicKey: null,
      preferences,
      devices: [{ id: 'x', label: 'PRIVATE', status: 'expired', fingerprint: null }],
    })
    await flushPromises()
    expect(wrapper.text()).toContain('登录')
    expect(wrapper.text()).not.toContain('PRIVATE')
    wrapper.unmount()
  })
  it('rejects stale reports when navigating to a different revision of the same notice', async () => {
    const account = useAccountStore()
    account.user = alice
    const result = Promise.withResolvers<Report[]>()
    vi.mocked(getReports).mockReturnValueOnce(result.promise)
    const wrapper = mount(NoticeCorrection, { props: { notice }, global: { stubs } })
    await wrapper.get('button').trigger('click')
    expect(getReports).toHaveBeenCalledWith('alice', 'canonical')
    await wrapper.setProps({ notice: { ...notice, revision: 4 } })
    result.resolve([
      {
        noticeId: 'canonical',
        id: 'report',
        type: 'summary',
        revision: 3,
        description: null,
        status: 'resolved',
        createdAt: '',
        updatedAt: '',
      },
    ])
    await flushPromises()
    expect(wrapper.text()).not.toContain('已处理')
    expect(wrapper.find('form').exists()).toBe(false)
    expect(getAlerts).not.toHaveBeenCalled()
    wrapper.unmount()
  })
  it('does not report an unversioned offline cache as the latest version', async () => {
    const account = useAccountStore()
    account.user = alice
    const wrapper = mount(NoticeCorrection, {
      props: { notice: { ...notice, revision: null } },
      global: { stubs },
    })
    await wrapper.get('button').trigger('click')
    expect(wrapper.text()).toContain('缺少版本号')
    expect(getReports).not.toHaveBeenCalled()
    wrapper.unmount()
  })
})
