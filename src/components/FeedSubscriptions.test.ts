import { createPinia } from 'pinia'
import { createMemoryHistory, createRouter } from 'vue-router'
import { createVuetify } from 'vuetify/dist/vuetify.js'
import { enableAutoUnmount, flushPromises, mount } from '@vue/test-utils'
import { afterEach, expect, it, vi } from 'vitest'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { useUserSettingsStore } from '../stores/userSettings'
import FeedSubscriptions from './FeedSubscriptions.vue'

enableAutoUnmount(afterEach)
afterEach(() => {
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

it('previews the effective public scope before copying, excluding private search filters and local blocked terms', async () => {
  vi.stubEnv('VITE_API_BASE_URL', 'https://api.example.org/api')
  vi.stubGlobal(
    'ResizeObserver',
    class {
      observe() {}
      unobserve() {}
      disconnect() {}
    },
  )
  const writeText = vi.fn().mockResolvedValue(undefined)
  const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/discover', component: {} }],
  })
  await router.push('/discover')
  const pinia = createPinia()
  const settings = useUserSettingsStore(pinia)
  settings.addKeyword('保密')
  const prefs = useCampusPreferences()
  prefs.saveSearch({
    id: 'test-rule',
    label: '我的定期检索',
    weekday: 5,
    query: {
      mode: 'notices',
      keyword: '保密公告',
      sourceId: 'teach',
      audience: '本科生',
      starred: '1',
    },
  })
  const wrapper = mount(FeedSubscriptions, {
    props: { sourceId: 'teach' },
    global: {
      plugins: [pinia, router, createVuetify()],
      stubs: { VIcon: true, transition: false },
    },
  })
  try {
    Object.defineProperty(navigator, 'clipboard', { configurable: true, value: { writeText } })
    await flushPromises()
    const button = (text: string) => wrapper.findAll('button').find((b) => b.text() === text)!
    expect(wrapper.get('a[href*="rule="]').attributes('href')).toBe('/discover?rule=test-rule')
    await button('带入订阅链接').trigger('click')
    expect(wrapper.text()).toContain('不限关键词')
    expect(wrapper.get('a[href*="atom.xml"]').attributes('href')).toBe(
      'https://api.example.org/api/atom.xml?source=teach',
    )
    await wrapper.get('input[maxlength="128"]').setValue('科研 & 交流')
    expect(wrapper.text()).toContain('关键词「科研 & 交流」')
    expect(writeText).not.toHaveBeenCalled()
    await button('复制 ICS').trigger('click')
    const copied = new URL(writeText.mock.calls[0][0])
    expect(Object.fromEntries(copied.searchParams)).toEqual({
      source: 'teach',
      keyword: '科研 & 交流',
      kind: 'all',
      days: '30',
    })
    expect(wrapper.get('a[href*="events.ics"]').attributes('href')).toBe(
      'https://api.example.org/api/schedule/events.ics',
    )
    expect(wrapper.text()).toContain('登录后可创建或撤销私有日历')
  } finally {
    if (original) Object.defineProperty(navigator, 'clipboard', original)
    else Reflect.deleteProperty(navigator, 'clipboard')
    prefs.removeSearch('test-rule')
    settings.removeKeyword('保密')
  }
})
