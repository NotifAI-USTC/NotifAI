import { createServer } from 'node:http'
import { shallowMount } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { h } from 'vue'
import { createMemoryHistory, createRouter, RouterView } from 'vue-router'
import { afterAll, beforeAll, expect, it, vi } from 'vitest'
import { parseSession } from '../src/schedule/api'
import { calendarEventsFor, calendarExport } from '../src/schedule/calendar'
import { parseSettingsValue } from '../src/stores/settingsPersistence'
import { actionTask, isTask, reconcileAction, reminderTime } from '../src/utils/agenda'
import { calculateRemainingDays, parseLocalDate } from '../src/utils/date'
import { buildMonthIcs } from '../src/utils/ics'
import vectors from './fixtures/business.json'
import examples from './fixtures/examples.json'

it('migrates old aliases, duplicate favorites and broken folder references', () => {
  const migrated = parseSettingsValue(JSON.stringify(vectors.backup))
  expect(migrated.needsMigration).toBe(true)
  expect(migrated.settings).toMatchObject(vectors.normalized)
})

it.each(vectors.calendar)('uses civil days through $deadline', ({ today, deadline, days, end }) => {
  expect(calculateRemainingDays(deadline, parseLocalDate(today)!)).toBe(days)
  const event = { uid: 'course-deadline', start: deadline, title: '截止 · 选课', revision: 7 }
  const ics = buildMonthIcs([event, event])
  expect(ics.match(/UID:course-deadline@notifai/g)).toHaveLength(1)
  expect(ics).toContain('DTEND;VALUE=DATE:' + end)
  expect(ics).toContain('SEQUENCE:7')
})

it('keeps a 24:00 opening on its civil day and preserves personal edits across changes', () => {
  const { session, opening, personal, revisions } = vectors.schedule
  let action = opening
  const first = parseSession({ ...session, actions: [opening] })
  const original = { ...actionTask(first, first.actions[0]!, false), ...personal }
  let task = original
  let uid: string | undefined
  for (const row of revisions) {
    action = { ...action, ...row.changes }
    const current = parseSession({ ...session, actions: [action], updatedAt: row.updatedAt })
    const events = calendarEventsFor({
      start: action.date,
      end: action.date,
      notices: [],
      sessions: [current],
      tasks: [],
      layers: { event: true, personal: false, publish: false, deadline: false },
      role: '',
      starred: [],
      blocked: [],
    })
    expect(events).toHaveLength(1)
    const ics = buildMonthIcs(events.map(calendarExport)).replaceAll('\r\n ', '')
    uid ??= ics.match(/^UID:.+$/m)?.[0]
    expect(uid).toBeTruthy()
    expect(ics.split('\r\n')).toContain(uid)
    expect(ics).toContain(`DTSTART:${row.startUtc}`)
    expect(ics).toContain(`DTEND:${row.endUtc}`)
    expect(ics.includes('STATUS:CANCELLED')).toBe(row.cancelled)

    task = reconcileAction(task, [current])
    expect(isTask(task)).toBe(true)
    expect(task).toMatchObject({ ...personal, id: original.id, cancelled: row.cancelled })
    expect(task.deadlines[0]?.date).toBe(opening.date)
    expect(task.proposed?.[0]?.date ?? null).toBe(row.proposed)
    expect(reminderTime(task)).toBe(row.cancelled ? '' : personal.remindAt)
  }
  expect(reconcileAction(task, [first])).toEqual(task)
})

// Return an unfiltered page to exercise Home's own filtering (also used offline).
const server = createServer((req, res) => {
  const route = req.url?.split('?')[0]
  const wire =
    route === '/api/notices/deadlines'
      ? examples.deadlines
      : route === '/api/stats'
        ? examples.stats
        : examples.lightList
  res.writeHead(200, { 'content-type': 'application/json' })
  res.end(JSON.stringify(wire.body))
})
beforeAll(async () => {
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  const bound = server.address()
  if (!bound || typeof bound === 'string') throw new Error('No loopback port')
  vi.stubEnv('VITE_API_BASE_URL', 'http://127.0.0.1:' + bound.port + '/api')
  vi.stubEnv('VITE_USE_MOCK', 'false')
})
afterAll(() => {
  server.close()
  vi.unstubAllEnvs()
})

it.each(vectors.feed)('filters: $name', async (row) => {
  const { default: Home } = await import('../src/views/Home.vue')
  const { useUserSettingsStore } = await import('../src/stores/userSettings')
  const pinia = createPinia()
  setActivePinia(pinia)
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [{ path: '/', component: Home }],
  })
  await router.push('/')
  localStorage.setItem(
    'notifai-user-settings',
    JSON.stringify({
      schemaVersion: 3,
      customTags: vectors.backup.customTags,
      readIds: row.readIds || [],
      blacklistKeywords: row.blacklist || [],
      subscriptionMode: row.subscriptions ? 'custom' : 'all',
      subscribedDepts: row.subscriptions || [],
    }),
  )
  const store = useUserSettingsStore()
  store.replaceAvailableSources(['教务处'])
  const wrapper = shallowMount(
    { render: () => h(RouterView) },
    {
      global: {
        plugins: [pinia, router],
        stubs: {
          RouterView: false,
          Home: false,
          FeedControls: false,
          FeedStatus: false,
          VBtn: true,
          VBtnToggle: true,
          VIcon: true,
          VProgressCircular: true,
          VProgressLinear: true,
          VTooltip: true,
          VChip: true,
        },
      },
    },
  )
  try {
    if (row.tags || row.categories || row.hasDeadline) {
      await wrapper.get('[title="高级搜索"]').trigger('click')
      wrapper.getComponent({ name: 'AdvancedSearch' }).vm.$emit('search', {
        keyword: '',
        source: '',
        categories: row.categories || [],
        contentType: null,
        dateFrom: '',
        dateTo: '',
        hasDeadline: row.hasDeadline ? 'yes' : 'any',
        isRead: 'any',
        isStarred: 'any',
        tags: row.tags || [],
      })
    }
    await vi.waitFor(() => {
      const cards = wrapper.findAllComponents({ name: 'NoticeCard' })
      expect(cards.map((card) => card.props('notice').id)).toEqual(row.ids)
      if (!row.ids.length) expect(wrapper.get('.empty-feed h2').text()).toContain('没有')
    })
  } finally {
    wrapper.unmount()
  }
})
