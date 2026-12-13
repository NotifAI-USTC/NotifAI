import { defineStore } from 'pinia'
import { computed, onScopeDispose, ref, watch } from 'vue'
import {
  AccountApiError,
  putRecommendationFeedback,
  queryRecommendationFeedback,
  type RecommendationDismissalReasons,
  type RecommendationInterest,
} from '../utils/accountApi'
import { useRecommendationConsentStore } from './recommendationFeedbackConsent'

export const RECOMMENDATION_FEEDBACK_BATCH_SIZE = 500

type Interest = NonNullable<RecommendationInterest>
interface LoadRequest {
  signal?: AbortSignal
}
interface FeedbackScope {
  userId: string
  loaded: Set<string>
  loading: Map<string, LoadRequest>
  writing: Set<string>
}

function emptyInterests(): Record<string, Interest> {
  return Object.create(null) as Record<string, Interest>
}

export const useRecommendationFeedbackStore = defineStore('recommendationFeedback', () => {
  const consent = useRecommendationConsentStore()
  const confirmedEnabled = ref<boolean | null>(null)
  const enabled = computed(() => confirmedEnabled.value === true)
  const interests = ref(emptyInterests())
  let scope: FeedbackScope | null = null

  function reset(): void {
    scope = null
    confirmedEnabled.value = null
    interests.value = emptyInterests()
  }

  function invalidateConsent(expected: boolean): boolean {
    if (confirmedEnabled.value === null || confirmedEnabled.value === expected) return false
    reset()
    return true
  }

  async function load(
    userId: string | null,
    ids: readonly string[],
    signal?: AbortSignal,
  ): Promise<void> {
    if (!userId || consent.userId !== userId || signal?.aborted || !ids.length) return
    // Direct detail visits have no Home composable to bootstrap the grant.
    if (consent.busy || (consent.settings === undefined && !consent.issue))
      await consent.check(userId)
    const generation = consent.generation
    if (consent.userId !== userId || signal?.aborted || !generation) return
    if (scope?.userId !== userId) {
      reset()
      scope = { userId, loaded: new Set(), loading: new Map(), writing: new Set() }
    }
    const current = scope
    const request: LoadRequest = { signal }
    const batch: string[] = []
    for (const id of ids) {
      const pending = current.loading.get(id)
      if (current.loaded.has(id) || (pending && !pending.signal?.aborted)) continue
      current.loading.set(id, request)
      batch.push(id)
      if (batch.length === RECOMMENDATION_FEEDBACK_BATCH_SIZE) break
    }
    if (!batch.length) return

    try {
      const result = await queryRecommendationFeedback(userId, batch, generation, signal)
      if (scope !== current || signal?.aborted || current.loading.get(batch[0]!) !== request) return
      if (!result.enabled) {
        await consent.reject(userId, generation, new AccountApiError('RECOMMENDATIONS_DISABLED'))
        return
      }
      confirmedEnabled.value = true
      for (const id of batch) {
        // A confirmed write may have set a newer value while the query was in flight.
        if (!current.loaded.has(id) && Object.hasOwn(result.items, id))
          interests.value[id] = result.items[id]!
        current.loaded.add(id)
      }
    } catch (error) {
      if (scope === current && !signal?.aborted) await consent.reject(userId, generation, error)
    } finally {
      for (const id of batch) {
        if (current.loading.get(id) === request) current.loading.delete(id)
      }
    }
  }

  async function toggle(userId: string, noticeId: string, value: Interest): Promise<boolean> {
    return save(userId, noticeId, interests.value[noticeId] === value ? null : value)
  }

  async function save(
    userId: string,
    noticeId: string,
    interest: RecommendationInterest,
    reasons?: RecommendationDismissalReasons,
  ): Promise<boolean> {
    const current = scope
    const generation = consent.generation
    if (
      !generation ||
      current?.userId !== userId ||
      !enabled.value ||
      current.writing.has(noticeId)
    )
      return false
    current.writing.add(noticeId)
    try {
      await putRecommendationFeedback(userId, noticeId, interest, generation, reasons)
      if (scope !== current) return false
      if (interest === null) delete interests.value[noticeId]
      else interests.value[noticeId] = interest
      current.loaded.add(noticeId)
      // A confirmed rating must not make the current card disappear.
      return true
    } catch (error) {
      if (scope === current) await consent.reject(userId, generation, error)
      return false
    } finally {
      current.writing.delete(noticeId)
    }
  }

  watch([() => consent.userId, () => consent.generation], reset, { flush: 'sync' })
  onScopeDispose(reset)

  return { enabled, interests, load, toggle, save, reset, invalidateConsent }
})
