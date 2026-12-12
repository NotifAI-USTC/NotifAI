import { enableAutoUnmount, flushPromises, shallowMount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'

const mocks = vi.hoisted(() => ({
  loadBatchNotices: vi.fn(),
  push: vi.fn(),
  store: {
    folders: [] as Array<{ id: string; name: string }>,
    starredFolderMap: {} as Record<string, string>,
    pinnedIds: [] as string[],
    starredIds: ['new', 'null-b', 'old', 'null-a'],
    isRead: () => false,
    markRead: vi.fn(),
    toggleStar: vi.fn(),
  },
}))

vi.mock('../stores/userSettings', () => ({
  useUserSettingsStore: () => mocks.store,
}))

vi.mock('../composables/useBatchNoticeLoader', () => ({
  loadBatchNotices: mocks.loadBatchNotices,
}))

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: mocks.push }),
}))

import NoticeCard from '../components/NoticeCard.vue'
import Favorites from './Favorites.vue'

function makeNotice(id: string, publishDate: string | null): NoticeItem {
  return {
    id,
    title: `通知 ${id}`,
    source: '教务处',
    categories: [],
    contentType: null,
    publishDate,
    aiSummary: '',
    deadline: null,
    targetAudience: '',
    coreAction: '',
    originUrl: '',
    cleanContent: '',
    attachments: [],
  }
}

enableAutoUnmount(afterEach)

const global = {
  stubs: {
    AppBanner: { template: '<div><slot/><slot name="append"/></div>' },
    VBtn: { template: '<button><slot/></button>' },
    VChip: { template: '<button><slot/></button>' },
  },
}

describe('Favorites', () => {
  beforeEach(() => {
    mocks.loadBatchNotices.mockReset()
    mocks.push.mockReset()
    mocks.store.starredIds = ['new', 'null-b', 'old', 'null-a']
    mocks.store.folders = []
    mocks.store.starredFolderMap = {}
    mocks.store.pinnedIds = []
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('shows the real empty state without requesting any notices', async () => {
    mocks.store.starredIds = []
    const wrapper = shallowMount(Favorites, { global })
    await flushPromises()
    expect(wrapper.text()).toContain('暂无收藏通知')
    expect(mocks.loadBatchNotices).not.toHaveBeenCalled()
  })

  it('distinguishes failed requests from empty folders and keeps cached cards on retry', async () => {
    mocks.store.starredIds = ['a']
    let finishRetry!: () => void
    mocks.loadBatchNotices
      .mockResolvedValueOnce({ items: [], failedCount: 1 })
      .mockResolvedValueOnce({ items: [makeNotice('a', null)], staleFallbackCount: 1 })
      .mockImplementationOnce(() => new Promise((resolve) => {
        finishRetry = () => resolve({ items: [], failedCount: 1 })
      }))
    const wrapper = shallowMount(Favorites, { global })
    await flushPromises()
    expect(wrapper.text()).toContain('加载失败')
    expect(wrapper.text()).not.toContain('暂无收藏通知')
    expect(wrapper.text()).not.toContain('该收藏夹暂无通知')
    window.dispatchEvent(new Event('online'))
    await flushPromises()
    expect(wrapper.text()).toContain('使用缓存数据')
    await wrapper.get('[aria-label="重试加载收藏"]').trigger('click')
    expect(wrapper.findComponent(NoticeCard).exists()).toBe(true)
    finishRetry()
    await flushPromises()
    expect(wrapper.findComponent(NoticeCard).exists()).toBe(true)
    expect(wrapper.text()).toContain('加载失败')
  })

  it('requests only the active page, with older and pinned favorites accessible by folder', async () => {
    const ids = Array.from({ length: 1100 }, (_, i) => 'n' + i)
    mocks.store.starredIds = ids
    mocks.store.pinnedIds = ['n1']
    mocks.store.folders = [{ id: 'old', name: '早期' }, { id: 'empty', name: '新建' }]
    mocks.store.starredFolderMap = { n0: 'old' }
    mocks.loadBatchNotices.mockImplementation(async (page: string[]) => ({
      items: page.map((id) => makeNotice(id, null)),
    }))
    const wrapper = shallowMount(Favorites, { global })
    await flushPromises()
    const first = mocks.loadBatchNotices.mock.calls[0]![0] as string[]
    expect(first.length).toBeLessThan(500)
    expect(first).toContain('n1099')
    expect(wrapper.getComponent(NoticeCard).props('notice').id).toBe('n1')
    await wrapper.findAll('nav button')[1]!.trigger('click')
    await flushPromises()
    const second = mocks.loadBatchNotices.mock.calls[1]![0] as string[]
    expect(second.every((id) => !first.includes(id))).toBe(true)
    await wrapper.findAll('[role="tab"]')[1]!.trigger('click')
    await flushPromises()
    expect(wrapper.getComponent(NoticeCard).props('notice').id).toBe('n0')
    await wrapper.findAll('[role="tab"]')[2]!.trigger('click')
    await flushPromises()
    expect(wrapper.text()).toContain('该收藏夹暂无通知')
    expect(wrapper.text()).not.toContain('暂无收藏通知')
  })

  it('puts missing publication dates last and ties them by ID stably', async () => {
    mocks.loadBatchNotices.mockResolvedValue({
      items: [
        makeNotice('null-b', null),
        makeNotice('old', '2026-10-10'),
        makeNotice('new', '2026-10-20'),
        makeNotice('null-a', null),
      ],
      omittedCount: 0,
      staleFallbackCount: 0,
      failedCount: 0,
    })

    const wrapper = shallowMount(Favorites)
    await flushPromises()

    const renderedIds = wrapper
      .findAllComponents(NoticeCard)
      .map((card) => (card.props('notice') as NoticeItem).id)
    expect(renderedIds).toEqual(['new', 'old', 'null-a', 'null-b'])
  })
})
