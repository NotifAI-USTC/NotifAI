import { ref } from 'vue'
import { createPinia } from 'pinia'
import { createMemoryHistory, createRouter } from 'vue-router'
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
const block = { template: '<div><slot /></div>' }
const stubs = {
  VContainer: block,
  VCard: block,
  VCardTitle: block,
  VCardText: block,
  VBtn: { template: '<button><slot /></button>' },
  VSelect: true,
  VTextField: true,
  VCheckbox: true,
  VDivider: true,
}

async function openPage(path: string) {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/discover', component: Discovery }],
  })
  await router.push(path)
  const pinia = createPinia()
  const wrapper = mount(Discovery, { global: { plugins: [pinia, router], stubs } })
  await flushPromises()
  return { router, wrapper, account: useAccountStore(pinia) }
}

beforeEach(() => {
  vi.stubEnv('VITE_API_BASE_URL', 'https://api.example.org/api')
  vi.stubGlobal('fetch', network.mockReset())
})
afterEach(() => {
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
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
  await flushPromises()
  expect(wrapper.text()).toContain('面向未来')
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
  await flushPromises()
  expect(wrapper.get('a[href*="calendar.ics"]').attributes('href')).toContain('source=teach')
  expect(wrapper.get('a[href*="atom.xml"]').attributes('href')).toContain('source=teach')
  expect(wrapper.text()).toContain('登录后可创建')
  wrapper.unmount()
})
