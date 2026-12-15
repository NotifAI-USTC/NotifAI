import type { NoticeItem, NoticePaginationMode } from '../types/notice'
import { isValidIsoTimestamp, isValidNoticeId, parseNoticeItem } from './validation'

/**
 * 首页通知缓存的持久化版本。
 *
 * 缓存只用于加速首屏和网络失败时的兜底，不替代服务端数据。IndexedDB
 * 不可用、配额不足或缓存损坏时，调用方应继续走正常网络请求。
 */
const CACHE_SCHEMA_VERSION = 3
const DATABASE_NAME = 'notifai-cache'
// 只升级本地数据库结构，保留旧版首页快照和详情。
const DATABASE_VERSION = 3
const STORE_NAME = 'notice-feeds'
const PAGE_STORE_NAME = 'notice-feed-pages'
const DETAIL_STORE_NAME = 'notice-details'
const CARD_STORE_NAME = 'favorite-cards'
const MAX_CARD_ENTRIES = 1000
const PAGE_ITEMS = 60
const MAX_CACHE_ITEMS = 30 * PAGE_ITEMS
const MAX_CACHE_ENTRIES = 20
const MAX_CACHE_ENTRY_CHARS = 8 * 1024 * 1024
const MAX_DETAIL_CACHE_ENTRIES = 500
const MAX_DETAIL_CACHE_ENTRY_CHARS = 2 * 1024 * 1024

const DETAIL_CACHE_SCHEMA_VERSION = 2

/** 缓存最多保留 30 天；过期缓存仍可作为离线兜底，但会标记为陈旧。 */
export const NOTICE_FEED_CACHE_MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000

export interface NoticeFeedCacheEntry {
  key: string
  items: NoticeItem[]
  total: number
  nextPage: number
  nextCursor?: string | null
  paginationMode?: NoticePaginationMode
  finished: boolean
  scanPaused: boolean
  fetchedAt: string
}

export interface NoticeFeedCacheSnapshot extends NoticeFeedCacheEntry {
  stale: boolean
}

interface StoredNoticeFeedCacheEntry extends NoticeFeedCacheEntry {
  schemaVersion: number
}

export interface NoticeDetailCacheEntry {
  id: string
  notice: NoticeItem
  fetchedAt: string
}

export interface NoticeDetailCacheSnapshot extends NoticeDetailCacheEntry {
  stale: boolean
}

interface StoredNoticeDetailCacheEntry extends NoticeDetailCacheEntry {
  schemaVersion: number
}

// 短列表沿用原有内联格式。长列表只在主记录中保存恢复点和分块数量。
interface FeedManifest extends Omit<StoredNoticeFeedCacheEntry, 'items'> {
  itemCount: number
  revision: string
}

interface CachedFeed {
  header: FeedManifest | StoredNoticeFeedCacheEntry
  pages: string[]
}

const memoryCache = new Map<string, CachedFeed>()
const detailMemoryCache = new Map<string, StoredNoticeDetailCacheEntry>()
let databasePromise: Promise<IDBDatabase | null> | null = null

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function parseCacheEntry(value: unknown, expectedKey?: string): StoredNoticeFeedCacheEntry | null {
  if (!isRecord(value)) return null
  if (value.schemaVersion !== CACHE_SCHEMA_VERSION && value.schemaVersion !== 2) return null
  if (typeof value.key !== 'string' || value.key.length === 0 || value.key.length > 20_000) {
    return null
  }
  if (expectedKey !== undefined && value.key !== expectedKey) return null
  if (!Array.isArray(value.items) || value.items.length > MAX_CACHE_ITEMS) return null
  if (typeof value.total !== 'number' || !Number.isSafeInteger(value.total) || value.total < 0) {
    return null
  }
  if (
    typeof value.nextPage !== 'number' ||
    !Number.isSafeInteger(value.nextPage) ||
    value.nextPage < 1
  ) {
    return null
  }
  if (typeof value.finished !== 'boolean' || typeof value.scanPaused !== 'boolean') return null
  if (
    value.nextCursor !== undefined &&
    value.nextCursor !== null &&
    (typeof value.nextCursor !== 'string' ||
      value.nextCursor.length === 0 ||
      value.nextCursor.length > 4096)
  )
    return null
  if (
    value.paginationMode !== undefined &&
    value.paginationMode !== 'offset' &&
    value.paginationMode !== 'cursor'
  )
    return null
  if (!isValidIsoTimestamp(value.fetchedAt)) return null

  const items: NoticeItem[] = []
  const seenIds = new Set<string>()
  for (const [index, rawItem] of value.items.entries()) {
    let item: NoticeItem
    try {
      // IndexedDB 内容也属于外部边界，不能直接断言为 NoticeItem。
      item = parseNoticeItem(rawItem, `cache.items[${index}]`)
      // Keep offline titles and articles, but pre-verification dates cannot drive actions.
      if (value.schemaVersion === 2) {
        item.deadlineOccurrences = []
        item.deadline = null
      }
    } catch {
      return null
    }
    if (seenIds.has(item.id)) return null
    seenIds.add(item.id)
    items.push(item)
  }

  if (value.total < items.length) return null

  return {
    schemaVersion: CACHE_SCHEMA_VERSION,
    key: value.key,
    items,
    total: value.total,
    nextPage: value.nextPage,
    nextCursor: value.nextCursor ?? null,
    paginationMode: value.paginationMode ?? (value.nextCursor ? 'cursor' : 'offset'),
    finished: value.finished,
    scanPaused: value.scanPaused,
    fetchedAt: value.fetchedAt,
  }
}

function toSnapshot(entry: StoredNoticeFeedCacheEntry): NoticeFeedCacheSnapshot {
  const age = Math.max(0, Date.now() - Date.parse(entry.fetchedAt))
  return {
    ...entry,
    items: entry.items.map((item) => ({ ...item, attachments: [...item.attachments] })),
    stale: age > NOTICE_FEED_CACHE_MAX_AGE_MS,
  }
}

function parseDetailCacheEntry(
  value: unknown,
  expectedId?: string,
): StoredNoticeDetailCacheEntry | null {
  if (!isRecord(value)) return null
  if (value.schemaVersion !== DETAIL_CACHE_SCHEMA_VERSION && value.schemaVersion !== 1) return null
  if (!isValidNoticeId(value.id) || (expectedId !== undefined && value.id !== expectedId)) {
    return null
  }
  if (!isValidIsoTimestamp(value.fetchedAt)) return null

  let notice: NoticeItem
  try {
    // Details restored from IndexedDB are untrusted just like API responses.
    notice = parseNoticeItem(value.notice, 'cache.notice')
    if (value.schemaVersion === 1) {
      notice.deadlineOccurrences = []
      notice.deadline = null
    }
  } catch {
    return null
  }
  if (notice.id !== value.id) return null

  return {
    schemaVersion: DETAIL_CACHE_SCHEMA_VERSION,
    id: value.id,
    notice,
    fetchedAt: value.fetchedAt,
  }
}

function toDetailSnapshot(entry: StoredNoticeDetailCacheEntry): NoticeDetailCacheSnapshot {
  return {
    id: entry.id,
    notice: { ...entry.notice, attachments: [...entry.notice.attachments] },
    fetchedAt: entry.fetchedAt,
    stale: Math.max(0, Date.now() - Date.parse(entry.fetchedAt)) > NOTICE_FEED_CACHE_MAX_AGE_MS,
  }
}

function remember<T>(cache: Map<string, T>, key: string, entry: T, limit: number): void {
  cache.delete(key)
  cache.set(key, entry)
  if (cache.size > limit) {
    const oldest = cache.keys().next().value
    if (oldest !== undefined) cache.delete(oldest)
  }
}

function openDatabase(): Promise<IDBDatabase | null> {
  if (databasePromise) return databasePromise

  databasePromise = new Promise((resolve) => {
    let request: IDBOpenDBRequest
    try {
      request = indexedDB.open(DATABASE_NAME, DATABASE_VERSION)
    } catch {
      resolve(null)
      return
    }
    request.onupgradeneeded = () => {
      const database = request.result
      for (const name of [STORE_NAME, DETAIL_STORE_NAME, CARD_STORE_NAME]) {
        const store = database.objectStoreNames.contains(name)
          ? request.transaction!.objectStore(name)
          : database.createObjectStore(name, { keyPath: name === STORE_NAME ? 'key' : 'id' })
        if (!store.indexNames.contains('fetchedAt')) store.createIndex('fetchedAt', 'fetchedAt')
      }
      if (!database.objectStoreNames.contains(PAGE_STORE_NAME)) {
        database.createObjectStore(PAGE_STORE_NAME)
      }
    }
    request.onsuccess = () => {
      const database = request.result
      database.onversionchange = () => {
        database.close()
        databasePromise = null
      }
      resolve(database)
    }
    request.onerror = () => resolve(null)
    request.onblocked = () => resolve(null)
  })
  return databasePromise
}

function readRecord(store: IDBObjectStore, key: IDBValidKey): Promise<unknown> {
  return new Promise((resolve, reject) => {
    const request = store.get(key)
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })
}

/** 只遍历需要淘汰的主键，不把正文或整个列表反序列化到主线程。 */
function pruneDatabaseStore(store: IDBObjectStore, keep: number): void {
  const index = store.index('fetchedAt')
  const count = index.count()
  count.onsuccess = () => {
    let excess = count.result - keep
    if (excess <= 0) return
    const request = index.openKeyCursor()
    request.onsuccess = () => {
      const cursor = request.result
      if (!cursor) return
      store.delete(cursor.primaryKey)
      if (store.name === STORE_NAME) {
        const pages = store.transaction.objectStore(PAGE_STORE_NAME)
        pages.delete(IDBKeyRange.bound([cursor.primaryKey], [cursor.primaryKey, Infinity]))
      }
      if (--excess > 0) cursor.continue()
    }
  }
}

function runTransaction(
  database: IDBDatabase,
  stores: string[],
  action: (store: IDBObjectStore) => void,
): Promise<void> {
  return new Promise((resolve, reject) => {
    const transaction = database.transaction(stores, 'readwrite')
    transaction.oncomplete = () => resolve()
    transaction.onabort = () => reject(transaction.error)
    try {
      action(transaction.objectStore(stores[0]!))
    } catch (error) {
      transaction.abort()
      reject(error)
    }
  })
}

/** 只有明确的配额错误才额外淘汰旧记录并重试一次，其他错误保留已有快照。 */
async function persist(
  name: string,
  limit: number,
  write: (store: IDBObjectStore) => void,
): Promise<boolean> {
  const database = await openDatabase()
  if (!database) return false
  const stores = name === STORE_NAME ? [name, PAGE_STORE_NAME] : [name]
  const save = (store: IDBObjectStore) => {
    write(store)
    pruneDatabaseStore(store, limit)
  }
  try {
    await runTransaction(database, stores, save)
  } catch (error) {
    if (!isRecord(error) || error.name !== 'QuotaExceededError') return false
    try {
      await runTransaction(database, stores, (store) => pruneDatabaseStore(store, limit / 2))
      await runTransaction(database, stores, save)
    } catch {
      return false
    }
  }
  return true
}

/** 所有分块和游标必须来自同一事务；残缺快照不能用于继续翻页。 */
export async function readNoticeFeedCache(key: string): Promise<NoticeFeedCacheSnapshot | null> {
  try {
    const cached = memoryCache.get(key)
    let header: unknown = cached?.header
    let pageStore: IDBObjectStore | undefined
    if (!cached) {
      const database = await openDatabase()
      if (!database) return null
      const transaction = database.transaction([STORE_NAME, PAGE_STORE_NAME])
      pageStore = transaction.objectStore(PAGE_STORE_NAME)
      header = await readRecord(transaction.objectStore(STORE_NAME), key)
    }
    if (!isRecord(header) || header.key !== key) return null
    if (!('itemCount' in header)) {
      const parsed = parseCacheEntry(header, key)
      if (!parsed) return null
      remember(memoryCache, key, { header: parsed, pages: [] }, MAX_CACHE_ENTRIES)
      return toSnapshot(parsed)
    }
    const { itemCount, revision } = header
    if (
      typeof itemCount !== 'number' ||
      !Number.isSafeInteger(itemCount) ||
      itemCount <= PAGE_ITEMS ||
      itemCount > MAX_CACHE_ITEMS ||
      typeof revision !== 'string'
    )
      return null
    const pages =
      cached?.pages ??
      (await Promise.all(
        Array.from({ length: Math.ceil(itemCount / PAGE_ITEMS) }, (_, i) =>
          readRecord(pageStore!, [key, i]),
        ),
      ))
    if (!pages.every((text): text is string => typeof text === 'string')) return null
    const items: unknown[] = []
    let chars = 0
    for (const text of pages) {
      chars += text.length
      if (chars > MAX_CACHE_ENTRY_CHARS) return null
      const page: unknown = JSON.parse(text)
      if (!Array.isArray(page) || page.length !== Math.min(PAGE_ITEMS, itemCount - items.length))
        return null
      items.push(...page)
    }
    const parsed = parseCacheEntry({ ...header, items }, key)
    if (!parsed || parsed.items.length !== itemCount) return null
    const { items: notices, ...meta } = parsed
    remember(
      memoryCache,
      key,
      { header: { ...meta, itemCount, revision }, pages },
      MAX_CACHE_ENTRIES,
    )
    return {
      ...meta,
      items: notices,
      stale: Date.now() - Date.parse(meta.fetchedAt) > NOTICE_FEED_CACHE_MAX_AGE_MS,
    }
  } catch {
    return null
  }
}

/** 接受 Home 的合并快照；达到数量或字节上限时保留上一完整恢复点，绝不截断后套用新游标。 */
export async function writeNoticeFeedCache(entry: NoticeFeedCacheEntry): Promise<void> {
  const parsed = parseCacheEntry({ schemaVersion: CACHE_SCHEMA_VERSION, ...entry }, entry.key)
  if (!parsed) return
  const { items, ...meta } = parsed
  const previous = memoryCache.get(entry.key)
  const pages: string[] = []
  let header: CachedFeed['header'] = parsed
  if (items.length > PAGE_ITEMS) {
    header = {
      ...meta,
      itemCount: items.length,
      revision: crypto.getRandomValues(new Uint32Array(4)).join('-'),
    }
    let chars = JSON.stringify(header).length
    for (let start = 0; start < items.length; start += PAGE_ITEMS) {
      const text = JSON.stringify(items.slice(start, start + PAGE_ITEMS))
      chars += text.length
      if (chars > MAX_CACHE_ENTRY_CHARS) return
      pages.push(text)
    }
  } else if (JSON.stringify(header).length > MAX_CACHE_ENTRY_CHARS) return
  remember(memoryCache, entry.key, { header, pages }, MAX_CACHE_ENTRIES)
  await persist(STORE_NAME, MAX_CACHE_ENTRIES, (store) => {
    const chunks = store.transaction.objectStore(PAGE_STORE_NAME)
    const current = store.get(entry.key)
    store.put(header)
    current.onsuccess = () => {
      // 多标签页、被淘汰或上次写入失败时，不能假定库中仍是内存里的前缀。
      const oldPages =
        previous &&
        'revision' in previous.header &&
        current.result?.revision === previous.header.revision
          ? previous.pages
          : null
      for (const [i, text] of pages.entries()) {
        if (oldPages?.[i] !== text) chunks.put(text, [entry.key, i])
      }
      if (current.result?.itemCount > items.length) {
        chunks.delete(IDBKeyRange.bound([entry.key, pages.length], [entry.key, Infinity]))
      }
    }
  })
}

/**
 * 读取通知详情的持久化缓存。陈旧详情仍会返回，供详情页离线展示并标记为
 * 可刷新状态；调用方必须继续尝试网络请求。
 */
export async function readNoticeDetailCache(id: string): Promise<NoticeDetailCacheSnapshot | null> {
  if (!isValidNoticeId(id)) return null
  const memoryEntry = detailMemoryCache.get(id)
  if (memoryEntry) return toDetailSnapshot(memoryEntry)

  const database = await openDatabase()
  if (!database) return null
  try {
    const store = database.transaction(DETAIL_STORE_NAME).objectStore(DETAIL_STORE_NAME)
    const entry = parseDetailCacheEntry(await readRecord(store, id), id)
    if (!entry) return null
    remember(detailMemoryCache, id, entry, MAX_DETAIL_CACHE_ENTRIES)
    return toDetailSnapshot(entry)
  } catch {
    return null
  }
}

/** 保存一份完整、已由 API 校验过的通知详情。 */
export async function writeNoticeDetailCache(notice: NoticeItem): Promise<void> {
  await saveOfflineNoticeDetail(notice)
}

export async function saveOfflineNoticeDetail(notice: NoticeItem): Promise<boolean> {
  const parsed = parseDetailCacheEntry(
    {
      schemaVersion: DETAIL_CACHE_SCHEMA_VERSION,
      id: notice.id,
      notice,
      fetchedAt: new Date().toISOString(),
    },
    notice.id,
  )
  if (!parsed) return false
  if (JSON.stringify(parsed).length > MAX_DETAIL_CACHE_ENTRY_CHARS) return false
  remember(detailMemoryCache, parsed.id, parsed, MAX_DETAIL_CACHE_ENTRIES)
  return persist(DETAIL_STORE_NAME, MAX_DETAIL_CACHE_ENTRIES, (store) => store.put(parsed))
}

/** 收藏时未必打开过详情，独立保存轻量卡片，绝不覆盖完整正文。 */
export async function writeFavoriteCards(notices: readonly NoticeItem[]): Promise<void> {
  const fetchedAt = new Date().toISOString()
  const cards: StoredNoticeDetailCacheEntry[] = []
  for (const notice of notices) {
    const card = parseDetailCacheEntry({
      id: notice.id,
      notice: { ...notice, cleanContent: '', attachments: [] },
      fetchedAt,
      schemaVersion: DETAIL_CACHE_SCHEMA_VERSION,
    })
    if (card) cards.push(card)
  }
  if (!cards.length) return
  await persist(CARD_STORE_NAME, MAX_CARD_ENTRIES, (store) => {
    for (const card of cards) store.put(card)
  })
}

export async function readFavoriteCards(ids: readonly string[]): Promise<Map<string, NoticeItem>> {
  const cards = new Map<string, NoticeItem>()
  const database = await openDatabase()
  if (!database || !ids.length) return cards
  try {
    const store = database.transaction(CARD_STORE_NAME).objectStore(CARD_STORE_NAME)
    await Promise.all(
      ids.map(async (id) => {
        const card = parseDetailCacheEntry(await readRecord(store, id), id)
        if (card) cards.set(id, card.notice)
      }),
    )
  } catch {
    // 未命中由调用方逐项提示。
  }
  return cards
}

/** 清理详情及收藏卡片；首页 feed 缓存保持不变。 */
export async function removeNoticeDetailCache(id: string): Promise<void> {
  const database = await openDatabase()
  if (database) {
    await runTransaction(database, [DETAIL_STORE_NAME], (store) => store.delete(id))
  }
  detailMemoryCache.delete(id)
}

export async function clearNoticeDetailCache(): Promise<void> {
  detailMemoryCache.clear()
  const database = await openDatabase()
  if (!database) return
  await runTransaction(database, [DETAIL_STORE_NAME, CARD_STORE_NAME], (store) => {
    store.clear()
    store.transaction.objectStore(CARD_STORE_NAME).clear()
  }).catch(() => {})
}

/** 清理全部持久化首页缓存，包括各查询的分块。 */
export async function clearNoticeFeedCache(): Promise<void> {
  memoryCache.clear()
  const database = await openDatabase()
  if (!database) return
  await runTransaction(database, [STORE_NAME, PAGE_STORE_NAME], (store) => {
    store.clear()
    store.transaction.objectStore(PAGE_STORE_NAME).clear()
  }).catch(() => {})
}
