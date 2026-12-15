import { effectScope, ref, type EffectScope } from 'vue'
import { flushPromises } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import {
  createFeed,
  listFeeds,
  publicLinks,
  publicPreview,
  revokeFeed,
  type FeedOptions,
} from './feeds'
import { usePrivateCalendar } from './usePrivateCalendar'

const network = vi.fn<(request: Request) => Promise<Response>>()
const user = 'a'.repeat(32)
const signal = new AbortController().signal
const options: FeedOptions = {
  kind: 'campus',
  days: 30,
  source: 'teach',
  category: 'campus_event',
  keyword: '科研 & 交流',
}
const feed = {
  ...options,
  id: 'b'.repeat(32),
  scope: 'filtered',
  createdAt: '2026-05-21T13:14:15Z',
  expiresAt: '2027-05-21T13:14:15Z',
}
const path = '/api/me/calendar-feeds/private/' + 'q'.repeat(43) + '.ics'
let effects: EffectScope
beforeEach(() => {
  vi.stubEnv('VITE_API_BASE_URL', 'https://api.example.org/api/')
  vi.stubGlobal('fetch', network.mockReset())
  setActivePinia(createPinia())
  effects = effectScope()
})
afterEach(() => {
  effects.stop()
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

it('uses only backend-supported public filters and never copies account fields', () => {
  const privateSettings = {
    ...feed,
    path,
    user,
    keyword: `  ${options.keyword}  `,
    role: '新生',
    notes: '私人备注',
    blocked: ['屏蔽词'],
  }
  expect(publicPreview(privateSettings)).toEqual({
    source: options.source,
    category: options.category,
    keyword: options.keyword,
    calendar: expect.stringContaining('30'),
  })
  const links = publicLinks(privateSettings)
  const atom = new URL(links.atom)
  expect(atom.pathname).toBe('/api/atom.xml')
  const common = { source: 'teach', category: 'campus_event', keyword: options.keyword }
  expect(Object.fromEntries(atom.searchParams)).toEqual(common)
  const ics = new URL(links.ics)
  expect(ics.pathname).toBe('/api/calendar.ics')
  expect(Object.fromEntries(ics.searchParams)).toEqual({ ...common, kind: 'campus', days: '30' })
  for (const change of [
    { days: 91 },
    { days: 1.5 },
    { days: 0 },
    { keyword: path },
    { keyword: 'a\nb' },
    { source: '../x' },
  ]) {
    expect(() => publicLinks({ ...options, ...change })).toThrow()
  }
  vi.stubEnv('VITE_API_BASE_URL', 'https://foo@example.org/api')
  expect(() => publicLinks(options)).toThrow()
})

it('binds list, create and revoke to the session; splits capability from metadata', async () => {
  network
    .mockResolvedValueOnce(
      Response.json({ items: [{ ...feed, keyword: null, category: null, source: null }] }),
    )
    .mockResolvedValueOnce(Response.json({ ...feed, path }, { status: 201 }))
    .mockResolvedValueOnce(new Response(null, { status: 204 }))
  expect((await listFeeds(user, signal))[0]?.keyword).toBe('')
  const created = await createFeed(user, 'filtered', options, signal)
  expect(created).toEqual({ item: feed, url: 'https://api.example.org' + path })
  await revokeFeed(user, feed.id, signal)
  const requests = network.mock.calls.map(([request]) => request)
  for (const request of requests) {
    expect(request.credentials).toBe('include')
    expect(request.redirect).toBe('error')
    expect(request.cache).toBe('no-store')
    expect(request.headers.get('X-NotifAI-Account')).toBe(user)
    expect(request.url).not.toContain(user)
    expect(request.url).not.toContain('/private/')
  }
  expect(await requests[1]!.json()).toEqual({ ...options, scope: 'filtered' })
  expect(requests[2]!.url).toBe(
    'https://api.example.org/api/me/calendar-feeds/' + feed.id + '/revoke',
  )
  expect(requests[2]!.method).toBe('POST')
})

it('rejects token smuggling, unsafe origins, changed scopes and untrusted error details', async () => {
  for (const change of [
    { path: '//evil.example' + path },
    { path: path + '?leak' },
    { path, scope: 'starred' },
    { path, expiresAt: feed.createdAt },
  ]) {
    network.mockResolvedValueOnce(Response.json({ ...feed, ...change }, { status: 201 }))
    await expect(createFeed(user, 'filtered', options, signal)).rejects.toThrow('格式异常')
  }
  network.mockResolvedValueOnce(Response.json({ items: [{ ...feed, path }] }))
  await expect(listFeeds(user, signal)).rejects.toThrow('格式异常')
  network.mockRejectedValueOnce(new Error(path))
  await expect(listFeeds(user, signal)).rejects.toThrow('无法连接')
  vi.stubEnv('VITE_API_BASE_URL', 'http://api.example.org/api')
  await expect(listFeeds(user, signal)).rejects.toThrow('安全连接')
})

it('exposes a private URL only for explicit copy, clears it on success and retains rows on failed revoke', async () => {
  const writeText = vi
    .fn()
    .mockRejectedValueOnce(new Error('denied'))
    .mockResolvedValueOnce(undefined)
  vi.stubGlobal('navigator', { clipboard: { writeText } })
  network.mockResolvedValueOnce(Response.json({ items: [] }))
  const state = effects.run(() => usePrivateCalendar(ref(user)))!
  await flushPromises()
  network.mockResolvedValueOnce(Response.json({ ...feed, path }, { status: 201 }))
  await state.run({ type: 'create', scope: 'filtered', options })
  expect(state.feeds.value).toEqual([feed])
  expect(state.manual.value).toBe('')
  expect(writeText).not.toHaveBeenCalled()
  await state.copy()
  expect(state.manual.value).toBe('https://api.example.org' + path)
  await state.copy()
  expect(state.manual.value).toBe('')
  expect(state.issued.value).toBe('')
  expect(localStorage.length).toBe(0)
  network.mockResolvedValueOnce(Response.json({ detail: path }, { status: 503 }))
  await state.run({ type: 'revoke', id: feed.id })
  expect(state.feeds.value).toEqual([feed])
  expect(state.error.value).not.toContain(path)
  network.mockResolvedValueOnce(new Response(null, { status: 204 }))
  await state.run({ type: 'revoke', id: feed.id })
  expect(state.feeds.value).toEqual([])
  expect(state.message.value).toContain('移除旧订阅')
})

it('clears even a manually exposed capability when its feed is revoked', async () => {
  vi.stubGlobal('navigator', {
    clipboard: { writeText: vi.fn().mockRejectedValue(new Error('denied')) },
  })
  network
    .mockResolvedValueOnce(Response.json({ items: [] }))
    .mockResolvedValueOnce(Response.json({ ...feed, path }, { status: 201 }))
    .mockResolvedValueOnce(new Response(null, { status: 204 }))
  const state = effects.run(() => usePrivateCalendar(ref(user)))!
  await flushPromises()
  await state.run({ type: 'create', scope: 'filtered', options })
  await state.copy()
  expect(state.manual.value).toContain(path)
  await state.run({ type: 'revoke', id: feed.id })
  await state.copy()
  expect(state.manual.value).toBe('')
  expect(state.issued.value).toBe('')
})

it('never commits a late capability after switching accounts or requests private feeds as guest', async () => {
  const owner = ref('guest')
  const state = effects.run(() => usePrivateCalendar(owner))!
  expect(network).not.toHaveBeenCalled()
  network.mockResolvedValueOnce(Response.json({ items: [] }))
  owner.value = user
  await flushPromises()
  network
    .mockImplementationOnce(async () => {
      owner.value = 'c'.repeat(32)
      return Response.json({ ...feed, path }, { status: 201 })
    })
    .mockResolvedValueOnce(Response.json({ items: [] }))
  await state.run({ type: 'create', scope: 'filtered', options })
  await flushPromises()
  expect(owner.value).toBe('c'.repeat(32))
  expect(state.issued.value).toBe('')
  expect(state.feeds.value).toEqual([])
})
