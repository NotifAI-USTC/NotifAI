import { defineStore } from 'pinia'
import { computed, onScopeDispose, ref, watch } from 'vue'
import {
  AccountApiError,
  putRecommendationFeedback,
  queryRecommendationFeedback,
  type RecommendationDismissalReasons,
  type RecommendationInterest,
} from '../utils/accountApi'
import { useAccountStore } from './account'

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
  const account = useAccountStore()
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

  async function load(userId: string | null, ids: readonly string[], signal?: AbortSignal): Promise<void> {
    if (!userId || signal?.aborted) return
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
      const result = await queryRecommendationFeedback(userId, batch, signal)
      if (scope !== current || signal?.aborted || current.loading.get(batch[0]!) !== request) return
      confirmedEnabled.value = result.enabled
      if (!result.enabled) interests.value = emptyInterests()
      for (const id of batch) {
        // A confirmed write may have set a newer value while the query was in flight.
        if (!current.loaded.has(id) && Object.hasOwn(result.items, id)) interests.value[id] = result.items[id]!
        current.loaded.add(id)
      }
    } catch (error) {
      if (scope === current && !signal?.aborted && error instanceof AccountApiError &&
        (error.code === 'AUTH_REQUIRED' || error.code === 'ACCOUNT_CHANGED')) reset()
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
    userId: string, noticeId: string, interest: RecommendationInterest, reasons?: RecommendationDismissalReasons,
  ): Promise<boolean> {
    const current = scope
    if (current?.userId !== userId || !enabled.value || current.writing.has(noticeId)) return false
    current.writing.add(noticeId)
    try {
      await putRecommendationFeedback(userId, noticeId, interest, reasons)
      if (scope === current) {
        if (interest === null) delete interests.value[noticeId]
        else interests.value[noticeId] = interest
        current.loaded.add(noticeId)
        // Deliberately no recommendation refetch here: a confirmed rating must
        // not make the card the user just acted on disappear from the page.
      }
      return true
    } catch (error) {
      if (scope === current && error instanceof AccountApiError && error.code === 'RECOMMENDATIONS_DISABLED') {
        confirmedEnabled.value = false
        current.loading.clear()
      }
      return false
    } finally {
      current.writing.delete(noticeId)
    }
  }

  watch(
    () => account.transitioning || account.loggingOut ? null : account.user?.id,
    reset,
    { flush: 'sync' },
  )
  onScopeDispose(reset)

  return { enabled, interests, load, toggle, save, reset, invalidateConsent }
})
