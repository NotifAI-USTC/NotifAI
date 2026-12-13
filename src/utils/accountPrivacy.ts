import { accountClient, AccountApiError } from './accountApi'
import { isRecord } from '../stores/settingsPersistence'

export interface DeviceSession {
  current: boolean
  createdAt: string
  expiresAt: string
}

export class PrivacyError extends Error {
  constructor(code: 'REAUTH_REQUIRED' | 'DELETE_CONFIRMATION_REQUIRED') {
    super(code)
    this.name = 'PrivacyError'
  }
}

async function request(userId: string, signal: AbortSignal, path: string, proof?: string) {
  const connection = accountClient()
  const read = path === 'export' || path === 'sessions'
  const { data, status } = await connection.request<unknown>({
    url: `/me/${path}`, method: read ? 'GET' : 'POST',
    headers: { 'X-NotifAI-Account': userId }, signal,
    ...(proof ? { data: { challenge: proof, confirmation: 'DELETE' } } : {}),
    ...(path === 'export' ? { timeout: 30000 } : {}),
  }).catch(() => { throw new AccountApiError('NETWORK') })
  if (status === (proof ? 204 : 200)) return data
  const detail = isRecord(data) ? data.detail : null
  if ((status === 401 && detail === 'AUTH_REQUIRED') || (status === 409 && detail === 'ACCOUNT_CHANGED')) {
    throw new AccountApiError(detail)
  }
  if ((status === 403 && detail === 'REAUTH_REQUIRED') || (status === 409 && detail === 'DELETE_CONFIRMATION_REQUIRED')) {
    throw new PrivacyError(detail)
  }
  throw new AccountApiError('INVALID_RESPONSE')
}

function validDate(value: unknown): value is string {
  return typeof value === 'string' && Number.isFinite(Date.parse(value))
}

function sessions(value: unknown): DeviceSession[] {
  if (!Array.isArray(value)) throw new AccountApiError('INVALID_RESPONSE')
  return value.map((item: unknown) => {
    if (!isRecord(item) || typeof item.current !== 'boolean' || !validDate(item.createdAt) || !validDate(item.expiresAt)) {
      throw new AccountApiError('INVALID_RESPONSE')
    }
    return { current: item.current, createdAt: item.createdAt, expiresAt: item.expiresAt }
  })
}

export async function getSessions(userId: string, signal: AbortSignal) {
  const data = await request(userId, signal, 'sessions')
  return sessions(isRecord(data) && data.items)
}

export async function revokeOthers(userId: string, signal: AbortSignal) {
  const data = await request(userId, signal, 'sessions/revoke-others')
  if (!isRecord(data) || typeof data.revoked !== 'number' || !Number.isSafeInteger(data.revoked) || data.revoked < 0) {
    throw new AccountApiError('INVALID_RESPONSE')
  }
  return data.revoked
}

export async function exportAccount(userId: string, signal: AbortSignal) {
  const data = await request(userId, signal, 'export')
  if (!isRecord(data) || !isRecord(data.user) || data.user.id !== userId || !validDate(data.exportedAt) ||
      !isRecord(data.cloud) || !Array.isArray(data.feedback) || !Array.isArray(data.calendarFeeds) ||
      !Array.isArray(data.corrections) || typeof data.recommendationsEnabled !== 'boolean' ||
      typeof data.alertsEnabled !== 'boolean') throw new AccountApiError('INVALID_RESPONSE')
  return new Blob([JSON.stringify({ ...data, sessions: sessions(data.sessions) }, null, 2)], { type: 'application/json' })
}

export async function getDeleteChallenge(userId: string, signal: AbortSignal) {
  const data = await request(userId, signal, 'delete-challenge')
  if (!isRecord(data) || typeof data.challenge !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(data.challenge) ||
      !validDate(data.expiresAt)) throw new AccountApiError('INVALID_RESPONSE')
  return { challenge: data.challenge, expiresAt: data.expiresAt }
}

export async function deleteAccount(userId: string, signal: AbortSignal, proof: string) {
  if (!/^[A-Za-z0-9_-]{43}$/.test(proof)) throw new PrivacyError('DELETE_CONFIRMATION_REQUIRED')
  await request(userId, signal, 'delete', proof)
}
