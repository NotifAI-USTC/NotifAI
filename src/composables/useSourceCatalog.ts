import { ref } from 'vue'
import { useUserSettingsStore } from '../stores/userSettings'
import type { SourceItem } from '../types/notice'
import { normalizeNoticeSource, SOURCE_CATALOG_FALLBACK } from '../types/notice'
import { fetchSources } from '../utils/request'
import {
  readSourceCatalogCache,
  SOURCE_CATALOG_CACHE_MAX_AGE_MS,
  writeSourceCatalogCache,
} from '../utils/sourceCatalogCache'

type SourceCatalogOrigin = 'fallback' | 'cache' | 'network'

const SOURCE_REQUEST_COOLDOWN_MS = 5 * 60 * 1000
const SOURCE_REQUEST_TIMEOUT_MS = 6000

/**
 * 旧来源名先归一化再合并，避免同一来源以别名重复出现；合并时保留
 * 服务端通知数之和，保证目录排序/计数不因迁移而丢失。
 */
function normalizeSources(sources: readonly SourceItem[]): SourceItem[] {
  const merged = new Map<string, SourceItem>()
  for (const source of sources) {
    const name = normalizeNoticeSource(source.name)
    const existing = merged.get(name)
    if (existing) {
      existing.noticeCount += source.noticeCount
      if (!existing.id && source.id) existing.id = source.id
      continue
    }
    merged.set(name, { ...source, name })
  }
  return [...merged.values()]
}

// These refs intentionally live at module scope. Advanced search, onboarding
// and subscription settings must share one source snapshot and one request.
const sourceItems = ref<SourceItem[]>(normalizeSources(SOURCE_CATALOG_FALLBACK))
const loading = ref(false)
const error = ref('')
const origin = ref<SourceCatalogOrigin>('fallback')

let sourceCacheHydrated = false
let cachedFetchedAt = 0
let lastRequestAttemptAt = 0
let loadPromise: Promise<boolean> | null = null
let activeController: AbortController | null = null

function syncSourcesToStore(store: ReturnType<typeof useUserSettingsStore>): void {
  if (origin.value !== 'network' || !hasFreshSnapshot()) {
    // Fallback and persisted snapshots are useful for rendering, but neither
    // is fresh enough to prove that a saved dynamic source disappeared.
    store.registerSources(sourceItems.value)
    return
  }
  store.replaceAvailableSources(sourceItems.value)
}

function hasFreshSnapshot(): boolean {
  return (
    origin.value !== 'fallback' && Date.now() - cachedFetchedAt < SOURCE_CATALOG_CACHE_MAX_AGE_MS
  )
}

async function loadCatalog(
  store: ReturnType<typeof useUserSettingsStore>,
  force: boolean,
): Promise<boolean> {
  if (!force) {
    if (hasFreshSnapshot()) return true
    if (
      lastRequestAttemptAt > 0 &&
      Date.now() - lastRequestAttemptAt < SOURCE_REQUEST_COOLDOWN_MS
    ) {
      return false
    }
  }

  loading.value = true
  error.value = ''

  try {
    if (!sourceCacheHydrated) {
      sourceCacheHydrated = true
      const cached = await readSourceCatalogCache()
      if (cached) {
        cachedFetchedAt = Date.parse(cached.fetchedAt)
        sourceItems.value = normalizeSources(cached.items)
        origin.value = 'cache'
        syncSourcesToStore(store)
      }
    }

    if (!force && hasFreshSnapshot()) return true
    lastRequestAttemptAt = Date.now()

    const controller = new AbortController()
    activeController = controller
    const timeout = window.setTimeout(() => {
      controller.abort(new Error('来源目录更新超时'))
    }, SOURCE_REQUEST_TIMEOUT_MS)
    const loadedSources = await fetchSources(controller.signal).finally(() =>
      window.clearTimeout(timeout),
    )
    if (controller.signal.aborted) return false

    sourceItems.value = normalizeSources(loadedSources)
    origin.value = 'network'
    cachedFetchedAt = Date.now()
    syncSourcesToStore(store)
    void writeSourceCatalogCache({
      items: sourceItems.value,
      fetchedAt: new Date(cachedFetchedAt).toISOString(),
    })
    return true
  } catch (requestError) {
    const reason = activeController?.signal.reason ?? requestError
    if (reason instanceof Error && reason.name === 'AbortError') return false

    // Keep either the persisted snapshot or the checked-in /sources snapshot;
    // a failed refresh must never turn a valid directory into an empty list.
    syncSourcesToStore(store)
    const fallbackLabel = origin.value === 'fallback' ? '内置来源' : '缓存来源'
    error.value =
      reason instanceof Error
        ? `${reason.message}，已展示${fallbackLabel}`
        : `来源列表加载失败，已展示${fallbackLabel}`
    return false
  } finally {
    activeController = null
    loading.value = false
  }
}

export function useSourceCatalog() {
  const store = useUserSettingsStore()
  // Make the static snapshot available to the settings whitelist immediately,
  // before the asynchronous cache/API step completes.
  syncSourcesToStore(store)

  async function loadSources(force = false): Promise<boolean> {
    if (loadPromise) return loadPromise

    const promise = loadCatalog(store, force)
    loadPromise = promise
    void promise.then(
      () => {
        if (loadPromise === promise) loadPromise = null
      },
      () => {
        if (loadPromise === promise) loadPromise = null
      },
    )
    return promise
  }

  return {
    sourceItems,
    loading,
    error,
    origin,
    loadSources,
  }
}

/** Reset only the module singleton; intended for isolated unit tests. */
export function resetSourceCatalogStateForTests(): void {
  activeController?.abort()
  activeController = null
  loadPromise = null
  sourceCacheHydrated = false
  cachedFetchedAt = 0
  lastRequestAttemptAt = 0
  sourceItems.value = normalizeSources(SOURCE_CATALOG_FALLBACK)
  loading.value = false
  error.value = ''
  origin.value = 'fallback'
}
