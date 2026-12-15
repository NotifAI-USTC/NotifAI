import { flushPromises, shallowMount } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { useUserSettingsStore } from '../stores/userSettings'
import { resetSourceCatalogStateForTests } from '../composables/useSourceCatalog'
import { clearSourceCatalogCache } from '../utils/sourceCatalogCache'
import Subscription from './Subscription.vue'

const mocks = vi.hoisted(() => ({
  fetchCategories: vi.fn(),
  fetchSources: vi.fn(),
  getAtomFeedUrl: vi.fn(),
  push: vi.fn(),
}))

vi.mock('../utils/request', () => ({
  fetchCategories: mocks.fetchCategories,
  fetchSources: mocks.fetchSources,
}))

vi.mock('../utils/atomFeed', () => ({
  getAtomFeedUrl: mocks.getAtomFeedUrl,
}))

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: mocks.push }),
}))

const slotStub = { template: '<div><slot /></div>' }
const stubs = {
  AppBanner: {
    template: '<div v-bind="$attrs"><slot /><slot name="prepend" /><slot name="append" /></div>',
  },
  VAppBar: slotStub,
  VAppBarTitle: slotStub,
  VBtn: { template: '<button v-bind="$attrs"><slot /></button>' },
  VContainer: slotStub,
  VCard: slotStub,
  VCardTitle: slotStub,
  VCardSubtitle: slotStub,
  VCardText: slotStub,
  VDivider: true,
  VSpacer: true,
  VList: slotStub,
  VListItem: {
    name: 'VListItemStub',
    props: ['title', 'subtitle'],
    template:
      '<div><span>{{ title }}</span><span>{{ subtitle }}</span><slot name="append" /></div>',
  },
  VSwitch: {
    name: 'VSwitchStub',
    props: ['modelValue', 'disabled'],
    emits: ['update:modelValue'],
    template: '<button :disabled="disabled" />',
  },
  VProgressCircular: true,
  VAlert: slotStub,
  VRow: slotStub,
  VCol: slotStub,
  VTextField: true,
  VChipGroup: slotStub,
  VChip: slotStub,
  VIcon: true,
}

describe('Subscription category preferences', () => {
  beforeEach(async () => {
    window.localStorage.clear()
    setActivePinia(createPinia())
    await clearSourceCatalogCache()
    resetSourceCatalogStateForTests()
    vi.clearAllMocks()
    mocks.getAtomFeedUrl.mockImplementation((sourceId?: string) =>
      sourceId
        ? `https://api.example.test/api/atom.xml?source=${sourceId}`
        : 'https://api.example.test/api/atom.xml',
    )
    mocks.fetchSources.mockResolvedValue([
      { id: 'teach', name: '教务处', group: '校级部门', noticeCount: 10 },
    ])
    mocks.fetchCategories.mockResolvedValue([
      { key: 'exam', name: '考试安排', description: '考试相关通知', noticeCount: 8 },
      { key: 'research', name: '科研通知', description: '科研相关通知', noticeCount: 4 },
    ])
  })

  it('loads category metadata and persists a category toggle', async () => {
    const wrapper = shallowMount(Subscription, {
      global: { plugins: [createPinia()], stubs },
    })
    await flushPromises()

    expect(mocks.fetchCategories).toHaveBeenCalledWith(expect.any(AbortSignal))
    expect(wrapper.text()).toContain('考试安排')
    expect(wrapper.text()).toContain('考试相关通知 · 8 条通知')

    const examItem = wrapper
      .findAllComponents({ name: 'VListItemStub' })
      .find((item) => item.props('title') === '考试安排')
    if (!examItem) throw new Error('未渲染考试分类')
    examItem.findComponent({ name: 'VSwitchStub' }).vm.$emit('update:modelValue', false)
    await flushPromises()

    const store = useUserSettingsStore()
    expect(store.categoryMode).toBe('custom')
    expect(store.isCategorySubscribed('exam')).toBe(false)
  })

  it('links the all-notices feed and each source feed', async () => {
    const wrapper = shallowMount(Subscription, {
      global: { plugins: [createPinia()], stubs },
    })
    await flushPromises()

    const allFeed = wrapper.findAll('button').find((button) => button.text() === '订阅全部通知')
    expect(allFeed?.attributes('href')).toBe('https://api.example.test/api/atom.xml')
    expect(wrapper.find('[aria-label="在 Atom 阅读器中订阅教务处"]').attributes('href')).toBe(
      'https://api.example.test/api/atom.xml?source=teach',
    )
  })

  it('renders only the three source groups in order, including cached unrecognized groups', async () => {
    mocks.fetchSources.mockResolvedValue([
      { id: 'lug', name: 'Linux用户组', group: '其他', noticeCount: 10 },
      { id: 'teach', name: '教务处', group: '校级部门', noticeCount: 7 },
      { id: 'hfnl', name: '微尺度研究中心', group: '科研平台', noticeCount: 7 },
      { id: 'math', name: '数学科学学院', group: '二级学院', noticeCount: 5 },
    ])
    const wrapper = shallowMount(Subscription, {
      global: { plugins: [createPinia()], stubs },
    })
    await flushPromises()

    const groups = wrapper.findAll('[tag="h2"]').map((heading) => heading.text())
    expect(groups).toEqual(['校级部门', '二级学院', '其他'])
    expect(wrapper.text()).toContain('微尺度研究中心')
  })

  it('keeps stars separate from subscriptions through a directory retry and rename', async () => {
    mocks.fetchSources.mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce([
      { id: 'teach', name: '教务部门', group: '校级部门', noticeCount: 3 },
      { id: 'lib', name: '图书馆', group: '其他', noticeCount: 8 },
    ])
    const wrapper = shallowMount(Subscription, { global: { plugins: [createPinia()], stubs } })
    await flushPromises()
    const store = useUserSettingsStore()
    store.completeOnboarding({
      identity: 'custom',
      channels: ['图书馆'],
      categories: [],
      keywords: [],
    })
    await wrapper.get('[aria-label="星标教务处"]').trigger('click')
    expect(store.subscribedDepts).toEqual(['图书馆'])
    await wrapper.get('[aria-label="重试加载来源列表"]').trigger('click')
    await flushPromises()
    const star = wrapper.get('[aria-label="星标教务部门"]')
    expect(star.attributes('aria-pressed')).toBe('true')
    await star.trigger('click')
    expect(star.attributes('aria-pressed')).toBe('false')
    expect(store.subscribedDepts).toEqual(['图书馆'])
    const followAll = wrapper.findAll('button').find((button) => button.text() === '关注全部来源')
    await followAll?.trigger('click')
    expect(store.isSubscribed('教务部门')).toBe(true)
    expect(store.subscriptionMode).toBe('all')
  })

  it('does not render a source feed without a source identifier', async () => {
    mocks.fetchSources.mockResolvedValue([{ name: '教务处', group: '校级部门', noticeCount: 10 }])
    const wrapper = shallowMount(Subscription, {
      global: { plugins: [createPinia()], stubs },
    })
    await flushPromises()

    expect(wrapper.find('[aria-label="在 Atom 阅读器中订阅教务处"]').exists()).toBe(false)
  })

  it('falls back to built-in categories when the metadata request fails', async () => {
    mocks.fetchCategories.mockRejectedValue(new Error('network unavailable'))
    const wrapper = shallowMount(Subscription, {
      global: { plugins: [createPinia()], stubs },
    })
    await flushPromises()

    expect(wrapper.text()).toContain('已展示内置分类列表')
    expect(wrapper.text()).toContain('选课通知')
    expect(wrapper.text()).toContain('其他通知')
  })
})
