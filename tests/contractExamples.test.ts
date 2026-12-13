import { existsSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import axios from 'axios'
import { afterAll, beforeAll, expect, it, vi } from 'vitest'
import * as account from '../src/utils/accountApi'
import { parseCloudSettings, projectCloudSettings } from '../src/utils/cloudSettings'
import { normalizeStoredSettings } from '../src/stores/settingsPersistence'
import {
  parseCalendarListResponse,
  parseDeadlineListResponse,
  parseNoticeBatchResponse,
  parseNoticeItem,
  parseNoticeListResponse,
} from '../src/utils/validation'
import examples from './fixtures/examples.json'

it('pins the exact backend export when both repositories are present', () => {
  const backend = resolve(process.env.NOTIFAI_BACKEND || '../backend')
  const copy = readFileSync('tests/fixtures/examples.json', 'utf8')
  if (process.env.NOTIFAI_BACKEND || existsSync(resolve(backend, 'scripts/export_examples.py'))) {
    expect(copy).toBe(readFileSync(resolve(backend, 'contracts/examples.json'), 'utf8'))
  }
  expect(copy).not.toContain('notifai_session')
})

it('keeps all light, unknown-date and multi-category records, not just the envelope', () => {
  const page = parseNoticeListResponse(examples.lightList.body, true)
  expect(page.invalidItemCount).toBe(0)
  expect(page.items.map((item) => item.id)).toEqual(['course', 'exam', 'pending'])
  expect(page.items[2]).toMatchObject({
    publishDate: null,
    originUrl: '',
    categories: [],
    attachments: [],
  })
  const detail = parseNoticeItem(examples.detail.body)
  expect(detail).toMatchObject({
    revision: 1,
    sourceId: 'teach',
    categories: ['course_selection', 'exam'],
    publishDate: '2026-11-08',
  })
  expect(detail.cleanContent).toContain('学生证')
  expect(detail.attachments[0]?.name).toBe('课表.pdf')
  expect(examples.lightList.body.items.every((item) => item.cleanContent === '')).toBe(true)
  const batch = parseNoticeBatchResponse(examples.batch.body, true)
  expect(batch.items).toMatchObject([{ id: detail.id, cleanContent: '' }])
  expect(batch.missing).toEqual(['missing'])
  const month = parseCalendarListResponse(examples.calendar.body)
  expect(month).toMatchObject({
    total: 2,
    truncated: true,
    nextCursor: expect.any(String),
    items: [{ id: detail.id, deadline: '2026-11-10' }],
  })
  expect(parseDeadlineListResponse(examples.deadlines.body).items.map((item) => item.id)).toEqual([
    'course',
    'exam',
  ])
})

it('an expired registration does not hide the two remaining actions', () => {
  const page = parseDeadlineListResponse(examples.stages.body)
  expect(page.items.map((item) => item.id)).toEqual(['course', 'course'])
  expect(page.items.map((item) => item.deadlineTime)).toEqual(['17:00', null])
  const calendar = parseCalendarListResponse(examples.stageCalendar.body)
  const notice = calendar.items[0]!
  expect(notice.deadline).toBe('2026-11-09')
  expect(notice.deadlineOccurrences?.map((point) => point.label)).toEqual([
    '报名',
    '材料提交',
    '院系审核',
  ])
  expect(notice.deadlineOccurrences?.slice(1).map((point) => point.occurrenceId)).toEqual(
    page.items.map((item) => item.occurrenceId),
  )
})
// Replay the wire capture through the production Axios client, including response headers.
const original = axios.defaults.adapter
let next: keyof typeof examples
const user = '1'.repeat(32)
const generation = 'x-notifai-recommendation-generation'
beforeAll(() => {
  vi.stubEnv('VITE_API_BASE_URL', '/api')
  axios.defaults.adapter = async (config) => {
    const wire = examples[next]
    expect('/api' + config.url).toBe(wire.path)
    expect(config.method?.toUpperCase()).toBe(wire.method)
    expect(config.headers.get('X-NotifAI-Account')).toBe(user)
    if (wire.method === 'PUT' && wire.path === '/api/me/settings') {
      expect(config.headers.get('If-Match')).toBe('"0"')
      expect(JSON.parse(config.data)).toEqual({
        schemaVersion: 1,
        settings: examples.saved.body.settings,
      })
    }
    return { data: wire.body, headers: wire.headers, status: wire.status, statusText: '', config }
  }
})
afterAll(() => {
  axios.defaults.adapter = original
  vi.unstubAllEnvs()
})

it('round-trips only cloud fields and enforces revision errors', async () => {
  next = 'empty'
  expect(await account.getCloudSettings(user)).toEqual({
    schemaVersion: 1,
    revision: 0,
    settings: null,
  })
  const settings = examples.saved.body.settings
  expect(settings).not.toHaveProperty('importantIds')
  const local = normalizeStoredSettings({ ...settings, readIds: ['exam'], importantIds: ['exam'] })
  expect(projectCloudSettings(local)).toEqual(parseCloudSettings(settings))
  next = 'saved'
  expect(await account.putCloudSettings(user, 0, projectCloudSettings(local))).toEqual(
    examples.restored.body,
  )
  next = 'restored'
  expect(await account.getCloudSettings(user)).toEqual(examples.saved.body)
  next = 'conflict'
  await expect(
    account.putCloudSettings(user, 0, projectCloudSettings(local)),
  ).rejects.toMatchObject({ code: 'REVISION_CONFLICT' })
  for (const key of ['unauthorized', 'accountChanged'] as const) {
    next = key
    await expect(account.getCloudSettings(user)).rejects.toMatchObject({
      code: examples[key].body.detail,
    })
  }
})

it('checks opt-in fencing, reason alignment and interest round trips', async () => {
  next = 'consent'
  const consent = await account.getRecommendationSettings(user)
  expect(consent?.enabled).toBe(false)
  next = 'disabled'
  expect((await account.getRecommendations(user, consent!.generation)).items).toEqual([])
  next = 'enabled'
  const active = await account.putRecommendationSettings(user, true, consent!.generation)
  expect(active.generation).not.toBe(consent!.generation)
  next = 'staleGeneration'
  await expect(account.getRecommendations(user, consent!.generation)).rejects.toMatchObject({
    code: 'RECOMMENDATION_GENERATION_CONFLICT',
  })
  next = 'ranked'
  const result = await account.getRecommendations(user, active.generation)
  expect(active.generation).toBe(examples.ranked.headers[generation])
  expect(result.source).toBe('fallback')
  expect(result.items.map((item) => item.id)).toEqual(['exam', 'pending'])
  expect(result.reasons.get('exam')).toBe('deadline')
  next = 'feedback'
  await account.putRecommendationFeedback(user, 'exam', 'interested', active.generation)
  next = 'interests'
  expect(await account.queryRecommendationFeedback(user, ['exam'], active.generation)).toEqual({
    enabled: true,
    items: { exam: 'interested' },
  })
})
