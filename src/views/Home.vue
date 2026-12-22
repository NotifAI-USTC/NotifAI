<script setup lang="ts">
import {
  computed,
  nextTick,
  onActivated,
  onBeforeUnmount,
  onDeactivated,
  onMounted,
  ref,
  shallowRef,
  watch,
} from 'vue'
import { onBeforeRouteLeave, useRouter } from 'vue-router'
import { mdiTuneVariant, mdiArrowUp } from '@mdi/js'
import HomeSearch from '../components/HomeSearch.vue'
import FeedControls from '../components/FeedControls.vue'
import HomeBrief from '../components/HomeBrief.vue'
import FeedStatus from '../components/FeedStatus.vue'
import { useHomeOption } from '../composables/useHomeOption'
import { useHomeDeadlines } from '../composables/useHomeDeadlines'
import { useAccountStore } from '../stores/account'
import {
  RECOMMENDATION_FEEDBACK_BATCH_SIZE,
  useRecommendationFeedbackStore,
} from '../stores/recommendationFeedback'
import { useUserSettingsStore } from '../stores/userSettings'
import { ApiConfigurationError, fetchNotices } from '../utils/request'
import type { FetchNoticesParams } from '../utils/request'
import type {
  NoticeCategoryKey,
  NoticeContentType,
  NoticeItem,
  NoticePaginationMode,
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
import { useCampusPreferences } from '../composables/useCampusPreferences'
import HomeActivityPreview from '../components/HomeActivityPreview.vue'
import { beijingMinute } from '../schedule/api'
import { features } from '../schedule/features'
import { isIntentQuery, isPersonalQuery } from '../discovery/intent'
import { recordSearchHistory } from '../utils/searchHistory'
import { loadBatchNotices } from '../composables/useBatchNoticeLoader'
import { orderFeed } from '../utils/feedOrder'
import { useVirtualGrid, VIRTUAL_GRID_MIN_ITEMS } from '../composables/useVirtualGrid'
import { comparePublishDate, formatLocalTimestamp, shiftLocalDays } from '../utils/date'
import { comparePoints, deadlinePoints } from '../utils/deadlines'
import { readNoticeFeedCache, writeNoticeFeedCache } from '../utils/noticeFeedCache'
import AppBanner from '../components/AppBanner.vue'

const PAGE_SIZE = 15
const MAX_PAGES_PER_BATCH = 5
const PULL_THRESHOLD = 72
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
  onlyStarredSources?: string[]
  updatedOnly?: boolean
  dueBy?: string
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
const { width } = useWindowSize()
const { starredSources, toggleSource, error: preferenceError } = useCampusPreferences()
const sourceStars = computed(() => new Set(starredSources.value))
const now = ref(beijingMinute())
const day = computed(() => now.value.slice(0, 10))
const searchForm = ref<InstanceType<typeof HomeSearch>>()
const board = ref<HTMLElement | null>(null)
const awayFromTop = ref(false)
const previewRevision = ref(0)
const compact = useHomeOption('compact')
const starredOnly = ref(false)
const updatedOnly = ref(false)
const upcomingOnly = ref(false)
const unread = ref<boolean | null>(null)
const draft = ref('')
const lastFilters = ref<SearchFilters | null>(null)
const intro = ref<HTMLElement | null>(null)
let introObserver: ResizeObserver | undefined
let clock: number | undefined
let returnControl: HTMLElement | null = null
const allSources = ref(false)
const restoredPins = ref<NoticeItem[]>([])
let returnFocusId: string | null = null

const notices = shallowRef<NoticeItem[]>([])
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
  () =>
    !allSources.value &&
    !searchQuery.value.trim() &&
    !advancedFilters.value &&
    !starredOnly.value &&
    !updatedOnly.value &&
    !upcomingOnly.value &&
    unread.value === null,
)
const unreadOnly = computed(
  () => defaultFeed.value || unread.value === true || advancedFilters.value?.isRead === 'no',
)
const hasExtraFilters = computed(
  () => starredOnly.value || updatedOnly.value || upcomingOnly.value || unread.value !== null,
)
const scopeDescription = computed(() => {
  if (allSources.value || advancedFilters.value?.allSources) return '全校公开信息'
  const sources =
    store.subscriptionMode === 'custom' && store.subscribedDepts.length
      ? `已关注的 ${store.effectiveSubscribedDepts.length} 个来源`
      : '全校公开信息'
  return store.categoryMode === 'custom' && !advancedFilters.value
    ? `${sources} · ${store.subscribedCategories.map(getNoticeCategoryName).join('、')}`
    : sources
})
const readIds = computed(() => new Set(store.readIds))
// 当前卡片保留到下次刷新，便于从详情返回或直接撤销反馈。
const retainedFeedIds = ref(new Set<string>())

function staysInDefaultFeed({ id, activityPreview }: NoticeItem): boolean {
  if (features.events && activityPreview) return false
  return (
    retainedFeedIds.value.has(id) ||
    (!readIds.value.has(id) && feedback.interests[id] !== 'not_interested')
  )
}

let loadedQueryKey = ''
let pullStartY: number | null = null
let searchTimer: ReturnType<typeof setTimeout> | null = null
let requestController: AbortController | null = null
let feedbackLoadController: AbortController | undefined
let loadSequence = 0
let refreshingQueryKey: string | null = null
let savedScrollTop = 0
let pageActive = true

const {
  visibleUrgentDeadlines,
  deadlineLoading,
  moreDeadlines,
  deadlineError,
  loadUrgentDeadlines,
  resetDeadlines,
} = useHomeDeadlines()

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
    isRead: unread.value === null ? (filters?.isRead ?? 'any') : unread.value ? 'no' : 'any',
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
    onlyStarredSources: starredOnly.value ? starredSources.value : undefined,
    updatedOnly: updatedOnly.value || undefined,
    dueBy: upcomingOnly.value ? shiftLocalDays(day.value, 6)! : undefined,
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
    hasDeadline: context.dueBy ? true : context.hasDeadline,
    rangeFrom: context.dueBy ? day.value : undefined,
    rangeTo: context.dueBy,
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
  if (context.onlyStarredSources && !sourceStars.value.has(notice.sourceId ?? '')) return false
  if (context.updatedOnly && (notice.revision ?? 0) < 2) return false
  if (
    context.dueBy &&
    !deadlinePoints(notice).some(
      (point) =>
        point.occurrenceId &&
        point.date <= context.dueBy! &&
        (point.date > day.value ||
          (point.date === day.value &&
            (point.time ? point.time > now.value.slice(11) : !point.before))),
    )
  )
    return false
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

function hasLocalFilters(context: QueryContext): boolean {
  return (
    context.isRead !== 'any' ||
    context.isStarred !== 'any' ||
    context.tags.length > 0 ||
    !!context.onlyStarredSources ||
    !!context.updatedOnly ||
    !!context.dueBy ||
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
  if (context.subscribedSources?.length === 0 || context.onlyStarredSources?.length === 0) {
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

function returnToSearch() {
  if (noticeGrid.value) noticeGrid.value.scrollTop = 0
  searchForm.value?.focus()
}

function searchShortcut(event: KeyboardEvent) {
  if (
    !pageActive ||
    event.defaultPrevented ||
    event.isComposing ||
    event.repeat ||
    event.key.toLowerCase() !== 'k' ||
    !(event.ctrlKey || event.metaKey) ||
    event.altKey ||
    event.shiftKey ||
    document.querySelector('[role="dialog"][aria-modal="true"]')
  )
    return
  event.preventDefault()
  returnToSearch()
}

function onSearch(value: string): void {
  if (searchTimer) clearTimeout(searchTimer)
  draft.value = value
  if (!value.trim()) keywordSearch()
  else if (!isPersonalQuery(value)) searchTimer = setTimeout(keywordSearch, 300)
}

function keywordSearch() {
  if (searchTimer) clearTimeout(searchTimer)
  if (searchQuery.value !== draft.value.trim() && noticeGrid.value) noticeGrid.value.scrollTop = 0
  searchQuery.value = draft.value.trim()
  if (advancedFilters.value) advancedFilters.value.keyword = searchQuery.value
  void refresh()
}

function openPrivateSearch(value: string) {
  if (searchTimer) clearTimeout(searchTimer)
  draft.value = searchQuery.value
  void router.push({
    path: '/favorites',
    query: { scope: 'personal', q: value.trim() || undefined },
  })
}

function submitSearch(value = draft.value, exact = false): void {
  if (searchTimer) clearTimeout(searchTimer)
  draft.value = value.trim()
  if (isPersonalQuery(draft.value)) return openPrivateSearch(draft.value)
  if (draft.value) recordSearchHistory(draft.value)
  if (!exact && features.search && draft.value.length <= 160 && isIntentQuery(draft.value)) {
    void router.push({ path: '/discover', query: { mode: 'search', q: draft.value } })
  } else keywordSearch()
}

function handleAdvancedSearch(filters: SearchFilters): void {
  if (isPersonalQuery(filters.keyword)) {
    showAdvancedSearch.value = false
    openPrivateSearch(filters.keyword)
    return
  }
  lastFilters.value = { ...filters }
  advancedFilters.value = filters
  unread.value = null
  if (filters.hasDeadline === 'no') upcomingOnly.value = false
  showAdvancedSearch.value = false
  submitSearch(filters.keyword, true)
}

function clearAdvancedSearch(): void {
  advancedFilters.value = null
  onSearch('')
}

function selectFeed(all: boolean): void {
  allSources.value = all
  if (noticeGrid.value) noticeGrid.value.scrollTop = 0
  unread.value = null
  updatedOnly.value = starredOnly.value = upcomingOnly.value = false
  clearAdvancedSearch()
}

const quickFilters = { starredOnly, updatedOnly, upcomingOnly }
function toggleQuickFilter(key: keyof typeof quickFilters) {
  const filter = quickFilters[key]
  filter.value = !filter.value
  void refresh()
}

function toggleUnread() {
  if (advancedFilters.value) advancedFilters.value.isRead = unreadOnly.value ? 'any' : 'no'
  else if (
    unread.value === false &&
    !allSources.value &&
    !searchQuery.value &&
    !updatedOnly.value &&
    !starredOnly.value &&
    !upcomingOnly.value
  )
    unread.value = null
  else unread.value = !unreadOnly.value
  void refresh()
}

function refreshHome() {
  void refresh()
  void loadUrgentDeadlines()
  previewRevision.value++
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
  if (!el) return
  awayFromTop.value = el.scrollTop > 480
  if (loading.value || finished.value || requestError.value) return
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
    refreshHome()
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

  const stars = sourceStars.value
  const starRank = (a: NoticeItem, b: NoticeItem) =>
    Number(stars.has(b.sourceId ?? '')) - Number(stars.has(a.sourceId ?? ''))
  if (advancedFilters.value?.sort !== 'deadline') {
    if (advancedFilters.value?.sort === 'relevance' || searchQuery.value.trim())
      return visibleNotices
    const following = allSources.value ? new Set(store.effectiveSubscribedDepts) : null
    if (!stars.size && !following?.size) return visibleNotices
    return visibleNotices.sort(
      (a, b) =>
        Number(following?.has(normalizeNoticeSource(b.source)) ?? false) -
          Number(following?.has(normalizeNoticeSource(a.source)) ?? false) ||
        comparePublishDate(a.publishDate, b.publishDate, 'desc') ||
        starRank(a, b),
    )
  }
  return visibleNotices
    .map((notice) => ({
      notice,
      next: deadlinePoints(notice).find(
        (point) =>
          point.date > day.value ||
          (point.date === day.value &&
            (point.time ? point.time > now.value.slice(11) : !point.before)),
      ),
    }))
    .sort((a, b) =>
      a.next && b.next
        ? a.next.date.localeCompare(b.next.date) ||
          starRank(a.notice, b.notice) ||
          comparePoints(a.next, b.next)
        : Number(!!b.next) - Number(!!a.next),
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

const virtualColumns = computed(() => {
  if (compact.value) return 1
  if (width.value >= 1080 && !defaultFeed.value) return 3
  if (width.value >= 720) return 2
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
    lastFilters.value = null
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

// 监听订阅内容的快照而非数组引用：store.applySettings 在每次持久化时都会重建
// subscribedDepts / blacklistKeywords 的数组引用（内容相同），若直接监听引用，
// 收藏/置顶/加标签等无关操作也会触发 refresh 导致首页重新加载。
watch(
  () =>
    JSON.stringify([
      store.accountId,
      store.subscriptionMode,
      store.effectiveSubscribedDepts,
      store.effectiveSubscribedSourceIds,
    ]),
  () => {
    resetDeadlines()
    void refresh()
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

watch(day, () => {
  if (upcomingOnly.value) void refresh()
  void loadUrgentDeadlines()
})
watch(starredSources, () => {
  if (starredOnly.value) void refresh()
})

function tick() {
  window.clearTimeout(clock)
  now.value = beijingMinute()
  clock = window.setTimeout(tick, 60000 - (Date.now() % 60000))
}

onBeforeRouteLeave(() => {
  savedScrollTop = noticeGrid.value?.scrollTop ?? 0
  returnControl =
    document.activeElement instanceof HTMLElement &&
    noticeGrid.value?.contains(document.activeElement)
      ? document.activeElement
      : null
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
  virtualGrid.updateScrollMargin()
  if (!returnFocusId && returnControl?.isConnected) returnControl.focus({ preventScroll: true })
  returnControl = null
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
  tick()
  window.addEventListener('focus', tick)
  window.addEventListener('keydown', searchShortcut)
  document.addEventListener('visibilitychange', tick)
  if (intro.value && typeof ResizeObserver !== 'undefined') {
    introObserver = new ResizeObserver(() => {
      if (pageActive) virtualGrid.updateScrollMargin()
    })
    introObserver.observe(intro.value)
    if (board.value) introObserver.observe(board.value)
  }
  initialLoading.value = true
  void loadInitial({ allowCache: true })
  void loadUrgentDeadlines()
})

onBeforeUnmount(() => {
  stopFeedbackLoads()
  loadSequence += 1
  requestController?.abort()
  introObserver?.disconnect()
  window.clearTimeout(clock)
  window.removeEventListener('focus', tick)
  window.removeEventListener('keydown', searchShortcut)
  document.removeEventListener('visibilitychange', tick)
  if (searchTimer) clearTimeout(searchTimer)
})
</script>

<template>
  <div class="home-page">
    <div
      ref="noticeGrid"
      class="notice-grid"
      @scroll="onScroll"
      @touchstart.passive="onTouchStart"
      @touchmove.passive="onTouchMove"
      @touchend="onTouchEnd"
      @touchcancel="onTouchEnd"
    >
      <div ref="board">
        <div
          v-if="pullDistance > 0"
          class="pull-indicator"
          :style="{ height: `${pullDistance}px` }"
          :aria-label="pullReady ? '松开即可刷新' : '继续下拉以刷新'"
          role="status"
        >
          <v-icon color="primary" :class="{ 'pull-indicator__icon--ready': pullReady }"
            >$refresh</v-icon
          >
        </div>
        <HomeSearch
          ref="searchForm"
          :day="day"
          :draft="draft"
          :last-filters="lastFilters"
          :searching="!!searchQuery || !!advancedFilters"
          @input="onSearch"
          @submit="submitSearch"
          @advanced="handleAdvancedSearch"
          @private="openPrivateSearch"
        />
        <div v-show="defaultFeed"><slot name="onboarding" /></div>
      </div>
      <div class="dashboard" :class="{ 'with-brief': defaultFeed }">
        <aside v-show="defaultFeed" class="day-column" aria-label="我的校园简报">
          <DdlNoticeBar
            :notices="visibleUrgentDeadlines"
            :now="now"
            :loading="deadlineLoading"
            :partial="moreDeadlines"
            :error="deadlineError"
            @more="loadUrgentDeadlines(true)"
            @retry="loadUrgentDeadlines()"
          />
          <HomeBrief
            :day="day"
            :notices="filteredNotices"
            :loading="initialLoading"
            :error="requestError"
            :cached="!!cacheStatusMessage"
          >
            <HomeActivityPreview
              v-if="features.events"
              v-show="defaultFeed"
              :day="day"
              :refresh="previewRevision"
              :blocked="store.blacklistKeywords"
            />
          </HomeBrief>
        </aside>
        <section class="board-stream" aria-label="通知信息流">
          <div ref="intro">
            <div
              class="feed-context d-flex align-center flex-wrap justify-space-between text-body-small text-on-surface-variant"
            >
              <div class="scope-info d-flex flex-wrap align-center ga-1">
                <h2>{{ searchQuery || advancedFilters ? '搜索结果' : '校园通知' }}</h2>
                <span>{{ scopeDescription }}</span>
                <span v-if="store.blacklistKeywords.length"
                  >· 已应用 {{ store.blacklistKeywords.length }} 个屏蔽词</span
                >
                <v-btn
                  variant="text"
                  to="/user/subscription"
                  :prepend-icon="mdiTuneVariant"
                  min-height="44"
                  size="small"
                  class="px-2"
                  >学院与屏蔽词</v-btn
                >
              </div>
            </div>
            <FeedControls
              v-model:compact="compact"
              :all="allSources || !!advancedFilters?.allSources"
              :filters="advancedFilters"
              :unread="unreadOnly"
              :active="{ starredOnly, updatedOnly, upcomingOnly }"
              :can-clear="!!(hasExtraFilters || searchQuery || advancedFilters)"
              :dialog-open="showAdvancedSearch"
              :busy="refreshing || backgroundRefreshing"
              :initial="initialLoading"
              @source="selectFeed"
              @unread="toggleUnread"
              @filter="toggleQuickFilter"
              @clear="selectFeed(allSources)"
              @advanced="showAdvancedSearch = true"
              @refresh="refreshHome"
            />
            <p v-if="preferenceError" role="alert">{{ preferenceError }}</p>
            <p
              v-if="searchQuery && !advancedFilters"
              class="text-body-medium mb-2 feed-term"
              role="status"
            >
              关键词：{{ searchQuery }}
            </p>
            <!-- 高级搜索提示 -->
            <AppBanner
              v-if="advancedFilters"
              type="info"
              variant="tonal"
              density="compact"
              class="mb-3 feed-term"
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

            <FeedStatus
              v-if="requestError"
              kind="error"
              :text="requestError"
              @retry="retryRequest"
            />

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
              最近 {{ PAGE_SIZE * MAX_PAGES_PER_BATCH }} 条通知里没有符合条件的。
            </AppBanner>
          </div>
          <SkeletonLoader v-if="initialLoading" type="card" />
          <div
            v-else-if="virtualEnabled"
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
                    :compact="compact"
                    :query="searchQuery"
                    :now="notice.deadlineOccurrences?.length ? now : day"
                    :source-starred="sourceStars.has(notice.sourceId ?? '')"
                    @source-star="toggleSource"
                    :is-read="readIds.has(notice.id)"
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
          <div
            v-else
            class="feed-cards"
            :style="{ gridTemplateColumns: `repeat(${virtualColumns}, minmax(0, 1fr))` }"
          >
            <div v-for="notice in displayNotices" :key="notice.id" class="notice-col d-flex">
              <NoticeCard
                :notice="notice"
                :compact="compact"
                :query="searchQuery"
                :now="notice.deadlineOccurrences?.length ? now : day"
                :source-starred="sourceStars.has(notice.sourceId ?? '')"
                @source-star="toggleSource"
                :is-read="readIds.has(notice.id)"
                :show-read-action="false"
                :feedback-enabled="feedback.enabled"
                :interest="feedback.interests[notice.id] ?? null"
                @click="goToDetail"
                @star="handleStar"
                @interest="(_, value) => handleInterest(notice, value)"
              />
            </div>
          </div>

          <!-- 加载状态 -->
          <FeedStatus v-if="loading && !initialLoading" kind="loading" text="正在加载通知" />

          <div
            v-else-if="!initialLoading && !finished && !requestError"
            class="d-flex justify-center pa-4"
          >
            <v-btn variant="tonal" color="primary" @click="loadMore">
              {{ scanPaused ? '继续查找' : '加载更多' }}
            </v-btn>
          </div>

          <p
            v-if="finished && displayNotices.length > 0 && !requestError"
            class="text-body-small text-on-surface-variant text-center py-4"
            role="status"
          >
            没有更多通知
          </p>

          <FeedStatus
            kind="empty"
            text="没有符合条件的通知"
            v-if="
              finished &&
              displayNotices.length === 0 &&
              !loading &&
              !requestError &&
              !scanPaused &&
              invalidItemCount === 0
            "
          >
            <p v-if="starredOnly && !starredSources.length" class="text-body-medium">
              还没有星标来源，点击通知来源旁的星标即可添加。
            </p>
            <p v-else class="text-body-medium">
              当前范围：{{ buildQueryContext().subscribedSources?.length ?? '全部' }} 个来源 ·
              {{ buildQueryContext().categories.length || '全部' }} 个分类 ·
              {{ store.blacklistKeywords.length }} 个屏蔽词
            </p>
            <p v-if="defaultFeed" class="text-body-small text-on-surface-variant">
              已读通知默认隐藏。
            </p>
            <v-btn
              v-if="hasExtraFilters || advancedFilters || searchQuery"
              variant="tonal"
              @click="selectFeed(allSources)"
              >取消筛选</v-btn
            >
            <v-btn
              v-if="!allSources || advancedFilters || searchQuery"
              variant="tonal"
              @click="selectFeed(true)"
              >清除筛选，查看全部来源</v-btn
            >
            <v-btn variant="text" @click="router.push('/user/subscription')">检查订阅与屏蔽</v-btn>
          </FeedStatus>
        </section>
      </div>
    </div>

    <v-btn
      v-if="awayFromTop"
      class="top-search"
      :icon="mdiArrowUp"
      aria-label="回到顶部搜索"
      color="primary"
      size="44"
      @click="returnToSearch"
    />
    <RecommendationDismissalDialog ref="dismissalDialog" :user-id="recommendationUserId" />

    <!-- 高级搜索对话框 -->
    <AdvancedSearch
      v-if="showAdvancedSearch"
      :initial-filters="advancedFilters ? { ...advancedFilters, keyword: draft } : undefined"
      :initial-keyword="draft"
      @search="handleAdvancedSearch"
      @close="showAdvancedSearch = false"
    />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .home-page {
    position: relative;
    height: calc(100vh - var(--v-layout-top, 0px) - var(--v-layout-bottom, 0px));
    height: calc(100dvh - var(--v-layout-top, 0px) - var(--v-layout-bottom, 0px));
    display: flex;
    flex-direction: column;
    background: rgb(var(--v-theme-background));
  }

  .dashboard {display:grid;grid-template-columns: minmax(0,1fr);gap:14px;align-items:start}
  .day-column, .board-stream {min-width:0;}
  .board-stream {container:stream / inline-size}
  @media (min-width:1080px) {
    .dashboard.with-brief {grid-template-columns:minmax(0,1fr) clamp(312px,26vw,354px);gap:22px}
    .with-brief .day-column {grid-area:1/2; padding-top:8px}
    .with-brief .board-stream {grid-area:1/1}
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

  .feed-cards,
  .virtual-notice-row__grid {
    display: grid;
    gap: 16px;
    align-items: stretch;
  }

  .notice-col,
  .virtual-notice-cell {
    min-width: 0;
  }

  .virtual-notice-cell > * {
    width: 100%;
  }

  .notice-grid {
    flex: 1;
    padding-inline: max(
      var(--page-gutter),
      calc((100% - var(--page-width)) / 2 + var(--page-gutter))
    );
    padding-block: clamp(12px, 2vw, 24px) 64px;
    overflow-y: auto;
    overscroll-behavior-y: contain;
    scroll-padding-block: 12px;
    container-type: inline-size;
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

  .feed-context {
    padding-block: 8px;
    gap: 0 12px;
  }
  .scope-info h2 {
    font-size: 1.25rem;
    margin-inline-end: 10px;
    color: rgb(var(--v-theme-on-surface));
  }
  .scope-info > span {
    font-size: 0.85rem;
  }
  .feed-context .scope-info :deep(.v-btn) {
    height: auto;
    white-space: normal;
  }
  .feed-term,
  .feed-context {
    overflow-wrap: anywhere;
  }
  .top-search {
    position: absolute;
    inset-inline-end: 18px;
    bottom: 12px;
    z-index: 2;
  }
  @container (max-width: 44rem) {
    .scope-info h2 {
      margin-inline-end: 4px;
      font-size: 1.1rem;
    }
  }
}
</style>
