import { onActivated, onBeforeUnmount, onDeactivated, onMounted, ref, shallowRef, watch } from 'vue'
import type { Ref } from 'vue'
import {
  AccountApiError,
  getRecommendations,
  getRecommendationSettings,
  type Recommendations,
} from '../utils/accountApi'

export function useRecommendations(userId: Readonly<Ref<string | null>>, revision: () => string) {
  const eligible = ref(false)
  const loading = ref(false)
  const failed = ref(false)
  const result = shallowRef<Recommendations | null>(null)
  let active = false
  let completedRevision: string | null = null
  let controller: AbortController | undefined
  let sequence = 0

  function cancel() {
    sequence++
    controller?.abort()
    controller = undefined
    loading.value = false
  }

  async function refresh(recheckOnly = false) {
    const id = userId.value
    if (!active || !id) return
    const version = revision()
    const reuse = recheckOnly && completedRevision === version ? result.value : null
    const wasEligible = eligible.value
    cancel()
    completedRevision = null
    const current = sequence
    const request = new AbortController()
    controller = request
    failed.value = false
    result.value = null
    if (recheckOnly) eligible.value = false
    loading.value = true
    try {
      const preferences = await getRecommendationSettings(id, request.signal)
      if (sequence !== current) return
      if (!preferences?.available || !preferences.enabled) {
        eligible.value = false
      } else {
        eligible.value = true
        const recommendations = reuse ?? await getRecommendations(id, request.signal)
        if (sequence !== current) return
        eligible.value = recommendations.source !== null
        if (eligible.value) result.value = recommendations
      }
      completedRevision = version
    } catch (error) {
      if (sequence !== current) return
      const identityChanged = error instanceof AccountApiError &&
        (error.code === 'AUTH_REQUIRED' || error.code === 'ACCOUNT_CHANGED')
      eligible.value = !identityChanged && (eligible.value || wasEligible)
      failed.value = eligible.value
    } finally {
      if (sequence === current) {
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

  watch([userId, revision], ([id], [previousId]) => {
    if (id !== previousId) {
      cancel()
      eligible.value = false
      failed.value = false
      result.value = null
      completedRevision = null
    }
    if (id) void refresh()
  }, { flush: 'sync' })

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

  return { eligible, result, loading, failed, refresh }
}
