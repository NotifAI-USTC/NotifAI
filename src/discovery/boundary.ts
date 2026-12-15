import axios from 'axios'
import { isValidApiBaseUrl } from '../utils/apiBaseUrl'
import { assertDateOnly, isValidIsoTimestamp } from '../utils/validation'

export class DiscoveryError extends Error {}

export function check(
  condition: unknown,
  message = '数据格式异常，请稍后重试。',
): asserts condition {
  if (!condition) throw new DiscoveryError(message)
}

export function record(value: unknown): Record<string, unknown> {
  check(value && typeof value === 'object' && !Array.isArray(value))
  return value as Record<string, unknown>
}

export function text(value: unknown, max = 200, empty = false): string {
  check(typeof value === 'string' && value.length <= max && (empty || value.trim()))
  return value
}

export function filterText(value: unknown, max: number) {
  const raw = text(value, max, true)
  check(
    !/\p{Cc}/u.test(raw) && !/calendar-feeds\/private\//i.test(raw),
    '请移除控制字符或私密链接。',
  )
  return raw.trim()
}

export function sourceId(value: unknown): string {
  check(
    typeof value === 'string' &&
      (/^[a-zA-Z0-9_][a-zA-Z0-9_-]{0,79}$/.test(value) ||
        /^partner:(official|api):[a-z][a-z0-9_-]{0,47}:[a-z][a-z0-9_-]{0,47}$/.test(value)),
  )
  return value
}

export function flag(value: unknown) {
  check(typeof value === 'boolean')
  return value
}

export function numberValue(value: unknown) {
  check(typeof value === 'number' && Number.isFinite(value))
  return value
}

export function integer(value: unknown, min = 0, max = Number.MAX_SAFE_INTEGER) {
  const n = numberValue(value)
  check(Number.isSafeInteger(n) && n >= min && n <= max)
  return n
}

export function day(value: unknown) {
  check(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value))
  return assertDateOnly(value)
}

export function timestamp(value: unknown) {
  check(isValidIsoTimestamp(value))
  return value
}

export function list<T>(
  value: unknown,
  max: number,
  parse: (v: unknown) => T,
  key?: (item: T) => string,
) {
  check(Array.isArray(value) && value.length <= max)
  const items = value.map((v) => parse(v))
  if (key) check(new Set(items.map(key)).size === items.length)
  return items
}

export function apiBase(privateRequest = false) {
  const raw = import.meta.env.VITE_API_BASE_URL?.trim()
  const { origin, protocol, hostname } = window.location
  check(isValidApiBaseUrl(raw, origin) && !/[?#\\]/.test(raw), '服务地址未配置或无效。')
  const url = new URL(raw, origin)
  if (privateRequest) {
    check(
      url.protocol === 'https:' ||
        (protocol === 'http:' &&
          url.hostname === hostname &&
          ['localhost', '127.0.0.1', '[::1]'].includes(hostname)),
      '私有日历需要安全连接。',
    )
  }
  return url.href.replace(/\/+$/, '')
}

export function accountId(value: unknown) {
  check(typeof value === 'string' && /^[a-f0-9]{32}$/.test(value))
  return value
}

// Isolated client: never send public searches with cookies, follow a redirect with
// the account header, or pass a raw Axios error/response to the global reporter.
const client = axios.create({
  adapter: 'fetch',
  timeout: 10000,
  validateStatus: () => true,
  fetchOptions: { redirect: 'error', cache: 'no-store', referrerPolicy: 'no-referrer' },
  maxContentLength: 4 * 1024 * 1024,
})

export async function request(
  path: string,
  signal: AbortSignal,
  options: {
    account?: string
    status?: 201 | 204
    method?: 'GET' | 'POST'
    data?: unknown
    params?: URLSearchParams
  } = {},
): Promise<unknown> {
  const { account, status = 200, data, params } = options
  const authenticated = account !== undefined
  const baseURL = apiBase(authenticated)
  const headers = authenticated ? { 'X-NotifAI-Account': accountId(account) } : undefined
  const response = await client
    .request<unknown>({
      baseURL,
      url: path,
      signal,
      params,
      headers,
      data,
      method: options.method ?? (status === 200 ? 'GET' : 'POST'),
      withCredentials: authenticated,
    })
    .catch(() => {
      throw new DiscoveryError('无法连接服务，请检查网络后重试。')
    })
  if (
    authenticated &&
    response.status === 409 &&
    response.data &&
    typeof response.data === 'object' &&
    'detail' in response.data &&
    response.data.detail === 'CALENDAR_FEED_LIMIT'
  ) {
    throw new DiscoveryError('已达到私有日历上限，请先撤销不再使用的日历。')
  }
  if (authenticated && (response.status === 401 || response.status === 409)) {
    throw new SessionError('账号会话已变更，请刷新页面。')
  }
  if (path.startsWith('/sources/issues')) {
    if (response.status === 429) throw new DiscoveryError('提交较多，请稍后再试。')
    if (response.status === 409) throw new DiscoveryError('记录已变化，请刷新后重试。')
    if (response.status === 422)
      throw new DiscoveryError('请检查公开链接格式，说明中不要填写链接。')
  }
  if (response.status === 422) throw new DiscoveryError('筛选条件不适用，请检查关键词和日期范围。')
  if (response.status === 404) throw new DiscoveryError('暂时找不到该记录或服务。')
  check(response.status === status, '服务暂不可用，请稍后重试。')
  return response.data
}

export class SessionError extends DiscoveryError {}

export function problem(error: unknown) {
  return error instanceof DiscoveryError ? error.message : '数据格式异常，请稍后重试。'
}
