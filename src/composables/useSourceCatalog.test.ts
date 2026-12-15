import { createPinia, setActivePinia } from 'pinia'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { SOURCE_CATALOG_FALLBACK } from '../types/notice'
import { useUserSettingsStore } from '../stores/userSettings'

const mocks = vi.hoisted(() => ({
  fetchSources: vi.fn(),
}))

vi.mock('../utils/request', () => ({
  fetchSources: mocks.fetchSources,
}))

import { resetSourceCatalogStateForTests, useSourceCatalog } from './useSourceCatalog'
import {
  clearSourceCatalogCache,
  SOURCE_CATALOG_CACHE_MAX_AGE_MS,
  writeSourceCatalogCache,
} from '../utils/sourceCatalogCache'

describe('useSourceCatalog', () => {
  afterEach(async () => {
    resetSourceCatalogStateForTests()
    await clearSourceCatalogCache()
    vi.clearAllMocks()
    vi.useRealTimers()
  })

  it('shares one in-flight request between consumers', async () => {
    let resolveRequest!: (sources: typeof SOURCE_CATALOG_FALLBACK) => void
    mocks.fetchSources.mockImplementation(
      () => new Promise((resolve) => (resolveRequest = resolve)),
    )
    setActivePinia(createPinia())

    const first = useSourceCatalog()
    const second = useSourceCatalog()
    const firstLoad = first.loadSources()
    const secondLoad = second.loadSources()

    await new Promise<void>((resolve) => setTimeout(resolve, 0))
    expect(mocks.fetchSources).toHaveBeenCalledOnce()
    resolveRequest([{ name: '教务处', group: '校级部门', noticeCount: 20 }])
    await expect(Promise.all([firstLoad, secondLoad])).resolves.toEqual([true, true])
    expect(first.sourceItems.value).toEqual([
      { name: '教务处', group: '校级部门', noticeCount: 20 },
    ])
  })

  it('normalizes legacy source names and merges their notice counts', async () => {
    mocks.fetchSources.mockResolvedValue([
      { name: '招生办公室', group: '校级部门', noticeCount: 5 },
      { name: '本科招生网', group: '校级部门', noticeCount: 7 },
      { name: '国际合作与交流部', group: '校级部门', noticeCount: 3 },
    ])
    setActivePinia(createPinia())

    const catalog = useSourceCatalog()
    await catalog.loadSources()

    expect(catalog.sourceItems.value).toEqual([
      { name: '本科招生网', group: '校级部门', noticeCount: 12 },
      { name: '国际合作交流', group: '校级部门', noticeCount: 3 },
    ])
  })

  it('uses the checked-in /sources snapshot when the API is unavailable', async () => {
    mocks.fetchSources.mockRejectedValue(new Error('network unavailable'))
    setActivePinia(createPinia())

    const catalog = useSourceCatalog()
    await expect(catalog.loadSources()).resolves.toBe(false)

    expect(catalog.sourceItems.value).toEqual(SOURCE_CATALOG_FALLBACK)
    expect(catalog.error.value).toContain('已展示内置来源')
  })

  it('revalidates a network snapshot at expiry, retaining it across a failed refresh', async () => {
    vi.useFakeTimers()
    setActivePinia(createPinia())
    const initial = [{ name: '教务处', group: '校级部门', noticeCount: 20 }]
    mocks.fetchSources
      .mockResolvedValueOnce(initial)
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce([])
    const catalog = useSourceCatalog()
    await catalog.loadSources()
    vi.advanceTimersByTime(SOURCE_CATALOG_CACHE_MAX_AGE_MS - 1)
    await expect(catalog.loadSources()).resolves.toBe(true)
    vi.advanceTimersByTime(1)
    await expect(catalog.loadSources()).resolves.toBe(false)
    expect(catalog.sourceItems.value).toEqual(initial)
    expect(catalog.error.value).toContain('缓存来源')
    await expect(catalog.loadSources()).resolves.toBe(false)
    await expect(catalog.loadSources(true)).resolves.toBe(true)
    expect(catalog.sourceItems.value).toEqual([])
  })

  it('does not start a network cooldown when only hydrating a nearly expired cache', async () => {
    vi.useFakeTimers()
    setActivePinia(createPinia())
    await writeSourceCatalogCache({
      items: [],
      fetchedAt: new Date(Date.now() - SOURCE_CATALOG_CACHE_MAX_AGE_MS + 1).toISOString(),
    })
    const catalog = useSourceCatalog()
    mocks.fetchSources.mockResolvedValue([{ name: '教务处', group: '校级部门', noticeCount: 21 }])
    await catalog.loadSources()
    expect(catalog.origin.value).toBe('cache')
    vi.advanceTimersByTime(1)
    await catalog.loadSources()
    expect(catalog.sourceItems.value[0]?.noticeCount).toBe(21)
  })

  it('keeps the fallback selection and its stable ID through timeout and retry', async () => {
    vi.useFakeTimers()
    setActivePinia(createPinia())
    const catalog = useSourceCatalog()
    const store = useUserSettingsStore()
    store.completeOnboarding({
      identity: 'custom',
      channels: ['教务处'],
      categories: [],
      keywords: ['招生'],
    })
    const pending = Promise.withResolvers<never>()
    mocks.fetchSources
      .mockImplementationOnce((signal: AbortSignal) => {
        signal.addEventListener('abort', () =>
          pending.reject(new DOMException('cancelled', 'AbortError')),
        )
        return pending.promise
      })
      .mockResolvedValueOnce([
        { id: 'teach', name: '本科教务处', group: '校级部门', noticeCount: 3 },
      ])
    const attempt = catalog.loadSources()
    await vi.advanceTimersByTimeAsync(6000)
    await expect(attempt).resolves.toBe(false)
    expect(catalog.error.value).toContain('超时')
    expect(catalog.sourceItems.value).toEqual(SOURCE_CATALOG_FALLBACK)
    expect(store.subscribedDepts).toEqual(['教务处'])
    await expect(catalog.loadSources(true)).resolves.toBe(true)
    expect(catalog.error.value).toBe('')
    expect(store.subscribedDepts).toEqual(['本科教务处'])
    expect(store.blacklistKeywords).toEqual(['招生'])
  })

  it('does not refetch a fresh source snapshot on every page mount', async () => {
    mocks.fetchSources.mockResolvedValue([{ name: '教务处', group: '校级部门', noticeCount: 20 }])
    setActivePinia(createPinia())

    const first = useSourceCatalog()
    await first.loadSources()
    const second = useSourceCatalog()
    await second.loadSources()

    expect(mocks.fetchSources).toHaveBeenCalledOnce()
  })
})
