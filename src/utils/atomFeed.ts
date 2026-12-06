import { isValidApiBaseUrl } from './apiBaseUrl'

const SOURCE_ID_PATTERN = /^[A-Za-z0-9_]+$/

/** 解析 Atom 订阅地址；无效配置或来源标识返回 null，调用方不渲染死链接。 */
export function resolveAtomFeedUrl(
  apiBaseUrl: unknown,
  origin: string,
  sourceId?: string,
): string | null {
  if (!isValidApiBaseUrl(apiBaseUrl, origin)) return null
  if (sourceId !== undefined && !SOURCE_ID_PATTERN.test(sourceId)) return null

  const base = apiBaseUrl.trim().replace(/\/+$/, '')
  const url = new URL(`${base}/atom.xml`, origin)
  if (sourceId !== undefined) url.searchParams.set('source', sourceId)
  return url.href
}

/** 当前构建的 Atom 订阅地址；模拟数据模式没有订阅端点。 */
export function getAtomFeedUrl(sourceId?: string): string | null {
  if (import.meta.env.VITE_USE_MOCK === 'true') return null
  const origin = typeof window === 'undefined' ? 'http://localhost' : window.location.origin
  return resolveAtomFeedUrl(import.meta.env.VITE_API_BASE_URL?.trim(), origin, sourceId)
}
