import { defineStore } from 'pinia'
import { computed, onScopeDispose, ref, shallowRef, watch } from 'vue'
import {
  AccountApiError,
  getRecommendationSettings,
  putRecommendationSettings,
  type RecommendationMode,
  type RecommendationSettings,
} from '../utils/accountApi'
import { useAccountStore } from './account'

type Issue = 'load' | 'save' | 'changed' | 'unknown' | 'still-enabled'

function generationError(error: unknown): boolean {
  return (
    error instanceof AccountApiError &&
    (error.code === 'RECOMMENDATION_GENERATION_CONFLICT' ||
      error.code === 'INVALID_RECOMMENDATION_GENERATION' ||
      error.code === 'RECOMMENDATION_GENERATION_REQUIRED')
  )
}

// A request belongs to the confirmed session, not to whichever view started it.
// In particular, navigating away during opt-out must not cancel verification.
export const useRecommendationConsentStore = defineStore('recommendationConsent', () => {
  const account = useAccountStore()
  const userId = computed(() =>
    account.transitioning || account.loggingOut ? null : (account.user?.id ?? null),
  )
  const settings = shallowRef<RecommendationSettings | null>()
  const issue = ref<Issue | null>(null)
  const writing = ref(false)
  const checking = ref(false)
  const busy = computed(() => writing.value || checking.value)
  const generation = computed(() =>
    !writing.value && !issue.value && settings.value?.enabled && settings.value.available
      ? settings.value.generation
      : null,
  )
  const mode = ref<RecommendationMode>('discover')
  const modeSaved = ref(true)
  const modeKey = computed(() => `notifai-recommendation-mode:${userId.value}`)
  let request: AbortController | undefined
  let reading: Promise<void> | undefined

  function loadMode() {
    modeSaved.value = true
    try {
      mode.value =
        userId.value && localStorage.getItem(modeKey.value) === 'strict' ? 'strict' : 'discover'
    } catch {
      mode.value = 'discover'
    }
  }

  function setMode(value: RecommendationMode) {
    if (!userId.value) return
    mode.value = value
    try {
      localStorage.setItem(modeKey.value, value)
      modeSaved.value = true
    } catch {
      modeSaved.value = false
    }
  }

  function storageChanged(event: StorageEvent) {
    if (event.key === null || event.key === modeKey.value) loadMode()
  }

  // Detail can be the entry point, with no active Home view to check consent.
  // On Home the simultaneous check joins this same settings request.
  function recheckVisibleGrant() {
    if (document.visibilityState === 'visible' && userId.value && generation.value)
      void check(userId.value)
  }

  function reset() {
    request?.abort()
    request = undefined
    reading = undefined
    settings.value = undefined
    issue.value = null
    checking.value = writing.value = false
  }

  function check(id: string, conflict = false): Promise<void> {
    if (userId.value !== id || writing.value) return Promise.resolve()
    if (reading) return reading
    checking.value = true
    const verifying = issue.value === 'unknown' || issue.value === 'still-enabled'
    const current = new AbortController()
    request = current
    reading = getRecommendationSettings(id, current.signal)
      .then((value) => {
        if (current.signal.aborted) return
        settings.value = value
        if (verifying) issue.value = !value ? 'unknown' : value.enabled ? 'still-enabled' : null
        else issue.value = conflict ? 'changed' : null
      })
      .catch(() => {
        if (current.signal.aborted) return
        settings.value = undefined
        issue.value = verifying ? 'unknown' : 'load'
      })
      .finally(() => {
        if (current.signal.aborted) return
        reading = undefined
        request = undefined
        checking.value = false
      })
    return reading
  }

  async function save(id: string, enabled: boolean) {
    if (
      userId.value !== id ||
      busy.value ||
      !settings.value ||
      (enabled && !settings.value.available)
    )
      return
    const current = new AbortController()
    request = current
    writing.value = true
    issue.value = null
    let conflict = false
    try {
      const confirmed = await putRecommendationSettings(
        id,
        enabled,
        settings.value.generation,
        current.signal,
      )
      if (!current.signal.aborted) settings.value = confirmed
    } catch (error) {
      if (current.signal.aborted) return
      conflict = generationError(error)
      // A lost response does not tell us whether revocation committed.
      issue.value = !enabled ? 'unknown' : conflict ? 'changed' : 'save'
      if (!enabled || conflict) settings.value = undefined
    } finally {
      if (!current.signal.aborted) {
        writing.value = false
        request = undefined
      }
    }
    if (!current.signal.aborted && !settings.value) await check(id, conflict)
  }

  // Invalidate synchronously, including any concurrent bootstrap. Re-read only
  // settings: a stale action must never be retried against a different grant.
  async function reject(id: string, token: string, error: unknown) {
    if (userId.value !== id || generation.value !== token) return
    const identity =
      error instanceof AccountApiError &&
      (error.code === 'ACCOUNT_CHANGED' || error.code === 'AUTH_REQUIRED')
    if (
      !identity &&
      !generationError(error) &&
      !(error instanceof AccountApiError && error.code === 'RECOMMENDATIONS_DISABLED')
    )
      return
    reset()
    issue.value = identity ? 'load' : 'changed'
    if (!identity) await check(id, true)
  }

  watch(
    userId,
    () => {
      reset()
      loadMode()
    },
    { immediate: true, flush: 'sync' },
  )
  window.addEventListener('storage', storageChanged)
  document.addEventListener('visibilitychange', recheckVisibleGrant)
  onScopeDispose(() => {
    reset()
    window.removeEventListener('storage', storageChanged)
    document.removeEventListener('visibilitychange', recheckVisibleGrant)
  })

  return {
    userId,
    settings,
    busy,
    writing,
    issue,
    generation,
    mode,
    modeSaved,
    setMode,
    check,
    save,
    reject,
  }
})
