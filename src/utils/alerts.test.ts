import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authorize,
  correct,
  getAlerts,
  getReports,
  parseAlerts,
  removeDevice,
  type AlertState,
} from './alerts'

const sample: AlertState = {
  version: 1,
  enabled: false,
  devices: [],
  publicKey: 'B' + 'd'.repeat(86),
  preferences: {
    new: true,
    changes: true,
    deadlines: true,
    digest: false,
    digestAt: '18:00',
    quietStart: '22:00',
    quietEnd: '08:00',
    dailyLimit: 10,
    devicePolicy: 'latest',
    sources: [],
    categories: [],
    keywords: [],
    mutedIds: [],
  },
}
const request = vi.fn<typeof fetch>()
function mockBrowser() {
  const sub = {
    endpoint: 'https://fcm.googleapis.com/fcm/send/abcdefghijklmnop',
    keys: { auth: 'a', p256dh: 'secret' },
  }
  const subscribe = vi.fn().mockResolvedValue({ ...sub, toJSON: () => sub })
  const register = vi.fn().mockResolvedValue({
    active: { state: 'activated' },
    pushManager: { subscribe, getSubscription: vi.fn().mockResolvedValue(null) },
  })
  const requestPermission = vi.fn().mockResolvedValue('granted')
  vi.stubGlobal('isSecureContext', true)
  vi.stubGlobal('PushManager', {})
  vi.stubGlobal('Notification', { permission: 'default', requestPermission })
  vi.stubGlobal('navigator', { serviceWorker: { register } })
  return { subscribe, register, requestPermission, sub }
}

beforeEach(() => {
  vi.stubEnv('VITE_API_BASE_URL', 'https://api.test/api')
  vi.stubGlobal('fetch', request)
})
afterEach(() => {
  vi.unstubAllEnvs()
  vi.unstubAllGlobals()
  request.mockReset()
})

describe('remote notifications', () => {
  it('loads a private snapshot without registration, permission prompt or redirects', async () => {
    const browser = mockBrowser()
    request.mockResolvedValue(Response.json(sample))
    await getAlerts('alice')
    expect(browser.register).not.toHaveBeenCalled()
    expect(browser.requestPermission).not.toHaveBeenCalled()
    expect(request).toHaveBeenCalledWith(
      'https://api.test/api/me/alerts/preferences',
      expect.objectContaining({
        credentials: 'include',
        cache: 'no-store',
        redirect: 'error',
        headers: { 'X-NotifAI-Account': 'alice' },
      }),
    )
    vi.stubEnv('VITE_API_BASE_URL', 'http://api.test/api')
    await expect(getAlerts('alice')).rejects.toThrow('CONFIGURATION')
    expect(request).toHaveBeenCalledTimes(1)
  })
  it('requires permission and abandons work on account changes', async () => {
    const browser = mockBrowser()
    browser.requestPermission.mockResolvedValueOnce('denied')
    await expect(
      authorize('alice', sample, sample.preferences, 'home', () => true),
    ).rejects.toThrow('DENIED')
    const current = vi.fn().mockReturnValueOnce(true).mockReturnValue(false)
    await expect(authorize('alice', sample, sample.preferences, 'home', current)).rejects.toThrow(
      'ACCOUNT_CHANGED',
    )
    expect(browser.register).not.toHaveBeenCalled()
    expect(request).not.toHaveBeenCalled()
  })
  it('sends only explicit consent to the account route and checks the bound device', async () => {
    const browser = mockBrowser()
    const digest = new Uint8Array(
      await crypto.subtle.digest('SHA-256', new TextEncoder().encode(browser.sub.endpoint)),
    )
    const fingerprint = Array.from(digest, (v) => v.toString(16).padStart(2, '0')).join('')
    const enabled = {
      ...sample,
      version: 2,
      enabled: true,
      devices: [{ id: 'device', label: 'home', fingerprint, status: 'active' }],
    }
    request
      .mockResolvedValueOnce(Response.json(enabled))
      .mockResolvedValueOnce(Response.json(enabled))
    const result = await authorize('alice', sample, sample.preferences, 'home', () => true)
    expect(result.enabled).toBe(true)
    expect(browser.subscribe).toHaveBeenCalledWith({
      userVisibleOnly: true,
      applicationServerKey: sample.publicKey,
    })
    expect(JSON.parse(String(request.mock.calls[0]![1]!.body))).toMatchObject({
      consent: true,
      subscription: browser.sub,
      version: 1,
    })
    await expect(removeDevice('alice', 'device')).rejects.toThrow('INVALID_UPDATE')
  })
  it('accepts partner source filters without widening notice or account IDs', () => {
    const sources = ['partner:official:math:talks', 'partner:api:clubs:events']
    const preferences = { ...sample.preferences, sources }
    expect(parseAlerts({ ...sample, preferences }).preferences.sources).toEqual(sources)
    expect(() =>
      parseAlerts({ ...sample, preferences: { ...preferences, mutedIds: sources } }),
    ).toThrow('INVALID_STATE')
  })
  it('rejects malformed settings instead of silently widening filters', () => {
    for (const bad of [
      { dailyLimit: '10' },
      { quietEnd: '24:01' },
      { keywords: [''] },
      { categories: ['invented'] },
      { sources: ['partner:official:math:../talks'] },
      { sources: ['partner:unknown:math:talks'] },
      { mutedIds: ['../x'] },
    ]) {
      expect(() =>
        parseAlerts({ ...sample, preferences: { ...sample.preferences, ...bad } }),
      ).toThrow('INVALID_STATE')
    }
    expect(() => parseAlerts({ ...sample, enabled: true })).toThrow('INVALID_STATE')
  })
  it('never treats a report for another notice, version or status as a successful correction', async () => {
    const feedback = { noticeId: 'a', revision: 3, type: 'summary' as const, description: null }
    const report = {
      ...feedback,
      id: 'r',
      status: 'pending',
      createdAt: '2026-05-10T08:00:00Z',
      updatedAt: '2026-05-10T08:00:00Z',
    }
    request
      .mockResolvedValueOnce(Response.json({ ...report, revision: 4 }))
      .mockResolvedValueOnce(Response.json([{ ...report, noticeId: 'b' }]))
      .mockResolvedValueOnce(Response.json([{ ...report, status: 'constructor' }]))
    await expect(correct('alice', feedback)).rejects.toThrow('INVALID_REPORT')
    await expect(getReports('alice', 'a')).rejects.toThrow('INVALID_REPORT')
    await expect(getReports('alice', 'a')).rejects.toThrow('INVALID_REPORT')
  })
})
