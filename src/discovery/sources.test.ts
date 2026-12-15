import { createMemoryHistory, createRouter } from 'vue-router'
import { createVuetify } from 'vuetify/dist/vuetify.js'
import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import SourceHealth from '../components/SourceHealth.vue'
import ReportIssue from '../components/ReportIssue.vue'
import { fetchSourceDetail } from './sources'
import { publicLink } from './issues'

const status = {
  sourceId: 'teach',
  name: '教务处',
  group: '校级部门',
  channel: 'website',
  available: true,
  status: 'timeout',
  alerts: ['stale', 'consecutive_failures'],
  scope: '本科教学',
  homepage: 'https://www.teach.ustc.edu.cn/',
  expectedIntervalSeconds: 600,
  latestArticleDate: '2026-12-10',
  hasUpdates: null,
  failureCategory: '采集超时',
  lastAttemptAt: '2026-12-14T04:00:00Z',
  lastSuccessAt: '2026-12-13T16:30:00Z',
  freshnessSeconds: 41400,
  validCount: 0,
  discardedCount: 0,
  retryPending: 3,
  consecutiveFailures: 2,
  durationSeconds: 30,
  exitCode: 1,
  noticeCount: 4,
  analyzedCount: 2,
  analysisCoverage: 0.5,
  bodyCoverage: 0.75,
  postersChecked: 3,
  postersRecognized: 1,
  validSessions: 2,
  independentSessions: 1,
}
const response = (changes = {}) =>
  Response.json({ items: [{ ...status, ...changes }], generatedAt: '2026-12-14T04:00:00Z' })
const network = vi.fn<(request: Request) => Promise<Response>>()
enableAutoUnmount(afterEach)
beforeEach(() => {
  vi.stubEnv('VITE_API_BASE_URL', 'https://api.example.org/api')
  vi.stubGlobal('fetch', network.mockReset())
  vi.stubGlobal(
    'ResizeObserver',
    class {
      observe() {}
      unobserve() {}
      disconnect() {}
    },
  )
})
afterEach(() => {
  sessionStorage.clear()
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

it('T12 retains the last article and success across refresh failure, clearing the warning on a quiet recovery', async () => {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/discover', component: {} }],
  })
  await router.push('/discover')
  network
    .mockResolvedValueOnce(response())
    .mockResolvedValueOnce(new Response(null, { status: 503 }))
    .mockResolvedValueOnce(
      response({
        status: 'ok',
        alerts: [],
        failureCategory: null,
        consecutiveFailures: 0,
        retryPending: 0,
        lastSuccessAt: '2026-12-14T04:00:00Z',
        freshnessSeconds: 0,
        hasUpdates: false,
      }),
    )
  const view = mount(SourceHealth, {
    props: { sourceId: 'teach' },
    global: {
      plugins: [router, createVuetify()],
      stubs: { transition: false, 'transition-group': false },
    },
  })
  await flushPromises()
  expect(view.text()).toContain('更新可能延迟')
  expect(view.text()).toContain('00:30')
  expect(view.text()).toContain('75.0%')
  expect(view.text()).toContain('1 / 3 张已识别')
  expect(view.get('a[target="_blank"]').attributes('rel')).toBe('noopener noreferrer')
  await view.get('button').trigger('click')
  await flushPromises()
  expect(view.get('p[role="alert"]').text()).toContain('仍展示')
  expect(view.text()).toContain('2026-12-10')
  await view.get('button').trigger('click')
  await flushPromises()
  expect(view.text()).not.toContain('更新可能延迟')
  expect(view.text()).toContain('暂无新发布')
  expect(view.text()).toContain('12:00')
})

it('supports partner namespaces but rejects inconsistent counters and drops unsafe homepage URLs', async () => {
  const id = 'partner:official:ustc:club'
  const signal = new AbortController().signal
  network.mockResolvedValueOnce(
    response({
      sourceId: id,
      channel: 'wechat',
      homepage: 'https://evil.example.org/',
      addedSessions: 1,
    }),
  )
  const item = await fetchSourceDetail(id, signal)
  expect(item.channel).toBe('公众号')
  expect(item.homepage).toBe('')
  expect(item.metrics['本批新增独立场次']).toBe(1)
  for (const invalid of [
    { independentSessions: 3 },
    { postersRecognized: 4 },
    { bodyCoverage: 12 },
    { latestArticleDate: '2026-02-29' },
  ]) {
    network.mockResolvedValueOnce(response(invalid))
    await expect(fetchSourceDetail('teach', signal)).rejects.toThrow()
  }
})

it('uses an anonymous body-bound receipt for a retry and withdrawal, never sending notes in the URL', async () => {
  const id = '1'.repeat(32)
  network
    .mockResolvedValueOnce(new Response(null, { status: 503 }))
    .mockResolvedValueOnce(Response.json({ id, state: 'pending' }, { status: 201 }))
    .mockResolvedValueOnce(Response.json({ id, state: 'withdrawn' }))
  const view = mount(ReportIssue, {
    props: { noticeId: 'abc', version: 4 },
    global: { plugins: [createVuetify()], stubs: { transition: false, 'transition-group': false } },
  })
  await view.get('input[name="note"]').setValue('场次有误')
  await view.get('form').trigger('submit')
  await flushPromises()
  expect(view.get('p[role="alert"]').text()).toContain('暂不可用')
  await view.get('form').trigger('submit')
  await flushPromises()
  expect(view.text()).toContain('等待人工核对')
  await view.get('button[aria-label^="撤回提交"]').trigger('click')
  await flushPromises()
  expect(view.text()).toContain('已撤回')
  expect(view.find('button[aria-label^="撤回提交"]').exists()).toBe(false)
  const bodies = []
  for (const [req] of network.mock.calls) {
    expect(req.method).toBe('POST')
    expect(new URL(req.url).search).toBe('')
    expect(req.headers.has('X-NotifAI-Account')).toBe(false)
    bodies.push(await req.json())
  }
  expect(bodies[0]).toMatchObject({
    noticeId: 'abc',
    version: 4,
    token: expect.stringMatching(/^[0-9a-f]{64}$/),
    note: '场次有误',
  })
  expect(bodies[1]).toEqual(bodies[0])
  expect(bodies[2]).toEqual({ token: bodies[0].token })
})

it('keeps directory filters after a timeout and sends a suggestion only for human review', async () => {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/discover', component: {} }],
  })
  await router.push('/discover?mode=source')
  network
    .mockRejectedValueOnce(new Error('timeout'))
    .mockResolvedValueOnce(response())
    .mockResolvedValueOnce(Response.json({ id: '2'.repeat(32), state: 'pending' }, { status: 201 }))
  const view = mount(SourceHealth, {
    global: {
      plugins: [router, createVuetify()],
      stubs: { transition: false, 'transition-group': false },
    },
  })
  await flushPromises()
  expect(view.text()).toContain('本地来源目录')
  await view.get('input[type="search"]').setValue('教务')
  await view.get('button').trigger('click')
  await flushPromises()
  expect((view.get('input[type="search"]').element as HTMLInputElement).value).toBe('教务')
  expect(view.get('article a').attributes('href')).toContain('sourceId=teach')
  const url = 'https://math.ustc.edu.cn/news/1'
  await view.get('input[name="url"]').setValue(url)
  await view.get('form').trigger('submit')
  await flushPromises()
  expect(view.text()).toContain('等待人工核对')
  const [request] = network.mock.calls[2]!
  expect(request.url).toBe('https://api.example.org/api/sources/issues')
  expect(await request.json()).toEqual({ kind: 'link', token: expect.any(String), note: '', url })
})

it('limits suggested links to credential-free reviewable articles', () => {
  expect(publicLink('https://mp.weixin.qq.com/s/99_article_link')).toBe(true)
  expect(publicLink('https://math.ustc.edu.cn/info/1.htm')).toBe(true)
  for (const bad of [
    'https://math.ustc.edu.cn.evil.org/info',
    'https://math.ustc.edu.cn/info?secret=x',
    'https://u@ustc.edu.cn/1',
    'https://ustc.edu.cn/calendar-feeds/private/123',
  ]) {
    expect(publicLink(bad)).toBe(false)
  }
})
