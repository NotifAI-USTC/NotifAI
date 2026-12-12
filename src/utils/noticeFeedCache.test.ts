import { afterEach, describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'
import {
  clearNoticeDetailCache,
  clearNoticeFeedCache,
  readNoticeDetailCache,
  readNoticeFeedCache,
  writeNoticeDetailCache,
  writeNoticeFeedCache,
} from './noticeFeedCache'

function makeNotice(overrides: Partial<NoticeItem> = {}): NoticeItem {
  return {
    id: 'notice-1',
    title: '测试通知',
    source: '教务处',
    contentType: null,
    categories: [],
    publishDate: '2026-08-01',
    firstSeen: null,
    lastCrawl: null,
    aiSummary: '测试摘要',
    deadline: null,
    targetAudience: '全体学生',
    coreAction: '查看通知',
    originUrl: 'https://www.ustc.edu.cn/notices/1',
    cleanContent: '通知正文',
    attachments: [],
    ...overrides,
  }
}

describe('noticeFeedCache', () => {
  afterEach(async () => {
    await clearNoticeFeedCache()
    await clearNoticeDetailCache()
    vi.useRealTimers()
  })

  it('round-trips a validated feed entry through the cache', async () => {
    await writeNoticeFeedCache({
      key: 'home-default',
      items: [makeNotice({ contentType: 'public_notice' })],
      total: 1,
      nextPage: 2,
      finished: true,
      scanPaused: false,
      fetchedAt: new Date().toISOString(),
    })

    await expect(readNoticeFeedCache('home-default')).resolves.toMatchObject({
      items: [makeNotice({ contentType: 'public_notice' })],
      total: 1,
      nextPage: 2,
      finished: true,
      stale: false,
    })
  })

  it('keeps the last full checkpoint past 500 items instead of advancing over uncached IDs', async () => {
    const items = Array.from({ length: 615 }, (_, i) => makeNotice({ id: 'notice-' + i }))
    const checkpoint = {
      key: 'paged',
      items,
      total: 3000,
      nextPage: 42,
      nextCursor: 'cursor-615',
      paginationMode: 'cursor' as const,
      finished: false,
      scanPaused: true,
      fetchedAt: new Date().toISOString(),
    }
    await writeNoticeFeedCache(checkpoint)
    await writeNoticeFeedCache({
      ...checkpoint,
      items: Array.from({ length: 3000 }, (_, i) => makeNotice({ id: 'notice-' + i })),
      nextPage: 201,
      nextCursor: null,
      finished: true,
    })
    const restored = await readNoticeFeedCache('paged')
    expect(restored?.items.map((notice) => notice.id)).toEqual(items.map((notice) => notice.id))
    expect(restored).toMatchObject({
      nextPage: 42,
      nextCursor: 'cursor-615',
      paginationMode: 'cursor',
      finished: false,
      scanPaused: true,
    })
  })

  it('clears unsafe cached origin URLs instead of dropping the entry', async () => {
    await writeNoticeFeedCache({
      key: 'unsafe-origin',
      items: [makeNotice({ originUrl: 'javascript:alert(1)' })],
      total: 1,
      nextPage: 2,
      finished: true,
      scanPaused: false,
      fetchedAt: new Date().toISOString(),
    })

    const entry = await readNoticeFeedCache('unsafe-origin')
    expect(entry?.items[0]?.originUrl).toBe('')
  })

  it('marks old entries as stale while keeping them available for offline fallback', async () => {
    vi.useFakeTimers()
    vi.setSystemTime(new Date('2026-08-08T08:00:00.000Z'))
    await writeNoticeFeedCache({
      key: 'old',
      items: [makeNotice()],
      total: 1,
      nextPage: 2,
      finished: true,
      scanPaused: false,
      fetchedAt: '2026-06-01T08:00:00.000Z',
    })

    await expect(readNoticeFeedCache('old')).resolves.toMatchObject({ stale: true })
  })

  it('persists complete notice details independently from the feed cache', async () => {
    const notice = makeNotice({ cleanContent: '# 完整正文\n\n详情内容', contentType: 'other' })
    await writeNoticeDetailCache(notice)

    await expect(readNoticeDetailCache(notice.id)).resolves.toMatchObject({
      id: notice.id,
      notice,
      stale: false,
    })
  })

  it('clears an unsafe origin URL in detail cache writes', async () => {
    await writeNoticeDetailCache(makeNotice({ originUrl: 'javascript:alert(1)' }))

    const entry = await readNoticeDetailCache('notice-1')
    expect(entry?.notice.originUrl).toBe('')
  })
})

// jsdom 不提供 IndexedDB。用异步请求边界模拟重启，避免内存命中掩盖持久化失败。
describe('persistent cache recovery', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.resetModules()
  })

  function installStorage() {
    const records = new Map<string, unknown>()
    const writes: string[] = []
    const clear = vi.fn()
    const remove = vi.fn()
    const fullRead = vi.fn()
    const count = vi.fn(() => 1)
    const failures: DOMException[] = []
    function request(result: unknown) {
      const pending = { result, onsuccess: () => {} }
      queueMicrotask(() => pending.onsuccess())
      return pending
    }
    const database = {
      transaction() {
        let active = true
        const transaction = {
          oncomplete: () => {},
          abort() { active = false },
          objectStore(name: string) {
            return {
              name,
              transaction,
              put(value: { key?: string; id?: string }, key?: unknown) {
                const failure = failures.shift()
                if (failure) throw failure
                writes.push(name)
                records.set(JSON.stringify([name, key ?? value.key ?? value.id]), structuredClone(value))
              },
              get(key: unknown) {
                return request(records.get(JSON.stringify([name, key])))
              },
              index() {
                return {
                  count() {
                    const pending = request(count())
                    queueMicrotask(() => { if (active) transaction.oncomplete() })
                    return pending
                  },
                  openKeyCursor: () => request({ primaryKey: 'oldest', continue: () => {} }),
                }
              },
              delete: remove,
              clear,
              getAll: fullRead,
            }
          },
        }
        return transaction
      },
    }
    vi.stubGlobal('indexedDB', { open: () => request(database) })
    return { records, writes, failures, clear, remove, count, fullRead }
  }

  it('restores persisted pages after reload, refusing an incomplete chain', async () => {
    const { records, writes, fullRead } = installStorage()
    vi.resetModules()
    const cache = await import('./noticeFeedCache')
    const items = Array.from({ length: 135 }, (_, i) => makeNotice({ id: 'n' + i }))
    const entry = {
      key: 'offset', items, total: 150, nextPage: 10,
      finished: false, scanPaused: false, fetchedAt: new Date().toISOString(),
    }
    await cache.writeNoticeFeedCache({ ...entry, items: items.slice(0, 120), nextPage: 9 })
    writes.length = 0
    await cache.writeNoticeFeedCache(entry)
    expect(writes.filter((name) => name === 'notice-feed-pages')).toHaveLength(1)
    vi.resetModules()
    const reopened = await import('./noticeFeedCache')
    const restored = await reopened.readNoticeFeedCache(entry.key)
    expect(restored?.items).toEqual(items)
    expect(restored?.nextPage).toBe(10)
    expect(fullRead).not.toHaveBeenCalled()
    records.delete(JSON.stringify(['notice-feed-pages', ['offset', 1]]))
    vi.resetModules()
    const damaged = await import('./noticeFeedCache')
    expect(await damaged.readNoticeFeedCache(entry.key)).toBeNull()
  })

  it('keeps a light card and complete detail independently after restart', async () => {
    installStorage()
    vi.resetModules()
    const cache = await import('./noticeFeedCache')
    const notice = makeNotice()
    await cache.writeNoticeDetailCache(notice)
    await cache.writeFavoriteCards([notice])
    vi.resetModules()
    const reopened = await import('./noticeFeedCache')
    const cards = await reopened.readFavoriteCards([notice.id, 'absent'])
    expect(cards.get(notice.id)?.cleanContent).toBe('')
    expect(cards.has('absent')).toBe(false)
    expect((await reopened.readNoticeDetailCache(notice.id))?.notice).toEqual(notice)
  })

  it('only evicts on quota failure and retries without clearing the store', async () => {
    const { failures, remove, clear, count, fullRead, writes } = installStorage()
    vi.resetModules()
    const cache = await import('./noticeFeedCache')
    count.mockReturnValue(251)
    failures.push(new DOMException('storage unavailable', 'InvalidStateError'))
    await cache.writeNoticeDetailCache(makeNotice())
    expect(remove).not.toHaveBeenCalled()
    expect(writes).toEqual([])
    failures.push(new DOMException('storage full', 'QuotaExceededError'))
    await cache.writeNoticeDetailCache(makeNotice({ id: 'next' }))
    expect(remove).toHaveBeenCalledWith('oldest')
    expect(writes).toEqual(['notice-details'])
    expect(fullRead).not.toHaveBeenCalled()
    expect(clear).not.toHaveBeenCalled()
  })
})
