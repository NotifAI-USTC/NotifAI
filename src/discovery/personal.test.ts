import { flushPromises, mount } from '@vue/test-utils'
import { createPinia } from 'pinia'
import { createMemoryHistory, createRouter } from 'vue-router'
import { createVuetify } from 'vuetify/dist/vuetify.js'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { useUserSettingsStore } from '../stores/userSettings'
import { useAgenda } from '../composables/useAgenda'
import { newTask, type AgendaTask } from '../utils/agenda'
import { isPersonalQuery } from './intent'
import { personalEntries, personalIntent, personalMatches } from './personal'
import MatchText from './MatchText.vue'
import Favorites from '../views/Favorites.vue'

const batch = vi.hoisted(() => vi.fn())
vi.mock('../composables/useBatchNoticeLoader', () => ({ loadBatchNotices: batch }))

function task(id: string, fields: Partial<AgendaTask> = {}): AgendaTask {
  return { ...newTask(), noticeId: id, title: `记录 ${id}`, ...fields }
}
const phrase = '我收藏过但还没有办理的通知'

describe('local unified search', () => {
  it('joins by notice, keeps independent tasks and separates unknown from unfinished', () => {
    const entries = personalEntries(
      ['active', 'absent', 'done', 'hidden', 'cancel'],
      new Map(),
      {},
      {},
      [
        task('active', { title: '待提交' }),
        task('active', { completedAt: '2026-12-21T00:00:00Z' }),
        task('hidden', { hidden: true }),
        task('cancel', { cancelled: true }),
        task('done', { completedAt: '2026-12-21T00:00:00Z' }),
        task('other'),
        task('solo', { noticeId: null, notes: '个人物品' }),
      ],
    )
    expect(isPersonalQuery(phrase)).toBe(true)
    expect(personalIntent('我收藏过，但还没有办理的通知有哪些？')).toEqual(personalIntent(phrase))
    const pending = personalMatches(entries, personalIntent(phrase))
    expect(pending.map(({ entry }) => entry.noticeId)).toEqual(['active'])
    expect(pending[0]!.tasks.map(({ title }) => title)).toEqual(['待提交'])
    expect(
      personalMatches(entries, personalIntent('已收藏 未添加待办')).map(
        ({ entry }) => entry.noticeId,
      ),
    ).toEqual(['absent'])
    expect(personalMatches(entries, personalIntent('个人物品'))[0]!.entry.noticeId).toBeNull()
    expect(personalMatches(entries, personalIntent('已完成的待办'))).toHaveLength(2)
  })

  it('checks all terms on the same task, not private text on a different or hidden action', () => {
    const entries = personalEntries(
      ['one'],
      new Map(),
      { 'notice:one': '新生' },
      { one: ['科研'] },
      [
        task('one', { notes: '表格', materials: [{ text: '身份证', checked: false }] }),
        task('one', { notes: '学号' }),
        task('one', { hidden: true, notes: '证书' }),
      ],
    )
    expect(
      personalMatches(entries, personalIntent('新生 科研 表格 身份证'))[0]!.tasks,
    ).toHaveLength(1)
    expect(personalMatches(entries, personalIntent('身份证 学号'))).toHaveLength(0)
    expect(personalMatches(entries, personalIntent('证书'))).toHaveLength(0)
  })

  it('matches verified deadlines across the year boundary but not openings or unverified dates', () => {
    const point = {
      label: '提交',
      date: '2027-01-03',
      time: '',
      audience: '',
      evidence: '',
      verification: 'explicit' as const,
    }
    const entries = personalEntries([], new Map(), {}, {}, [
      task('due', { deadlines: [point] }),
      task('event', { deadlines: [point], actionKind: 'event' }),
      task('unverified', { deadlines: [{ ...point, verification: 'unknown' }] }),
      task('later', { deadlines: [{ ...point, date: '2027-01-04' }] }),
    ])
    const plan = personalIntent('本周截止的待办', '2026-12-31')
    expect(plan.dates).toEqual(['2026-12-28', '2027-01-03'])
    expect(personalMatches(entries, plan).map(({ entry }) => entry.noticeId)).toEqual(['due'])
  })

  it('marks longest literal terms without interpreting HTML, patterns or losing Unicode offsets', async () => {
    const text = 'İ <img onerror=x> AI+ ai [a] AI+'
    const wrapper = mount(MatchText, { props: { text, query: 'ai AI+ [a]' } })
    expect(wrapper.text()).toBe(text)
    expect(wrapper.find('img').exists()).toBe(false)
    expect(wrapper.findAll('mark').map((element) => element.text())).toEqual([
      'AI+',
      'ai',
      '[a]',
      'AI+',
    ])
    await wrapper.setProps({ query: '   ' })
    expect(wrapper.findAll('mark')).toHaveLength(0)
    expect(wrapper.text()).toBe(text)
    wrapper.unmount()
  })
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

it('opens personal deep links without batch requests and rejects duplicate query parameters', async () => {
  vi.stubGlobal(
    'ResizeObserver',
    class {
      observe() {}
      unobserve() {}
      disconnect() {}
    },
  )
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/favorites', component: Favorites },
      { path: '/agenda', component: {} },
      { path: '/detail/:id', name: 'Detail', component: {} },
    ],
  })
  await router.push({ path: '/favorites', query: { scope: 'personal', q: phrase } })
  const pinia = createPinia()
  const settings = useUserSettingsStore(pinia)
  settings.starredIds = ['tracked', 'empty']
  const agenda = useAgenda(pinia)
  agenda.snapshot = {
    tasks: [task('tracked', { title: '研究计划确认' })],
    cursor: 0,
    updates: null,
  }
  const wrapper = mount(Favorites, {
    attachTo: document.body,
    global: { plugins: [pinia, router, createVuetify()], stubs: { VIcon: true } },
  })
  try {
    await flushPromises()
    expect(wrapper.get('article').text()).toContain('研究计划确认')
    expect(wrapper.get('article a[href^="/agenda"]').attributes('href')).toContain(
      agenda.snapshot.tasks[0]!.id,
    )
    window.dispatchEvent(
      new KeyboardEvent('keydown', { key: 'k', ctrlKey: true, cancelable: true }),
    )
    expect(document.activeElement).toBe(wrapper.get('input[type="search"]').element)
    expect(wrapper.text()).toContain('另看全部未添加待办的收藏（1）')
    await wrapper.get('[aria-label="移除未办理"]').trigger('click')
    await flushPromises()
    expect(wrapper.findAll('article')).toHaveLength(2)
    expect(router.currentRoute.value.query.q).toBe('已收藏')
    await router.replace({
      path: '/favorites',
      query: { scope: 'personal', q: [phrase, 'private'] },
    })
    await flushPromises()
    expect(wrapper.get('[role=alert]').text()).toContain('单条搜索语句')
    expect(wrapper.find('article').exists()).toBe(false)
    expect(batch).not.toHaveBeenCalled()
  } finally {
    wrapper.unmount()
  }
})
