import { enableAutoUnmount, flushPromises, shallowMount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'

const mocks = vi.hoisted(() => ({
  loadBatchNotices: vi.fn(),
  push: vi.fn(),
  batch: vi.fn(),
  detail: new Map<string, NoticeItem>(),
  remove: vi.fn(),
  save: vi.fn(),
  store: {
    folders: [] as Array<{ id: string; name: string }>,
    accountId: null as string | null,
    moveToFolder: vi.fn(),
    getCachedNotice: vi.fn(),
    cacheNotice: vi.fn(),
    isStarred: vi.fn<(id: string) => boolean>(() => true),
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

vi.mock('../utils/request', () => ({ fetchNoticesByIds: mocks.batch }))
vi.mock('../utils/noticeFeedCache', () => ({
  readNoticeDetailCache: async (id: string) =>
    mocks.detail.has(id) ? { notice: mocks.detail.get(id), stale: false } : null,
  saveOfflineNoticeDetail: mocks.save,
  removeNoticeDetailCache: mocks.remove,
}))

vi.mock('../composables/useBatchNoticeLoader', () => ({
  loadBatchNotices: mocks.loadBatchNotices,
}))

vi.mock('vue-router', () => ({
  useRouter: () => ({ push: mocks.push }),
  useRoute: () => ({ path: '/favorites', query: {} }),
}))

import { getLocalToday, shiftLocalDays } from '../utils/date'
import NoticeCard from '../components/NoticeCard.vue'
import FolderDialog from '../components/FolderDialog.vue'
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
    VAppBarTitle: { template: '<h1><slot/></h1>' },
    VIcon: true,
    VProgressCircular: true,
    AppBanner: { template: '<div><slot/><slot name="append"/></div>' },
    VBtn: { template: '<button><slot/></button>' },
    VChip: { template: '<button><slot/></button>' },
    VTextField: {
      props: ['modelValue'],
      template: `<input type="search" :value="modelValue" @input="$emit('update:modelValue',$event.target.value)"/>`,
    },
    VTextarea: {
      props: ['modelValue'],
      template: `<textarea :value="modelValue" @input="$emit('update:modelValue',$event.target.value)"/>`,
    },
    VDialog: { template: '<div><slot/></div>' },
    VCard: { template: '<div><slot/></div>' },
    VCardActions: { template: '<div><slot/></div>' },
    VCardText: { template: '<div><slot/></div>' },
  },
}

describe('Favorites', () => {
  beforeEach(() => {
    mocks.loadBatchNotices.mockReset()
    mocks.detail.clear()
    mocks.save.mockReset().mockImplementation(async (notice: NoticeItem) => {
      mocks.detail.set(notice.id, notice)
      return true
    })
    mocks.batch.mockReset()
    mocks.store.accountId = null
    mocks.store.moveToFolder.mockReset()
    mocks.store.cacheNotice.mockReset()
    mocks.store.getCachedNotice.mockReset()
    mocks.store.isStarred.mockReset().mockReturnValue(true)
    mocks.remove.mockReset().mockImplementation(async (id: string) => mocks.detail.delete(id))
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
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            finishRetry = () => resolve({ items: [], failedCount: 1 })
          }),
      )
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
    mocks.store.folders = [
      { id: 'old', name: '早期' },
      { id: 'empty', name: '新建' },
    ]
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

  async function workspace() {
    mocks.loadBatchNotices.mockImplementation(async (ids: string[]) => ({
      items: ids.map((id) => makeNotice(id, null)),
    }))
    const wrapper = shallowMount(Favorites, { global })
    await flushPromises()
    const click = async (text: string) => {
      await wrapper
        .findAll('button')
        .find((button) => button.text() === text)!
        .trigger('click')
      await flushPromises()
    }
    return { wrapper, click }
  }

  it('scans beyond the current page in bounded steps and restores normal navigation', async () => {
    mocks.store.starredIds = Array.from({ length: 230 }, (_, i) => `n${i}`)
    const { wrapper, click } = await workspace()
    await wrapper.get('[type="search"]').setValue('通知 N0')
    await wrapper.get('form').trigger('submit')
    await flushPromises()
    expect(wrapper.text()).toContain('已检索 200/230')
    expect(wrapper.findComponent(NoticeCard).exists()).toBe(false)
    await click('继续检索')
    expect(wrapper.getComponent(NoticeCard).props('notice').id).toBe('n0')
    expect(mocks.batch).not.toHaveBeenCalled()
    await click('退出预览')
    expect(wrapper.findAllComponents(NoticeCard)).toHaveLength(50)
  })

  it('sorts favorites by next matching stage and exports all stages without negative skip counts', async () => {
    mocks.store.starredIds = ['one', 'two', 'empty']
    const { wrapper, click } = await workspace()
    const date = getLocalToday()
    const point = {
      occurrenceId: 'a'.repeat(32),
      label: '登记',
      date,
      time: '09:00',
      audience: null,
    }
    const later = { ...point, time: '16:30', occurrenceId: 'b'.repeat(32), label: '确认' }
    const old = { ...point, date: shiftLocalDays(date, -5)! }
    mocks.loadBatchNotices.mockResolvedValue({
      items: [
        { ...makeNotice('one', null), deadline: old.date, deadlineOccurrences: [old, later] },
        { ...makeNotice('two', null), deadlineOccurrences: [later, point] },
        makeNotice('empty', null),
      ],
    })
    await click('未来 7 天截止')
    expect(wrapper.findAllComponents(NoticeCard).map((card) => card.props('notice').id)).toEqual([
      'two',
      'one',
    ])
    const blobs: Blob[] = []
    vi.spyOn(URL, 'createObjectURL').mockImplementation((value) => {
      blobs.push(value as Blob)
      return 'blob:https://localhost/download'
    })
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
    await click('导出收藏夹')
    await click('导出 ICS')
    expect(wrapper.text()).toContain('4 项日历，跳过 1 条无日期通知')
    const data = (await blobs[0].text()).replaceAll('\r\n ', '')
    expect(data.match(/^UID:.+$/gm)?.sort()).toEqual(
      ['one', 'two'].flatMap((id) =>
        [point, later].map((p) => `UID:${id}-deadline-${p.occurrenceId}@notifai`),
      ),
    )
  })
  it('exports across pages but never includes private notes, raw HTML or other folders', async () => {
    mocks.store.starredIds = Array.from({ length: 54 }, (_, i) => `n${i}`)
    mocks.store.folders = [{ id: 'f', name: '课程' }]
    mocks.store.starredFolderMap = Object.fromEntries(
      mocks.store.starredIds.slice(1).map((id) => [id, 'f']),
    )
    const blobs: Blob[] = []
    const url = vi.spyOn(URL, 'createObjectURL').mockImplementation((value) => {
      blobs.push(value as Blob)
      return 'blob:https://localhost/download'
    })
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
    const { wrapper, click } = await workspace()
    await click('课程')
    await click('收藏夹备注')
    await wrapper.get('textarea').setValue('私密备注')
    await click('保存备注')
    mocks.loadBatchNotices.mockImplementation(async (ids: string[]) => ({
      items: ids.map((id) => ({
        ...makeNotice(id, '2026-05-06'),
        cleanContent: '<script>body</script>',
      })),
    }))
    await click('导出收藏夹')
    expect(url).not.toHaveBeenCalled()
    await click('导出 Markdown')
    await click('导出 ICS')
    expect(blobs).toHaveLength(2)
    for (const blob of blobs) {
      const text = (await blob.text()).replaceAll('\r\n ', '')
      expect(text).toContain('通知 n1')
      expect(text).toContain('通知 n53')
      expect(text).not.toMatch(/通知 n0|私密备注|<script>/)
    }
  })

  it('persists local notes and order without sharing them across account scopes', async () => {
    mocks.store.starredIds = ['a', 'b']
    const { wrapper, click } = await workspace()
    await click('收藏夹备注')
    await wrapper.get('textarea').setValue('<script>private</script>')
    await click('保存备注')
    expect(wrapper.find('script').exists()).toBe(false)
    await click('批量整理与离线')
    await wrapper.get('[aria-label="下移：通知 a"]').trigger('click')
    expect(wrapper.getComponent(NoticeCard).props('notice').id).toBe('b')
    const same = await workspace()
    expect(same.wrapper.text()).toContain('<script>private</script>')
    expect(same.wrapper.getComponent(NoticeCard).props('notice').id).toBe('b')
    mocks.store.accountId = 'other'
    expect((await workspace()).wrapper.text()).not.toContain('private')
    expect(mocks.store.moveToFolder).not.toHaveBeenCalled()
  })

  it('archives reversibly and never re-stars a concurrently removed item during a move', async () => {
    mocks.store.starredIds = ['a', 'b']
    mocks.store.folders = [{ id: 'f', name: '讲座' }]
    const { wrapper, click } = await workspace()
    await click('批量整理与离线')
    await wrapper.get('[aria-label="选择：通知 a"]').setValue(true)
    await click('批量归档')
    expect(wrapper.getComponent(NoticeCard).props('notice').id).toBe('b')
    await click('已归档')
    expect(wrapper.getComponent(NoticeCard).props('notice').id).toBe('a')
    await wrapper.get('input[type="checkbox"]').setValue(true)
    await click('恢复归档')
    await click('返回未归档')
    for (const box of wrapper.findAll('input[type="checkbox"]')) await box.setValue(true)
    await click('批量移动')
    mocks.store.isStarred.mockImplementation((id: string) => id === 'b')
    wrapper.getComponent(FolderDialog).vm.$emit('select', 'f')
    await flushPromises()
    expect(mocks.store.moveToFolder.mock.calls).toEqual([['b', 'f']])
  })

  it('saves only complete requested bodies, distinguishes missing notices, confirms selective removal', async () => {
    mocks.store.starredIds = ['a', 'b', 'c']
    const { wrapper, click } = await workspace()
    await click('批量整理与离线')
    const a = { ...makeNotice('a', null), cleanContent: '离线正文' }
    mocks.batch.mockResolvedValue({
      items: [a, { ...a, id: 'extra' }, makeNotice('b', null)],
      missing: ['c'],
    })
    await click('保存收藏夹离线包')
    expect([...mocks.detail.keys()]).toEqual(['a'])
    expect(wrapper.text()).toContain('成功 1 条，失败 2 条')
    expect(wrapper.text()).toContain('原通知可能已失效')
    await wrapper.get('[aria-label="选择：通知 a"]').setValue(true)
    await click('清理所选正文')
    expect(mocks.remove).not.toHaveBeenCalled()
    mocks.store.getCachedNotice.mockReturnValue(a)
    await click('确认清理')
    expect(mocks.remove.mock.calls).toEqual([['a']])
    expect(mocks.store.cacheNotice).toHaveBeenLastCalledWith({ ...a, cleanContent: '' })
    expect(wrapper.text()).toContain('本页已缓存正文 0/3')
    expect(wrapper.findAllComponents(NoticeCard)).toHaveLength(3)
  })

  it('does not report a memory-only cache hit as an offline save', async () => {
    mocks.store.starredIds = ['a']
    const a = { ...makeNotice('a', null), cleanContent: '临时正文' }
    mocks.detail.set('a', a)
    mocks.save.mockResolvedValue(false)
    mocks.batch.mockResolvedValue({ items: [a], missing: [] })
    const { wrapper, click } = await workspace()
    await click('批量整理与离线')
    await click('保存收藏夹离线包')
    expect(wrapper.text()).toContain('成功 0 条，失败 1 条')
    expect(mocks.store.cacheNotice).not.toHaveBeenCalled()
  })

  it('aborts a body batch without writing late results or starting another chunk', async () => {
    mocks.store.starredIds = Array.from({ length: 1000 }, (_, i) => `n${i}`)
    const { click } = await workspace()
    await click('批量整理与离线')
    mocks.batch.mockImplementationOnce(async (ids: string[]) => {
      await flushPromises()
      await click('停止操作')
      return { items: [{ ...makeNotice(ids[0]!, null), cleanContent: '不要写入' }], missing: [] }
    })
    await click('保存本页离线包')
    const [ids, signal] = mocks.batch.mock.calls[0]!
    expect(ids.length).toBeLessThanOrEqual(5)
    await flushPromises()
    expect(signal.aborted).toBe(true)
    await flushPromises()
    expect(mocks.detail.size).toBe(0)
    expect(mocks.batch).toHaveBeenCalledOnce()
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

    const wrapper = shallowMount(Favorites, { global })
    await flushPromises()

    const renderedIds = wrapper
      .findAllComponents(NoticeCard)
      .map((card) => (card.props('notice') as NoticeItem).id)
    expect(renderedIds).toEqual(['new', 'old', 'null-a', 'null-b'])
  })
})
