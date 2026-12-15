/// <reference lib="es2024.promise" />
import { flushPromises, shallowMount, type VueWrapper } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useUserSettingsStore } from '../stores/userSettings'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { resetSourceCatalogStateForTests } from '../composables/useSourceCatalog'
import { clearSourceCatalogCache } from '../utils/sourceCatalogCache'
import OnboardingModal from './OnboardingModal.vue'

const fetchSources = vi.hoisted(() => vi.fn())
vi.mock('../utils/request', () => ({ fetchSources }))
const slot = { template: '<div><slot /></div>' }
function modal() {
  return shallowMount(OnboardingModal, {
    global: {
      stubs: {
        VDialog: { name: 'VDialog', ...slot },
        VCard: slot,
        VCardText: slot,
        AppBanner: slot,
        VBtn: { template: '<button><slot /></button>' },
      },
    },
  })
}
function button(wrapper: VueWrapper, text: string) {
  return wrapper.findAll('button').find((item) => item.text().includes(text))!
}

describe('OnboardingModal', () => {
  beforeEach(() => {
    setActivePinia(createPinia())
    fetchSources.mockReset().mockResolvedValue([
      { id: 'teach', name: '本科教学中心', group: '校级部门', noticeCount: 5 },
      { id: 'cs', name: '计算机学院', group: '二级学院', noticeCount: 1 },
    ])
  })
  afterEach(async () => {
    resetSourceCatalogStateForTests()
    await clearSourceCatalogCache()
    window.localStorage.clear()
  })
  it('一次选择后进入首页，按稳定来源 ID 采用新名称，保留分类和新旧身份', async () => {
    const wrapper = modal()
    await flushPromises()
    await button(wrapper, '本科生').trigger('click')
    const store = useUserSettingsStore()
    expect(store.hasOnboarded).toBe(true)
    expect(store.userIdentity).toBe('undergraduate')
    expect(useCampusPreferences().role.value).toBe('本科生')
    expect(store.subscribedChannels).toEqual(['本科教学中心'])
    expect(store.subscribedCategories).toContain('course_selection')
    wrapper.unmount()
  })
  it('目录超时后重试不清空用户已有条件，跳过身份也可直接浏览', async () => {
    fetchSources.mockRejectedValueOnce(new Error('来源请求超时'))
    const store = useUserSettingsStore()
    store.addKeyword('宣讲会')
    const wrapper = modal()
    await flushPromises()
    expect(wrapper.text()).toContain('已展示内置来源')
    await button(wrapper, '重试加载来源列表').trigger('click')
    await flushPromises()
    expect(wrapper.text()).not.toContain('超时')
    await button(wrapper, '暂不设置').trigger('click')
    expect(store.subscriptionMode).toBe('all')
    expect(store.blacklistKeywords).toEqual(['宣讲会'])
    expect(store.hasOnboarded).toBe(true)
    expect(useCampusPreferences().role.value).toBe('暂不设置')
    wrapper.unmount()
  })
  it('目录仍在请求中时可立即使用内置来源，后台请求不会覆盖手选结果', async () => {
    const { promise, resolve: finish } = Promise.withResolvers<unknown[]>()
    fetchSources.mockReturnValue(promise)
    const wrapper = modal()
    await flushPromises()
    await button(wrapper, '研究生').trigger('click')
    const store = useUserSettingsStore()
    expect(store.hasOnboarded).toBe(true)
    expect(store.subscribedChannels).toEqual(['研究生院'])
    finish([{ id: 'gradschool', name: '研究生院', group: '校级部门', noticeCount: 1 }])
    await flushPromises()
    expect(store.subscribedChannels).toEqual(['研究生院'])
    wrapper.unmount()
  })
})
