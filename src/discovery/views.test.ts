import { h, ref } from 'vue'
import { createPinia } from 'pinia'
import { createMemoryHistory, createRouter, RouterView } from 'vue-router'
import { createVuetify } from 'vuetify/dist/vuetify.js'
import { flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import Discovery from '../views/Discovery.vue'
import { useAccountStore } from '../stores/account'
import { useAgenda } from '../composables/useAgenda'

vi.mock('../composables/useSourceCatalog', () => {
  return {
    useSourceCatalog: () => ({
      sourceItems: ref([{ id: 'teach', name: '教务处' }]),
      loadSources: async () => true,
      error: ref(''),
    }),
  }
})

const network = vi.fn<(request: Request) => Promise<Response>>()
const hit = {
  id: 'talk',
  title: '课程分享',
  source: '教务处',
  sourceId: 'teach',
  publishDate: '',
  deadline: '2026-12-01',
  originUrl: 'https://teach.ustc.edu.cn/talk',
  targetAudience: '本科生',
  categories: ['academic_lecture'],
  contentType: 'notice',
  score: 8,
  reasons: ['标题匹配'],
  matchField: 'aiSummary',
  matchSnippet: '<b>分享</b>',
  places: ['报告厅'],
}

async function openPage(path: string) {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/discover', component: Discovery },
      { path: '/detail/:id', component: { template: '<div>详情</div>' } },
      { path: '/agenda', component: { template: '<div>待办</div>' } },
      { path: '/favorites', component: { template: '<div>个人搜索</div>' } },
      { path: '/user/subscription', component: {} },
      { path: '/user/feeds', component: {} },
    ],
  })
  await router.push(path)
  const pinia = createPinia()
  const wrapper = mount(
    { render: () => h(RouterView) },
    {
      attachTo: document.body,
      global: {
        plugins: [pinia, router, createVuetify()],
        stubs: { VIcon: true, transition: false, 'transition-group': false },
      },
    },
  )
  await flushPromises()
  return { router, wrapper, account: useAccountStore(pinia), pinia }
}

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
  vi.useRealTimers()
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

const session = {
  id: 'a'.repeat(32),
  noticeId: hit.id,
  title: '周五的报告',
  source: hit.source,
  sourceId: hit.sourceId,
  originUrl: hit.originUrl,
  publishDate: '2026-12-14',
  category: '讲座',
  mode: '线下',
  campus: '东校区',
  location: '报告厅',
  organizer: '理学院',
  speaker: '',
  cover: 'javascript:alert(1)',
  registration: '无需报名',
  audience: '本科生',
  status: 'active',
  sources: [],
  updatedAt: '2026-12-14T00:00:00Z',
  actions: [
    {
      id: 'b'.repeat(32),
      sessionId: 'a'.repeat(32),
      noticeId: hit.id,
      kind: 'event',
      label: '开场',
      audience: '',
      date: '2026-12-18',
      time: '19:00',
      startDate: '',
      startTime: '',
      endDate: '',
      endTime: '',
      verification: 'explicit',
      status: 'active',
      evidence: '12月18日 19:00',
      reason: '',
      previousDate: '',
      previousTime: '',
      version: 1,
      capacityLimited: false,
      before: false,
    },
  ],
}
const activity = {
  ...hit,
  kind: 'activity',
  session,
  actionId: 'b'.repeat(32),
  category: '讲座',
  missing: [],
  updated: false,
  summary: '摘录',
  channel: '官网',
  stage: '',
}
function respond(data: Record<string, unknown> = {}) {
  network.mockResolvedValueOnce(
    Response.json({
      query: '',
      literal: false,
      mode: 'activities',
      filters: {},
      items: [activity],
      total: 1,
      pending: [],
      pendingTotal: 0,
      expanded: [],
      expandedTotal: 0,
      suggestions: [],
      truncated: false,
      ...data,
    }),
  )
}

it('keeps uncertain sessions out of the main count and removes only the requested constraint', async () => {
  const q = '周五15:00后东区讲座'
  const filters = { category: '讲座', date: '2026-12-18', after: '15:00', campus: '东校区' }
  const missing = {
    ...activity,
    actionId: '',
    session: { ...session, actions: [], campus: '' },
    missing: ['缺少开场时间', '校区未注明'],
  }
  respond({
    query: q,
    filters,
    total: 0,
    items: [],
    pending: [missing],
    pendingTotal: 1,
    suggestions: ['campus', 'after'],
  })
  const { wrapper } = await openPage(`/discover?mode=search&q=${encodeURIComponent(q)}`)
  expect(wrapper.text()).toContain('符合条件 0 场，另有 1 场待核对')
  expect(wrapper.get('article').text()).toContain('缺少开场时间、校区未注明')
  expect(wrapper.get('article').text()).not.toContain('加入日历')
  expect(wrapper.find('img').exists()).toBe(false)
  respond({ query: q, filters: { ...filters, campus: '' } })
  await wrapper.get('button[aria-label="移除校区：东校区"]').trigger('click')
  await flushPromises()
  const request = network.mock.calls[1]![0]
  expect(request.method).toBe('POST')
  expect(await request.json()).toMatchObject({ q, mode: 'activities', filters: { campus: '' } })
  expect(wrapper.get('article').text()).toContain('2026-12-18 19:00')
  expect(wrapper.get('article').get('a[href*="session="]').attributes('href')).toContain(session.id)
  wrapper.unmount()
})

it('moves private intent to favorites without submitting the sentence to the public feed', async () => {
  const q = '我收藏过但还没有办理的通知'
  const { wrapper, router } = await openPage(`/discover?mode=search&q=${encodeURIComponent(q)}`)
  await vi.waitFor(() => expect(router.currentRoute.value.path).toBe('/favorites'))
  expect(router.currentRoute.value.query).toEqual({ scope: 'personal', q })
  expect(network).not.toHaveBeenCalled()
  wrapper.unmount()
})

it('explains alias hits and removes a single term without clearing a time range', async () => {
  const q = '周末 AI 课程'
  const filters = { keyword: 'AI 课程', after: '14:00', before: '16:00' }
  respond({
    query: q,
    filters,
    items: [
      { ...activity, reasons: ['标题包含：ai → 人工智能'], matchSnippet: '<b>人工智能课程</b>' },
    ],
  })
  const { wrapper } = await openPage(`/discover?mode=search&q=${encodeURIComponent(q)}`)
  expect(wrapper.text()).toContain('开场时段含起点、不含终点')
  expect(wrapper.get('article').text()).toContain('相关词匹配')
  expect(
    wrapper
      .get('article details')
      .findAll('mark')
      .some((mark) => mark.text() === '人工智能'),
  ).toBe(true)
  expect(wrapper.find('article b').exists()).toBe(false)
  respond({ query: q, filters: { ...filters, keyword: '课程' } })
  await wrapper.get('[aria-label="移除关键词：AI"]').trigger('click')
  await flushPromises()
  expect(await network.mock.calls[1]![0].json()).toMatchObject({ q, filters: { keyword: '课程' } })
  expect(wrapper.find('[aria-label="移除关键词：AI"]').exists()).toBe(false)
  expect(wrapper.find('[aria-label="移除早于：16:00"]').exists()).toBe(true)
  wrapper.unmount()
})

it('restores a previous feed entry, draft filters and keyboard focus after detail navigation', async () => {
  respond({ filters: { date: '2026-12-18', after: '18:00' } })
  const { wrapper, router } = await openPage(
    '/discover?mode=activities&date=2026-12-18&after=18:00',
  )
  expect(await network.mock.calls[0]![0].json()).toMatchObject({
    mode: 'activities',
    filters: { date: '2026-12-18', after: '18:00' },
  })
  await wrapper
    .findAll('button')
    .find((b) => b.text() === '更多筛选')!
    .trigger('click')
  await wrapper.get('form input[type=search]').setValue('人工智能')
  const link = wrapper.get('article h3 a')
  ;(link.element as HTMLElement).focus()
  await link.trigger('click')
  await vi.waitFor(() => expect(router.currentRoute.value.path).toBe('/detail/talk'))
  respond({ filters: { date: '2026-12-18', after: '18:00' } })
  router.back()
  await vi.waitFor(() => expect(wrapper.find('article h3 a').exists()).toBe(true))
  expect((wrapper.get('form input[type=search]').element as HTMLInputElement).value).toBe(
    '人工智能',
  )
  expect(wrapper.get('fieldset').text()).toContain('适用对象')
  expect(document.activeElement).toBe(wrapper.get('article h3 a').element)
  wrapper.unmount()
})

it('saves a recurring rule privately, then replays it by id with the original date removed', async () => {
  vi.useFakeTimers({ toFake: ['Date'] })
  vi.setSystemTime(new Date('2026-12-31T17:00:00Z'))
  const filters = { date: '2026-12-18', keyword: 'AI', audience: '本科生', unread: '1' }
  respond({ filters })
  const { wrapper, router } = await openPage('/discover')
  const button = (label: string) => wrapper.findAll('button').find((b) => b.text().includes(label))!
  await button('保存搜索').trigger('click')
  await button('每周五').trigger('click')
  await button('已保存（').trigger('click')
  const link = wrapper.get('a[href*="rule="]')
  expect(link.attributes('href')).toMatch(/^\/discover\?rule=[0-9a-f]{32}$/)
  respond({ filters })
  await link.trigger('click')
  await vi.waitFor(() => expect(router.currentRoute.value.query.rule).toBeTruthy())
  const data = await network.mock.calls[1]![0].json()
  expect(data.filters).toMatchObject({ keyword: 'AI', audience: '本科生', unread: '1' })
  expect(data.filters.date).toBe('2027-01-01')
  wrapper.unmount()
})

it('copies only the public session link and keeps registration and attendance independent', async () => {
  vi.useFakeTimers({ toFake: ['Date'] })
  vi.setSystemTime(new Date('2026-12-14T04:00:00Z'))
  const copy = vi.fn().mockResolvedValue(undefined)
  vi.stubGlobal('navigator', { userAgent: navigator.userAgent, clipboard: { writeText: copy } })
  const registration = {
    ...session.actions[0],
    id: 'c'.repeat(32),
    kind: 'registration',
    label: '报名',
    date: '2026-12-17',
    time: '17:00',
    evidence: '12 月 17 日 17:00 截止报名',
  }
  const item = {
    ...activity,
    session: { ...session, registration: '报名期内', actions: [...session.actions, registration] },
  }
  respond({ items: [item], filters: { audience: '本科生' } })
  const { wrapper, router, pinia } = await openPage('/discover?mode=activities&audience=本科生')
  const agenda = useAgenda(pinia)
  const button = (name: string) =>
    wrapper
      .get('article')
      .findAll('button')
      .find((b) => b.text() === name)!
  await button('复制本场链接').trigger('click')
  expect(new URL(copy.mock.calls[0]![0]).hash).toBe(`#/detail/talk?session=${session.id}`)
  await button('报名提醒').trigger('click')
  await vi.waitFor(() => expect(router.currentRoute.value.path).toBe('/agenda'))
  expect(agenda.snapshot.tasks[0]).toMatchObject({
    id: router.currentRoute.value.query.task,
    actionId: registration.id,
  })
  respond({ items: [item], filters: { audience: '本科生' } })
  router.back()
  await vi.waitFor(() => expect(wrapper.find('article').exists()).toBe(true))
  await button('加入日历').trigger('click')
  await vi.waitFor(() => expect(router.currentRoute.value.path).toBe('/agenda'))
  expect(agenda.snapshot.tasks.map((task) => task.actionId)).toEqual([
    registration.id,
    activity.actionId,
  ])
  wrapper.unmount()
})

it('rejects a registration deadline mislabeled as an event start', async () => {
  respond({
    items: [
      {
        ...activity,
        session: { ...session, actions: [{ ...session.actions[0], kind: 'registration' }] },
      },
    ],
  })
  const { wrapper } = await openPage('/discover?mode=activities')
  expect(wrapper.get('[role=alert]').text()).toContain('加载失败')
  expect(wrapper.find('article').exists()).toBe(false)
  wrapper.unmount()
})

it('keeps synonym results separate and sends exact matching only on request', async () => {
  const constraints = { keyword: '奖学金' }
  const expanded = {
    ...activity,
    kind: 'notice',
    title: '科研奖金申请',
    session: null,
    actionId: '',
    category: '奖助',
  }
  respond({
    mode: 'notices',
    query: '奖学金',
    filters: constraints,
    items: [],
    total: 0,
    expandedTotal: 1,
    expanded: [expanded],
  })
  const { wrapper } = await openPage('/discover?mode=search&q=奖学金')
  expect(wrapper.text()).toContain('符合条件 0 条')
  expect(wrapper.text()).toContain('同义词扩展 · 1 条')
  respond({ mode: 'notices', query: '奖学金', filters: constraints, items: [], total: 0 })
  await wrapper
    .findAll('button')
    .find((b) => b.text() === '只看原词')!
    .trigger('click')
  await flushPromises()
  expect(await network.mock.calls[1]![0].json()).toMatchObject({
    exact: true,
    literal: false,
    q: '奖学金',
  })
  expect(wrapper.text()).not.toContain('科研奖金申请')
  wrapper.unmount()
})

it('retains the previous result and retries a failed query without accidentally widening the scope', async () => {
  respond({
    mode: 'notices',
    items: [
      { ...activity, kind: 'notice', session: null, actionId: '', category: '奖助', stage: '公示' },
    ],
  })
  const { wrapper } = await openPage('/discover?mode=notices')
  network.mockRejectedValueOnce(new Error('offline'))
  await wrapper.get('input[type=search]').setValue('本科生奖学金')
  await wrapper
    .findAll('button')
    .find((b) => b.text() === '申请中')!
    .trigger('click')
  await flushPromises()
  expect(wrapper.get('[role=alert]').text()).toContain('保留上次结果')
  expect(wrapper.get('article').text()).toContain('公示')
  const card = wrapper.get('article')
  expect(card.get('h3 a').text()).toBe(hit.title)
  expect(card.get('[aria-label="预览详情"]').isVisible()).toBe(true)
  expect(card.get('[aria-label="收藏通知"]').isVisible()).toBe(true)
  const more = card.get('button[aria-label="更多通知操作"]')
  await more.trigger('click')
  await card
    .findAll('button')
    .find((control) => control.text() === '置顶通知')!
    .trigger('click')
  await more.trigger('click')
  expect(
    card
      .findAll('button')
      .find((control) => control.text() === '取消置顶通知')!
      .isVisible(),
  ).toBe(true)
  expect(card.get('[aria-label="分享通知"]').isVisible()).toBe(true)
  respond({
    mode: 'notices',
    query: '本科生奖学金',
    total: 0,
    items: [],
    filters: { stage: '申请中', keyword: '奖学金', audience: '本科生' },
  })
  await wrapper.get('[role=alert] button').trigger('click')
  await flushPromises()
  expect(await network.mock.calls[2]![0].json()).toMatchObject({
    mode: 'notices',
    q: '本科生奖学金',
    filters: { stage: '申请中' },
  })
  expect(wrapper.find('article').exists()).toBe(false)
  wrapper.unmount()
})

it('keeps submitted evidence distinct from edits and restores saved filters after reset', async () => {
  const { wrapper } = await openPage('/discover?mode=search')
  const form = wrapper.get('form[role=search]')
  const button = (label: string) => form.findAll('button').find((b) => b.text().includes(label))!
  await form.get('input[type=search]').setValue('课程')
  await button('更多筛选').trigger('click')
  await form.get('input[maxlength="48"]').setValue('本科生')
  await form.findAll('input[type=date]')[0]!.setValue('2026-10-01')
  await form.get('input[type=number]').setValue('12')
  await form.get('input[type=checkbox]').trigger('click')
  await button('更多筛选').trigger('click')
  expect(button('更多筛选').attributes('aria-expanded')).toBe('false')
  expect(button('更多筛选').text()).toContain('本科生')
  await button('保存为智能订阅').trigger('click')
  expect(network).not.toHaveBeenCalled()
  await button('重置').trigger('click')
  expect(button('更多筛选').text()).not.toContain('本科生')
  await button('本机智能订阅').trigger('click')
  const saved = button('课程')
  expect(saved.text()).toContain('2026-10-01')
  network.mockResolvedValueOnce(
    Response.json({ query: '课程', items: [hit], interpretation: [], truncated: false }),
  )
  await saved.trigger('click')
  await flushPromises()
  expect(Object.fromEntries(new URL(network.mock.calls[0]![0].url).searchParams)).toMatchObject({
    q: '课程',
    audience: '本科生',
    limit: '12',
    openOnly: 'true',
    dateFrom: '2026-10-01',
  })
  await form.get('input[type=search]').setValue('新关键词')
  expect(wrapper.get('h2').text()).toContain('课程')
  const article = wrapper.get('article')
  expect(article.get('a[href="/detail/talk"]').text()).toBe(hit.title)
  expect(article.get('a[href*="sourceId=teach"]').text()).toBe(hit.source)
  expect(article.text()).toContain('截止：2026-12-01')
  expect(article.text()).toContain('摘要：<b>分享</b>')
  expect(article.find('b').exists()).toBe(false)
  wrapper.unmount()
})

it('shows range errors before searching and clears invalid filters for a preset', async () => {
  const { wrapper } = await openPage('/discover?mode=search')
  const form = wrapper.get('form[role=search]')
  await form.get('input[type=search]').setValue('选课')
  await form.get('button[aria-expanded]').trigger('click')
  const dates = form.findAll('input[type=date]')
  await dates[2]!.setValue('2026-11-05')
  await dates[3]!.setValue('2026-11-01')
  await form.trigger('submit')
  expect(wrapper.get('[role=alert]').text()).toContain('截止起始日不能晚于结束日')
  expect(network).not.toHaveBeenCalled()
  network.mockResolvedValueOnce(
    Response.json({ query: '本周 讲座', items: [], interpretation: [], truncated: true }),
  )
  await form
    .findAll('button')
    .find((button) => button.text() === '本周 讲座')!
    .trigger('keydown', { key: 'Enter' })
  await flushPromises()
  expect(wrapper.find('[role=alert]').exists()).toBe(false)
  expect(wrapper.text()).toContain('已达结果上限')
  expect(wrapper.text()).toContain('暂无匹配')
  expect(network).toHaveBeenCalledTimes(1)
  expect(new URL(network.mock.calls[0]![0].url).searchParams.has('deadlineFrom')).toBe(false)
  wrapper.unmount()
})

it('opens legacy map links in knowledge search without fetching a map', async () => {
  const { wrapper } = await openPage('/discover?mode=places')
  expect(wrapper.get('nav').text()).not.toContain('讲座地图')
  expect(wrapper.get('nav [aria-current="page"]').text()).toBe('知识检索')
  expect(wrapper.get('form[role=search]').text()).toContain('本周 讲座')
  expect(network).not.toHaveBeenCalled()
  wrapper.unmount()
})

it('keeps service notices and retries the last query after a failure', async () => {
  const service = {
    sourceId: 'teach',
    name: '教务处',
    group: '教学',
    keywords: ['课程'],
    originUrl: 'javascript:bad',
    notices: [hit],
  }
  network.mockResolvedValueOnce(Response.json({ items: [service] }))
  const { wrapper, router } = await openPage('/discover?mode=services')
  const card = wrapper.get('article')
  expect(card.find('a[target=_blank]').exists()).toBe(false)
  const toggle = card.get('button[aria-expanded]')
  await toggle.trigger('click')
  expect(card.get('a[href="/detail/talk"]').text()).toBe(hit.title)
  network.mockRejectedValueOnce(new Error('offline'))
  await wrapper.get('input[type=search]').setValue('选课')
  await wrapper.get('form').trigger('submit')
  await flushPromises()
  const alert = wrapper.get('[role=alert]')
  expect(alert.text()).toContain('仍展示上次结果')
  expect(wrapper.text()).toContain(hit.title)
  network.mockResolvedValueOnce(Response.json({ items: [{ ...service, notices: [] }] }))
  await alert.get('button').trigger('click')
  await flushPromises()
  expect(new URL(network.mock.calls[2]![0].url).searchParams.get('q')).toBe('选课')
  expect(wrapper.text()).toContain('暂无近期通知')
  await wrapper.get('button[aria-label="订阅：教务处"]').trigger('click')
  await vi.waitFor(() =>
    expect(router.currentRoute.value.query).toEqual({ mode: 'feeds', sourceId: 'teach' }),
  )
  wrapper.unmount()
})

it('saves and replays an opportunity even when the first request fails, and removes it on identity change', async () => {
  network.mockRejectedValueOnce(new Error('offline'))
  const { router, wrapper, account } = await openPage('/discover?mode=opportunities')
  expect(wrapper.get('[role=alert]').text()).toContain('无法连接')
  await wrapper
    .findAll('button')
    .find((b) => b.text() === '保存为智能订阅')!
    .trigger('click')
  await router.push('/discover?mode=feeds')
  await flushPromises()
  const link = wrapper.get('a[href*="saved="]')
  expect(link.text()).toBe('报名')
  expect(link.attributes('href')).not.toContain('报名')
  network.mockResolvedValueOnce(
    Response.json({
      query: '报名',
      interpretation: ['面向未来'],
      items: [],
      truncated: false,
    }),
  )
  await link.trigger('click')
  await vi.waitFor(() => expect(wrapper.text()).toContain('面向未来'))
  expect(new URL(network.mock.calls[1]![0].url).searchParams.get('openOnly')).toBe('true')
  account.user = { id: 'a'.repeat(32), username: null, displayName: '测试' }
  await flushPromises()
  expect(wrapper.text()).not.toContain('面向未来')
  expect(wrapper.text()).toContain('当前账号在本机没有这条订阅')
  wrapper.unmount()
})

it('keeps the subscription entry when the source scheduler has no data and applies the source to public links', async () => {
  network.mockResolvedValueOnce(new Response(null, { status: 404 }))
  const { wrapper } = await openPage('/discover?sourceId=teach')
  expect(wrapper.text()).toContain('暂时找不到')
  await wrapper
    .findAll('button')
    .find((b) => b.text() === '订阅此来源')!
    .trigger('click')
  await vi.waitFor(() => expect(wrapper.text()).toContain('公开订阅链接'))
  expect(wrapper.get('a[href*="calendar.ics"]').attributes('href')).toContain('source=teach')
  expect(wrapper.get('a[href*="atom.xml"]').attributes('href')).toContain('source=teach')
  expect(wrapper.text()).toContain('登录后可创建')
  wrapper.unmount()
})
