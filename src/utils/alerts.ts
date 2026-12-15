/// <reference lib="es2024.promise" />
import { isRecord } from '../stores/settingsPersistence'
import { isSourceId } from '../stores/sourceSubscriptions'
import { isNoticeCategoryKey } from '../types/notice'
import { isValidApiBaseUrl } from './apiBaseUrl'

export interface Preferences {
  new: boolean
  changes: boolean
  deadlines: boolean
  digest: boolean
  digestAt: string
  quietStart: string
  quietEnd: string
  dailyLimit: number
  devicePolicy: 'all' | 'latest'
  sources: string[]
  categories: string[]
  keywords: string[]
  mutedIds: string[]
}

export interface AlertState {
  preferences: Preferences
  publicKey: string | null
  version: number
  enabled: boolean
  devices: { id: string; label: string; fingerprint: string | null; status: 'active' | 'expired' }[]
}

export const reasons = {
  deadline: '截止日期错误',
  summary: '摘要错误',
  category: '分类错误',
  source: '来源失效',
  content: '正文缺失',
  attachment: '附件打不开',
  duplicate: '重复通知',
  withdrawn: '通知已撤销',
}
export const statuses = {
  pending: '待审核',
  reviewing: '审核中',
  resolved: '已处理',
  rejected: '未采纳',
}
export interface Correction {
  noticeId: string
  revision: number
  type: keyof typeof reasons
  description: string | null
}
export interface Report extends Correction {
  id: string
  status: keyof typeof statuses
  createdAt: string
  updatedAt: string
}

const id = (v: unknown): v is string =>
  typeof v === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/.test(v)
const clock = (v: unknown) => typeof v === 'string' && /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(v)
const strings = (v: unknown, limit: number, valid: (s: string) => boolean) =>
  Array.isArray(v) &&
  v.length <= limit &&
  new Set(v).size === v.length &&
  v.every((s: unknown) => typeof s === 'string' && valid(s))

export function parseAlerts(value: unknown): AlertState {
  if (
    !isRecord(value) ||
    !Number.isSafeInteger(value.version) ||
    Number(value.version) < 0 ||
    typeof value.enabled !== 'boolean' ||
    !Array.isArray(value.devices) ||
    value.devices.length > 8 ||
    (value.publicKey !== null &&
      !(typeof value.publicKey === 'string' && /^B[A-Za-z0-9_-]{86}$/.test(value.publicKey))) ||
    !value.devices.every(
      (d: unknown) =>
        isRecord(d) &&
        id(d.id) &&
        typeof d.label === 'string' &&
        d.label.length <= 120 &&
        (d.status === 'expired'
          ? d.fingerprint === null
          : d.status === 'active' &&
            typeof d.fingerprint === 'string' &&
            /^[a-f0-9]{64}$/.test(d.fingerprint)),
    ) ||
    value.enabled !== value.devices.some((d) => d.status === 'active')
  )
    throw new Error('INVALID_STATE')
  const p = value.preferences
  if (
    !isRecord(p) ||
    ![p.new, p.changes, p.deadlines, p.digest].every((v) => typeof v === 'boolean') ||
    ![p.digestAt, p.quietStart, p.quietEnd].every(clock) ||
    !Number.isInteger(p.dailyLimit) ||
    Number(p.dailyLimit) < 1 ||
    Number(p.dailyLimit) > 50 ||
    (p.devicePolicy !== 'latest' && p.devicePolicy !== 'all') ||
    !strings(p.categories, 17, isNoticeCategoryKey) ||
    !strings(p.keywords, 30, (s) => s.length > 0 && [...s].length <= 60 && s === s.trim()) ||
    !strings(p.sources, 200, isSourceId) ||
    !strings(p.mutedIds, 200, id)
  )
    throw new Error('INVALID_STATE')
  return value as unknown as AlertState
}

function report(v: unknown, notice: string): Report {
  if (
    !isRecord(v) ||
    !id(v.id) ||
    v.noticeId !== notice ||
    !Number.isSafeInteger(v.revision) ||
    Number(v.revision) < 1 ||
    typeof v.type !== 'string' ||
    !Object.hasOwn(reasons, v.type) ||
    typeof v.status !== 'string' ||
    !Object.hasOwn(statuses, v.status) ||
    !(
      v.description === null ||
      (typeof v.description === 'string' && [...v.description].length <= 500)
    ) ||
    typeof v.createdAt !== 'string' ||
    typeof v.updatedAt !== 'string'
  )
    throw new Error('INVALID_REPORT')
  return v as unknown as Report
}

const messages: Record<string, string> = {
  TARGET_ALREADY_BOUND: '此浏览器已绑定其他账号，请先在原账号中取消订阅。',
  ALERT_SETTINGS_CHANGED: '设置已变更，请重新读取后再试。',
  ACCOUNT_CHANGED: '账号已切换，请刷新页面。',
  ALREADY_REPORTED: '此版本已有同类反馈，请重新读取审核状态。',
  DEVICE_LIMIT: '最多绑定 8 台设备，请先取消一台。',
  AUTH_REQUIRED: '登录已过期，请重新登录。',
  NOTICE_VERSION_NOT_FOUND: '找不到此版本，请刷新通知。',
  REPORT_LIMIT: '提交过于频繁，请稍后再试。',
  INVALID_INPUT: '请检查输入内容和浏览器推送服务是否受支持。',
  EXPIRED_TARGET: '设备订阅已失效，请重新授权。',
  NO_ALERT_TYPES: '请至少选择一种推送类型。',
  DENIED: '请在浏览器的网站设置中允许通知。',
}
export function alertError(e: unknown) {
  if (e instanceof Error && Object.hasOwn(messages, e.message)) return messages[e.message]!
  return '无法确认操作结果，请检查网络后重试。'
}

async function request(
  user: string,
  path: string,
  method: string,
  body?: unknown,
): Promise<unknown> {
  const base = import.meta.env.VITE_API_BASE_URL
  if (!id(user) || !isValidApiBaseUrl(base, location.origin) || /[?#\\]/.test(base))
    throw new Error('CONFIGURATION')
  const url = new URL(base.trim(), location.origin)
  if (
    url.protocol !== 'https:' &&
    !(
      location.protocol === 'http:' &&
      location.hostname === url.hostname &&
      ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)
    )
  )
    throw new Error('CONFIGURATION')
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 8000)
  try {
    const response = await fetch(`${url.href.replace(/\/+$/, '')}/me/alerts/${path}`, {
      method,
      credentials: 'include',
      redirect: 'error',
      cache: 'no-store',
      signal: controller.signal,
      headers: {
        'X-NotifAI-Account': user,
        ...(body ? { 'Content-Type': 'application/json' } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    })
    const value: unknown = await response.json()
    if (!response.ok)
      throw new Error(
        isRecord(value) && typeof value.detail === 'string' ? value.detail : 'UNKNOWN',
      )
    return value
  } finally {
    clearTimeout(timer)
  }
}

export async function getReports(user: string, notice: string) {
  const value = await request(user, `corrections?noticeId=${encodeURIComponent(notice)}`, 'GET')
  if (!Array.isArray(value)) throw new Error('INVALID_REPORTS')
  return value.map((v) => report(v, notice))
}
export async function correct(user: string, input: Correction) {
  const result = report(await request(user, 'corrections', 'POST', input), input.noticeId)
  if (result.revision !== input.revision || result.type !== input.type)
    throw new Error('INVALID_REPORT')
  return result
}
export async function getAlerts(user: string) {
  return parseAlerts(await request(user, 'preferences', 'GET'))
}
export async function updateAlerts(
  user: string,
  state: AlertState,
  preferences: Preferences,
  enabled: boolean,
) {
  const result = parseAlerts(
    await request(user, 'preferences', 'PUT', { version: state.version, preferences, enabled }),
  )
  if (result.enabled !== enabled || result.version <= state.version)
    throw new Error('INVALID_UPDATE')
  return result
}
export async function removeDevice(user: string, device: string) {
  const result = parseAlerts(
    await request(user, `subscriptions/${encodeURIComponent(device)}`, 'DELETE'),
  )
  if (result.devices.some((d) => d.id === device)) throw new Error('INVALID_UPDATE')
  return result
}

export function supportsPush() {
  return (
    window.isSecureContext &&
    'Notification' in window &&
    'PushManager' in window &&
    'serviceWorker' in navigator &&
    typeof Promise.withResolvers === 'function'
  )
}
function worker() {
  return new URL(`${import.meta.env.BASE_URL}notifications-sw.js`, location.href)
}
async function fingerprint(sub: PushSubscription) {
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(sub.endpoint))
  return Array.from(new Uint8Array(hash), (n) => n.toString(16).padStart(2, '0')).join('')
}
export interface LocalDevice {
  sub: PushSubscription
  fingerprint: string
}
export async function localDevice(): Promise<LocalDevice | null> {
  if (!supportsPush()) return null
  const scope = new URL('./notifai-push/', worker()).href
  const reg = await navigator.serviceWorker.getRegistration(scope)
  if (reg?.scope !== scope) return null
  const sub = await reg.pushManager.getSubscription()
  return sub ? { sub, fingerprint: await fingerprint(sub) } : null
}

async function activate(reg: ServiceWorkerRegistration) {
  if (reg.active?.state === 'activated') return
  const installing = reg.installing ?? reg.waiting ?? reg.active
  if (!installing) throw new Error('UNAVAILABLE')
  const { promise, resolve, reject } = Promise.withResolvers<void>()
  const check = () => {
    if (installing.state === 'activated') resolve()
    if (installing.state === 'redundant') reject(new Error('UNAVAILABLE'))
  }
  const timer = setTimeout(() => reject(new Error('UNAVAILABLE')), 10000)
  installing.addEventListener('statechange', check)
  try {
    check()
    await promise
  } finally {
    clearTimeout(timer)
    installing.removeEventListener('statechange', check)
  }
}

// Called only in a user-initiated click handler. No silent subscription renewal.
export async function authorize(
  user: string,
  state: AlertState,
  preferences: Preferences,
  label: string,
  stillCurrent: () => boolean,
) {
  if (!state.publicKey || !supportsPush() || !stillCurrent()) throw new Error('UNAVAILABLE')
  if (
    Notification.permission !== 'granted' &&
    (await Notification.requestPermission()) !== 'granted'
  )
    throw new Error('DENIED')
  if (!stillCurrent()) throw new Error('ACCOUNT_CHANGED')
  const reg = await navigator.serviceWorker.register(worker(), {
    scope: new URL('./notifai-push/', worker()).href,
  })
  await activate(reg)
  if (!stillCurrent()) throw new Error('ACCOUNT_CHANGED')
  const stale = await reg.pushManager.getSubscription()
  const previous = stale?.options?.applicationServerKey
  if (stale && previous && stillCurrent()) {
    const previousKey = btoa(String.fromCharCode(...new Uint8Array(previous)))
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '')
    if (previousKey !== state.publicKey) await stale.unsubscribe()
  }
  if (!stillCurrent()) throw new Error('ACCOUNT_CHANGED')
  const sub = await reg.pushManager.subscribe({
    userVisibleOnly: true,
    applicationServerKey: state.publicKey,
  })
  if (!stillCurrent()) throw new Error('ACCOUNT_CHANGED')
  const result = parseAlerts(
    await request(user, 'subscriptions', 'POST', {
      version: state.version,
      consent: true,
      preferences,
      label,
      subscription: sub.toJSON(),
    }),
  )
  const digest = await fingerprint(sub)
  if (!result.enabled || !result.devices.some((d) => d.fingerprint === digest))
    throw new Error('INVALID_STATE')
  return result
}
