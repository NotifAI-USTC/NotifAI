/// <reference lib="es2024.promise" />

import { createPinia, disposePinia, setActivePinia, type Pinia } from 'pinia'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import * as api from '../utils/accountApi'
import { useAccountStore } from './account'
import { useRecommendationFeedbackStore } from './recommendationFeedback'

vi.mock('../utils/accountApi', async (importOriginal) => ({
  ...await importOriginal<typeof api>(),
  queryRecommendationFeedback: vi.fn(),
  putRecommendationFeedback: vi.fn(),
}))

const USER = { id: 'alice', username: 'alice', displayName: 'Alice' }
const OTHER = { id: 'bob', username: 'bob', displayName: 'Bob' }
const query = vi.mocked(api.queryRecommendationFeedback)
const put = vi.mocked(api.putRecommendationFeedback)
let pinia: Pinia

beforeEach(() => {
  pinia = createPinia()
  setActivePinia(pinia)
  useAccountStore().user = USER
})

afterEach(() => {
  disposePinia(pinia)
  vi.resetAllMocks()
})

it('batches unseen ids, deduplicates them and defers ids beyond the batch limit', async () => {
  const feedback = useRecommendationFeedbackStore()
  const ids = Array.from({ length: 501 }, (_, i) => `notice-${i}`)
  query.mockResolvedValueOnce({ enabled: true, items: { 'notice-0': 'interested' } })
    .mockResolvedValueOnce({ enabled: true, items: { 'notice-500': 'not_interested' } })

  await feedback.load(null, ids)
  await feedback.load(USER.id, [ids[0]!, ...ids])
  expect(feedback.interests).toEqual({ 'notice-0': 'interested' })
  await feedback.load(USER.id, ids)
  await feedback.load(USER.id, ids)

  expect(query.mock.calls).toEqual([
    [USER.id, ids.slice(0, 500), undefined],
    [USER.id, ['notice-500'], undefined],
  ])
  expect(feedback.enabled).toBe(true)
  expect(feedback.interests).toEqual({ 'notice-0': 'interested', 'notice-500': 'not_interested' })
})

it('clears ratings on a disabled response without re-querying the checked ids', async () => {
  const feedback = useRecommendationFeedbackStore()
  query.mockResolvedValueOnce({ enabled: true, items: { old: 'interested' } })
    .mockResolvedValueOnce({ enabled: false, items: {} })
  await feedback.load(USER.id, ['old'])
  await feedback.load(USER.id, ['new'])
  await feedback.load(USER.id, ['old', 'new'])

  expect(feedback.enabled).toBe(false)
  expect(feedback.interests).toEqual({})
  expect(query).toHaveBeenCalledTimes(2)
})

it('undoes a selected rating without refetching recommendations', async () => {
  const feedback = useRecommendationFeedbackStore()
  query.mockResolvedValueOnce({ enabled: true, items: { notice: 'interested' } })
  await feedback.load(USER.id, ['notice'])
  put.mockResolvedValueOnce(undefined)

  expect(await feedback.toggle(USER.id, 'notice', 'interested')).toBe(true)
  expect(put).toHaveBeenCalledWith(USER.id, 'notice', null, undefined)
  expect(feedback.interests).toEqual({})
  expect(query).toHaveBeenCalledTimes(1)
})

it('keeps a confirmed rating when the write fails', async () => {
  const feedback = useRecommendationFeedbackStore()
  query.mockResolvedValueOnce({ enabled: true, items: { notice: 'interested' } })
  await feedback.load(USER.id, ['notice'])
  put.mockRejectedValueOnce(new api.AccountApiError('NETWORK'))
    .mockRejectedValueOnce(new api.AccountApiError('RECOMMENDATIONS_DISABLED'))

  expect(await feedback.toggle(USER.id, 'notice', 'not_interested')).toBe(false)
  expect(feedback.enabled).toBe(true)
  expect(await feedback.toggle(USER.id, 'notice', 'not_interested')).toBe(false)
  expect(feedback.enabled).toBe(false)
  expect(feedback.interests).toEqual({ notice: 'interested' })
})

it('skips in-flight ids and ignores a late query after an account change', async () => {
  const account = useAccountStore()
  const feedback = useRecommendationFeedbackStore()
  const { promise, resolve: settle } = Promise.withResolvers<api.RecommendationFeedbackQuery>()
  query.mockReturnValueOnce(promise)
    .mockResolvedValueOnce({ enabled: true, items: { other: 'not_interested' } })
    .mockResolvedValueOnce({ enabled: true, items: { notice: 'not_interested' } })

  const oldRequest = feedback.load(USER.id, ['notice'])
  await feedback.load(USER.id, ['notice', 'other'])
  expect(query).toHaveBeenNthCalledWith(2, USER.id, ['other'], undefined)
  account.user = OTHER
  await feedback.load(OTHER.id, ['notice'])
  settle({ enabled: true, items: { notice: 'interested' } })
  await oldRequest

  expect(feedback.interests).toEqual({ notice: 'not_interested' })
})

it('can retry a failed query and resets confirmed feedback on an identity error', async () => {
  const feedback = useRecommendationFeedbackStore()
  query.mockResolvedValueOnce({ enabled: true, items: { old: 'interested' } })
    .mockRejectedValueOnce(new api.AccountApiError('INVALID_RESPONSE'))
    .mockRejectedValueOnce(new api.AccountApiError('ACCOUNT_CHANGED'))
  await feedback.load(USER.id, ['old'])
  await feedback.load(USER.id, ['new'])
  expect(feedback.interests).toEqual({ old: 'interested' })
  await feedback.load(USER.id, ['new'])

  expect(query).toHaveBeenLastCalledWith(USER.id, ['new'], undefined)
  expect(feedback.enabled).toBe(false)
  expect(feedback.interests).toEqual({})
})
