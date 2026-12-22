import { effectScope, nextTick, type EffectScope } from 'vue'
import { createPinia, setActivePinia } from 'pinia'
import { createMemoryHistory, createRouter } from 'vue-router'
import { createVuetify } from 'vuetify/dist/vuetify.js'
import { mdiRefresh } from '@mdi/js'
import { flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { useAccountStore } from '../stores/account'
import RelatedNotices from '../components/RelatedNotices.vue'
import { directory, emptySearch, parseHit, parseSearch, searchNotices } from './api'
import { fetchSourceDetail } from './sources'
import { useResource } from './useResource'
import { useSaved } from './saved'

const hit = {
  id: 'id1',
  title: '课程安排',
  source: '教务处',
  sourceId: 'teach',
  publishDate: '',
  deadline: null,
  originUrl: 'https://teach.ustc.edu.cn/x',
  targetAudience: '',
  categories: ['course_selection'],
  contentType: 'notice',
  score: 1.2,
  reasons: ['提及课程'],
  matchField: 'cleanContent',
  matchSnippet: '<img src=x onerror="alert(1)">',
  places: [],
}
const search = {
  ...emptySearch(),
  q: '奖学金 & 交流',
  limit: 50,
  sourceId: 'teach',
  audience: '本科生',
  openOnly: true,
  category: 'scholarship',
  contentType: 'notice',
  dateFrom: '2024-02-29',
  dateTo: '2025-03-01',
  deadlineFrom: '2025-05-01',
  deadlineTo: '2025-12-31',
}
const signal = new AbortController().signal
const network = vi.fn<(request: Request) => Promise<Response>>()
let effects: EffectScope
beforeEach(() => {
  vi.stubEnv('VITE_API_BASE_URL', 'https://api.example.org/api')
  vi.stubGlobal('fetch', network.mockReset())
  setActivePinia(createPinia())
  effects = effectScope()
})
afterEach(() => {
  effects.stop()
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

it('preserves all filters, encodes terms, and never sends a session for public discovery', async () => {
  network.mockResolvedValueOnce(
    Response.json({ query: search.q, interpretation: ['奖助学金'], items: [hit], truncated: true }),
  )
  const response = await searchNotices(parseSearch(search), signal)
  const [request] = network.mock.calls[0]!
  expect(request.credentials).toBe('omit')
  expect(request.headers.has('X-NotifAI-Account')).toBe(false)
  const url = new URL(request.url)
  expect(url.pathname).toBe('/api/discovery/search')
  expect(Object.fromEntries(url.searchParams)).toEqual({ ...search, openOnly: 'true', limit: '50' })
  expect(response.items[0]?.publishDate).toBeNull()
  expect(response.truncated).toBe(true)
})

it.each([
  { q: '  ' },
  { limit: 0 },
  { limit: 51 },
  { limit: 1.5 },
  { openOnly: 'false' },
  { sourceId: 'a/b' },
  { category: 'fake' },
  { dateFrom: '2025-02-29' },
  { deadlineFrom: '2026-01-01' },
  { contentType: 'markdown' },
  { q: 'x'.repeat(161) },
])('rejects invalid saved search %o', (change) => {
  expect(() => parseSearch({ ...search, ...change })).toThrow()
})

it('rejects malformed evidence, unsafe links and malformed directories', async () => {
  expect(parseHit({ ...hit, originUrl: 'https://ustc.edu.cn.evil.example/' }).originUrl).toBe('')
  for (const change of [
    { deadline: '' },
    { score: NaN },
    { categories: ['bogus'] },
    { places: '东区' },
    { id: '../../a' },
  ]) {
    expect(() => parseHit({ ...hit, ...change })).toThrow()
  }
  network.mockResolvedValueOnce(Response.json({ items: [{}] }))
  await expect(directory('', signal)).rejects.toThrow()
  const row = {
    name: '图书馆',
    sourceId: 'lib',
    group: '其他',
    keywords: ['借书'],
    originUrl: 'javascript:bad',
    notices: [],
  }
  network.mockResolvedValueOnce(Response.json({ items: [row] }))
  expect((await directory('借书', signal)).items).toEqual([{ ...row, originUrl: '' }])
})

it('renders snippets as text, compares history and clears the old timeline on a stale id', async () => {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/:all(.*)*', component: {} }],
  })
  await router.push('/detail/id1')
  const related = {
    notice: hit,
    timeline: [hit],
    history: [{ ...hit, id: 'past', title: '往年事项', publishDate: '2024-07-01' }],
    differences: ['截止时间不同'],
    patterns: ['七月发布'],
    truncated: true,
  }
  network.mockResolvedValueOnce(Response.json(related))
  const wrapper = mount(RelatedNotices, {
    props: { noticeId: 'id1' },
    global: {
      plugins: [router, createVuetify({ icons: { aliases: { refresh: mdiRefresh } } })],
      stubs: { transition: false },
    },
  })
  await flushPromises()
  expect(wrapper.text()).toContain(hit.matchSnippet)
  const current = wrapper.get('article')
  expect(current.get('[aria-current="true"]').text()).toContain('本条 · 课程安排')
  expect(current.find('a[href="/detail/id1"]').exists()).toBe(false)
  expect(current.text()).toContain('发布：未知')
  expect(current.text()).not.toContain('排序分')
  expect(current.get('a[target="_blank"]').attributes('rel')).toBe('noopener noreferrer')
  expect(wrapper.find('img').exists()).toBe(false)
  expect(wrapper.get('table').text()).toContain('2024-07-01')
  expect(wrapper.text()).toContain('截止时间不同')
  network.mockResolvedValueOnce(Response.json({ ...related, timeline: [] }))
  await wrapper.setProps({ noticeId: 'id2' })
  await flushPromises()
  expect(wrapper.find('table').exists()).toBe(false)
  expect(wrapper.get('[role="alert"]').text()).toContain('加载失败')
  wrapper.unmount()
})

it('distinguishes missing scheduler records from independent analysis quality', async () => {
  const status = {
    sourceId: 'teach',
    name: '教务处',
    group: '教学',
    available: false,
    status: 'unavailable',
    alerts: ['unavailable'],
    lastAttemptAt: null,
    lastSuccessAt: null,
    freshnessSeconds: null,
    validCount: null,
    discardedCount: null,
    retryPending: null,
    consecutiveFailures: null,
    durationSeconds: null,
    exitCode: null,
    noticeCount: 4,
    analyzedCount: 2,
    analysisCoverage: 0.5,
  }
  const generatedAt = '2026-01-01T08:00:00Z'
  network.mockResolvedValueOnce(Response.json({ items: [status], generatedAt }))
  const result = await fetchSourceDetail('teach', signal)
  expect(result.metrics['分析覆盖率']).toBe('50.0%')
  expect(result.metrics['有效记录']).toBeNull()
  for (const change of [
    { sourceId: 'wrong' },
    { analysisCoverage: 2 },
    { available: 1 },
    { freshnessSeconds: -3 },
  ]) {
    network.mockResolvedValueOnce(Response.json({ items: [{ ...status, ...change }], generatedAt }))
    await expect(fetchSourceDetail('teach', signal)).rejects.toThrow()
  }
})

it('ignores superseded requests, keeps the previous result on failure and retries', async () => {
  const state = effects.run(() => useResource<string>())!
  const old = state.load(async () => {
    await nextTick()
    return '过期'
  })
  await state.load(async () => '新结果')
  await old
  let fail = true
  await state.load(async () => {
    if (fail) throw new Error('sensitive body')
    return '重试成功'
  })
  expect(state.data.value).toBe('新结果')
  expect(state.error.value).not.toContain('sensitive body')
  fail = false
  state.retry()
  await nextTick()
  expect(state.data.value).toBe('重试成功')
})

it('isolates accounts and guest, strips extra fields, rejects corruption and reports failed writes', () => {
  const account = useAccountStore()
  const alice = { id: 'a'.repeat(32), username: null, displayName: '甲' }
  account.user = alice
  const state = effects.run(useSaved)!
  const input = { ...parseSearch(search), path: 'never store this' }
  state.update(input)
  state.update(input)
  expect(state.saved.value).toEqual([{ id: expect.any(String), search }])
  account.user = { ...alice, id: 'b'.repeat(32) }
  expect(state.saved.value).toEqual([])
  account.user = null
  account.startupUnavailable = true
  expect(state.saved.value).toEqual([])
  state.update({ ...input, q: '离线检索' })
  expect(state.saved.value[0]?.search.q).toBe('离线检索')
  account.startupUnavailable = false
  account.user = alice
  expect(state.saved.value[0]?.search).toEqual(search)
  const key = localStorage.key(0)!
  expect(localStorage.getItem(key)).not.toContain('never store this')
  const id = state.saved.value[0]!.id
  vi.spyOn(localStorage, 'setItem').mockImplementationOnce(() => {
    throw new Error('quota')
  })
  state.update(id)
  expect(state.message.value).toContain('未能更新')
  expect(state.saved.value[0]?.id).toBe(id)
  state.update(id)
  expect(state.saved.value).toEqual([])
  localStorage.setItem(
    key,
    JSON.stringify({ version: 1, items: [{ id, search: { ...search, limit: 99 } }] }),
  )
  state.refresh()
  expect(state.saved.value).toEqual([])
  expect(state.message.value).toContain('无法读取')
})
