import { flushPromises } from '@vue/test-utils'
import { createPinia, disposePinia, setActivePinia, type Pinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type * as AccountApi from '../utils/accountApi'
import { useAccountStore } from '../stores/account'
import {
  ONBOARDING_FLAG_STORAGE_KEY,
  ONBOARDING_IDENTITY_STORAGE_KEY,
  USER_SETTINGS_STORAGE_KEY,
  useUserSettingsStore,
} from '../stores/userSettings'
import { useCampusPreferences, type SavedRule } from './useCampusPreferences'

const request = vi.hoisted(() => vi.fn())
vi.mock('../utils/accountApi', async (load) => ({
  ...(await load<typeof AccountApi>()),
  accountClient: () => ({ request }),
}))

let pinia: Pinia
const alice = { id: 'a'.repeat(32), username: null, displayName: 'Alice' }
const bob = { ...alice, id: 'b'.repeat(32), displayName: 'Bob' }
const weekly: SavedRule = {
  id: 'weekly',
  label: '每周五的讲座',
  weekday: 5,
  query: { mode: 'activities', category: '讲座', campus: '东校区', literal: '1' },
}
const remote = { role: '研究生', starredSources: ['lib'], searches: [weekly] }
function response(revision: number, preferences: unknown) {
  return {
    status: 200,
    headers: { etag: `"${revision}"` },
    data: { schemaVersion: 1, revision, preferences },
  }
}

function restart() {
  disposePinia(pinia)
  pinia = createPinia()
  setActivePinia(pinia)
}

function signedIn() {
  const account = useAccountStore()
  account.user = alice
  account.cloudReady = true
  return useCampusPreferences()
}

beforeEach(() => {
  pinia = createPinia()
  setActivePinia(pinia)
  request.mockReset()
})
afterEach(() => disposePinia(pinia))

describe('campus preferences', () => {
  it('retains legacy guest identity and settings without exposing guest data to an account', () => {
    localStorage.setItem(ONBOARDING_FLAG_STORAGE_KEY, 'true')
    localStorage.setItem(ONBOARDING_IDENTITY_STORAGE_KEY, 'postgraduate')
    const legacy = JSON.stringify({ blacklistKeywords: ['新闻'], readIds: ['notice'] })
    localStorage.setItem(USER_SETTINGS_STORAGE_KEY, legacy)
    const settings = useUserSettingsStore()
    expect(settings.blacklistKeywords).toEqual(['新闻'])
    expect(settings.readIds).toEqual(['notice'])
    const migrated = localStorage.getItem(USER_SETTINGS_STORAGE_KEY)
    const guest = useCampusPreferences()
    expect(guest.role.value).toBe('研究生')
    guest.toggleSource('partner:api:ustc:art')
    guest.saveSearch(weekly)
    guest.setSyncEnabled(true)
    expect(guest.syncEnabled.value).toBe(false)
    expect(localStorage.getItem(USER_SETTINGS_STORAGE_KEY)).toBe(migrated)
    restart()
    const prefs = signedIn()
    expect(prefs.role.value).toBe('')
    expect(prefs.starredSources.value).toEqual([])
    expect(prefs.searches.value).toEqual([])
    prefs.setRole('本科生')
    prefs.toggleSource('teach')
    restart()
    expect(signedIn().starredSources.value).toEqual(['teach'])
    restart()
    const restored = useCampusPreferences()
    expect(restored.searches.value).toEqual([weekly])
    expect(restored.starredSources.value).toEqual(['partner:api:ustc:art'])
    expect(request).not.toHaveBeenCalled()
  })

  it('rejects invalid private and impossible filters without losing the prior rule', () => {
    const prefs = useCampusPreferences()
    prefs.saveSearch(weekly)
    const invalid: Record<string, string>[] = [
      { blocked: '新闻' },
      { tasks: 'private' },
      { keyword: 'calendar-feeds/private/token' },
      { from: '2026-03-01', to: '2026-02-28' },
      { after: '17:00', before: '16:00' },
      { date: '2026-02-29' },
      { literal: 'true' },
      { mode: 'unsupported' },
    ]
    for (const query of invalid) {
      prefs.saveSearch({ ...weekly, query: { ...weekly.query, ...query } })
      expect(prefs.error.value).toContain('搜索条件无效')
      expect(prefs.searches.value).toEqual([weekly])
    }
    prefs.saveSearch({ ...weekly, weekday: 0 })
    prefs.setRole('admin')
    prefs.toggleSource('partner:invalid:ustc:art')
    expect(prefs.role.value).toBe('')
    expect(prefs.starredSources.value).toEqual([])
    expect(prefs.searches.value).toEqual([weekly])
    prefs.saveSearch({ ...weekly, weekday: 7 })
    expect(prefs.searches.value).toEqual([{ ...weekly, weekday: 7 }])
    prefs.removeSearch('weekly')
    restart()
    expect(useCampusPreferences().searches.value).toEqual([])
  })

  it('keeps a future snapshot intact, warns, and does not inherit its sync consent', () => {
    const key = `notifai-campus:v1:${alice.id}`
    const future = JSON.stringify({ schemaVersion: 2, enabled: true, futureProperty: true })
    localStorage.setItem(key, future)
    const prefs = signedIn()
    prefs.setRole('新生')
    expect(prefs.error.value).toContain('未覆盖')
    expect(prefs.role.value).toBe('新生')
    expect(localStorage.getItem(key)).toBe(future)
    expect(request).not.toHaveBeenCalled()
  })

  it('only syncs after opt-in, serializes pending changes, and keeps disabled edits local', async () => {
    const prefs = signedIn()
    prefs.setRole('本科生')
    expect(request).not.toHaveBeenCalled()
    const initial = { role: '本科生', starredSources: [], searches: [] }
    const pending = Promise.withResolvers<unknown>()
    request
      .mockResolvedValueOnce(response(0, null))
      .mockReturnValueOnce(pending.promise)
      .mockResolvedValueOnce(
        response(2, { ...initial, starredSources: ['teach'], searches: [weekly] }),
      )
    prefs.setSyncEnabled(true)
    await flushPromises()
    expect(request).toHaveBeenNthCalledWith(
      2,
      expect.objectContaining({
        method: 'PUT',
        headers: { 'X-NotifAI-Account': alice.id, 'If-Match': '"0"' },
        data: { schemaVersion: 1, preferences: initial },
      }),
    )
    prefs.toggleSource('teach')
    prefs.saveSearch(weekly)
    pending.resolve(response(1, initial))
    await flushPromises()
    expect(request).toHaveBeenNthCalledWith(
      3,
      expect.objectContaining({
        method: 'PUT',
        headers: { 'X-NotifAI-Account': alice.id, 'If-Match': '"1"' },
        data: {
          schemaVersion: 1,
          preferences: { ...initial, starredSources: ['teach'], searches: [weekly] },
        },
      }),
    )
    expect(prefs.syncError.value).toBe('')
    prefs.setSyncEnabled(false)
    prefs.removeSearch('weekly')
    restart()
    const restored = signedIn()
    expect(restored.searches.value).toEqual([])
    expect(restored.syncEnabled.value).toBe(false)
    expect(request).toHaveBeenCalledTimes(3)
  })

  it('retains pending local changes on network failure and requires review of a newer cloud revision', async () => {
    const prefs = signedIn()
    request.mockRejectedValueOnce(new Error('offline'))
    prefs.setSyncEnabled(true)
    await flushPromises()
    expect(prefs.syncError.value).toContain('重试')
    prefs.toggleSource('teach')
    request.mockResolvedValueOnce(response(2, remote))
    restart()
    const restored = signedIn()
    await flushPromises()
    expect(restored.starredSources.value).toEqual(['teach'])
    expect(restored.conflict.value).toEqual(remote)
    expect(request).toHaveBeenCalledTimes(2)
    const changed = { ...remote, role: '新生' }
    request.mockResolvedValueOnce(response(3, changed)).mockResolvedValueOnce(response(3, changed))
    restored.resolveConflict('remote')
    await flushPromises()
    expect(restored.conflict.value).toEqual(changed)
    expect(restored.starredSources.value).toEqual(['teach'])
    restored.resolveConflict('remote')
    await flushPromises()
    expect(restored.starredSources.value).toEqual(['lib'])
    expect(restored.role.value).toBe('新生')
    expect(restored.conflict.value).toBeUndefined()
  })

  it('retains the previous device copy after a server snapshot rollback', async () => {
    const prefs = signedIn()
    request.mockResolvedValueOnce(response(2, remote)).mockResolvedValueOnce(response(0, null))
    prefs.setSyncEnabled(true)
    await flushPromises()
    await prefs.refresh()
    expect(prefs.starredSources.value).toEqual(['lib'])
    expect(prefs.searches.value).toEqual([weekly])
    expect(prefs.conflict.value?.searches).toEqual([])
    expect(request).toHaveBeenCalledTimes(2)
  })

  it('does not overwrite another device on 412 without explicit consent', async () => {
    const prefs = signedIn()
    request
      .mockResolvedValueOnce(response(0, null))
      .mockResolvedValueOnce({ status: 412 })
      .mockResolvedValueOnce(response(1, remote))
    prefs.setSyncEnabled(true)
    await flushPromises()
    prefs.setRole('新生')
    await flushPromises()
    expect(prefs.conflict.value).toEqual(remote)
    expect(prefs.role.value).toBe('新生')
    expect(request).toHaveBeenCalledTimes(3)
    request.mockResolvedValueOnce(response(2, { role: '新生', starredSources: [], searches: [] }))
    prefs.resolveConflict('local')
    await flushPromises()
    expect(request).toHaveBeenLastCalledWith(
      expect.objectContaining({
        method: 'PUT',
        headers: { 'X-NotifAI-Account': alice.id, 'If-Match': '"1"' },
      }),
    )
    expect(prefs.syncError.value).toBe('')
  })

  it('keeps local edits when cloud access is unavailable and ignores a revoked in-flight read', async () => {
    const account = useAccountStore()
    account.user = alice
    const prefs = useCampusPreferences()
    prefs.setSyncEnabled(true)
    prefs.saveSearch(weekly)
    expect(request).not.toHaveBeenCalled()
    expect(prefs.syncEnabled.value).toBe(false)
    account.cloudReady = true
    const pending = Promise.withResolvers<unknown>()
    request.mockReturnValueOnce(pending.promise)
    prefs.setSyncEnabled(true)
    prefs.setSyncEnabled(false)
    pending.resolve(response(1, remote))
    await flushPromises()
    expect(prefs.conflict.value).toBeUndefined()
    expect(prefs.starredSources.value).toEqual([])
    expect(prefs.searches.value).toEqual([weekly])
    expect(request).toHaveBeenCalledTimes(1)
  })

  it('ignores a late response after account change and rejects inconsistent ETags', async () => {
    const prefs = signedIn()
    const pending = Promise.withResolvers<unknown>()
    request.mockReturnValueOnce(pending.promise)
    prefs.setSyncEnabled(true)
    useAccountStore().user = bob
    pending.resolve(response(2, remote))
    await flushPromises()
    expect(prefs.syncEnabled.value).toBe(false)
    expect(prefs.searches.value).toEqual([])
    request.mockResolvedValueOnce({ ...response(3, remote), headers: { etag: '"4"' } })
    prefs.setSyncEnabled(true)
    await flushPromises()
    expect(prefs.syncError.value).toContain('未能同步')
    expect(prefs.starredSources.value).toEqual([])
  })
})
