import { computed, onBeforeUnmount, onMounted, ref, shallowRef, watch } from 'vue'
import { useUserSettingsStore } from '../stores/userSettings'
import { isValidNoticeId } from '../utils/validation'

export const NOTE_LIMIT = 500

// Local-only data is not part of settings, cloud journals or notice objects.
interface Workspace {
  archived: string[]
  order: string[]
  notes: Record<string, string>
}

function readWorkspace(key: string): Workspace {
  const raw = localStorage.getItem(key)
  if (!raw) return { archived: [], order: [], notes: Object.create(null) }
  const data = JSON.parse(raw) as Workspace
  if (
    ![data.archived, data.order].every((ids) => Array.isArray(ids) && ids.every(isValidNoticeId)) ||
    !data.notes ||
    typeof data.notes !== 'object' ||
    Array.isArray(data.notes) ||
    !Object.values(data.notes).every(
      (text) => typeof text === 'string' && text.length <= NOTE_LIMIT,
    )
  ) {
    throw new Error('收藏工作区格式错误')
  }
  return data
}

export function useFavoriteWorkspace() {
  const store = useUserSettingsStore()
  const scope = computed(() =>
    store.scopeReady === false
      ? ''
      : `notifai-favorites-v1:${store.accountId ? `account:${store.accountId}` : 'local'}`,
  )
  const workspace = shallowRef<Workspace>()
  const error = ref('')
  const archived = computed(() => new Set(workspace.value?.archived))
  const rank = computed(() => new Map(workspace.value?.order.map((id, index) => [id, index])))
  const notes = computed(() => workspace.value?.notes ?? {})

  function refresh() {
    workspace.value = undefined
    error.value = ''
    if (!scope.value) return
    try {
      workspace.value = readWorkspace(scope.value)
    } catch {
      error.value = '无法读取本机备注、顺序和归档，请检查浏览器存储。'
    }
  }

  function save(change: (data: Workspace) => void): boolean {
    if (!scope.value) return false
    try {
      const data = readWorkspace(scope.value)
      change(data)
      localStorage.setItem(scope.value, JSON.stringify(data))
      workspace.value = data
      error.value = ''
      return true
    } catch {
      error.value = '未能保存更改，请检查本机存储空间和权限。'
      return false
    }
  }

  function setNote(key: string, text: string) {
    return save((data) => {
      const value = text.trim().slice(0, NOTE_LIMIT)
      if (value) data.notes[key] = value
      else delete data.notes[key]
    })
  }

  function archive(ids: string[], enabled: boolean) {
    return save((data) => {
      const set = new Set(data.archived)
      for (const id of ids) {
        if (enabled) set.add(id)
        else set.delete(id)
      }
      data.archived = [...set]
    })
  }

  // A single local ranking also keeps the All view consistent after a move.
  function reorder(ordered: string[]) {
    return save((data) => {
      data.order = ordered
    })
  }

  function onStorage(event: StorageEvent) {
    if (event.key === null || event.key === scope.value) refresh()
  }
  watch(scope, refresh, { immediate: true, flush: 'sync' })
  onMounted(() => window.addEventListener('storage', onStorage))
  onBeforeUnmount(() => window.removeEventListener('storage', onStorage))
  return { scope, error, archived, rank, notes, setNote, archive, reorder }
}
