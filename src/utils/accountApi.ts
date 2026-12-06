import axios, { type AxiosInstance, type AxiosRequestConfig, type AxiosResponse } from 'axios'
import { isRecord } from '../stores/settingsPersistence'
import type { NoticeCategoryKey, NoticeItem } from '../types/notice'
import { isValidApiBaseUrl } from './apiBaseUrl'
import { parseCloudSettings, type CloudSettings } from './cloudSettings'
import { parseNoticeItem } from './validation'

export interface AccountUser {
  id: string
  username: string | null
  displayName: string
}

export interface CloudSnapshot {
  schemaVersion: 1
  revision: number
  settings: CloudSettings | null
}

export interface RecommendationSettings {
  available: boolean
  enabled: boolean
}

export interface Recommendations {
  source: 'gorse' | 'fallback' | null
  items: NoticeItem[]
}

export type RecommendationInterest = 'interested' | 'not_interested' | null

export interface RecommendationDismissalReasons {
  source?: boolean
  categories?: NoticeCategoryKey[]
  keyword?: string
  other?: boolean
}

interface RecommendationFeedback {
  enabled: boolean
  interest: RecommendationInterest
}

export interface RecommendationFeedbackQuery {
  enabled: boolean
  items: Record<string, NonNullable<RecommendationInterest>>
}

const ERRORS = {
  ORIGIN_NOT_ALLOWED: 403,
  ACCOUNTS_DISABLED: 404,
  AUTH_REQUIRED: 401,
  INVALID_CREDENTIALS: 401,
  LOGIN_RATE_LIMITED: 429,
  ACCOUNT_CHANGED: 409,
  SSO_PROVIDER_UNAVAILABLE: 404,
  SSO_SIGNUP_REQUIRED: 401,
  SSO_ALREADY_REGISTERED: 409,
  REVISION_EXHAUSTED: 409,
  REVISION_CONFLICT: 412,
  BODY_TOO_LARGE: 413,
  INVALID_INPUT: 422,
  ACCOUNT_STORAGE_UNAVAILABLE: 503,
  RECOMMENDATIONS_UNAVAILABLE: 503,
  RECOMMENDATIONS_DISABLED: 403,
} as const

type AccountApiCode = keyof typeof ERRORS | 'INVALID_RESPONSE' | 'NETWORK' | 'CONFIGURATION'

export class AccountApiError extends Error {
  readonly code: AccountApiCode

  constructor(code: AccountApiCode) {
    super(code)
    this.name = 'AccountApiError'
    this.code = code
  }
}

let client: AxiosInstance | undefined

function accountClient(): AxiosInstance {
  if (client) return client
  const raw = import.meta.env.VITE_API_BASE_URL
  const { origin, hostname, protocol } = window.location
  if (!isValidApiBaseUrl(raw, origin) || /[?#\\]/.test(raw)) {
    throw new AccountApiError('CONFIGURATION')
  }
  const url = new URL(raw.trim(), origin)
  if (
    url.protocol !== 'https:' &&
    !(protocol === 'http:' && url.hostname === hostname &&
      (hostname === 'localhost' || hostname === '127.0.0.1' || hostname === '[::1]'))
  ) {
    throw new AccountApiError('CONFIGURATION')
  }
  client = axios.create({
    baseURL: url.href.replace(/\/+$/, ''),
    withCredentials: true,
    timeout: 3000,
    validateStatus: () => true,
  })
  return client
}

async function send(
  config: AxiosRequestConfig,
  status: number,
  allowNotFound = false,
): Promise<AxiosResponse<unknown>> {
  const connection = accountClient()
  let response: AxiosResponse<unknown>
  try {
    response = await connection.request(config)
  } catch {
    // Never surface an AxiosError, whose request config may contain a password.
    throw new AccountApiError('NETWORK')
  }
  if (response.status === status || (allowNotFound && response.status === 404)) return response
  const code = isRecord(response.data) ? response.data.detail : undefined
  if (typeof code === 'string' && Object.hasOwn(ERRORS, code)) {
    const known = code as keyof typeof ERRORS
    if (response.status === ERRORS[known]) throw new AccountApiError(known)
  }
  throw new AccountApiError('INVALID_RESPONSE')
}

export function normalizeDisplayName(value: string): string | null {
  const trimmed = value.trim()
  if (!trimmed) return null
  let length = 0
  for (const character of trimmed) {
    const point = character.codePointAt(0)!
    if (
      ++length > 32 || point <= 0x1f || (point >= 0x7f && point <= 0x9f) ||
      point === 0x061c || (point >= 0x200e && point <= 0x200f) ||
      (point >= 0x2028 && point <= 0x202e) || (point >= 0x2066 && point <= 0x2069) ||
      (point >= 0xd800 && point <= 0xdfff)
    ) return null
  }
  return trimmed
}

function parseUser(value: unknown): AccountUser {
  if (
    !isRecord(value) ||
    typeof value.id !== 'string' ||
    value.id.length !== 32 ||
    !/^[a-f0-9]{32}$/.test(value.id) ||
    (value.username !== null && (
      typeof value.username !== 'string' ||
      value.username.trim() !== value.username ||
      !/^[a-z0-9][a-z0-9_.-]{2,31}$/.test(value.username)
    )) ||
    typeof value.displayName !== 'string' ||
    normalizeDisplayName(value.displayName) !== value.displayName
  ) {
    throw new AccountApiError('INVALID_RESPONSE')
  }
  return { id: value.id, username: value.username, displayName: value.displayName }
}

function parseSnapshot(response: AxiosResponse<unknown>): CloudSnapshot {
  const value = response.data
  if (
    !isRecord(value) ||
    Object.keys(value).length !== 3 ||
    value.schemaVersion !== 1 ||
    typeof value.revision !== 'number' ||
    !Number.isSafeInteger(value.revision) ||
    value.revision < 0 ||
    response.headers.etag !== `"${value.revision}"` ||
    (value.revision === 0) !== (value.settings === null)
  ) {
    throw new AccountApiError('INVALID_RESPONSE')
  }
  try {
    return {
      schemaVersion: 1,
      revision: value.revision,
      settings: value.settings === null ? null : parseCloudSettings(value.settings),
    }
  } catch {
    throw new AccountApiError('INVALID_RESPONSE')
  }
}

export async function getCapabilities(signal?: AbortSignal): Promise<{ password: true; ssoProviders: string[] }> {
  const { data } = await send({ url: '/auth/capabilities', signal }, 200)
  if (
    !isRecord(data) || Object.keys(data).length !== 2 || data.password !== true ||
    !Array.isArray(data.ssoProviders) ||
    !data.ssoProviders.every((provider: unknown) => typeof provider === 'string')
  ) {
    throw new AccountApiError('INVALID_RESPONSE')
  }
  return { password: true, ssoProviders: data.ssoProviders }
}

export function getOidcStartUrl(): string {
  return accountClient().getUri({ url: '/auth/sso/oidc/start' })
}

export async function getOidcSignup(signal?: AbortSignal): Promise<{ formId: string }> {
  const { data } = await send({ url: '/auth/sso/oidc/signup', signal }, 200)
  if (
    !isRecord(data) || Object.keys(data).length !== 1 ||
    typeof data.formId !== 'string' || data.formId.length !== 32 ||
    !/^[a-f0-9]{32}$/.test(data.formId)
  ) {
    throw new AccountApiError('INVALID_RESPONSE')
  }
  return { formId: data.formId }
}

export async function completeOidcSignup(
  formId: string, nickname: string, signal?: AbortSignal,
): Promise<AccountUser> {
  const { data } = await send({
    method: 'POST', url: '/auth/sso/oidc/signup', data: { formId, nickname }, signal,
  }, 201)
  return parseUser(data)
}

export async function getSession(signal?: AbortSignal): Promise<AccountUser | null> {
  try {
    return parseUser((await send({ url: '/auth/session', signal }, 200)).data)
  } catch (error) {
    if (error instanceof AccountApiError && error.code === 'AUTH_REQUIRED') return null
    throw error
  }
}

export async function login(username: string, password: string, signal?: AbortSignal): Promise<AccountUser> {
  return parseUser((await send({ method: 'POST', url: '/auth/login', data: { username, password }, signal }, 200)).data)
}

export async function logout(userId: string, signal?: AbortSignal): Promise<void> {
  await send({ method: 'POST', url: '/auth/logout', headers: { 'X-NotifAI-Account': userId }, signal }, 204)
}

export async function getCloudSettings(userId: string, signal?: AbortSignal): Promise<CloudSnapshot> {
  return parseSnapshot(await send({ url: '/me/settings', headers: { 'X-NotifAI-Account': userId }, signal }, 200))
}

export async function putCloudSettings(
  userId: string, revision: number, settings: CloudSettings, signal?: AbortSignal,
): Promise<CloudSnapshot> {
  const snapshot = parseSnapshot(await send({
    method: 'PUT',
    url: '/me/settings',
    headers: { 'X-NotifAI-Account': userId, 'If-Match': `"${revision}"` },
    data: { schemaVersion: 1, settings },
    signal,
  }, 200))
  if (snapshot.revision !== revision + 1) throw new AccountApiError('INVALID_RESPONSE')
  return snapshot
}

function parseRecommendationSettings(value: unknown): RecommendationSettings {
  if (
    !isRecord(value) ||
    Object.keys(value).length !== 2 ||
    typeof value.available !== 'boolean' ||
    typeof value.enabled !== 'boolean'
  ) throw new AccountApiError('INVALID_RESPONSE')
  return { available: value.available, enabled: value.enabled }
}

export function parseRecommendations(value: unknown): Recommendations {
  if (
    !isRecord(value) ||
    Object.keys(value).length !== 2 ||
    (value.source !== 'gorse' && value.source !== 'fallback' && value.source !== null) ||
    !Array.isArray(value.items) ||
    value.items.length > 3 ||
    (value.source === null && value.items.length !== 0)
  ) throw new AccountApiError('INVALID_RESPONSE')
  try {
    const items = value.items.map((item, index) =>
      parseNoticeItem(item, `recommendations.items[${index}]`),
    )
    if (new Set(items.map(({ id }) => id)).size !== items.length) {
      throw new AccountApiError('INVALID_RESPONSE')
    }
    return { source: value.source, items }
  } catch {
    throw new AccountApiError('INVALID_RESPONSE')
  }
}

export async function getRecommendationSettings(
  userId: string, signal?: AbortSignal,
): Promise<RecommendationSettings | null> {
  const response = await send({
    url: '/me/recommendation-settings', headers: { 'X-NotifAI-Account': userId }, signal,
  }, 200, true)
  return response.status === 404 ? null : parseRecommendationSettings(response.data)
}

export async function putRecommendationSettings(
  userId: string, enabled: boolean, signal?: AbortSignal,
): Promise<RecommendationSettings> {
  const { data } = await send({
    method: 'PUT',
    url: '/me/recommendation-settings',
    headers: { 'X-NotifAI-Account': userId },
    data: { enabled },
    signal,
  }, 200)
  return parseRecommendationSettings(data)
}

export async function getRecommendations(userId: string, signal?: AbortSignal): Promise<Recommendations> {
  const { data } = await send({
    url: '/me/recommendations', headers: { 'X-NotifAI-Account': userId }, signal,
  }, 200)
  return parseRecommendations(data)
}

function parseRecommendationFeedback(value: unknown): RecommendationFeedback {
  if (
    !isRecord(value) || Object.keys(value).length !== 2 ||
    typeof value.enabled !== 'boolean' ||
    (value.interest !== null && (
      !value.enabled || (value.interest !== 'interested' && value.interest !== 'not_interested')
    ))
  ) throw new AccountApiError('INVALID_RESPONSE')
  return { enabled: value.enabled, interest: value.interest }
}

export function parseRecommendationFeedbackQuery(value: unknown): RecommendationFeedbackQuery {
  if (
    !isRecord(value) || Reflect.ownKeys(value).length !== 2 ||
    !Object.hasOwn(value, 'enabled') || typeof value.enabled !== 'boolean' ||
    !Object.hasOwn(value, 'items') || !isRecord(value.items)
  ) throw new AccountApiError('INVALID_RESPONSE')
  const prototype: unknown = Object.getPrototypeOf(value.items)
  const interests = Object.values(value.items)
  if (
    (prototype !== Object.prototype && prototype !== null) ||
    (!value.enabled && interests.length !== 0) ||
    interests.some((interest) => interest !== 'interested' && interest !== 'not_interested')
  ) throw new AccountApiError('INVALID_RESPONSE')
  return { enabled: value.enabled, items: value.items as RecommendationFeedbackQuery['items'] }
}

export async function queryRecommendationFeedback(
  userId: string, ids: string[], signal?: AbortSignal,
): Promise<RecommendationFeedbackQuery> {
  const { data } = await send({
    method: 'POST',
    url: '/me/recommendation-feedback/query',
    headers: { 'X-NotifAI-Account': userId },
    data: { ids },
    signal,
  }, 200)
  return parseRecommendationFeedbackQuery(data)
}

export async function putRecommendationFeedback(
  userId: string, noticeId: string, interest: RecommendationInterest, reasons?: RecommendationDismissalReasons,
): Promise<void> {
  const { data } = await send({
    method: 'PUT',
    url: `/me/recommendation-feedback/${encodeURIComponent(noticeId)}`,
    headers: { 'X-NotifAI-Account': userId },
    data: { interest, reasons },
  }, 200)
  const result = parseRecommendationFeedback(data)
  if (!result.enabled || result.interest !== interest) throw new AccountApiError('INVALID_RESPONSE')
}
