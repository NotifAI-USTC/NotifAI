import { ref } from 'vue'
import { createPinia } from 'pinia'
import { createMemoryHistory, createRouter } from 'vue-router'
import { createVuetify } from 'vuetify/dist/vuetify.js'
import { flushPromises, mount } from '@vue/test-utils'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import Discovery from '../views/Discovery.vue'
import { useAccountStore } from '../stores/account'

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
      { path: '/detail/:id', component: {} },
    ],
  })
  await router.push(path)
  const pinia = createPinia()
  const wrapper = mount(Discovery, {
    attachTo: document.body,
    global: {
      plugins: [pinia, router, createVuetify()],
      stubs: { VIcon: true, transition: false },
    },
  })
  await flushPromises()
  return { router, wrapper, account: useAccountStore(pinia) }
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
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

it('keeps submitted evidence distinct from edits and restores saved filters after reset', async () => {
  const { wrapper } = await openPage('/discover')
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
  expect(article.text()).toContain('排序分 8')
  wrapper.unmount()
})

it('shows range errors before searching and clears invalid filters for a preset', async () => {
  const { wrapper } = await openPage('/discover')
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
  expect(wrapper.text()).toContain('已达到结果或候选上限')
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
  await flushPromises()
  expect(router.currentRoute.value.query).toEqual({ mode: 'feeds', sourceId: 'teach' })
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
