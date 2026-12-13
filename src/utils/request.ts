import axios from 'axios'
import type {
  CalendarListResponse,
  DeadlineListResponse,
  NoticeCategoryItem,
  NoticeCategoryKey,
  NoticeContentType,
  NoticeBatchResponse,
  NoticeItem,
  NoticeSort,
  SourceItem,
  StatsResponse,
} from '../types/notice'
import { useSnackbar } from '../composables/useSnackbar'
import {
  DataValidationError,
  assertDateOnly,
  assertNoticeId,
  parseCalendarListResponse,
  parseDeadlineListResponse,
  parseCategoryListResponse,
  parseNoticeBatchResponse,
  parseNoticeItem,
  parseNoticeListResponse,
  parseSourceListResponse,
  parseStatsResponse,
  isValidIsoTimestamp,
} from './validation'
import type { ValidatedNoticeListResponse } from './validation'
import { isNoticeCategoryKey, isNoticeContentType } from '../types/notice'
import { isValidApiBaseUrl } from './apiBaseUrl'

declare module 'axios' {
  interface AxiosRequestConfig {
    suppressGlobalError?: boolean
  }

  interface InternalAxiosRequestConfig {
    suppressGlobalError?: boolean
  }
}

const apiBaseUrl = import.meta.env.VITE_API_BASE_URL?.trim()
const mockRequested = import.meta.env.VITE_USE_MOCK === 'true'
const MAX_NOTICE_LIST_RESPONSE_BYTES = 16 * 1024 * 1024
const MAX_NOTICE_DETAIL_RESPONSE_BYTES = 8 * 1024 * 1024

export class ApiConfigurationError extends Error {
  constructor(message: string) {
    super(message)
    this.name = 'ApiConfigurationError'
  }
}

function shouldUseMock(): boolean {
  if (mockRequested) {
    if (import.meta.env.PROD) {
      throw new ApiConfigurationError('生产环境禁止使用模拟通知数据')
    }
    return true
  }

  if (!apiBaseUrl) {
    throw new ApiConfigurationError(
      '未配置通知 API 地址，请设置 VITE_API_BASE_URL；本地模拟数据需显式设置 VITE_USE_MOCK=true',
    )
  }

  const baseUrl = typeof window === 'undefined' ? 'http://localhost' : window.location.origin
  if (!isValidApiBaseUrl(apiBaseUrl, baseUrl)) {
    throw new ApiConfigurationError(
      'VITE_API_BASE_URL 必须是不含凭据、查询参数或片段的 HTTP(S) 地址或根相对路径',
    )
  }
  return false
}

const request = axios.create({
  adapter: 'fetch',
  baseURL: apiBaseUrl,
  timeout: 10000,
})

// 响应拦截器：统一错误处理
const snackbar = useSnackbar()
request.interceptors.response.use(
  (response) => response,
  (error) => {
    if (
      axios.isCancel(error) ||
      (axios.isAxiosError(error) && error.config?.suppressGlobalError === true)
    ) {
      return Promise.reject(error)
    }

    const message = axios.isAxiosError(error)
      ? error.code === 'ECONNABORTED'
        ? '请求超时，请稍后重试'
        : error.response?.status
          ? `通知服务请求失败（${error.response.status}）`
          : '无法连接通知服务，请检查网络'
      : '网络请求失败'
    console.error('[API Error]', message)
    snackbar.showError(message)
    return Promise.reject(error)
  },
)

export default request

interface SourceFilters {
  sources?: string[]
  sourceIds?: string[]
}

export interface FetchNoticesParams extends SourceFilters {
  keyword?: string
  source?: string
  sort?: NoticeSort
  snapshot?: string
  includeTotal?: boolean
  includeUnanalyzed?: boolean
  synonyms?: boolean
  includeSnippet?: boolean
  /** AI 分类 key；多项为 OR 语义。 */
  categories?: NoticeCategoryKey[]
  /** AI 内容类型，单选精确匹配。 */
  contentType?: NoticeContentType
  dateFrom?: string
  dateTo?: string
  /** Match notices whose publish date or deadline overlaps this date-only range. */
  rangeFrom?: string
  rangeTo?: string
  hasDeadline?: boolean
  /** ISO8601 增量查询：仅返回 first_seen >= since 的通知 */
  since?: string
  /** 列表轻量模式；省略 cleanContent 正文。 */
  light?: boolean
  /** 服务端排除的通知 ID，最多 500 项。 */
  excludeIds?: string[]
  /** 不透明光标；传入后服务端忽略 page。 */
  cursor?: string
  page?: number
  pageSize?: number
}

/** GET /notices/calendar 查询参数（month、week、day 三选一） */
export interface FetchCalendarParams extends SourceFilters {
  day?: string
  deadlineOnly?: boolean
  source?: string
  page?: number
  pageSize?: number
  cursor?: string
  /** 月份 YYYY-MM，如 2026-08 */
  month?: string
  /** 周 YYYY-Www，如 2026-W32 */
  week?: string
}

/** GET /notices/deadlines 查询参数。 */
export interface FetchDeadlinesParams extends SourceFilters {
  /** 从今天起未来 N 天，范围为 1 到 365。 */
  days?: number
  page?: number
  pageSize?: number
}

function validateOptionalText(value: unknown, name: string, maxLength = 200): string | undefined {
  if (value === undefined) return undefined
  if (typeof value !== 'string' || value.length === 0 || value.length > maxLength) {
    throw new DataValidationError(`${name} 必须是长度为 1 到 ${maxLength} 的字符串`)
  }
  return value
}

function validateOptionalIsoTime(value: unknown, name: string): string | undefined {
  if (value === undefined) return undefined
  if (!isValidIsoTimestamp(value)) {
    throw new DataValidationError(`${name} 必须是合法的 ISO8601 时间字符串`)
  }
  return value
}

function validateSources(params: SourceFilters): SourceFilters {
  const result: SourceFilters = {}
  for (const field of ['sources', 'sourceIds'] as const) {
    const values = params[field]
    if (values === undefined) continue
    if (!Array.isArray(values) || values.length === 0 || values.length > 2000) {
      throw new DataValidationError(`${field} 必须是 1 到 2000 项的字符串数组`)
    }
    for (const value of values) {
      if (typeof value !== 'string' || !value.trim() || value.length > 200) {
        throw new DataValidationError(`${field} 包含无效来源`)
      }
    }
    result[field] = [...new Set(values)]
  }
  return result
}

// 只合并下方显式注册的公共读取，不拦截共享 Axios 实例上的账号或写操作。
interface PendingRead {
  controller: AbortController
  promise: Promise<unknown>
  subscribers: number
}
const pendingReads = new Map<string, PendingRead>()

function publicRead(
  endpoint: string,
  params: unknown,
  signal: AbortSignal | undefined,
  start: (transport: AbortSignal) => Promise<unknown>,
): Promise<unknown> {
  if (signal?.aborted) return Promise.reject(new axios.CanceledError())
  const key = JSON.stringify([endpoint, params])
  let pending = pendingReads.get(key)
  if (!pending) {
    const controller = new AbortController()
    const promise = start(controller.signal).finally(() => {
      // 最后一位调用者取消后，同键重试可能已经启动。
      if (pendingReads.get(key)?.controller === controller) pendingReads.delete(key)
    })
    pending = { controller, promise, subscribers: 0 }
    pendingReads.set(key, pending)
  }
  const read = pending
  read.subscribers++
  if (!signal) return read.promise
  return new Promise((resolve, reject) => {
    const cancel = () => {
      reject(new axios.CanceledError())
      if (--read.subscribers === 0 && pendingReads.get(key) === read) {
        pendingReads.delete(key)
        read.controller.abort()
      }
    }
    signal.addEventListener('abort', cancel, { once: true })
    read.promise.then(resolve, reject).finally(() => signal.removeEventListener('abort', cancel))
  })
}

function waitForMockDelay(delay: number, signal?: AbortSignal): Promise<void> {
  if (signal?.aborted) {
    return Promise.reject(new DOMException('请求已取消', 'AbortError'))
  }

  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', handleAbort)
      resolve()
    }, delay)
    const handleAbort = () => {
      clearTimeout(timer)
      reject(new DOMException('请求已取消', 'AbortError'))
    }
    signal?.addEventListener('abort', handleAbort, { once: true })
  })
}

/** 获取通知列表 */
export async function fetchNotices(
  params: FetchNoticesParams = {},
  signal?: AbortSignal,
): Promise<ValidatedNoticeListResponse> {
  const useMock = shouldUseMock()
  const page = params.page ?? 1
  const pageSize = params.pageSize ?? 15
  if (!Number.isSafeInteger(page) || page < 1 || page > 2147483647) {
    throw new DataValidationError('page 必须是正整数')
  }
  if (!Number.isSafeInteger(pageSize) || pageSize < 1 || pageSize > 1000) {
    throw new DataValidationError('pageSize 必须是 1 到 1000 之间的整数')
  }
  const keyword = validateOptionalText(params.keyword, 'keyword', 512)
  const source = validateOptionalText(params.source, 'source')
  const { sort } = params
  if (sort !== undefined && sort !== 'latest' && sort !== 'relevance' && sort !== 'deadline') {
    throw new DataValidationError('sort 不是支持的排序方式')
  }
  if (params.categories !== undefined) {
    if (!Array.isArray(params.categories) || params.categories.length > 17) {
      throw new DataValidationError('categories 必须是至多 17 项的分类 key 数组')
    }
    params.categories.forEach((item, index) => {
      if (!isNoticeCategoryKey(item)) {
        throw new DataValidationError(`categories[${index}] 不是支持的分类 key`)
      }
    })
  }
  if (params.contentType !== undefined && !isNoticeContentType(params.contentType)) {
    throw new DataValidationError('contentType 不是支持的内容类型')
  }
  const dateFrom =
    params.dateFrom === undefined ? undefined : assertDateOnly(params.dateFrom, 'dateFrom')
  const dateTo = params.dateTo === undefined ? undefined : assertDateOnly(params.dateTo, 'dateTo')
  if (dateFrom && dateTo && dateFrom > dateTo) {
    throw new DataValidationError('dateFrom 不能晚于 dateTo')
  }
  const rangeFrom =
    params.rangeFrom === undefined ? undefined : assertDateOnly(params.rangeFrom, 'rangeFrom')
  const rangeTo =
    params.rangeTo === undefined ? undefined : assertDateOnly(params.rangeTo, 'rangeTo')
  if (rangeFrom && rangeTo && rangeFrom > rangeTo) {
    throw new DataValidationError('rangeFrom 不能晚于 rangeTo')
  }
  for (const field of [
    'hasDeadline',
    'light',
    'includeTotal',
    'includeSnippet',
    'includeUnanalyzed',
    'synonyms',
  ] as const) {
    if (params[field] !== undefined && typeof params[field] !== 'boolean') {
      throw new DataValidationError(`${field} 必须是布尔值`)
    }
  }
  const since = validateOptionalIsoTime(params.since, 'since')
  const snapshot = validateOptionalIsoTime(params.snapshot, 'snapshot')
  if (since && snapshot && Date.parse(since) > Date.parse(snapshot)) {
    throw new DataValidationError('since 不能晚于 snapshot')
  }
  let excludeIds: string[] | undefined
  if (params.excludeIds !== undefined) {
    if (!Array.isArray(params.excludeIds) || params.excludeIds.length > 500) {
      throw new DataValidationError('excludeIds 必须是至多 500 项的数组')
    }
    excludeIds = [
      ...new Set(
        params.excludeIds
          .filter((id) => id !== '')
          .map((id, index) => assertNoticeId(id, `excludeIds[${index}]`)),
      ),
    ]
  }
  const cursor = validateOptionalText(params.cursor, 'cursor', 4096)
  const validatedParams: FetchNoticesParams = {
    keyword,
    source,
    ...validateSources(params),
    sort,
    snapshot,
    includeTotal: params.includeTotal,
    includeUnanalyzed: params.includeUnanalyzed,
    includeSnippet: params.includeSnippet,
    synonyms: params.synonyms,
    categories: params.categories ? [...new Set(params.categories)] : undefined,
    contentType: params.contentType,
    dateFrom,
    dateTo,
    rangeFrom,
    rangeTo,
    hasDeadline: params.hasDeadline,
    since,
    light: params.light,
    excludeIds,
    cursor,
    page,
    pageSize,
  }
  // 校验后的对象按固定字段顺序构造；不直接使用调用方对象生成合并键。
  const data = await publicRead('/notices', validatedParams, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchNotices } = await import('../mock/notices')
      await waitForMockDelay(300 + Math.random() * 500, transport)
      return mockFetchNotices(validatedParams)
    }
    const config = {
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    }
    const query = { params: validatedParams, paramsSerializer: { indexes: false } }
    // 按 Axios 实际编码后的 URL 判断，中文、数组键和游标均计入长度。
    const longQuery = request.getUri({ url: '/notices', ...query }).length > 1800
    const response = longQuery
      ? await request.post<unknown>('/notices/search', validatedParams, config)
      : await request.get<unknown>('/notices', { ...config, ...query })
    return response.data
  })
  return parseNoticeListResponse(data, validatedParams.light)
}

/** 获取单条通知详情 */
export async function fetchNoticeById(id: string, signal?: AbortSignal): Promise<NoticeItem> {
  const useMock = shouldUseMock()
  const validatedId = assertNoticeId(id)
  const url = `/notices/${encodeURIComponent(validatedId)}`
  const data = await publicRead(url, undefined, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchNoticeById } = await import('../mock/notices')
      await waitForMockDelay(200 + Math.random() * 300, transport)
      const notice = mockFetchNoticeById(validatedId)
      if (!notice) throw new Error('通知不存在')
      return notice
    }
    const response = await request.get<unknown>(url, {
      maxContentLength: MAX_NOTICE_DETAIL_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseNoticeItem(data)
}

const MAX_BATCH_IDS = 500

/** 批量获取通知详情（POST /notices/batch），最多 500 个 ID。 */
export async function fetchNoticesByIds(
  ids: string[],
  signal?: AbortSignal,
  options: { light?: boolean } = {},
): Promise<NoticeBatchResponse> {
  const useMock = shouldUseMock()
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MAX_BATCH_IDS) {
    throw new DataValidationError(`ids 必须是 1 到 ${MAX_BATCH_IDS} 项的数组`)
  }
  const uniqueIds = [...new Set(ids.map((id) => assertNoticeId(id, 'ids 元素')))]
  if (options.light !== undefined && typeof options.light !== 'boolean') {
    throw new DataValidationError('light 必须是布尔值')
  }
  const light = options.light === true
  const body = light ? { ids: uniqueIds, light: true } : { ids: uniqueIds }
  const data = await publicRead('/notices/batch', body, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchNoticesByIds } = await import('../mock/notices')
      await waitForMockDelay(200 + Math.random() * 300, transport)
      return mockFetchNoticesByIds(uniqueIds, light)
    }
    const response = await request.post<unknown>('/notices/batch', body, {
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseNoticeBatchResponse(data, light)
}

/** 获取日历轻量视图（GET /notices/calendar）。 */
export async function fetchCalendarNotices(
  params: FetchCalendarParams = {},
  signal?: AbortSignal,
): Promise<CalendarListResponse> {
  const useMock = shouldUseMock()
  const month = validateOptionalText(params.month, 'month', 20)
  const week = validateOptionalText(params.week, 'week', 20)
  const day = validateOptionalText(params.day, 'day', 10)
  if ([month, week, day].filter(Boolean).length !== 1) {
    throw new DataValidationError('须指定 day，或在 month 与 week 中二选一，不能同时指定')
  }
  if (month && !/^\d{4}-(0[1-9]|1[0-2])$/.test(month)) {
    throw new DataValidationError('month 必须是 YYYY-MM 格式')
  }
  if (week && !/^\d{4}-W(0[1-9]|[1-4]\d|5[0-3])$/.test(week)) {
    throw new DataValidationError('week 必须是 YYYY-Www 格式')
  }
  if (day) assertDateOnly(day, 'day')
  const { deadlineOnly, page, pageSize } = params
  if (deadlineOnly !== undefined && typeof deadlineOnly !== 'boolean') {
    throw new DataValidationError('deadlineOnly 必须是布尔值')
  }
  if (page !== undefined && (!Number.isSafeInteger(page) || page < 1 || page > 2147483647)) {
    throw new DataValidationError('page 必须是正整数')
  }
  if (
    pageSize !== undefined &&
    (!Number.isSafeInteger(pageSize) || pageSize < 1 || pageSize > 500)
  ) {
    throw new DataValidationError('pageSize 必须是 1 到 500 之间的整数')
  }
  const query: FetchCalendarParams = {
    ...(month ? { month } : week ? { week } : { day }),
    ...validateSources(params),
    ...(params.source !== undefined && { source: validateOptionalText(params.source, 'source') }),
    ...(params.cursor !== undefined && {
      cursor: validateOptionalText(params.cursor, 'cursor', 4096),
    }),
    ...(deadlineOnly !== undefined && { deadlineOnly }),
    ...(page !== undefined && { page }),
    ...(pageSize !== undefined && { pageSize }),
  }
  const data = await publicRead('/notices/calendar', query, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchCalendarNotices } = await import('../mock/notices')
      await waitForMockDelay(200 + Math.random() * 300, transport)
      return mockFetchCalendarNotices(query)
    }
    const response = await request.get<unknown>('/notices/calendar', {
      params: query,
      paramsSerializer: { indexes: false },
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseCalendarListResponse(data)
}

/** 获取即将截止轻量列表（GET /notices/deadlines）。 */
export async function fetchDeadlineNotices(
  params: FetchDeadlinesParams = {},
  signal?: AbortSignal,
): Promise<DeadlineListResponse> {
  const useMock = shouldUseMock()
  const days = params.days ?? 7
  const page = params.page ?? 1
  const pageSize = params.pageSize ?? 50

  if (!Number.isSafeInteger(days) || days < 1 || days > 365) {
    throw new DataValidationError('days 必须是 1 到 365 之间的整数')
  }
  if (!Number.isSafeInteger(page) || page < 1 || page > 2147483647) {
    throw new DataValidationError('page 必须是正整数')
  }
  if (!Number.isSafeInteger(pageSize) || pageSize < 1 || pageSize > 500) {
    throw new DataValidationError('pageSize 必须是 1 到 500 之间的整数')
  }
  const query: FetchDeadlinesParams = { days, ...validateSources(params), page, pageSize }
  const data = await publicRead('/notices/deadlines', query, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchDeadlineNotices } = await import('../mock/notices')
      await waitForMockDelay(150 + Math.random() * 250, transport)
      return mockFetchDeadlineNotices(query)
    }
    const response = await request.get<unknown>('/notices/deadlines', {
      params: query,
      paramsSerializer: { indexes: false },
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseDeadlineListResponse(data)
}

/** 获取来源列表（GET /sources）。 */
export async function fetchSources(signal?: AbortSignal): Promise<SourceItem[]> {
  const useMock = shouldUseMock()
  const data = await publicRead('/sources', undefined, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchSources } = await import('../mock/notices')
      await waitForMockDelay(150 + Math.random() * 250, transport)
      return mockFetchSources()
    }
    const response = await request.get<unknown>('/sources', {
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseSourceListResponse(data)
}

/** 获取 AI 通知分类列表（GET /categories）。 */
export async function fetchCategories(signal?: AbortSignal): Promise<NoticeCategoryItem[]> {
  const useMock = shouldUseMock()
  const data = await publicRead('/categories', undefined, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchCategories } = await import('../mock/notices')
      await waitForMockDelay(150 + Math.random() * 250, transport)
      return mockFetchCategories()
    }
    const response = await request.get<unknown>('/categories', {
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseCategoryListResponse(data)
}

/** 获取聚合统计（GET /stats）。 */
export async function fetchStats(signal?: AbortSignal): Promise<StatsResponse> {
  const useMock = shouldUseMock()
  const data = await publicRead('/stats', undefined, signal, async (transport) => {
    if (import.meta.env.DEV && useMock) {
      const { mockFetchStats } = await import('../mock/notices')
      await waitForMockDelay(150 + Math.random() * 250, transport)
      return mockFetchStats()
    }
    const response = await request.get<unknown>('/stats', {
      maxContentLength: MAX_NOTICE_LIST_RESPONSE_BYTES,
      signal: transport,
      suppressGlobalError: true,
    })
    return response.data
  })
  return parseStatsResponse(data)
}
