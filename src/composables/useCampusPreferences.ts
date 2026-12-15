import { defineStore } from 'pinia'
import { computed, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { useAccountStore } from '../stores/account'
import {
  CAMPUS_ROLES,
  MAX_SEARCHES,
  MAX_STARS,
  emptyPreferences,
  parsePreferences,
  parseRule,
  requestCampusPreferences,
  validRevision,
  type CampusPreferences,
  type CampusSnapshot,
  type SavedRule,
} from '../stores/campusPreferences'
import { isRecord } from '../stores/settingsPersistence'
import { isSourceId } from '../stores/sourceSubscriptions'
import { ONBOARDING_IDENTITY_STORAGE_KEY, useUserSettingsStore } from '../stores/userSettings'
import { AccountApiError } from '../utils/accountApi'

export type { SavedRule } from '../stores/campusPreferences'

// A separate document keeps legacy Web/mobile settings saves lossless. The
// device opt-in and unsent edits are scoped locally and never sent as fields.
const useCampusStore = defineStore('campusPreferences', () => {
  const account = useAccountStore()
  const settings = useUserSettingsStore()
  const owner = computed(() =>
    settings.scopeReady && !account.transitioning ? (account.user?.id ?? 'guest') : '',
  )
  const available = computed(
    () => !!account.user && account.cloudReady && !account.loggingOut && !account.transitioning,
  )
  const preferences = shallowRef(emptyPreferences())
  const syncEnabled = ref(false)
  const busy = ref(false)
  const conflict = shallowRef<CampusSnapshot | null>(null)
  const syncError = ref('')
  const error = ref('')
  const storageError = ref('')
  let revision = 0
  let dirty = false
  let key = ''
  let controller: AbortController | undefined
  let readOnly = false
  let lastRaw: string | null = null

  function cancel() {
    controller?.abort()
    controller = undefined
    busy.value = false
  }

  function restore() {
    cancel()
    preferences.value = emptyPreferences()
    revision = 0
    dirty = false
    syncEnabled.value = false
    conflict.value = null
    syncError.value = error.value = storageError.value = ''
    readOnly = false
    lastRaw = null
    key = owner.value ? `notifai-campus:v1:${owner.value}` : ''
    if (!key) return
    try {
      lastRaw = window.localStorage.getItem(key)
      if (lastRaw === null) {
        // Never infer a role from the wizard's unselected default, nor copy
        // the wizard's guest choice into any signed-in account.
        if (owner.value === 'guest' && settings.hasOnboarded) {
          const identity = window.localStorage.getItem(ONBOARDING_IDENTITY_STORAGE_KEY)
          const roles: Record<string, string> = {
            freshman: '新生',
            undergraduate: '本科生',
            postgraduate: '研究生',
            custom: '暂不设置',
          }
          if (identity && Object.hasOwn(roles, identity)) preferences.value.role = roles[identity]!
        }
        return
      }
      const row: unknown = JSON.parse(lastRaw)
      if (
        isRecord(row) &&
        row.schemaVersion === 1 &&
        row.owner === owner.value &&
        typeof row.enabled === 'boolean' &&
        typeof row.dirty === 'boolean' &&
        validRevision(row.revision)
      ) {
        const saved = parsePreferences(row.preferences)
        if (saved) {
          preferences.value = saved
          dirty = row.dirty
          revision = row.revision
          syncEnabled.value = owner.value !== 'guest' && row.enabled
          return
        }
      }
    } catch {
      // Unreadable or future snapshots must survive a later write unchanged.
    }
    readOnly = true
    storageError.value = '无法读取本机校园偏好，原数据未覆盖。新修改仅在当前页面有效。'
  }

  function persist() {
    if (readOnly || !key) return
    try {
      const raw = JSON.stringify({
        schemaVersion: 1,
        owner: owner.value,
        enabled: syncEnabled.value,
        revision,
        dirty,
        preferences: preferences.value,
      })
      if (raw !== lastRaw) window.localStorage.setItem(key, raw)
      lastRaw = raw
      storageError.value = ''
    } catch {
      storageError.value = '校园偏好未能写入本机，请检查浏览器存储空间和权限。'
    }
  }

  function adopt(snapshot: CampusSnapshot) {
    revision = snapshot.revision
    preferences.value = snapshot.preferences
    dirty = false
    conflict.value = null
    persist()
  }

  async function sync(refresh = true, useRemote?: CampusSnapshot): Promise<void> {
    const id = account.user?.id
    if (!id || owner.value !== id || !available.value || !syncEnabled.value || busy.value) return
    const request = new AbortController()
    const { signal } = request
    controller = request
    busy.value = true
    syncError.value = ''
    try {
      if (refresh) {
        const remote = await requestCampusPreferences(id, signal)
        if (signal.aborted) return
        // A restored account may predate this device's last successful save.
        // A lower revision is a conflict too, not an instruction to clear it.
        if (
          (!dirty && remote.revision >= revision) ||
          (useRemote && useRemote.revision === remote.revision && useRemote === conflict.value) ||
          JSON.stringify(remote.preferences) === JSON.stringify(preferences.value)
        ) {
          adopt(remote)
          return
        }
        if (remote.revision !== revision) {
          dirty = true
          conflict.value = remote
          return
        }
      }
      while (dirty && !signal.aborted) {
        const pending = preferences.value
        const result = await requestCampusPreferences(id, signal, {
          revision,
          preferences: pending,
        }).catch(async (cause: unknown) => {
          if (signal.aborted) return null
          if (!(cause instanceof AccountApiError && cause.code === 'REVISION_CONFLICT')) throw cause
          const newer = await requestCampusPreferences(id, signal)
          if (!signal.aborted) conflict.value = newer
          return null
        })
        if (!result) return
        if (signal.aborted) return
        revision = result.revision
        // An edit during the PUT must be sent against the newly acknowledged revision.
        dirty = preferences.value !== pending
        persist()
      }
    } catch (cause) {
      if (signal.aborted) return
      if (cause instanceof AccountApiError && cause.code === 'ACCOUNT_CHANGED')
        void account.checkSession()
      syncError.value = '未能同步校园偏好，已保留本机版本。检查网络或账号后重试。'
    } finally {
      if (controller === request) {
        busy.value = false
        controller = undefined
      }
    }
  }

  function setSyncEnabled(enabled: boolean) {
    if (!account.user || !key || (enabled && !available.value)) return
    cancel()
    syncEnabled.value = enabled
    syncError.value = ''
    conflict.value = null
    persist()
    if (enabled) void sync()
  }

  function resolveConflict(choice: 'local' | 'remote') {
    const remote = conflict.value
    if (!remote || busy.value || !available.value) return
    if (choice === 'remote') void sync(true, remote)
    else {
      revision = remote.revision
      conflict.value = null
      persist()
      void sync(false)
    }
  }

  function edit(next: CampusPreferences) {
    if (!key) {
      error.value = '账号状态确认中，请稍后再试。'
      return
    }
    error.value = ''
    if (conflict.value && busy.value) cancel()
    preferences.value = next
    dirty = true
    persist()
    if (!conflict.value && !syncError.value) void sync(false)
  }

  function toggleSource(sourceId: string) {
    const current = preferences.value
    if (!isSourceId(sourceId)) {
      error.value = '来源标识无效，请刷新来源目录。'
      return
    }
    const stars = current.starredSources
    if (!stars.includes(sourceId) && stars.length >= MAX_STARS) {
      error.value = `最多星标 ${MAX_STARS} 个来源，请先取消部分星标。`
      return
    }
    edit({
      ...current,
      starredSources: stars.includes(sourceId)
        ? stars.filter((id) => id !== sourceId)
        : [...stars, sourceId],
    })
  }

  function setRole(role: string) {
    if (role !== '' && !CAMPUS_ROLES.includes(role)) {
      error.value = '请选择有效身份。'
      return
    }
    edit({ ...preferences.value, role })
  }

  function saveSearch(input: SavedRule) {
    const rule = parseRule(input)
    if (!rule) {
      error.value = '搜索条件无效，请检查筛选内容后再保存。'
      return
    }
    const other = preferences.value.searches.filter((entry) => entry.id !== rule.id)
    if (other.length >= MAX_SEARCHES) {
      error.value = `最多保存 ${MAX_SEARCHES} 个搜索，请先移除不需要的搜索。`
      return
    }
    edit({ ...preferences.value, searches: [rule, ...other] })
  }

  function removeSearch(id: string) {
    const current = preferences.value
    edit({ ...current, searches: current.searches.filter((rule) => rule.id !== id) })
  }

  function onStorage(event: StorageEvent) {
    if (key && (event.key === key || event.key === null) && event.newValue !== lastRaw) restore()
  }

  watch(owner, restore, { immediate: true, flush: 'sync' })
  watch(
    [owner, available],
    () => {
      if (available.value && syncEnabled.value) void sync()
      else cancel()
    },
    { immediate: true },
  )
  if (typeof window !== 'undefined') window.addEventListener('storage', onStorage)
  onScopeDispose(() => {
    cancel()
    if (typeof window !== 'undefined') window.removeEventListener('storage', onStorage)
  })
  return {
    preferences,
    syncEnabled,
    available,
    busy,
    conflict,
    syncError,
    error,
    storageError,
    toggleSource,
    setRole,
    saveSearch,
    removeSearch,
    setSyncEnabled,
    resolveConflict,
    refresh: () => sync(),
  }
})

export function useCampusPreferences() {
  const store = useCampusStore()
  return {
    starredSources: computed(() => store.preferences.starredSources),
    searches: computed(() => store.preferences.searches),
    role: computed(() => store.preferences.role),
    error: computed(() => store.error || store.storageError),
    syncEnabled: computed(() => store.syncEnabled),
    syncAvailable: computed(() => store.available),
    syncing: computed(() => store.busy),
    syncError: computed(() => store.syncError),
    conflict: computed(() => store.conflict?.preferences),
    toggleSource: store.toggleSource,
    setRole: store.setRole,
    saveSearch: store.saveSearch,
    removeSearch: store.removeSearch,
    setSyncEnabled: store.setSyncEnabled,
    resolveConflict: store.resolveConflict,
    refresh: store.refresh,
  }
}
