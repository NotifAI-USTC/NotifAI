import { flushPromises, mount } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useAccountStore } from '../stores/account'
import type { NoticeItem } from '../types/notice'
import type { AlertState, Preferences, Report } from '../utils/alerts'
import { getAlerts, getReports } from '../utils/alerts'
import AlertPreferences from './AlertPreferences.vue'
import NoticeCorrection from './NoticeCorrection.vue'

vi.mock('../utils/alerts', async (importOriginal) => ({
  ...(await importOriginal<object>()),
  getAlerts: vi.fn(),
  getReports: vi.fn(),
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
}
const alice = { id: 'alice', username: null, displayName: 'Alice' }
const notice = { id: 'one', canonicalId: 'canonical', revision: 3 } as NoticeItem

beforeEach(() => {
  setActivePinia(createPinia())
})
afterEach(() => {
  vi.clearAllMocks()
})

describe('account changes in alert forms', () => {
  it('does not read private preferences anonymously or expose late device names after logout', async () => {
    const result = Promise.withResolvers<AlertState>()
    vi.mocked(getAlerts).mockReturnValueOnce(result.promise)
    const account = useAccountStore()
    const wrapper = mount(AlertPreferences, { global: { stubs } })
    expect(getAlerts).not.toHaveBeenCalled()
    account.user = alice
    expect(getAlerts).toHaveBeenCalledWith('alice')
    account.user = null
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
