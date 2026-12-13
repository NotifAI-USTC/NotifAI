import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { mockNotices } from '../mock/notices'
import {
  getRecommendations,
  getRecommendationSettings,
  putRecommendationFeedback,
  putRecommendationSettings,
  queryRecommendationFeedback,
} from './accountApi'

const request = vi.hoisted(() => vi.fn())
vi.mock('axios', () => ({ default: { create: () => ({ request }) } }))
const header = 'x-notifai-recommendation-generation'
const generation = 'ab12'.repeat(8)
const rotated = 'fedc'.repeat(8)
const disabled = { available: true, enabled: false }
const notices = { source: 'fallback', items: mockNotices.slice(0, 2) }

beforeEach(() => {
  vi.stubEnv('VITE_API_BASE_URL', '/api')
})
afterEach(() => {
  request.mockReset()
  vi.unstubAllEnvs()
})

it.each([undefined, '', generation.toUpperCase(), generation + '0', 'x'.repeat(32)])(
  'rejects an invalid grant even when disabled: %s', async (token) => {
    request.mockResolvedValue({ status: 200, headers: { [header]: token }, data: disabled })
    await expect(getRecommendationSettings('alice')).rejects.toMatchObject({ code: 'INVALID_RECOMMENDATION_GENERATION' })
  },
)

it('accepts rotation only from settings, never from recommendations or feedback', async () => {
  const headers = { [header]: rotated }
  request.mockResolvedValueOnce({ status: 200, headers, data: disabled })
    .mockResolvedValueOnce({ status: 200, headers, data: notices })
    .mockResolvedValueOnce({ status: 200, headers, data: { enabled: true, items: { id: 'interested' } } })
    .mockResolvedValueOnce({ status: 200, headers, data: { enabled: true, interest: 'interested' } })
  expect(await putRecommendationSettings('alice', false, generation)).toEqual({ ...disabled, generation: rotated })
  const conflict = { code: 'RECOMMENDATION_GENERATION_CONFLICT' }
  await expect(getRecommendations('alice', generation)).rejects.toMatchObject(conflict)
  await expect(queryRecommendationFeedback('alice', ['id'], generation)).rejects.toMatchObject(conflict)
  await expect(putRecommendationFeedback('alice', 'id', 'interested', generation)).rejects.toMatchObject(conflict)
})

it.each([
  [428, 'RECOMMENDATION_GENERATION_REQUIRED'],
  [400, 'INVALID_RECOMMENDATION_GENERATION'],
  [412, 'RECOMMENDATION_GENERATION_CONFLICT'],
] as const)('recognizes a %i generation error without retry', async (status, detail) => {
  request.mockResolvedValue({ status, data: { detail } })
  await expect(getRecommendations('alice', generation)).rejects.toMatchObject({ code: detail })
  expect(request).toHaveBeenCalledOnce()
})

it('never shifts reasons between notices or renders arbitrary response text', async () => {
  for (const codes of ['deadline', 'deadline,unknown', 'recent,topic', 'topic,similar,recent']) {
    request.mockResolvedValueOnce({
      status: 200, headers: { [header]: generation, 'x-notifai-recommendation-reasons': codes }, data: notices,
    })
  }
  const [first, second] = notices.items
  expect((await getRecommendations('alice', generation)).reasons.size).toBe(0)
  expect((await getRecommendations('alice', generation)).reasons).toEqual(new Map([[first!.id, 'deadline']]))
  expect((await getRecommendations('alice', generation)).reasons).toEqual(new Map([
    [first!.id, 'recent'], [second!.id, 'topic'],
  ]))
  expect((await getRecommendations('alice', generation)).reasons.size).toBe(0)
})
