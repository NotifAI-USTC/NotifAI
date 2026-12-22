import { flushPromises, shallowMount } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { nextTick, ref } from 'vue'
import { beijingDay } from '../schedule/api'
import { shiftLocalMonth } from '../utils/date'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { CalendarItem, DeadlineItem, NoticeItem } from '../types/notice'

interface MockSettingsStore {
  subscriptionMode: string
  subscribedDepts: string[]
  effectiveSubscribedDepts: string[]
  unavailableSubscriptions: string[]
  categoryMode: string
  subscribedCategories: string[]
  blacklistKeywords: string[]
  customTags: Record<string, string[]>
  starredIds: string[]
  pinnedIds: string[]
  darkMode: string
  readIds: string[]
  isRead: () => boolean
  isStarred: () => boolean
  isPinned: () => boolean
  toggleStar: ReturnType<typeof vi.fn>
  markRead: ReturnType<typeof vi.fn>
  cacheNotices: ReturnType<typeof vi.fn>
  setDarkMode: ReturnType<typeof vi.fn>
  markCachedNoticesRead: ReturnType<typeof vi.fn>
}

const mocks = vi.hoisted(() => ({
  fetchNotices: vi.fn(),
  stars: [] as string[],
  fetchNoticeById: vi.fn(),
  fetchCalendarNotices: vi.fn(),
  fetchDeadlineNotices: vi.fn(),
  readNoticeFeedCache: vi.fn(),
  writeNoticeFeedCache: vi.fn(),
  writeNoticeDetailCache: vi.fn(),
  push: vi.fn(),
  cacheNotices: vi.fn(),
  storeState: undefined as MockSettingsStore | undefined,
}))

vi.mock('../composables/useCampusPreferences', () => {
  return {
    useCampusPreferences: () => ({
      starredSources: ref(mocks.stars),
      searches: ref([]),
      error: ref(''),
      toggleSource: vi.fn(),
    }),
  }
})

vi.mock('../utils/request', () => ({
  ApiConfigurationError: class ApiConfigurationError extends Error {},
  fetchNotices: mocks.fetchNotices,
  fetchNoticeById: mocks.fetchNoticeById,
  fetchCalendarNotices: mocks.fetchCalendarNotices,
  fetchDeadlineNotices: mocks.fetchDeadlineNotices,
}))

vi.mock('../utils/noticeFeedCache', () => ({
  readNoticeFeedCache: mocks.readNoticeFeedCache,
  writeNoticeFeedCache: mocks.writeNoticeFeedCache,
  writeNoticeDetailCache: mocks.writeNoticeDetailCache,
}))

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: mocks.push }),
  onBeforeRouteLeave: vi.fn(),
}))

vi.mock('../stores/userSettings', async () => {
  const { reactive } = await import('vue')
  const storeState = reactive({
    subscriptionMode: 'all',
    subscribedDepts: [] as string[],
    effectiveSubscribedDepts: [] as string[],
    unavailableSubscriptions: [] as string[],
    categoryMode: 'all',
    subscribedCategories: [] as string[],
    blacklistKeywords: [] as string[],
    customTags: Object.create(null) as Record<string, string[]>,
    starredIds: ['notice-1'],
    pinnedIds: [] as string[],
    darkMode: 'auto',
    readIds: [] as string[],
    isRead: () => false,
    isStarred: () => false,
    isPinned: () => false,
    toggleStar: vi.fn(),
    markRead: vi.fn(),
    cacheNotices: mocks.cacheNotices,
    setDarkMode: vi.fn(),
    markCachedNoticesRead: vi.fn(),
  })
  Object.defineProperty(storeState, 'effectiveSubscribedDepts', {
    get: () => storeState.subscribedDepts,
  })
  Object.defineProperty(storeState, 'unavailableSubscriptions', { get: () => [] })
  mocks.storeState = storeState
  return { useUserSettingsStore: () => storeState }
})

import Calendar from './Calendar.vue'
import Home from './Home.vue'

function pendingPromise<T>(): Promise<T> {
  return new Promise(() => undefined)
}

function makeNotice(overrides: Partial<NoticeItem> = {}): NoticeItem {
  return {
    id: 'notice-1',
    title: '测试通知',
    source: '教务处',
    contentType: null,
    categories: [],
    publishDate: '2026-07-30',
    aiSummary: '测试摘要',
    deadline: '2026-08-10',
    targetAudience: '全体本科生',
    coreAction: '无',
    originUrl: 'https://www.ustc.edu.cn',
    cleanContent: '',
    attachments: [],
    ...overrides,
  }
}

function makeCalendarItem(overrides: Partial<CalendarItem> = {}): CalendarItem {
  return {
    id: 'notice-1',
    title: '测试通知',
    source: '教务处',
    contentType: null,
    publishDate: '2026-07-30',
    deadline: '2026-08-10',
    ...overrides,
  }
}

function makeDeadlineItem(overrides: Partial<DeadlineItem> = {}): DeadlineItem {
  return {
    id: 'notice-1',
    title: '测试通知',
    source: '教务处',
    contentType: null,
    publishDate: '2026-07-30',
    deadline: '2026-08-10',
    aiSummary: '测试摘要',
    targetAudience: '全体本科生',
    ...overrides,
  }
}

const stubs = {
  FeedStatus: false,
  ...Object.fromEntries(
    [
      'VTextField',
      'VBtnToggle',
      'VBtn',
      'VIcon',
      'VTooltip',
      'VProgressLinear',
      'VProgressCircular',
      'VAppBarTitle',
      'VExpandTransition',
      'VCard',
      'VChip',
      'VSheet',
      'VList',
      'VListItem',
      'VTabs',
      'VTab',
      'VMenu',
      'VSpacer',
      'VSelect',
      'VBtnGroup',
      'VCheckbox',
      'VSwitch',
      'VChipGroup',
      'VDivider',
      'RouterLink',
    ].map((name) => [name, { name, template: '<div><slot /></div>' }]),
  ),
  FeedControls: false,
  AppBanner: {
    name: 'AppBanner',
    template: '<div v-bind="$attrs"><slot /><slot name="prepend" /><slot name="append" /></div>',
  },
  AdvancedSearch: true,
  DdlNoticeBar: {
    props: ['notices'],
    template: '<div class="ddl-bar-stub">{{ notices.length }}</div>',
  },
  FolderDialog: true,
  NoticeCard: {
    props: ['notice'],
    template: '<div class="notice-card-stub">{{ notice.title }}</div>',
  },
  SkeletonLoader: true,
  ShareDialog: true,
  VCalendar: true,
}

describe('view request lifecycle', () => {
  const wrappers: Array<{ unmount: () => void }> = []

  beforeEach(() => {
    setActivePinia(createPinia())
    vi.clearAllMocks()
    mocks.readNoticeFeedCache.mockResolvedValue(null)
    mocks.stars = []
    mocks.fetchDeadlineNotices.mockResolvedValue({ items: [], total: 0 })
    const storeState = mocks.storeState!
    storeState.subscriptionMode = 'all'
    storeState.subscribedDepts = []
    storeState.categoryMode = 'all'
    storeState.subscribedCategories = []
    storeState.blacklistKeywords = []
    storeState.readIds = []
  })

  afterEach(() => {
    for (const wrapper of wrappers.splice(0)) wrapper.unmount()
  })

  it.each([
    ['Home', Home, mocks.fetchNotices],
    ['Calendar', Calendar, mocks.fetchCalendarNotices],
  ] as const)('aborts the pending %s request on unmount', async (_name, component, request) => {
    let signal: AbortSignal | undefined
    request.mockImplementation((_params: unknown, requestSignal?: AbortSignal) => {
      signal = requestSignal
      return pendingPromise()
    })

    const wrapper = shallowMount(component, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(signal).toBeInstanceOf(AbortSignal)
    expect(signal?.aborted).toBe(false)

    wrapper.unmount()
    wrappers.splice(wrappers.indexOf(wrapper), 1)
    expect(signal?.aborted).toBe(true)
  })

  it('stops calendar loading when a range exceeds its safety limit', async () => {
    mocks.fetchCalendarNotices.mockResolvedValue(
      Array.from({ length: 501 }, (_, index) => makeCalendarItem({ id: `notice-${index}` })),
    )

    const wrapper = shallowMount(Calendar, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchCalendarNotices).toHaveBeenCalledOnce()
    expect(wrapper.text()).toContain('无法加载当前范围通知')
  })

  it('loads the Home DDL bar from the deadline endpoint using subscribed sources', async () => {
    const storeState = mocks.storeState!
    storeState.subscriptionMode = 'custom'
    storeState.subscribedDepts = ['教务处', '计算机科学与技术学院']
    mocks.fetchNotices.mockResolvedValue({
      items: Array.from({ length: 15 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 15,
      invalidItemCount: 0,
    })
    mocks.fetchDeadlineNotices.mockResolvedValue({
      items: [makeDeadlineItem()],
      total: 1,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchDeadlineNotices).toHaveBeenCalledWith(
      {
        days: 7,
        sources: ['教务处', '计算机学院'],
        page: 1,
        pageSize: 100,
      },
      expect.any(AbortSignal),
    )
    expect(wrapper.get('.ddl-bar-stub').text()).toBe('1')
  })

  it('keeps the latest day first, then promotes starred sources without widening subscriptions', async () => {
    mocks.stars = ['cs']
    const store = mocks.storeState!
    store.subscriptionMode = 'custom'
    store.subscribedDepts = ['教务处', '计算机学院']
    mocks.fetchNotices.mockResolvedValue({
      total: 4,
      items: [
        makeNotice({ id: 'b', title: '同日普通', sourceId: 'teach' }),
        makeNotice({ id: 'c', title: '同日星标', source: '计算机学院', sourceId: 'cs' }),
        makeNotice({ id: 'd', title: '未关注', source: '研究生院', sourceId: 'gradschool' }),
        makeNotice({ id: 'a', title: '更新一天', publishDate: '2026-07-31', sourceId: 'teach' }),
      ],
    })
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(wrapper.findAll('.notice-card-stub').map((item) => item.text())).toEqual([
      '更新一天',
      '同日星标',
      '同日普通',
    ])
  })

  it('submits a sentence to discovery without leaking private filters and can still search the original words', async () => {
    mocks.fetchNotices.mockResolvedValue({ total: 0, items: [] })
    mocks.storeState!.blacklistKeywords = ['私人词']
    const wrapper = shallowMount(Home, {
      global: {
        stubs: {
          ...stubs,
          HomeSearch: false,
          VCard: { template: '<div><slot /></div>' },
          VTextField: {
            name: 'VTextField',
            template: '<input @input="$emit(\'update:modelValue\', $event.target.value)" />',
          },
          VBtn: { template: '<button><slot /></button>' },
        },
      },
    })
    wrappers.push(wrapper)
    const q = '周五下午三点后，东区的人工智能讲座'
    await wrapper.get('input').setValue(q)
    await wrapper.get('form').trigger('submit')
    expect(mocks.push).toHaveBeenCalledWith({ path: '/discover', query: { mode: 'search', q } })
    await wrapper.get('input').trigger('focus')
    await wrapper
      .findAll('button')
      .find((button) => button.text() === '按原词搜通知')!
      .trigger('click')
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ keyword: q }),
      expect.any(AbortSignal),
    )
    expect(wrapper.text()).toContain(`关键词：${q}`)
  })

  it('aborts the Home deadline request on unmount', async () => {
    let deadlineSignal: AbortSignal | undefined
    mocks.fetchNotices.mockImplementation(() => pendingPromise())
    mocks.fetchDeadlineNotices.mockImplementation((_params: unknown, signal?: AbortSignal) => {
      deadlineSignal = signal
      return pendingPromise()
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(deadlineSignal?.aborted).toBe(false)

    wrapper.unmount()
    wrappers.splice(wrappers.indexOf(wrapper), 1)
    expect(deadlineSignal?.aborted).toBe(true)
  })

  it('accepts a cursor page whose total exceeds the current page', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: Array.from({ length: 10 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 30,
      invalidItemCount: 0,
      nextCursor: 'cursor-2',
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenCalledOnce()
    expect(mocks.fetchNotices).toHaveBeenCalledWith(
      expect.objectContaining({
        light: true,
        cursor: undefined,
        page: undefined,
        pageSize: 15,
      }),
      expect.any(AbortSignal),
    )
    expect(wrapper.text()).not.toContain('通知加载失败')
  })

  it('continues past a page of activity previews without hiding an actionable notice', async () => {
    mocks.fetchNotices
      .mockResolvedValueOnce({
        items: [makeNotice({ activityPreview: true, title: '讲座预告' })],
        total: 2,
        nextCursor: 'next',
      })
      .mockResolvedValueOnce({
        items: [makeNotice({ id: 'submit', title: '提交材料' })],
        total: 2,
        nextCursor: null,
      })
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(wrapper.findAll('.notice-card-stub').map((card) => card.text())).toEqual(['提交材料'])
  })

  it('skips a fully read page to find unread notices in the default feed', async () => {
    const read = makeNotice({ id: 'read', title: '已读通知' })
    const unread = makeNotice({ id: 'unread', title: '未读通知' })
    mocks.storeState!.readIds = [read.id]
    mocks.fetchNotices
      .mockResolvedValueOnce({ items: [read], total: 2, nextCursor: 'cursor-2' })
      .mockResolvedValueOnce({ items: [unread], total: 2, nextCursor: null })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.findAll('.notice-card-stub').map((card) => card.text())).toEqual(['未读通知'])
  })

  it('continues past a rejected page using its cursor and shows the warning', async () => {
    mocks.fetchNotices
      .mockResolvedValueOnce({ items: [], total: 16, invalidItemCount: 15, nextCursor: 'c2' })
      .mockResolvedValueOnce({
        items: [makeNotice({ title: '下一页' })],
        total: null,
        nextCursor: null,
      })
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(wrapper.get('.notice-card-stub').text()).toBe('下一页')
    expect(wrapper.text()).toContain('15 条通知数据格式异常')
  })

  it('keeps pending notifications in default category subscriptions only', async () => {
    const state = mocks.storeState!
    state.categoryMode = 'custom'
    state.subscribedCategories = ['exam']
    mocks.fetchNotices.mockResolvedValue({
      items: [makeNotice({ title: '未分类', categories: [] })],
      total: 1,
    })
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(mocks.fetchNotices.mock.calls[0][0].includeUnanalyzed).toBe(true)
    expect(wrapper.get('.notice-card-stub').text()).toBe('未分类')
    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', {
      keyword: '',
      source: '',
      categories: ['exam'],
      contentType: null,
      dateFrom: '',
      dateTo: '',
      hasDeadline: 'any',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    })
    await flushPromises()
    expect(wrapper.find('.notice-card-stub').exists()).toBe(false)
  })

  it('keeps a short offset page eligible for loading more', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: Array.from({ length: 14 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 30,
      invalidItemCount: 0,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenCalledOnce()
    expect(wrapper.text()).not.toContain('通知加载失败')
    expect(wrapper.findAll('.notice-card-stub')).toHaveLength(14)

    await wrapper.get('.notice-grid').trigger('scroll')
    await flushPromises()
    expect(mocks.fetchNotices.mock.calls.map(([params]) => params)).toEqual([
      expect.objectContaining({ cursor: undefined, page: undefined }),
      expect.objectContaining({ cursor: undefined, page: 2 }),
    ])
  })

  it('shows a warning when the API skips malformed notice records', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: [makeNotice()],
      total: 1,
      invalidItemCount: 2,
      nextCursor: null,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('有 2 条通知数据格式异常，已跳过')
  })

  it('shows notices matching any subscribed category and keeps the all-category override', async () => {
    const storeState = mocks.storeState!
    storeState.categoryMode = 'custom'
    storeState.subscribedCategories = ['exam', 'graduation']
    mocks.fetchNotices.mockResolvedValue({
      items: [
        makeNotice({ id: 'exam', title: '考试通知', categories: ['exam'] }),
        makeNotice({ id: 'graduation', title: '毕业通知', categories: ['graduation'] }),
        makeNotice({ id: 'other', title: '其他通知', categories: ['other'] }),
      ],
      total: 3,
      invalidItemCount: 0,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenCalledWith(
      expect.objectContaining({ categories: ['exam', 'graduation'] }),
      expect.any(AbortSignal),
    )
    expect(wrapper.findAll('.notice-card-stub').map((card) => card.text())).toEqual([
      '考试通知',
      '毕业通知',
    ])

    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', {
      keyword: '',
      source: '',
      categories: [],
      contentType: null,
      dateFrom: '',
      dateTo: '',
      hasDeadline: 'any',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    })
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ categories: undefined }),
      expect.any(AbortSignal),
    )
    expect(wrapper.findAll('.notice-card-stub').map((card) => card.text())).toEqual([
      '考试通知',
      '毕业通知',
      '其他通知',
    ])
  })

  it('sends hasDeadline=false for the no-deadline advanced filter', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: [makeNotice({ id: 'no-deadline', title: '无截止日期通知', deadline: null })],
      total: 1,
      invalidItemCount: 0,
      nextCursor: null,
    })
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', {
      keyword: '',
      source: '',
      categories: [],
      contentType: null,
      dateFrom: '',
      dateTo: '',
      hasDeadline: 'no',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    })
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ hasDeadline: false }),
      expect.any(AbortSignal),
    )
    expect(wrapper.text()).toContain('无截止日期通知')
  })

  it('excludes unknown publish dates when a date range filter is applied', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: [
        makeNotice({ id: 'unknown-date', title: '未知日期通知', publishDate: null }),
        makeNotice({ id: 'in-range', title: '范围内通知', publishDate: '2026-09-15' }),
        makeNotice({ id: 'out-of-range', title: '范围外通知', publishDate: '2026-08-15' }),
      ],
      total: 3,
      invalidItemCount: 0,
      nextCursor: null,
    })
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', {
      keyword: '',
      source: '',
      categories: [],
      contentType: null,
      dateFrom: '2026-09-01',
      dateTo: '2026-09-30',
      hasDeadline: 'any',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    })
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ dateFrom: '2026-09-01', dateTo: '2026-09-30' }),
      expect.any(AbortSignal),
    )
    expect(wrapper.text()).toContain('范围内通知')
    expect(wrapper.text()).not.toContain('未知日期通知')
    expect(wrapper.text()).not.toContain('范围外通知')
  })

  it('keeps body-only keyword matches from light responses across pages while applying local rules', async () => {
    mocks.storeState!.blacklistKeywords = ['屏蔽']
    mocks.fetchNotices.mockImplementation(
      async (params: { keyword?: string; cursor?: string }) => ({
        items: !params.keyword
          ? []
          : params.cursor
            ? [makeNotice({ id: 'body-2', title: '第二页正文匹配', cleanContent: '' })]
            : [
                makeNotice({ id: 'body-1', title: '第一页正文匹配', cleanContent: '' }),
                makeNotice({ id: 'blocked', title: '屏蔽通知', cleanContent: '' }),
              ],
        total: params.keyword ? 3 : 0,
        invalidItemCount: 0,
        nextCursor: params.keyword && !params.cursor ? 'body-next' : null,
      }),
    )
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', {
      keyword: '量子芯片',
      source: '',
      categories: [],
      contentType: null,
      dateFrom: '',
      dateTo: '',
      hasDeadline: 'any',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    })
    await flushPromises()
    expect(wrapper.text()).toContain('第一页正文匹配')
    expect(wrapper.text()).not.toContain('屏蔽通知')
    await wrapper.get('.notice-grid').trigger('scroll')
    await flushPromises()
    expect(wrapper.text()).toContain('第二页正文匹配')
    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ keyword: '量子芯片', light: true, cursor: 'body-next' }),
      expect.any(AbortSignal),
    )
  })

  it('keeps the selected content type through refresh and pagination with separate cache keys', async () => {
    mocks.fetchNotices.mockImplementation(
      async (params: { contentType?: string; cursor?: string }) => ({
        items:
          params.contentType === 'other'
            ? [
                makeNotice({
                  id: params.cursor ? 'other-2' : 'other-1',
                  title: params.cursor ? '其他第二页' : '其他第一页',
                  contentType: 'other',
                }),
                makeNotice({ id: 'unknown', title: '未知类型' }),
              ]
            : [makeNotice({ id: 'unknown', title: '未知类型' })],
        total: params.contentType === 'other' ? 2 : 1,
        invalidItemCount: 0,
        nextCursor: params.contentType === 'other' && !params.cursor ? 'other-next' : null,
      }),
    )

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(wrapper.text()).toContain('未知类型')

    const filters = {
      keyword: '',
      source: '',
      categories: [],
      contentType: 'other',
      dateFrom: '',
      dateTo: '',
      hasDeadline: 'any',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    }
    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', filters)
    await flushPromises()
    expect(wrapper.text()).toContain('其他第一页')
    expect(wrapper.text()).not.toContain('未知类型')
    expect(wrapper.text()).toContain('类型: 其他')
    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ contentType: 'other', cursor: undefined }),
      expect.any(AbortSignal),
    )

    await wrapper.get('.notice-grid').trigger('scroll')
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ contentType: 'other', cursor: 'other-next' }),
      expect.any(AbortSignal),
    )
    expect(wrapper.text()).toContain('其他第二页')

    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', filters)
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenLastCalledWith(
      expect.objectContaining({ contentType: 'other', cursor: undefined }),
      expect.any(AbortSignal),
    )
    expect(wrapper.text()).not.toContain('其他第二页')

    const keys = mocks.writeNoticeFeedCache.mock.calls.map(([entry]) => entry.key as string)
    expect(keys).toContain(
      '{"keyword":"","source":"","categories":[],"dateFrom":"","dateTo":"","isRead":"any","isStarred":"any","tags":[],"blacklistKeywords":[]}',
    )
    expect(keys.some((key) => JSON.parse(key).contentType === 'other')).toBe(true)
    expect(new Set(keys).size).toBe(2)
  })

  it('replaces in-flight type searches and ignores stale completions including A to B to A', async () => {
    const pending: Array<{
      params: { contentType?: string }
      resolve: (value: {
        items: NoticeItem[]
        total: number
        invalidItemCount: number
        nextCursor: null
      }) => void
      reject: (reason: Error) => void
    }> = []
    mocks.fetchNotices.mockImplementation((params: { contentType?: string }) => {
      let resolve!: (value: {
        items: NoticeItem[]
        total: number
        invalidItemCount: number
        nextCursor: null
      }) => void
      let reject!: (reason: Error) => void
      const promise = new Promise<{
        items: NoticeItem[]
        total: number
        invalidItemCount: number
        nextCursor: null
      }>((resolvePromise, rejectPromise) => {
        resolve = resolvePromise
        reject = rejectPromise
      })
      pending.push({ params, resolve, reject })
      return promise
    })
    const response = (title: string, contentType: NoticeItem['contentType']) => ({
      items: [makeNotice({ title, contentType })],
      total: 1,
      invalidItemCount: 0,
      nextCursor: null,
    })
    const filters = {
      keyword: '',
      source: '',
      categories: [],
      contentType: 'news',
      dateFrom: '',
      dateTo: '',
      hasDeadline: 'any',
      isRead: 'any',
      isStarred: 'any',
      tags: [],
    }
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    pending[0]!.resolve(response('初始未知', null))
    await flushPromises()

    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', filters)
    await flushPromises()
    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper
      .findComponent({ name: 'AdvancedSearch' })
      .vm.$emit('search', { ...filters, contentType: 'public_notice' })
    await flushPromises()
    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', filters)
    await flushPromises()
    expect(pending.map(({ params }) => params.contentType)).toEqual([
      undefined,
      'news',
      'public_notice',
      'news',
    ])

    pending[1]!.resolve(response('过期新闻', 'news'))
    pending[2]!.reject(new Error('过期错误'))
    await flushPromises()
    await wrapper.find('[title="高级搜索"]').trigger('click')
    wrapper.findComponent({ name: 'AdvancedSearch' }).vm.$emit('search', filters)
    await flushPromises()
    expect(pending).toHaveLength(4)
    expect(wrapper.text()).not.toContain('过期新闻')
    expect(wrapper.text()).not.toContain('过期错误')
    expect(wrapper.findComponent({ name: 'SkeletonLoader' }).exists()).toBe(true)

    const banner = wrapper
      .findAllComponents({ name: 'AppBanner' })
      .find((item) => item.text().includes('高级搜索已启用'))!
    banner.vm.$emit('click:close')
    await flushPromises()
    expect(pending).toHaveLength(5)
    expect(pending[4]!.params.contentType).toBeUndefined()
    pending[4]!.resolve(response('恢复未知', null))
    await flushPromises()
    pending[3]!.resolve(response('过期最新新闻', 'news'))
    await flushPromises()
    expect(wrapper.text()).toContain('恢复未知')
    expect(wrapper.text()).not.toContain('过期最新新闻')
    expect(wrapper.text()).not.toContain('过期错误')
    expect(wrapper.text()).not.toContain('高级搜索已启用')
    expect(wrapper.findComponent({ name: 'SkeletonLoader' }).exists()).toBe(false)
    expect(wrapper.find('v-progress-linear-stub').exists()).toBe(false)
  })

  it('recovers the matching subscription cache when preferences hydrate after mount offline', async () => {
    mocks.readNoticeFeedCache.mockResolvedValueOnce(null).mockResolvedValueOnce({
      items: [makeNotice({ title: '订阅缓存', source: '教务处' })],
      total: 1,
      nextPage: 2,
      finished: true,
      scanPaused: false,
      fetchedAt: '2026-08-01T08:00:00.000Z',
      stale: false,
    })
    mocks.fetchNotices
      .mockResolvedValueOnce({ items: [], total: 0 })
      .mockRejectedValueOnce(new Error('offline'))
    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    mocks.storeState!.subscriptionMode = 'custom'
    mocks.storeState!.subscribedDepts = ['教务处']
    await flushPromises()
    expect(wrapper.get('.notice-card-stub').text()).toBe('订阅缓存')
    expect(wrapper.text()).toContain('当前显示缓存数据')
  })

  it('shows a persisted Home cache immediately while refreshing in the background', async () => {
    mocks.readNoticeFeedCache.mockResolvedValue({
      key: 'home-cache-key',
      items: [makeNotice({ title: '缓存通知' })],
      total: 1,
      nextPage: 2,
      finished: true,
      scanPaused: false,
      fetchedAt: '2026-08-01T08:00:00.000Z',
      stale: false,
    })
    mocks.fetchNotices.mockImplementation(() => pendingPromise())

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.readNoticeFeedCache).toHaveBeenCalledOnce()
    expect(mocks.fetchNotices).toHaveBeenCalledOnce()
    expect(wrapper.text()).toContain('缓存通知')
    expect(wrapper.text()).toContain('正在同步最新通知')
  })

  it('keeps cached Home data visible when the refresh request fails', async () => {
    mocks.readNoticeFeedCache.mockResolvedValue({
      key: 'home-cache-key',
      items: [makeNotice({ title: '离线缓存通知' })],
      total: 1,
      nextPage: 2,
      finished: true,
      scanPaused: false,
      fetchedAt: '2026-08-01T08:00:00.000Z',
      stale: true,
    })
    mocks.fetchNotices.mockRejectedValue(new Error('network unavailable'))

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('离线缓存通知')
    expect(wrapper.text()).toContain('当前显示缓存数据')
    expect(wrapper.text()).toContain('可点击重试')
  })

  it('continues Home pagination from the next unrequested page', async () => {
    mocks.fetchNotices.mockImplementation(async (params: { cursor?: string }) => ({
      items: Array.from({ length: 15 }, (_, index) =>
        makeNotice({ id: `notice-${params.cursor === 'cursor-2' ? 200 + index : 100 + index}` }),
      ),
      total: 45,
      invalidItemCount: 0,
      nextCursor: params.cursor === 'cursor-2' ? null : 'cursor-2',
    }))

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    await wrapper.get('.notice-grid').trigger('scroll')
    await flushPromises()

    expect(mocks.fetchNotices.mock.calls.map(([params]) => params.cursor)).toEqual([
      undefined,
      'cursor-2',
    ])
  })

  it('scans later Home pages when a local blacklist filters out the first page', async () => {
    const storeState = mocks.storeState!
    storeState.blacklistKeywords = ['屏蔽']
    mocks.fetchNotices.mockImplementation(async (params: { cursor?: string }) => ({
      items: Array.from({ length: 15 }, (_, index) =>
        makeNotice({
          id: `notice-${params.cursor === 'cursor-2' ? 200 + index : 100 + index}`,
          title: params.cursor === 'cursor-2' ? '可见通知' : '屏蔽通知',
        }),
      ),
      total: 30,
      invalidItemCount: 0,
      nextCursor: params.cursor === 'cursor-2' ? null : 'cursor-2',
    }))

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchNotices.mock.calls.map(([params]) => params.cursor)).toEqual([
      undefined,
      'cursor-2',
    ])
    expect(wrapper.text()).toContain('可见通知')
    expect(wrapper.text()).not.toContain('暂无通知')

    wrapper.unmount()
    wrappers.splice(wrappers.indexOf(wrapper), 1)
    storeState.blacklistKeywords = []
  })

  it('limits DOM rows when the home feed has 300 notices', async () => {
    const originalClientHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      'clientHeight',
    )
    Object.defineProperty(HTMLElement.prototype, 'clientHeight', {
      configurable: true,
      get() {
        return this.classList.contains('notice-grid') ? 600 : 320
      },
    })

    try {
      mocks.fetchNotices.mockResolvedValue({
        items: Array.from({ length: 300 }, (_, index) =>
          makeNotice({ id: `notice-${index}`, title: `通知 ${index}` }),
        ),
        total: 300,
        invalidItemCount: 0,
        nextCursor: null,
      })

      const wrapper = shallowMount(Home, { global: { stubs } })
      wrappers.push(wrapper)
      await flushPromises()
      await nextTick()
      await new Promise((resolve) => setTimeout(resolve, 20))

      const renderedRows = wrapper.findAll('.virtual-notice-row')
      expect(renderedRows.length).toBeGreaterThan(0)
      expect(renderedRows.length).toBeLessThan(75)
      expect(wrapper.findAll('.notice-card-stub').length).toBeGreaterThan(0)
      expect(wrapper.findAll('.notice-card-stub').length).toBeLessThan(300)
    } finally {
      if (originalClientHeight) {
        Object.defineProperty(HTMLElement.prototype, 'clientHeight', originalClientHeight)
      }
    }
  })

  it('merges cursor pages without requiring offset overlap checks', async () => {
    mocks.fetchNotices.mockImplementation(async (params: { cursor?: string }) => ({
      items: params.cursor
        ? Array.from({ length: 15 }, (_, index) => makeNotice({ id: `notice-${index + 15}` }))
        : Array.from({ length: 15 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 30,
      invalidItemCount: 0,
      nextCursor: params.cursor === 'cursor-2' ? null : 'cursor-2',
    }))

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    await wrapper.get('.notice-grid').trigger('scroll')
    await flushPromises()

    expect(mocks.fetchNotices.mock.calls.map(([params]) => params.cursor)).toEqual([
      undefined,
      'cursor-2',
    ])
    expect(mocks.writeNoticeFeedCache).toHaveBeenCalledTimes(2)
    expect(mocks.writeNoticeFeedCache).toHaveBeenLastCalledWith(
      expect.objectContaining({
        items: expect.arrayContaining([
          expect.objectContaining({ id: 'notice-1' }),
          expect.objectContaining({ id: 'notice-15' }),
        ]),
        nextCursor: null,
        paginationMode: 'cursor',
      }),
    )
    expect(wrapper.text()).not.toContain('更多通知加载失败')
  })

  it('renders deadline events when the publication date is unknown', async () => {
    const today = beijingDay()
    mocks.fetchCalendarNotices.mockResolvedValue({
      items: [
        makeCalendarItem({
          id: 'unknown-publish',
          title: '仅截止通知',
          publishDate: null,
          deadline: today,
          deadlineOccurrences: [
            {
              occurrenceId: 'a'.repeat(32),
              label: '交表',
              date: today,
              time: null,
              audience: null,
            },
          ],
        }),
      ],
      total: 1,
      truncated: false,
    })

    const wrapper = shallowMount(Calendar, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('仅截止通知')
    expect(wrapper.findAll('.event-chip')).toHaveLength(1)
    expect(wrapper.text()).not.toContain('null')
  })

  it('warns when the calendar response hit the server range limit', async () => {
    mocks.fetchCalendarNotices.mockResolvedValue({
      items: [],
      total: 2000,
      truncated: true,
    })

    const wrapper = shallowMount(Calendar, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('当前范围通知超过服务端单次上限')
  })

  it('shows an error when the calendar request fails', async () => {
    mocks.fetchCalendarNotices.mockRejectedValue(new Error('network unavailable'))

    const wrapper = shallowMount(Calendar, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.fetchCalendarNotices).toHaveBeenCalledOnce()
    expect(wrapper.text()).toContain('无法加载当前范围通知')
  })

  it('keeps the previous calendar range visible and recovers on retry', async () => {
    const today = beijingDay()
    const nextMonth = shiftLocalMonth(today, 1)!
    mocks.fetchCalendarNotices
      .mockResolvedValueOnce({
        items: [
          makeCalendarItem({
            id: 'current',
            title: '本月通知',
            publishDate: today,
            deadline: today,
            deadlineOccurrences: [
              {
                occurrenceId: 'b'.repeat(32),
                label: '报名',
                date: today,
                time: null,
                audience: null,
              },
            ],
          }),
        ],
        total: 1,
        truncated: false,
      })
      .mockRejectedValueOnce(new Error('network unavailable'))
      .mockResolvedValueOnce({
        items: [
          makeCalendarItem({
            id: 'next',
            title: '下月通知',
            publishDate: nextMonth,
            deadline: nextMonth,
            deadlineOccurrences: [
              {
                occurrenceId: 'c'.repeat(32),
                label: '报名',
                date: nextMonth,
                time: null,
                audience: null,
              },
            ],
          }),
        ],
        total: 1,
        truncated: false,
      })
    const buttonStub = {
      name: 'VBtn',
      inheritAttrs: false,
      emits: ['click'],
      template: '<button v-bind="$attrs" @click="$emit(\'click\')"><slot /></button>',
    }
    const wrapper = shallowMount(Calendar, {
      global: { stubs: { ...stubs, VBtn: buttonStub } },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('本月通知')

    await wrapper.get('[aria-label="下一个月"]').trigger('click')
    await flushPromises()

    expect(wrapper.text()).toContain('本月通知')
    expect(wrapper.text()).toContain('当前显示的是')
    expect(wrapper.text()).toContain('旧数据')

    const retry = wrapper.findAll('button').find((button) => button.text().includes('重试'))
    expect(retry).toBeDefined()
    await retry!.trigger('click')
    await flushPromises()

    expect(wrapper.text()).not.toContain('旧数据')
    expect(wrapper.text()).toContain('下月通知')
  })

  it('does not reload Home when unrelated store arrays are re-created with identical content', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: Array.from({ length: 15 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 15,
      invalidItemCount: 0,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenCalledOnce()

    // 模拟 store.applySettings：收藏/置顶/加标签后持久化会重建
    // subscribedDepts / blacklistKeywords 数组引用（内容相同），
    // 修复前这会触发 deep watch 导致 refresh() 重新加载首页。
    const storeState = mocks.storeState!
    storeState.subscribedDepts = [...storeState.subscribedDepts]
    storeState.subscribedCategories = [...storeState.subscribedCategories]
    storeState.blacklistKeywords = [...storeState.blacklistKeywords]
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenCalledOnce()
  })

  it('still reloads Home when subscription content actually changes', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: Array.from({ length: 15 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 15,
      invalidItemCount: 0,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenCalledOnce()

    const storeState = mocks.storeState!
    storeState.subscribedDepts = ['教务处']
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenCalledTimes(2)
  })

  it('reloads Home when the persisted category selection changes', async () => {
    mocks.fetchNotices.mockResolvedValue({
      items: Array.from({ length: 15 }, (_, index) => makeNotice({ id: `notice-${index + 1}` })),
      total: 15,
      invalidItemCount: 0,
    })

    const wrapper = shallowMount(Home, { global: { stubs } })
    wrappers.push(wrapper)
    await flushPromises()
    expect(mocks.fetchNotices).toHaveBeenCalledOnce()

    const storeState = mocks.storeState!
    storeState.categoryMode = 'custom'
    storeState.subscribedCategories = ['exam']
    await flushPromises()

    expect(mocks.fetchNotices).toHaveBeenCalledTimes(2)

    wrapper.unmount()
    wrappers.splice(wrappers.indexOf(wrapper), 1)
    storeState.categoryMode = 'all'
    storeState.subscribedCategories = []
  })
})
