import type { NoticeItem } from '../types/notice'
import { useUserSettingsStore } from '../stores/userSettings'
import { fetchNoticesByIds } from '../utils/request'
import { isValidNoticeId } from '../utils/validation'
import {
  readFavoriteCards,
  readNoticeDetailCache,
  writeFavoriteCards,
  writeNoticeDetailCache,
} from '../utils/noticeFeedCache'

const MAX_BATCH_SIZE = 500

export interface BatchNoticeLoaderOptions {
  /** 最多读取最近多少个 ID；默认与接口上限一致。 */
  maxIds?: number
  /** 单次 POST /notices/batch 的 ID 数量；不会超过接口上限。 */
  batchSize?: number
  signal?: AbortSignal
  /** 详情已成功加载/从缓存恢复后，是否展示该条通知。 */
  include?: (notice: NoticeItem) => boolean
  /** 只取列表字段，避免正文覆盖详情缓存；默认 true。 */
  light?: boolean
}

export interface BatchNoticeLoaderResult {
  items: NoticeItem[]
  omittedCount: number
  staleFallbackCount: number
  failedCount: number
}

function createAbortError(): Error {
  return new DOMException('请求已取消', 'AbortError')
}

function throwIfAborted(signal?: AbortSignal): void {
  if (signal?.aborted) throw createAbortError()
}

/**
 * 统一加载本地 ID 对应的通知详情。
 *
 * 收藏页按 ID 分批加载最新通知，失败时从缓存恢复，并统一处理去重和取消。
 */
export async function loadBatchNotices(
  ids: readonly string[],
  options: BatchNoticeLoaderOptions = {},
): Promise<BatchNoticeLoaderResult> {
  const store = useUserSettingsStore()
  const light = options.light ?? true
  const maxIds = Math.max(1, Math.floor(options.maxIds ?? MAX_BATCH_SIZE))
  const batchSize = Math.min(
    MAX_BATCH_SIZE,
    Math.max(1, Math.floor(options.batchSize ?? MAX_BATCH_SIZE)),
  )
  const uniqueIds = Array.from(new Set(ids)).filter(isValidNoticeId)
  const selectedIds = uniqueIds.slice(-maxIds)
  const omittedCount = uniqueIds.length - selectedIds.length
  const items: NoticeItem[] = []
  const seenItems = new Set<string>()
  let staleFallbackCount = 0
  let failedCount = 0

  const appendIfIncluded = (notice: NoticeItem): void => {
    if (seenItems.has(notice.id)) return
    if (options.include && !options.include(notice)) return
    seenItems.add(notice.id)
    items.push(notice)
  }

  for (let start = 0; start < selectedIds.length; start += batchSize) {
    throwIfAborted(options.signal)
    const chunk = selectedIds.slice(start, start + batchSize)
    const missing = new Set(chunk)
    let received: NoticeItem[] = []
    try {
      const response = await fetchNoticesByIds(chunk, options.signal, { light })
      received = response.items
    } catch (error) {
      throwIfAborted(options.signal)
      if (error instanceof Error && error.name === 'AbortError') throw error
      // 整批失败与服务端漏报的 ID 一样，逐项尝试离线恢复。
    }
    throwIfAborted(options.signal)

    const cards: NoticeItem[] = []
    for (const notice of received) {
      if (!missing.delete(notice.id)) continue
      const cached = light ? store.getCachedNotice(notice.id) : undefined
      const displayNotice =
        cached && !notice.cleanContent
          ? {
              ...notice,
              cleanContent: cached.cleanContent,
              attachments: notice.attachments.length ? notice.attachments : cached.attachments,
            }
          : notice
      store.cacheNotice(displayNotice)
      if (light) cards.push(notice)
      else void writeNoticeDetailCache(notice)
      appendIfIncluded(displayNotice)
    }
    if (cards.length) void writeFavoriteCards(cards)
    if (!missing.size) continue

    // 同一批只查缺失的 ID；内存中仅有列表项时仍优先恢复完整详情。
    const fallbackIds = [...missing]
    const restored = await Promise.all(
      fallbackIds.map(async (id) => {
        const cached = store.getCachedNotice(id)
        const memory = cached?.id === id ? cached : undefined
        if (memory?.cleanContent.trim()) return memory
        const detail = await readNoticeDetailCache(id).catch(() => null)
        return detail?.notice.id === id ? detail.notice : memory
      }),
    )
    throwIfAborted(options.signal)
    const absent = fallbackIds.filter((_, index) => !restored[index])
    const savedCards = absent.length && light ? await readFavoriteCards(absent) : null
    throwIfAborted(options.signal)
    for (const [index, id] of fallbackIds.entries()) {
      const notice = restored[index] ?? savedCards?.get(id)
      if (!notice || notice.id !== id) {
        failedCount++
        continue
      }
      store.cacheNotice(notice)
      appendIfIncluded(notice)
      if (seenItems.has(id)) staleFallbackCount++
    }
  }

  return { items, omittedCount, staleFallbackCount, failedCount }
}
