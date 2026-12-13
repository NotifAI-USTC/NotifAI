<script setup lang="ts">
import {
  computed,
  nextTick,
  onActivated,
  onBeforeUnmount,
  onDeactivated,
  onMounted,
  ref,
  watch,
} from 'vue'
import { onBeforeRouteLeave, useRouter } from 'vue-router'
import { useAccountStore } from '../stores/account'
import {
  RECOMMENDATION_FEEDBACK_BATCH_SIZE,
  useRecommendationFeedbackStore,
} from '../stores/recommendationFeedback'
import { useUserSettingsStore } from '../stores/userSettings'
import {
  ApiConfigurationError,
  fetchDeadlineNotices,
  fetchNotices,
  fetchStats,
} from '../utils/request'
import type { FetchNoticesParams } from '../utils/request'
import type {
  DeadlineItem,
  NoticeCategoryKey,
  NoticeContentType,
  NoticeItem,
  NoticePaginationMode,
  StatsResponse,
} from '../types/notice'
import {
  getNoticeCategoryName,
  getNoticeContentTypeName,
  normalizeNoticeSource,
} from '../types/notice'
import NoticeCard from '../components/NoticeCard.vue'
import RecommendationDismissalDialog from '../components/RecommendationDismissalDialog.vue'
import DdlNoticeBar from '../components/DdlNoticeBar.vue'
import SkeletonLoader from '../components/SkeletonLoader.vue'
import AdvancedSearch from '../components/AdvancedSearch.vue'
import type { SearchFilters, TriStateFilter } from '../components/AdvancedSearch.vue'
import { useRecommendations } from '../composables/useRecommendations'
import { useWindowSize } from '../composables/useWindowSize'
import { useToday } from '../composables/useToday'
import { loadBatchNotices } from '../composables/useBatchNoticeLoader'
import { orderFeed } from '../utils/feedOrder'
import { useVirtualGrid, VIRTUAL_GRID_MIN_ITEMS } from '../composables/useVirtualGrid'
import { formatLocalDate, isUrgent, formatLocalTimestamp } from '../utils/date'
import { comparePoints, deadlinePoints } from '../utils/deadlines'
import { readNoticeFeedCache, writeNoticeFeedCache } from '../utils/noticeFeedCache'
import AppBanner from '../components/AppBanner.vue'

const PAGE_SIZE = 15
const MAX_PAGES_PER_BATCH = 5
const PULL_THRESHOLD = 72
const URGENT_DDL_DAYS = 3
const URGENT_DDL_LIMIT = 10
const MAX_SERVER_EXCLUDE_IDS = 500
const VIRTUAL_FEED_ENABLED = import.meta.env.VITE_VIRTUAL_FEED !== 'false'
const configuredVirtualMin = Number(import.meta.env.VITE_VIRTUAL_FEED_MIN_ITEMS)
const VIRTUAL_FEED_MIN_ITEMS =
  Number.isFinite(configuredVirtualMin) && configuredVirtualMin > 0
    ? configuredVirtualMin
    : VIRTUAL_GRID_MIN_ITEMS

interface QueryContext {
  keyword: string
  source: string
  categories: NoticeCategoryKey[]
  contentType?: NoticeContentType
  dateFrom: string
  dateTo: string
  hasDeadline?: boolean
  isRead: TriStateFilter
  isStarred: TriStateFilter
  tags: string[]
  subscribedSources?: string[]
  sourceIds?: string[]
  includeUnanalyzed?: boolean
  sort?: SearchFilters['sort']
  synonyms?: boolean
  scope?: string
  blacklistKeywords: string[]
}

interface FetchBatchResult {
  items: NoticeItem[]
  nextPage: number
  nextCursor: string | null
  paginationMode: NoticePaginationMode
  finished: boolean
  scanPaused: boolean
  stale: boolean
  total: number
  invalidItemCount: number
}

interface FetchPageResult {
  items: NoticeItem[]
  page: number
  nextCursor: string | null
  paginationMode: NoticePaginationMode
  finished: boolean
  stale: boolean
  total: number
  invalidItemCount: number
}

type RetryAction = 'refresh' | 'load'

const router = useRouter()
const store = useUserSettingsStore()
const account = useAccountStore()
const feedback = useRecommendationFeedbackStore()
const recommendationUserId = computed(() =>
  store.scopeReady && account.cloudReady && !account.transitioning && !account.loggingOut
    ? (account.user?.id ?? null)
    : null,
)
const {
  consent: recommendationConsent,
  eligible: recommendationEligible,
  result: recommendationResult,
} = useRecommendations(recommendationUserId, () => String(account.revision))
const { width, isMobile } = useWindowSize()
const today = useToday()
const allSources = ref(false)
const restoredPins = ref<NoticeItem[]>([])
let returnFocusId: string | null = null

const notices = ref<NoticeItem[]>([])
const searchQuery = ref('')
const loading = ref(false)
const finished = ref(false)
const scanPaused = ref(false)
const refreshing = ref(false)
const backgroundRefreshing = ref(false)
const nextPage = ref(1)
const nextCursor = ref<string | null>(null)
const paginationMode = ref<NoticePaginationMode>('offset')
const loadedTotal = ref<number | null>(null)
const invalidItemCount = ref(0)
const initialLoading = ref(true)
const requestError = ref('')
const retryAction = ref<RetryAction>('refresh')
const cacheStatusMessage = ref('')
const showAdvancedSearch = ref(false)
const advancedFilters = ref<SearchFilters | null>(null)
const noticeGrid = ref<HTMLElement | null>(null)
const virtualContainer = ref<HTMLElement | null>(null)
const pullDistance = ref(0)

const defaultFeed = computed(
  () => !allSources.value && !searchQuery.value?.trim() && !advancedFilters.value,
)
const readIds = computed(() => new Set(store.readIds))
// 当前卡片保留到下次刷新，便于从详情返回或直接撤销反馈。
const retainedFeedIds = ref(new Set<string>())

function staysInDefaultFeed({ id }: NoticeItem): boolean {
  return (
    retainedFeedIds.value.has(id) ||
    (!readIds.value.has(id) && feedback.interests[id] !== 'not_interested')
  )
}

let loadedQueryKey = ''
let pullStartY: number | null = null
let searchTimer: ReturnType<typeof setTimeout> | null = null
let requestController: AbortController | null = null
let statsController: AbortController | null = null
let feedbackLoadController: AbortController | undefined
let loadSequence = 0
let refreshingQueryKey: string | null = null
let savedScrollTop = 0
let pageActive = true

const serverStats = ref<StatsResponse | null>(null)
const urgentDeadlines = ref<DeadlineItem[]>([])
let deadlinesController: AbortController | null = null
let deadlinesRequestId = 0

function triStateBoolean(value: TriStateFilter): boolean | undefined {
  if (value === 'yes') return true
  if (value === 'no') return false
  return undefined
}

function buildQueryContext(): QueryContext {
  const filters = advancedFilters.value
  const unrestricted = allSources.value || filters?.allSources
  const subscribedSources =
    !unrestricted && store.subscriptionMode === 'custom' && store.subscribedDepts.length > 0
      ? Array.from(new Set(store.effectiveSubscribedDepts.map(normalizeNoticeSource)))
      : undefined
  const preferredCategories = store.categoryMode === 'custom' ? [...store.subscribedCategories] : []
  // 打开高级搜索后，其分类选择（包括空数组=全部分类）临时覆盖长期偏好。
  const selectedCategories = filters
    ? [...filters.categories]
    : unrestricted
      ? []
      : preferredCategories
  const sourceIds = store.effectiveSubscribedSourceIds

  return {
    keyword: (filters ? filters.keyword : searchQuery.value).trim().toLocaleLowerCase(),
    source: filters?.source ? normalizeNoticeSource(filters.source) : '',
    categories: selectedCategories,
    contentType: filters?.contentType ?? undefined,
    dateFrom: filters?.dateFrom || '',
    dateTo: filters?.dateTo || '',
    hasDeadline: triStateBoolean(filters?.hasDeadline ?? 'any'),
    isRead: filters?.isRead ?? 'any',
    isStarred: filters?.isStarred ?? 'any',
    tags: filters ? [...filters.tags] : [],
    subscribedSources,
    sourceIds:
      sourceIds?.length && sourceIds.length === subscribedSources?.length
        ? [...sourceIds]
        : undefined,
    includeUnanalyzed: !filters && selectedCategories.length ? true : undefined,
    sort: filters?.sort,
    synonyms: filters?.synonyms || undefined,
    scope: store.accountId || (allSources.value ? 'all' : undefined),
    blacklistKeywords: [...store.blacklistKeywords],
  }
}

function buildServerParams(
  context: QueryContext,
  cursor: string | null,
  page: number,
  mode: NoticePaginationMode,
): FetchNoticesParams {
  const excludeIds = new Set<string>()
  if (context.isRead === 'no') {
    store.readIds.forEach((id) => excludeIds.add(id))
  }
  if (context.isStarred === 'no') {
    store.starredIds.forEach((id) => excludeIds.add(id))
  }

  return {
    keyword: context.keyword || undefined,
    source: context.source || undefined,
    categories: context.categories.length > 0 ? context.categories : undefined,
    contentType: context.contentType,
    sources: context.sourceIds ? undefined : context.subscribedSources,
    sourceIds: context.sourceIds,
    includeUnanalyzed: context.includeUnanalyzed,
    sort: context.sort,
    synonyms: context.synonyms,
    includeSnippet: context.keyword ? true : undefined,
    includeTotal: mode === 'cursor' && cursor ? false : undefined,
    dateFrom: context.dateFrom || undefined,
    dateTo: context.dateTo || undefined,
    hasDeadline: context.hasDeadline,
    light: true,
    // 后端最多接受 500 个排除 ID；其余记录仍会在客户端按本地状态二次过滤。
    excludeIds: excludeIds.size > 0 ? [...excludeIds].slice(0, MAX_SERVER_EXCLUDE_IDS) : undefined,
    // cursor 模式的第一页省略游标；后续只传服务端返回的游标。
    // 空字符串不是合法的不透明游标，不能用它代替“第一页”。
    cursor: mode === 'cursor' ? (cursor ?? undefined) : undefined,
    page: mode === 'offset' ? page : undefined,
    pageSize: PAGE_SIZE,
  }
}

function getQueryKey(context: QueryContext): string {
  const key = JSON.stringify(context)
  // 旧版多选快照已按“且”丢弃部分通知，不能作为“或”查询的离线结果。
  return context.categories.length > 1 ? `category-any:${key}` : key
}

function isBlacklisted(notice: NoticeItem, source: string, keywords: string[]): boolean {
  if (keywords.length === 0) return false
  const searchableText = `${notice.title} ${source} ${notice.aiSummary}`.toLocaleLowerCase()
  return keywords.some((keyword) => searchableText.includes(keyword.toLocaleLowerCase()))
}

function matchesLocalFilters(notice: NoticeItem, context: QueryContext): boolean {
  const source = normalizeNoticeSource(notice.source)
  if (context.source && source !== context.source) return false
  if (context.contentType !== undefined && notice.contentType !== context.contentType) return false
  if (
    context.categories.length > 0 &&
    !(context.includeUnanalyzed && !notice.categories.length) &&
    !context.categories.some((category) => notice.categories.includes(category))
  ) {
    return false
  }
  if (context.dateFrom) {
    if (!notice.publishDate || notice.publishDate < context.dateFrom) return false
  }
  if (context.dateTo) {
    if (!notice.publishDate || notice.publishDate > context.dateTo) return false
  }
  if (
    context.hasDeadline !== undefined &&
    deadlinePoints(notice).length > 0 !== context.hasDeadline
  ) {
    return false
  }
  if (context.sourceIds && notice.sourceId) {
    if (!context.sourceIds.includes(notice.sourceId)) return false
  } else if (context.subscribedSources && !context.subscribedSources.includes(source)) return false

  // keyword 由服务端全文搜索匹配；light 列表不含正文，不能在本地重复判断。

  if (context.isRead === 'yes' && !store.isRead(notice.id)) return false
  if (context.isRead === 'no' && store.isRead(notice.id)) return false
  if (context.isStarred === 'yes' && !store.isStarred(notice.id)) return false
  if (context.isStarred === 'no' && store.isStarred(notice.id)) return false

  if (isBlacklisted(notice, source, context.blacklistKeywords)) return false

  if (context.tags.length > 0) {
    const noticeTags = store.customTags[notice.id] || []
    if (!context.tags.some((tag) => noticeTags.includes(tag))) return false
  }

  return true
}

function applyClientFilters(items: NoticeItem[], context: QueryContext): NoticeItem[] {
  return items.filter((notice) => matchesLocalFilters(notice, context))
}

const visibleUrgentDeadlines = computed(() => {
  if (store.blacklistKeywords.length === 0) return urgentDeadlines.value
  const keywords = store.blacklistKeywords.map((keyword) => keyword.toLocaleLowerCase())
  return urgentDeadlines.value.filter((notice) => {
    const searchableText =
      `${notice.title} ${normalizeNoticeSource(notice.source)} ${notice.aiSummary}`.toLocaleLowerCase()
    return !keywords.some((keyword) => searchableText.includes(keyword))
  })
})

function hasLocalFilters(context: QueryContext): boolean {
  return (
    context.isRead !== 'any' ||
    context.isStarred !== 'any' ||
    context.tags.length > 0 ||
    context.blacklistKeywords.length > 0
  )
}

function mergeUniqueNotices(existing: NoticeItem[], incoming: NoticeItem[]): NoticeItem[] {
  const seen = new Set(existing.map((n) => n.id))
  const merged = [...existing]
  for (const notice of incoming) {
    if (!seen.has(notice.id)) {
      seen.add(notice.id)
      merged.push(notice)
    }
  }
  return merged
}

function staleBatchResult(cursor: string | null, mode: NoticePaginationMode): FetchBatchResult {
  return {
    items: [],
    nextPage: 1,
    nextCursor: cursor,
    paginationMode: mode,
    finished: true,
    scanPaused: false,
    stale: true,
    total: 0,
    invalidItemCount: 0,
  }
}

function stalePageResult(
  cursor: string | null,
  page: number,
  mode: NoticePaginationMode,
): FetchPageResult {
  return {
    items: [],
    page,
    nextCursor: cursor,
    paginationMode: mode,
    finished: true,
    stale: true,
    total: 0,
    invalidItemCount: 0,
  }
}

function hasHttpStatus(error: unknown, status: number): boolean {
  if (typeof error !== 'object' || error === null || !('response' in error)) return false
  const response = (error as { response?: unknown }).response
  return typeof response === 'object' && response !== null && 'status' in response
    ? (response as { status?: unknown }).status === status
    : false
}

async function fetchPage(
  context: QueryContext,
  cursor: string | null,
  page: number,
  mode: NoticePaginationMode,
  signal: AbortSignal,
): Promise<FetchPageResult> {
  try {
    let effectiveMode = mode
    let response
    try {
      response = await fetchNotices(buildServerParams(context, cursor, page, mode), signal)
    } catch (error) {
      // 旧版后端可能要求首个请求显式携带 page。仅对首个请求回退到
      // offset，后续请求的游标错误必须继续暴露，避免静默重复加载错误页面。
      if (mode !== 'cursor' || cursor !== null || !hasHttpStatus(error, 400)) throw error
      effectiveMode = 'offset'
      response = await fetchNotices(buildServerParams(context, cursor, page, effectiveMode), signal)
    }
    if (signal.aborted) {
      return {
        items: [],
        page,
        nextCursor: cursor,
        paginationMode: effectiveMode,
        finished: true,
        stale: true,
        total: 0,
        invalidItemCount: 0,
      }
    }

    const responseNextCursor = response.nextCursor ?? null
    const rawCount = response.items.length + (response.invalidItemCount ?? 0)
    if (cursor && responseNextCursor === cursor) throw new Error('通知分页游标未前进，请刷新重试')
    const total = response.total ?? loadedTotal.value ?? rawCount

    // 若服务端把空游标按旧 offset 请求处理，自动保持兼容；只有拿到
    // nextCursor 才继续使用 cursor 模式。
    if (
      effectiveMode === 'cursor' &&
      cursor === null &&
      responseNextCursor === null &&
      rawCount > 0 &&
      page * PAGE_SIZE < total
    ) {
      effectiveMode = 'offset'
    }

    const filtered = applyClientFilters(response.items, context)
    return {
      items: filtered,
      page,
      nextCursor: effectiveMode === 'cursor' ? responseNextCursor : null,
      paginationMode: effectiveMode,
      finished:
        effectiveMode === 'cursor'
          ? responseNextCursor === null
          : rawCount === 0 || page * PAGE_SIZE >= total,
      stale: false,
      total,
      invalidItemCount: response.invalidItemCount ?? 0,
    }
  } catch (error) {
    if (signal.aborted) return stalePageResult(cursor, page, mode)
    throw error
  }
}

/** 有客户端过滤条件时，跳过整页未命中的结果，但限制单次扫描的页数。 */
async function fetchBatch(
  context: QueryContext,
  startCursor: string | null,
  startPage: number,
  startMode: NoticePaginationMode,
  signal: AbortSignal,
): Promise<FetchBatchResult> {
  if (context.subscribedSources && context.subscribedSources.length === 0) {
    return {
      items: [],
      nextPage: 1,
      nextCursor: null,
      paginationMode: startMode,
      finished: true,
      scanPaused: false,
      stale: false,
      total: 0,
      invalidItemCount: 0,
    }
  }

  const browsingDefault = defaultFeed.value
  const shouldScan = browsingDefault || hasLocalFilters(context)
  // The parser can discard an entire page even when no local filters apply.
  const maxPages = MAX_PAGES_PER_BATCH
  let cursor = startCursor
  let page = startPage
  let mode = startMode
  let total = 0
  const visited = new Set<string>()
  let finished = false
  let invalidItemCount = 0
  let pagesFetched = 0
  let items: NoticeItem[] = []

  for (; pagesFetched < maxPages; pagesFetched += 1) {
    if (cursor && visited.has(cursor)) throw new Error('通知分页游标重复，请刷新重试')
    if (cursor) visited.add(cursor)
    const result = await fetchPage(context, cursor, page, mode, signal)
    if (result.stale) return staleBatchResult(cursor, mode)

    items = mergeUniqueNotices(items, result.items)
    finished = result.finished
    cursor = result.nextCursor
    mode = result.paginationMode
    page = result.page + 1
    if (!pagesFetched || mode === 'offset') total = result.total
    invalidItemCount += result.invalidItemCount

    if (
      finished ||
      (!shouldScan && !result.invalidItemCount) ||
      result.items.some((notice) => !browsingDefault || staysInDefaultFeed(notice))
    ) {
      break
    }
  }

  return {
    items,
    nextPage: page,
    nextCursor: mode === 'cursor' ? cursor : null,
    paginationMode: mode,
    finished,
    scanPaused: !finished && pagesFetched === maxPages,
    stale: false,
    total,
    invalidItemCount,
  }
}

function startNoticeRequest(): AbortController {
  requestController?.abort()
  const controller = new AbortController()
  requestController = controller
  return controller
}

interface LoadInitialOptions {
  allowCache?: boolean
  force?: boolean
}

function formatCacheTimestamp(timestamp: string): string {
  return formatLocalTimestamp(timestamp) || '未知时间'
}

async function loadInitial(options: LoadInitialOptions = {}): Promise<void> {
  const sequence = ++loadSequence
  const context = buildQueryContext()
  const queryKey = getQueryKey(context)
  const force = options.force === true
  const hasCurrentData = queryKey === loadedQueryKey && loadedTotal.value !== null

  if (!force && hasCurrentData) {
    return
  }

  const controller = startNoticeRequest()
  retainedFeedIds.value.clear()

  requestError.value = ''
  let hasVisibleData = hasCurrentData
  let showingCachedData = false
  let cachedFetchedAt: string | null = null

  if (!hasVisibleData && options.allowCache) {
    try {
      const cached = await readNoticeFeedCache(queryKey)
      if (sequence !== loadSequence) return
      if (cached) {
        notices.value = cached.items
        nextPage.value = cached.nextPage
        nextCursor.value = cached.nextCursor ?? null
        paginationMode.value = cached.paginationMode ?? 'offset'
        finished.value = cached.finished
        scanPaused.value = cached.scanPaused
        loadedTotal.value = cached.total
        invalidItemCount.value = 0
        loadedQueryKey = queryKey
        hasVisibleData = true
        showingCachedData = true
        cachedFetchedAt = cached.fetchedAt
        cacheStatusMessage.value = cached.stale
          ? `当前显示的是较旧缓存（${formatCacheTimestamp(cached.fetchedAt)}），正在同步最新通知。`
          : `已显示缓存数据（${formatCacheTimestamp(cached.fetchedAt)}），正在同步最新通知。`
        store.cacheNotices(cached.items)
      }
    } catch {
      // IndexedDB 不可用或缓存损坏时，继续正常请求最新数据。
    }
  }

  if (sequence !== loadSequence) return

  if (!hasVisibleData) {
    loading.value = true
    initialLoading.value = true
    nextPage.value = 1
    nextCursor.value = null
    paginationMode.value = 'cursor'
    finished.value = false
    scanPaused.value = false
    loadedTotal.value = null
    invalidItemCount.value = 0
    notices.value = []
    cacheStatusMessage.value = ''
  } else {
    // 有缓存或当前数据时保留卡片，网络请求只显示顶部的轻量进度条。
    loading.value = false
    initialLoading.value = false
    if (force && !showingCachedData) cacheStatusMessage.value = ''
  }
  backgroundRefreshing.value = hasVisibleData

  try {
    const result = await fetchBatch(context, null, 1, 'cursor', controller.signal)
    if (result.stale || sequence !== loadSequence) return

    notices.value = result.items
    nextPage.value = result.nextPage
    nextCursor.value = result.nextCursor
    paginationMode.value = result.paginationMode
    finished.value = result.finished
    scanPaused.value = result.scanPaused
    loadedTotal.value = result.total
    invalidItemCount.value = result.invalidItemCount
    loadedQueryKey = queryKey
    store.cacheNotices(result.items)
    cacheStatusMessage.value = ''
    cachedFetchedAt = null
    void writeNoticeFeedCache({
      key: queryKey,
      items: result.items,
      total: result.total,
      nextPage: result.nextPage,
      nextCursor: result.nextCursor,
      paginationMode: result.paginationMode,
      finished: result.finished,
      scanPaused: result.scanPaused,
      fetchedAt: new Date().toISOString(),
    })
    void loadServerStats()
  } catch (error) {
    if (sequence !== loadSequence || (error instanceof Error && error.name === 'AbortError')) return

    const errorMessage =
      error instanceof ApiConfigurationError
        ? error.message
        : error instanceof Error
          ? error.message || '加载失败，请重试'
          : '加载失败，请重试'

    if (hasVisibleData) {
      cacheStatusMessage.value = ''
      const dataSourceMessage = showingCachedData
        ? `当前显示缓存数据（最后更新于 ${cachedFetchedAt ? formatCacheTimestamp(cachedFetchedAt) : '未知时间'}）`
        : '当前继续显示上一次加载的数据'
      requestError.value = `${errorMessage}，${dataSourceMessage}；可点击重试。`
      retryAction.value = 'refresh'
    } else if (error instanceof ApiConfigurationError) {
      requestError.value = error.message
    } else if (error instanceof Error) {
      requestError.value = error.message || '加载失败，请重试'
      console.error('[NotifAI] 通知加载失败:', error)
      retryAction.value = 'refresh'
    } else {
      requestError.value = '加载失败，请重试'
      retryAction.value = 'refresh'
    }
  } finally {
    if (requestController === controller) requestController = null
    if (sequence === loadSequence) {
      loading.value = false
      backgroundRefreshing.value = false
      initialLoading.value = false
    }
  }
}

async function loadMore(): Promise<void> {
  if (loading.value || backgroundRefreshing.value || finished.value) return

  const sequence = loadSequence
  const context = buildQueryContext()
  const queryKey = getQueryKey(context)
  const controller = startNoticeRequest()
  loading.value = true
  requestError.value = ''

  try {
    const result = await fetchBatch(
      context,
      nextCursor.value,
      nextPage.value,
      paginationMode.value,
      controller.signal,
    )
    if (result.stale || sequence !== loadSequence || queryKey !== loadedQueryKey) return

    const mergedNotices = mergeUniqueNotices(notices.value, result.items)
    notices.value = mergedNotices
    nextPage.value = result.nextPage
    nextCursor.value = result.nextCursor
    paginationMode.value = result.paginationMode
    finished.value = result.finished
    scanPaused.value = result.scanPaused
    loadedTotal.value = result.total
    invalidItemCount.value += result.invalidItemCount
    store.cacheNotices(result.items)
    void writeNoticeFeedCache({
      key: queryKey,
      items: mergedNotices,
      total: result.total,
      nextPage: result.nextPage,
      nextCursor: result.nextCursor,
      paginationMode: result.paginationMode,
      finished: result.finished,
      scanPaused: result.scanPaused,
      fetchedAt: new Date().toISOString(),
    })
  } catch (error) {
    if (error instanceof ApiConfigurationError) {
      requestError.value = error.message
    } else if (error instanceof Error && error.name !== 'AbortError') {
      requestError.value = error.message || '加载失败，请重试'
      console.error('[NotifAI] 更多通知加载失败:', error)
      retryAction.value = 'load'
    }
  } finally {
    if (requestController === controller) requestController = null
    if (sequence === loadSequence) loading.value = false
  }
}

async function refresh(): Promise<void> {
  const queryKey = getQueryKey(buildQueryContext())
  if (refreshing.value && queryKey === refreshingQueryKey) return

  refreshing.value = true
  refreshingQueryKey = queryKey
  requestError.value = ''

  const pending = loadInitial({ force: true, allowCache: true })
  const sequence = loadSequence
  try {
    await pending
  } finally {
    if (sequence === loadSequence) {
      refreshing.value = false
      refreshingQueryKey = null
    }
  }
}

function retryRequest(): void {
  if (retryAction.value === 'refresh') {
    refresh()
  } else {
    loadMore()
  }
}

function onSearch(value: string | null): void {
  if (searchTimer) clearTimeout(searchTimer)
  searchQuery.value = value ?? ''
  if (advancedFilters.value) advancedFilters.value.keyword = searchQuery.value
  if (!searchQuery.value) void refresh()
  else searchTimer = setTimeout(refresh, 300)
}

function submitSearch(): void {
  if (searchTimer) clearTimeout(searchTimer)
  void refresh()
}

function handleAdvancedSearch(filters: SearchFilters): void {
  advancedFilters.value = filters
  searchQuery.value = filters.keyword
  showAdvancedSearch.value = false
  submitSearch()
}

function clearAdvancedSearch(): void {
  advancedFilters.value = null
  onSearch('')
}

function selectFeed(all: boolean): void {
  if (searchTimer) clearTimeout(searchTimer)
  allSources.value = all
  searchQuery.value = ''
  advancedFilters.value = null
  void refresh()
}

function goToDetail(id: string): void {
  if (defaultFeed.value) retainedFeedIds.value.add(id)
  returnFocusId = id
  router.push({ name: 'Detail', params: { id } })
}

function handleStar(id: string): void {
  store.toggleStar(id)
}

function onScroll(): void {
  if (!pageActive) return
  const el = noticeGrid.value
  if (!el || loading.value || finished.value || requestError.value) return
  // 虚拟列表用 virtualRows.endIndex 触发加载，避免虚拟总高度误差。
  if (virtualEnabled.value) return
  // 滚动到距底部 240px 内时加载下一页
  if (el.scrollHeight - el.scrollTop - el.clientHeight < 240) {
    loadMore()
  }
}

function onTouchStart(e: TouchEvent): void {
  pullStartY = e.touches[0]?.clientY ?? null
}

function onTouchMove(e: TouchEvent): void {
  if (pullStartY === null) return
  const currentY = e.touches[0]?.clientY ?? 0
  const distance = currentY - pullStartY

  if (distance > 0 && noticeGrid.value && noticeGrid.value.scrollTop === 0) {
    pullDistance.value = Math.min(distance, PULL_THRESHOLD * 1.5)
  }
}

function onTouchEnd(): void {
  if (pullDistance.value >= PULL_THRESHOLD) {
    refresh()
  }
  pullDistance.value = 0
  pullStartY = null
}

const pullReady = computed(() => pullDistance.value >= PULL_THRESHOLD)

const filteredNotices = computed(() => {
  // fetchBatch 会提前过滤以决定是否继续扫描分页；这里再过滤一次，
  // 让用户在当前页直接标记已读、收藏、加标签或修改屏蔽词后，列表能
  // 立即反映本地状态，而不必重新请求首页。
  const matchingNotices = applyClientFilters(notices.value, buildQueryContext())
  const visibleNotices = defaultFeed.value
    ? matchingNotices.filter(staysInDefaultFeed)
    : matchingNotices

  if (advancedFilters.value?.sort !== 'deadline') return visibleNotices
  const day = formatLocalDate(today.value)
  return visibleNotices
    .map((notice) => ({ notice, next: deadlinePoints(notice).find((point) => point.date >= day) }))
    .sort((a, b) =>
      a.next && b.next ? comparePoints(a.next, b.next) : Number(!!b.next) - Number(!!a.next),
    )
    .map(({ notice }) => notice)
})

const showRecommendations = computed(() => recommendationEligible.value && defaultFeed.value)
const recommendedItems = computed(() => {
  const items = recommendationResult.value?.items ?? []
  const keywords = store.blacklistKeywords
  return items.filter(
    (notice) =>
      staysInDefaultFeed(notice) &&
      !isBlacklisted(notice, normalizeNoticeSource(notice.source), keywords),
  )
})

/** 首页统一列表：置顶在前，其次推荐通知，最后普通通知；同一通知只出现一次。 */
const displayNotices = computed(() => {
  const pins = defaultFeed.value
    ? restoredPins.value.filter(
        (item) => !isBlacklisted(item, normalizeNoticeSource(item.source), store.blacklistKeywords),
      )
    : []
  return orderFeed(
    filteredNotices.value,
    showRecommendations.value ? recommendedItems.value : [],
    pins,
    store.pinnedIds,
  )
})

watch(
  () => JSON.stringify([store.accountId, store.pinnedIds]),
  async (_, __, onCleanup) => {
    restoredPins.value = []
    if (!store.pinnedIds.length) return
    const controller = new AbortController()
    onCleanup(() => controller.abort())
    try {
      const result = await loadBatchNotices(store.pinnedIds.slice(-500), {
        signal: controller.signal,
        light: true,
      })
      if (!controller.signal.aborted) restoredPins.value = result.items
    } catch (error) {
      if (!controller.signal.aborted) console.warn('[NotifAI] 置顶通知暂时无法恢复', error)
    }
  },
  { immediate: true },
)

/** 基于已加载数据的轻量统计（本地兜底，诚实标注口径）。 */
const localStats = computed(() => {
  const loaded = displayNotices.value
  const sources = new Set(loaded.map((notice) => normalizeNoticeSource(notice.source))).size
  let ddlSoon = 0
  for (const notice of loaded) {
    for (const point of deadlinePoints(notice)) {
      if (isUrgent(point.date, 7, today.value)) ddlSoon++
    }
  }
  return { loaded: loaded.length, sources, ddlSoon }
})

/** 展示统计：当前列表的数字只来自当前已加载、已筛选的数据。 */
const displayStats = computed(() => {
  return localStats.value
})

const virtualColumns = computed(() => {
  if (width.value >= 1280) return 4
  if (width.value >= 960) return 3
  return 1
})
const virtualEnabled = computed(
  () => VIRTUAL_FEED_ENABLED && displayNotices.value.length >= VIRTUAL_FEED_MIN_ITEMS,
)
const virtualGrid = useVirtualGrid({
  items: displayNotices,
  columns: virtualColumns,
  scrollElement: noticeGrid,
  container: virtualContainer,
  estimateRowHeight: 320,
})

const renderedFeedbackIds = computed(() => {
  if (!recommendationUserId.value) return []
  const ids = new Set<string>()
  if (showRecommendations.value) {
    for (const { id } of recommendedItems.value) ids.add(id)
  }
  if (!virtualEnabled.value) {
    for (const { id } of displayNotices.value) ids.add(id)
    return [...ids]
  }
  for (const { index } of virtualGrid.virtualRows.value) {
    const row = virtualGrid.rows.value[index]
    if (row) for (const notice of row) ids.add(notice.id)
  }
  return [...ids]
})

function stopFeedbackLoads(): void {
  feedbackLoadController?.abort()
  feedbackLoadController = undefined
}

async function loadRenderedFeedback(): Promise<void> {
  const userId = recommendationUserId.value
  const ids = renderedFeedbackIds.value
  if (!pageActive || !userId || !ids.length) return
  const { signal } = (feedbackLoadController ??= new AbortController())
  const size = RECOMMENDATION_FEEDBACK_BATCH_SIZE
  for (let start = 0; start < ids.length; start += size) {
    await feedback.load(userId, ids.length <= size ? ids : ids.slice(start, start + size), signal)
    if (signal.aborted || ids !== renderedFeedbackIds.value) return
  }
}

const dismissalDialog = ref<InstanceType<typeof RecommendationDismissalDialog> | null>(null)

function handleInterest(notice: NoticeItem, value: 'interested' | 'not_interested'): void {
  const userId = recommendationUserId.value
  if (!userId) return
  if (value === 'not_interested') {
    if (defaultFeed.value) retainedFeedIds.value.add(notice.id)
    void dismissalDialog.value?.open(notice)
  } else {
    void feedback.toggle(userId, notice.id, value)
  }
}

let scrollAnchorToken = 0

/**
 * 推荐通知只会出现在列表顶部。滚动中插入或移除顶部条目时，以视口内第一张
 * 卡片为锚点修正滚动位置，避免用户正在阅读的卡片跳动。虚拟列表的高度在
 * 渲染后才稳定，因此最多修正几帧；新一轮修正会让旧的一轮立即失效。
 */
async function keepReadingPosition(anchorId: string, anchorOffset: number): Promise<void> {
  const token = ++scrollAnchorToken
  for (let attempt = 0; attempt < 3; attempt += 1) {
    await nextTick()
    await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()))
    const grid = noticeGrid.value
    if (token !== scrollAnchorToken || !pageActive || !grid) return
    const anchor = Array.from(
      grid.querySelectorAll<HTMLElement>('.notice-card[data-notice-id]'),
    ).find((element) => element.dataset.noticeId === anchorId)
    if (!anchor) return
    const drift =
      anchor.getBoundingClientRect().top - grid.getBoundingClientRect().top - anchorOffset
    if (Math.abs(drift) < 1) return
    grid.scrollTop = Math.max(0, grid.scrollTop + drift)
  }
}

watch(
  displayNotices,
  (next, previous) => {
    const grid = noticeGrid.value
    if (!grid || !pageActive || !previous.length || grid.scrollTop <= 0) return
    if (next[0]?.id === previous[0]?.id) return
    const gridTop = grid.getBoundingClientRect().top
    const anchor = Array.from(
      grid.querySelectorAll<HTMLElement>('.notice-card[data-notice-id]'),
    ).find((element) => element.getBoundingClientRect().bottom > gridTop)
    if (!anchor?.dataset.noticeId) return
    void keepReadingPosition(anchor.dataset.noticeId, anchor.getBoundingClientRect().top - gridTop)
  },
  { flush: 'pre' },
)

watch(
  recommendationUserId,
  () => {
    stopFeedbackLoads()
    retainedFeedIds.value.clear()
    feedback.reset()
  },
  { flush: 'sync' },
)
watch(renderedFeedbackIds, () => void loadRenderedFeedback(), { flush: 'post', immediate: true })
watch(recommendationConsent, (consent) => {
  if (consent !== null && feedback.invalidateConsent(consent)) {
    stopFeedbackLoads()
    void loadRenderedFeedback()
  }
})

/** 虚拟列表只剩最后两行时继续加载;加载结束后再次检查,避免与分页请求竞争。 */
function maybeLoadMoreVirtual(): void {
  const lastRowIndex = virtualGrid.virtualRows.value.at(-1)?.index
  if (
    lastRowIndex === undefined ||
    !virtualEnabled.value ||
    !pageActive ||
    loading.value ||
    finished.value ||
    requestError.value ||
    scanPaused.value
  ) {
    return
  }
  if (lastRowIndex < virtualGrid.rows.value.length - 2) return
  void loadMore()
}

watch(
  () => [virtualGrid.virtualRows.value.at(-1)?.index, loading.value] as const,
  () => maybeLoadMoreVirtual(),
)

/** 拉取全局统计，失败时静默保留本地兜底。 */
async function loadServerStats(): Promise<void> {
  statsController?.abort()
  const controller = new AbortController()
  statsController = controller
  try {
    serverStats.value = await fetchStats(controller.signal)
  } catch {
    // 统计失败不影响通知流，保留本地统计兜底
  } finally {
    if (statsController === controller) statsController = null
  }
}

/** 使用轻量截止日期端点加载全局紧急 DDL，并按用户订阅来源约束结果。 */
async function loadUrgentDeadlines(): Promise<void> {
  const requestId = ++deadlinesRequestId
  deadlinesController?.abort()

  const sources =
    store.subscriptionMode === 'custom' && store.subscribedDepts.length > 0
      ? Array.from(new Set(store.effectiveSubscribedDepts.map(normalizeNoticeSource)))
      : undefined
  if (sources?.length === 0) {
    deadlinesController = null
    urgentDeadlines.value = []
    return
  }

  const controller = new AbortController()
  deadlinesController = controller
  try {
    const result = await fetchDeadlineNotices(
      {
        days: URGENT_DDL_DAYS,
        sources,
        page: 1,
        pageSize: URGENT_DDL_LIMIT,
      },
      controller.signal,
    )
    if (controller.signal.aborted || requestId !== deadlinesRequestId) return
    urgentDeadlines.value = result.items
  } catch {
    if (controller.signal.aborted || requestId !== deadlinesRequestId) return
    // DDL 横幅是增强信息；失败时保留上一批结果，不影响通知主列表。
  } finally {
    if (deadlinesController === controller) deadlinesController = null
  }
}

watch(
  () => [store.subscriptionMode, store.accountId],
  () => {
    refresh()
    void loadUrgentDeadlines()
  },
)

// 监听订阅内容的快照而非数组引用：store.applySettings 在每次持久化时都会重建
// subscribedDepts / blacklistKeywords 的数组引用（内容相同），若直接监听引用，
// 收藏/置顶/加标签等无关操作也会触发 refresh 导致首页重新加载。
watch(
  () => JSON.stringify([store.effectiveSubscribedDepts, store.effectiveSubscribedSourceIds]),
  () => {
    refresh()
    void loadUrgentDeadlines()
  },
)

watch(
  () => store.blacklistKeywords.join('\u0000'),
  () => {
    refresh()
  },
)

watch(
  () => store.categoryMode,
  () => {
    refresh()
  },
)

watch(
  () => store.subscribedCategories.join('\u0000'),
  () => {
    refresh()
  },
)

watch(today, () => void loadUrgentDeadlines())

onBeforeRouteLeave(() => {
  savedScrollTop = noticeGrid.value?.scrollTop ?? 0
})

onDeactivated(() => {
  pageActive = false
  stopFeedbackLoads()
  pullDistance.value = 0
  pullStartY = null
})

onActivated(async () => {
  pageActive = true
  await nextTick()
  if (!pageActive || !noticeGrid.value) return
  noticeGrid.value.scrollTop = savedScrollTop
  if (returnFocusId) {
    // Restore the viewport, not the virtual overscan row which received the click.
    if (virtualEnabled.value)
      await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()))
    if (!pageActive) return
    const cards = noticeGrid.value?.querySelectorAll<HTMLElement>('[data-notice-id]') ?? []
    Array.from(cards)
      .find((card) => card.dataset.noticeId === returnFocusId)
      ?.querySelector<HTMLElement>('.notice-card__open')
      ?.focus({ preventScroll: true })
    returnFocusId = null
  }
  void loadRenderedFeedback()
})

onMounted(() => {
  initialLoading.value = true
  void loadInitial({ allowCache: true })
  void loadUrgentDeadlines()
})

onBeforeUnmount(() => {
  stopFeedbackLoads()
  loadSequence += 1
  requestController?.abort()
  statsController?.abort()
  deadlinesRequestId += 1
  deadlinesController?.abort()
  deadlinesController = null
  if (searchTimer) clearTimeout(searchTimer)
})
</script>

<template>
  <div class="home-page">
    <v-sheet class="feed-header px-3 px-sm-4 py-2" color="surface" border="b">
      <h1 :class="isMobile ? 'sr-only' : 'text-title-large font-weight-bold'">通知看板</h1>
      <form
        class="feed-search d-flex align-center ga-2"
        role="search"
        @submit.prevent="submitSearch"
      >
        <v-text-field
          :model-value="searchQuery"
          prepend-inner-icon="$magnify"
          placeholder="搜索通知..."
          aria-label="搜索通知"
          maxlength="200"
          enterkeyhint="search"
          hide-details
          density="comfortable"
          rounded="xl"
          variant="solo-filled"
          flat
          clearable
          @update:model-value="onSearch"
        />
        <v-btn
          icon="$filterVariant"
          :color="advancedFilters || showAdvancedSearch ? 'primary' : 'on-surface-variant'"
          :variant="advancedFilters ? 'tonal' : 'text'"
          aria-haspopup="dialog"
          :aria-expanded="showAdvancedSearch"
          aria-label="打开高级搜索"
          title="高级搜索"
          type="button"
          @click="showAdvancedSearch = true"
        />
      </form>
      <nav aria-label="信息流范围" class="d-flex align-center ga-2">
        <v-btn-toggle
          :model-value="allSources ? 'all' : 'following'"
          color="primary"
          variant="tonal"
          rounded="xl"
          mandatory
          density="comfortable"
          aria-label="来源范围"
          @update:model-value="selectFeed($event === 'all')"
        >
          <v-btn value="following" :aria-pressed="!allSources">关注</v-btn>
          <v-btn value="all" :aria-pressed="allSources">全部</v-btn>
        </v-btn-toggle>
        <v-spacer v-if="isMobile" />
        <v-btn
          variant="text"
          color="primary"
          prepend-icon="$compass"
          @click="router.push('/discover')"
          >发现</v-btn
        >
        <v-divider vertical inset />
        <v-btn
          icon="$refresh"
          variant="text"
          color="on-surface-variant"
          aria-label="刷新通知"
          title="刷新通知"
          :loading="refreshing || backgroundRefreshing"
          :disabled="initialLoading"
          @click="submitSearch"
        />
      </nav>
    </v-sheet>

    <!-- 紧急 DDL 提示条：由轻量截止日期端点独立加载 -->
    <DdlNoticeBar :notices="visibleUrgentDeadlines" />

    <!-- 已加载数据统计概览 -->
    <div
      v-if="!initialLoading && !requestError"
      class="d-flex flex-wrap align-center ga-2 px-4 pt-2 text-body-small text-on-surface-variant"
      role="status"
      aria-label="通知统计概览"
    >
      <span><span class="sr-only">当前列表</span>已加载 {{ displayStats.loaded }} 条</span>
      <v-divider vertical inset />
      <span><span class="sr-only">当前列表覆盖 </span>{{ displayStats.sources }} 个来源</span>
      <v-divider vertical inset />
      <span :class="{ 'text-error': displayStats.ddlSoon > 0 }">
        <v-icon size="15" icon="$clockAlertOutline" />
        <span class="sr-only">当前列表</span>近 7 天 DDL {{ displayStats.ddlSoon }} 个
      </span>
      <span v-if="serverStats" class="ml-auto d-none d-sm-inline"
        >全站共 {{ serverStats.total }} 条通知</span
      >
    </div>

    <!-- 高级搜索提示 -->
    <AppBanner
      v-if="advancedFilters"
      type="info"
      variant="tonal"
      density="compact"
      class="mx-3 mt-2 overflow-auto"
      max-height="18vh"
      rounded="lg"
      closable
      close-label="清除高级搜索"
      @click:close="clearAdvancedSearch"
    >
      <span class="text-body-small">
        高级搜索已启用
        <span v-if="advancedFilters.keyword">· 关键词: {{ advancedFilters.keyword }}</span>
        <span v-if="advancedFilters.source"> · 来源: {{ advancedFilters.source }}</span>
        <span v-if="advancedFilters.synonyms"> · 含同义词</span>
        <span v-if="advancedFilters.sort === 'deadline'"> · 即将截止</span>
        <span v-if="advancedFilters.sort === 'relevance'"> · 相关度优先</span>
        <span v-if="advancedFilters.allSources"> · 不限订阅</span>
        <span v-if="advancedFilters.dateFrom || advancedFilters.dateTo">
          · 发布: {{ advancedFilters.dateFrom || '不限' }} 至
          {{ advancedFilters.dateTo || '不限' }}</span
        >
        <span v-if="advancedFilters.hasDeadline !== 'any'">
          · {{ advancedFilters.hasDeadline === 'yes' ? '有截止日期' : '无截止日期' }}</span
        >
        <span v-if="advancedFilters.isRead !== 'any'">
          · {{ advancedFilters.isRead === 'yes' ? '已读' : '未读' }}</span
        >
        <span v-if="advancedFilters.isStarred !== 'any'">
          · {{ advancedFilters.isStarred === 'yes' ? '已收藏' : '未收藏' }}</span
        >
        <span v-if="advancedFilters.tags.length">
          · 标签: {{ advancedFilters.tags.join('、') }}</span
        >
        <span v-if="advancedFilters.contentType">
          · 类型: {{ getNoticeContentTypeName(advancedFilters.contentType) }}
        </span>
        <span v-if="advancedFilters.categories.length">
          · 分类:
          {{ advancedFilters.categories.map(getNoticeCategoryName).join('、') }}
        </span>
      </span>
    </AppBanner>

    <v-progress-linear
      v-if="(refreshing || backgroundRefreshing) && !initialLoading"
      indeterminate
      color="primary"
    />

    <!-- 初始加载骨架屏 -->
    <SkeletonLoader v-if="initialLoading" type="card" />

    <!-- 通知卡片网格 -->
    <div
      v-else
      ref="noticeGrid"
      class="notice-grid pa-4"
      @scroll="onScroll"
      @touchstart.passive="onTouchStart"
      @touchmove.passive="onTouchMove"
      @touchend="onTouchEnd"
      @touchcancel="onTouchEnd"
    >
      <div
        v-if="pullDistance > 0"
        class="pull-indicator"
        :style="{ height: `${pullDistance}px` }"
        :aria-label="pullReady ? '松开即可刷新' : '继续下拉以刷新'"
        role="status"
      >
        <v-icon color="primary" :class="{ 'pull-indicator__icon--ready': pullReady }">
          $refresh
        </v-icon>
      </div>

      <AppBanner
        v-if="cacheStatusMessage"
        type="info"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="status"
      >
        {{ cacheStatusMessage }}
      </AppBanner>

      <AppBanner
        v-if="requestError"
        type="error"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="alert"
      >
        {{ requestError }}
        <template #append>
          <v-btn variant="text" size="small" @click="retryRequest">重试</v-btn>
        </template>
      </AppBanner>

      <AppBanner
        v-if="invalidItemCount > 0 && !requestError"
        type="warning"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="status"
      >
        有 {{ invalidItemCount }} 条通知数据格式异常，已跳过；可刷新后重试。
      </AppBanner>

      <AppBanner
        v-if="scanPaused && !requestError"
        type="info"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="status"
      >
        当前筛选在本批 {{ PAGE_SIZE * MAX_PAGES_PER_BATCH }} 条通知中暂无匹配，可继续查找后续页面。
      </AppBanner>

      <div
        v-if="virtualEnabled"
        ref="virtualContainer"
        class="virtual-notice-list"
        :style="{ height: `${virtualGrid.totalSize.value}px` }"
        role="list"
        aria-label="通知列表"
      >
        <div
          v-for="virtualRow in virtualGrid.virtualRows.value"
          :key="String(virtualRow.key)"
          :data-index="virtualRow.index"
          :ref="virtualGrid.measureElement"
          class="virtual-notice-row"
          :style="{
            transform: `translateY(${virtualRow.start - virtualGrid.scrollMargin.value}px)`,
          }"
        >
          <div
            class="virtual-notice-row__grid"
            :style="{ gridTemplateColumns: `repeat(${virtualColumns}, minmax(0, 1fr))` }"
          >
            <div
              v-for="notice in virtualGrid.rows.value[virtualRow.index]"
              :key="notice.id"
              class="virtual-notice-cell d-flex"
              role="listitem"
            >
              <NoticeCard
                :notice="notice"
                :recommendation-reason="
                  showRecommendations ? recommendationResult?.reasons.get(notice.id) : undefined
                "
                :is-read="store.isRead(notice.id)"
                :show-read-action="false"
                :feedback-enabled="feedback.enabled"
                :interest="feedback.interests[notice.id] ?? null"
                @click="goToDetail"
                @star="handleStar"
                @interest="(_, value) => handleInterest(notice, value)"
              />
            </div>
          </div>
        </div>
      </div>
      <v-row v-else>
        <v-col
          v-for="notice in displayNotices"
          :key="notice.id"
          cols="12"
          :sm="isMobile ? 12 : 6"
          :md="isMobile ? 12 : 4"
          :lg="isMobile ? 12 : 3"
          class="notice-col d-flex"
        >
          <NoticeCard
            :notice="notice"
            :recommendation-reason="
              showRecommendations ? recommendationResult?.reasons.get(notice.id) : undefined
            "
            :is-read="store.isRead(notice.id)"
            :show-read-action="false"
            :feedback-enabled="feedback.enabled"
            :interest="feedback.interests[notice.id] ?? null"
            @click="goToDetail"
            @star="handleStar"
            @interest="(_, value) => handleInterest(notice, value)"
          />
        </v-col>
      </v-row>

      <!-- 加载状态 -->
      <v-card v-if="loading" flat class="text-center pa-8 bg-transparent">
        <v-progress-circular indeterminate color="primary" />
        <div class="text-body-small mt-2">加载中...</div>
      </v-card>

      <div v-else-if="!finished && !requestError" class="d-flex justify-center pa-4">
        <v-btn variant="tonal" color="primary" @click="loadMore">
          {{ scanPaused ? '继续查找' : '加载更多' }}
        </v-btn>
      </div>

      <AppBanner
        v-if="finished && displayNotices.length > 0 && !requestError"
        type="info"
        variant="tonal"
        density="compact"
        class="mx-4"
        icon="$checkCircleOutline"
      >
        没有更多通知了
      </AppBanner>

      <v-empty-state
        v-if="
          finished &&
          displayNotices.length === 0 &&
          !loading &&
          !requestError &&
          !scanPaused &&
          invalidItemCount === 0
        "
        icon="$inboxOutline"
        class="px-2 py-6"
      >
        <h2 class="text-title-large mb-2">暂无通知</h2>
        <p class="text-body-medium">
          {{ buildQueryContext().subscribedSources?.length ?? '全部' }} 个来源 ·
          {{ buildQueryContext().categories.length || '全部' }} 个分类 ·
          {{ store.blacklistKeywords.length }} 个屏蔽词
        </p>
        <p v-if="defaultFeed">已读通知默认隐藏；待分析通知仍可查看。</p>
        <v-btn
          v-if="!allSources || advancedFilters || searchQuery"
          variant="tonal"
          @click="selectFeed(true)"
          >清除筛选，查看全部来源</v-btn
        >
        <v-btn variant="text" @click="router.push('/user/subscription')">检查订阅与屏蔽</v-btn>
      </v-empty-state>
    </div>

    <RecommendationDismissalDialog ref="dismissalDialog" :user-id="recommendationUserId" />

    <!-- 高级搜索对话框 -->
    <AdvancedSearch
      v-if="showAdvancedSearch"
      :initial-filters="advancedFilters ?? undefined"
      :initial-keyword="searchQuery"
      @search="handleAdvancedSearch"
      @close="showAdvancedSearch = false"
    />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .home-page {
    height: calc(100vh - var(--v-layout-bottom, 0px));
    height: calc(100dvh - var(--v-layout-bottom, 0px));
    display: flex;
    flex-direction: column;
    background: rgb(var(--v-theme-background));
  }

  .virtual-notice-list {
    position: relative;
    width: 100%;
  }

  .virtual-notice-row {
    position: absolute;
    top: 0;
    left: 0;
    width: 100%;
    padding-bottom: 16px;
  }

  .virtual-notice-row__grid {
    display: grid;
    gap: 16px;
    align-items: stretch;
  }

  .virtual-notice-cell {
    min-width: 0;
  }

  .virtual-notice-cell > * {
    width: 100%;
  }

  .notice-grid {
    flex: 1;
    overflow-y: auto;
    overscroll-behavior-y: contain;
    scroll-padding-block: 12px;
  }

  .pull-indicator {
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: hidden;
  }

  .pull-indicator :deep(.v-icon) {
    transition: transform 0.2s ease;
  }

  .pull-indicator__icon--ready {
    transform: rotate(180deg);
  }

  @media (max-width: 359px) {
    .feed-header nav {
      column-gap: 0;
      justify-content: space-between;
    }
    .feed-header nav :deep(.v-btn:not(.v-btn--icon)) {
      min-width: 54px;
      padding-inline: 8px;
    }
  }
  .feed-header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 24px;
  }
  .feed-search {
    flex: 1;
    min-width: 0;
  }
  @media (max-width: 959px) {
    .feed-search,
    .feed-header nav {
      flex-basis: 100%;
    }
  }
}
</style>
