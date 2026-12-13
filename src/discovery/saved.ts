import { computed, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { useAccountStore } from '../stores/account'
import { accountId, check, list, record } from './boundary'
import { parseSearch, type Search } from './api'

interface Saved {
  id: string
  search: Search
}
const limit = 40

function readSaved(key: string) {
  const raw = localStorage.getItem(key)
  if (raw === null) return []
  check(raw.length <= 128 * 1024)
  const data = record(JSON.parse(raw))
  check(data.version === 1)
  return list(
    data.items,
    limit,
    (v) => {
      const row = record(v)
      check(typeof row.id === 'string' && /^[0-9a-f]{32}$/.test(row.id))
      return { id: row.id, search: parseSearch(row.search) }
    },
    (item) => item.id,
  )
}

export function useOwner() {
  const account = useAccountStore()
  return computed(() => {
    if (account.transitioning || account.loggingOut) return null
    if (!account.user) return 'guest'
    if (account.startupUnavailable) return null
    try {
      return accountId(account.user.id)
    } catch {
      return null
    }
  })
}

export function useSaved() {
  const owner = useOwner()
  const key = computed(() => owner.value && 'notifai-discovery:' + owner.value)
  const saved = shallowRef<Saved[]>([])
  const message = ref('')
  function refresh() {
    message.value = ''
    try {
      saved.value = key.value ? readSaved(key.value) : []
    } catch {
      message.value = '无法读取本机订阅，请检查浏览器存储。'
    }
  }
  watch(
    key,
    () => {
      saved.value = []
      refresh()
    },
    { immediate: true, flush: 'sync' },
  )
  function onStorage(e: StorageEvent) {
    if (e.key === key.value || e.key === null) refresh()
  }
  window.addEventListener('storage', onStorage)
  onScopeDispose(() => window.removeEventListener('storage', onStorage))

  function update(action: Search | string) {
    if (!key.value) return
    try {
      const items = readSaved(key.value)
      if (typeof action === 'string') {
        const index = items.findIndex((row) => row.id === action)
        if (index < 0) return refresh()
        items.splice(index, 1)
      } else {
        const search = parseSearch(action)
        const encoded = JSON.stringify(search)
        if (items.some((row) => JSON.stringify(row.search) === encoded)) {
          message.value = '已订阅相同条件。'
          return
        }
        if (items.length >= limit) {
          message.value = '最多保存 40 条，请先移除旧订阅。'
          return
        }
        const id = Array.from(crypto.getRandomValues(new Uint8Array(16)), (v) =>
          v.toString(16).padStart(2, '0'),
        ).join('')
        items.unshift({ id, search })
      }
      localStorage.setItem(key.value, JSON.stringify({ version: 1, items }))
      saved.value = items
      message.value = typeof action === 'string' ? '已移除本机订阅。' : '已保存为本机智能订阅。'
    } catch {
      message.value = '未能更新订阅，请检查本机存储和筛选条件。'
    }
  }
  return { owner, saved, message, update, refresh }
}
