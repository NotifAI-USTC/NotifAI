/// <reference lib="es2024.promise" />

import { flushPromises, mount } from '@vue/test-utils'
import { createPinia, disposePinia, setActivePinia, type Pinia } from 'pinia'
import { computed, defineComponent, h } from 'vue'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { useAccountStore } from '../stores/account'
import { useRecommendationFeedbackStore } from '../stores/recommendationFeedback'
import { useRecommendationConsentStore } from '../stores/recommendationFeedbackConsent'
import { mockNotices } from '../mock/notices'
import * as api from '../utils/accountApi'
import { useRecommendations, type RecommendationState } from './useRecommendations'

vi.mock('../utils/accountApi', async (importOriginal) => ({
  ...(await importOriginal<typeof api>()),
  getRecommendationSettings: vi.fn(),
  putRecommendationSettings: vi.fn(),
  getRecommendations: vi.fn(),
  queryRecommendationFeedback: vi.fn(),
  putRecommendationFeedback: vi.fn(),
}))

const user = { id: 'alice', username: 'alice', displayName: 'Alice' }
const granted = { enabled: true, available: true, generation: 'a'.repeat(32) }
const rotated = { ...granted, generation: 'b'.repeat(32) }
const settings = vi.mocked(api.getRecommendationSettings)
const update = vi.mocked(api.putRecommendationSettings)
const list = vi.mocked(api.getRecommendations)
const query = vi.mocked(api.queryRecommendationFeedback)
const write = vi.mocked(api.putRecommendationFeedback)
let pinia: Pinia
let unmount: () => void
let home: RecommendationState

beforeEach(() => {
  pinia = createPinia()
  setActivePinia(pinia)
  const account = useAccountStore()
  account.user = user
  settings.mockResolvedValue(granted)
  list.mockResolvedValue({ source: 'fallback', items: mockNotices.slice(0, 1), reasons: new Map() })
  query.mockResolvedValue({ enabled: true, items: { old: 'interested' } })
})

function mountHome() {
  const account = useAccountStore()
  const wrapper = mount(
    defineComponent({
      setup() {
        home = useRecommendations(
          computed(() => account.user?.id ?? null),
          () => '1',
        )
        return () => h('main')
      },
    }),
    { global: { plugins: [pinia] } },
  )
  unmount = () => wrapper.unmount()
}

afterEach(() => {
  unmount()
  disposePinia(pinia)
  vi.resetAllMocks()
})

it('hides content before opt-out settles and rejects a late write after failed verification', async () => {
  mountHome()
  const feedback = useRecommendationFeedbackStore()
  const consent = useRecommendationConsentStore()
  await feedback.load(user.id, ['old'])
  await flushPromises()
  expect(home.result.value?.items[0]).toEqual(mockNotices[0])
  expect(feedback.interests.old).toBe('interested')
  const pending = Promise.withResolvers<void>()
  write.mockReturnValueOnce(pending.promise)
  const saving = feedback.toggle(user.id, 'old', 'interested')
  update.mockRejectedValueOnce(new api.AccountApiError('NETWORK'))
  settings.mockRejectedValueOnce(new api.AccountApiError('NETWORK'))
  const revoking = consent.save(user.id, false)
  expect(home.result.value).toBeNull()
  expect(feedback.enabled).toBe(false)
  expect(feedback.interests).toEqual({})
  await revoking
  expect(consent.issue).toBe('unknown')
  expect(settings).toHaveBeenCalledTimes(2)
  pending.resolve()
  expect(await saving).toBe(false)
  await feedback.load(user.id, ['new'])
  expect(query).toHaveBeenCalledOnce()
  await consent.check(user.id)
  expect(consent.issue).toBe('still-enabled')
  expect(consent.generation).toBeNull()
  expect(update).toHaveBeenCalledOnce()
  expect(list).toHaveBeenCalledOnce()
})

it('never reuses a cached list or interests after a same-account off/on cycle', async () => {
  mountHome()
  const feedback = useRecommendationFeedbackStore()
  await feedback.load(user.id, ['old'])
  await flushPromises()
  settings.mockResolvedValueOnce(rotated)
  list.mockResolvedValueOnce({ source: 'gorse', items: [mockNotices[1]!], reasons: new Map() })
  await home.refresh(true)
  expect(home.result.value?.items).toEqual([mockNotices[1]])
  expect(feedback.interests).toEqual({})
  expect(feedback.enabled).toBe(false)
})

it('drops stale query results, refreshes only settings, and fences the pending list', async () => {
  const pending = Promise.withResolvers<api.RankedRecommendations>()
  list.mockReturnValueOnce(pending.promise)
  mountHome()
  const feedback = useRecommendationFeedbackStore()
  await flushPromises()
  settings.mockResolvedValueOnce(rotated)
  query.mockRejectedValueOnce(new api.AccountApiError('RECOMMENDATION_GENERATION_CONFLICT'))
  await feedback.load(user.id, ['old'])
  pending.resolve({ source: 'gorse', items: [mockNotices[0]!], reasons: new Map() })
  await flushPromises()
  expect(home.result.value).toBeNull()
  expect(feedback.enabled).toBe(false)
  expect(settings).toHaveBeenCalledTimes(2)
  expect(list).toHaveBeenCalledOnce()
  expect(query).toHaveBeenCalledOnce()
})

it('does not replay a stale opt-out on a newer generation', async () => {
  mountHome()
  await flushPromises()
  const consent = useRecommendationConsentStore()
  update.mockRejectedValueOnce(new api.AccountApiError('RECOMMENDATION_GENERATION_CONFLICT'))
  settings.mockResolvedValueOnce(rotated)
  await consent.save(user.id, false)
  expect(consent.settings).toEqual(rotated)
  expect(consent.issue).toBe('still-enabled')
  expect(home.result.value).toBeNull()
  expect(update).toHaveBeenCalledOnce()
  expect(list).toHaveBeenCalledOnce()
})
