import {
  computed,
  onActivated,
  onBeforeUnmount,
  onDeactivated,
  onMounted,
  ref,
  shallowRef,
  watch,
} from 'vue'
import type { Ref } from 'vue'
import { useRecommendationConsentStore } from '../stores/recommendationFeedbackConsent'
import {
  AccountApiError,
  getRecommendations,
  type RankedRecommendations,
} from '../utils/accountApi'

export interface RecommendationState {
  consent: Readonly<Ref<boolean | null>>
  eligible: Ref<boolean>
  result: Ref<RankedRecommendations | null>
  loading: Ref<boolean>
  failed: Ref<boolean>
  refresh: (recheckOnly?: boolean) => Promise<void>
}

export function useRecommendations(
  userId: Readonly<Ref<string | null>>,
  revision: () => string,
): RecommendationState {
  const grants = useRecommendationConsentStore()
  const consent = computed(() =>
    userId.value && grants.settings ? grants.generation !== null : null,
  )
  const eligible = ref(false)
  const loading = ref(false)
  const failed = ref(false)
  const result = shallowRef<RankedRecommendations | null>(null)
  let active = false
  let completedRevision: string | null = null
  let controller: AbortController | undefined

  function cancel() {
    controller?.abort()
    controller = undefined
    loading.value = false
  }

  function clear() {
    completedRevision = null
    result.value = null
    eligible.value = false
    failed.value = false
  }

  async function refresh(recheckOnly = false) {
    const id = userId.value
    if (!active || !id || id !== grants.userId) return
    const version = revision()
    const previous = grants.generation
    const reuse = recheckOnly && completedRevision === version ? result.value : null
    cancel()
    completedRevision = null
    const request = new AbortController()
    controller = request
    failed.value = false
    // Keep the list anchored during a foreground check of the same grant.
    if (!recheckOnly) result.value = null
    loading.value = true
    try {
      await grants.check(id)
      if (request.signal.aborted) return
      const generation = grants.generation
      if (!generation) {
        clear()
        return
      }
      eligible.value = true
      try {
        const recommendations =
          reuse && previous === generation
            ? reuse
            : await getRecommendations(id, generation, grants.mode, request.signal)
        if (request.signal.aborted || generation !== grants.generation) return
        if (recommendations.source === null) {
          await grants.reject(id, generation, new AccountApiError('RECOMMENDATIONS_DISABLED'))
          return
        }
        result.value = recommendations
        completedRevision = version
      } catch (error) {
        if (request.signal.aborted) return
        failed.value = true
        await grants.reject(id, generation, error)
      }
    } finally {
      if (controller === request) {
        controller = undefined
        loading.value = false
      }
    }
  }

  function activate() {
    if (active) return
    active = true
    if (completedRevision !== revision()) void refresh()
  }

  function deactivate() {
    active = false
    cancel()
  }

  function recheckConsent() {
    if (document.visibilityState === 'visible') void refresh(true)
  }

  watch(
    () => grants.generation,
    (generation, previous) => {
      if (!previous) return
      clear()
      // A still-enabled rotation discovered by our own check can proceed with
      // fresh results. A revoked or rejected grant must stop the entire visit.
      if (!generation) cancel()
    },
    { flush: 'sync' },
  )

  watch(
    [userId, revision, () => grants.mode],
    ([id, , mode], [previousId, , previousMode]) => {
      if (id !== previousId || mode !== previousMode) {
        cancel()
        clear()
      }
      if (id) void refresh()
    },
    { flush: 'sync' },
  )

  onMounted(() => {
    document.addEventListener('visibilitychange', recheckConsent)
    activate()
  })
  onActivated(activate)
  onDeactivated(deactivate)
  onBeforeUnmount(() => {
    document.removeEventListener('visibilitychange', recheckConsent)
    deactivate()
  })

  return { consent, eligible, result, loading, failed, refresh }
}
