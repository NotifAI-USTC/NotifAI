import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { deleteAccount, exportAccount, getDeleteChallenge, getSessions, revokeOthers } from './accountPrivacy'

const request = vi.hoisted(() => vi.fn())
vi.mock('axios', () => ({ default: { create: () => ({ request }) } }))
const id = 'a'.repeat(32)
const signal = new AbortController().signal
const expiresAt = '2030-01-01T00:00:00Z'
const challenge = 'b'.repeat(43)

beforeEach(() => { vi.stubEnv('VITE_API_BASE_URL', '/api') })
afterEach(() => {
  request.mockReset()
  vi.unstubAllEnvs()
})

it('does not include credential or session identifiers in the session list', async () => {
  const session = { current: true, createdAt: '2029-12-31T00:00:00Z', expiresAt }
  request.mockResolvedValueOnce({ status: 200, data: { items: [{ ...session, token: 'secret' }] } })
    .mockResolvedValueOnce({ status: 200, data: { revoked: 3 } })
  expect(await getSessions(id, signal)).toEqual([session])
  expect(await revokeOthers(id, signal)).toBe(3)
  expect(request).toHaveBeenLastCalledWith({ url: '/me/sessions/revoke-others', signal,
    method: 'POST', headers: { 'X-NotifAI-Account': id } })
})

it('rejects exports belonging to another user and propagates verified identity failures', async () => {
  const data = { user: { id }, exportedAt: expiresAt, cloud: {}, sessions: [], feedback: [], calendarFeeds: [],
    corrections: [], recommendationsEnabled: false, alertsEnabled: false }
  request.mockResolvedValueOnce({ status: 200, data }).mockResolvedValueOnce({ status: 200, data })
    .mockResolvedValueOnce({ status: 409, data: { detail: 'ACCOUNT_CHANGED' } })
  expect((await exportAccount(id, signal)).type).toBe('application/json')
  await expect(exportAccount('c'.repeat(32), signal)).rejects.toThrow('INVALID_RESPONSE')
  await expect(exportAccount(id, signal)).rejects.toThrow('ACCOUNT_CHANGED')
})

it('restricts deletion to a valid challenge and never exposes Axios config in errors', async () => {
  request.mockResolvedValueOnce({ status: 403, data: { detail: 'REAUTH_REQUIRED' } })
    .mockResolvedValueOnce({ status: 200, data: { challenge, expiresAt } })
    .mockRejectedValueOnce(new Error(challenge)).mockResolvedValueOnce({ status: 204 })
  await expect(getDeleteChallenge(id, signal)).rejects.toThrow('REAUTH_REQUIRED')
  expect(await getDeleteChallenge(id, signal)).toEqual({ challenge, expiresAt })
  await expect(deleteAccount(id, signal, '')).rejects.toThrow('DELETE_CONFIRMATION_REQUIRED')
  await expect(deleteAccount(id, signal, challenge)).rejects.toThrow('NETWORK')
  await deleteAccount(id, signal, challenge)
  expect(request).toHaveBeenLastCalledWith({ url: '/me/delete', method: 'POST', signal,
    headers: { 'X-NotifAI-Account': id }, data: { confirmation: 'DELETE', challenge } })
})
