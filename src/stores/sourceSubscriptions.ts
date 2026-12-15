import { computed, ref, shallowRef, type Ref } from 'vue'
import { SOURCE_CATALOG_FALLBACK, type SourceItem } from '../types/notice'
import { isRecord, MAX_STORED_ITEMS, normalizeDepartmentName } from './settingsPersistence'

type CatalogEntry = string | Pick<SourceItem, 'id' | 'name'>
type Selection = { id: string; name: string; previous?: string }

export function isSourceId(value: unknown): value is string {
  return (
    typeof value === 'string' &&
    /^(?:[A-Za-z0-9_.-]{1,200}|partner:(?:official|api):[a-z][a-z0-9_-]{0,47}:[a-z][a-z0-9_-]{0,47})$/.test(
      value,
    )
  )
}

/** The guest journal and v1 cloud protocol use names. This scoped index binds
 * those keys to IDs, even when a newer catalog renames or retires a source. */
export function useSourceSubscriptions(selected: Ref<string[]>) {
  const names = shallowRef(new Map<string, string>())
  const available = shallowRef(new Map<string, string>())
  const bindings = shallowRef(new Map<string, string>())
  const lastKnown = shallowRef(new Map<string, string>())
  const live = ref(false)
  let storageKey: string | null = null
  let persisted = ''

  function restore(value: unknown) {
    const restored = new Map<string, string>()
    const labels = new Map<string, string>()
    for (const row of Array.isArray(value) ? value.slice(0, MAX_STORED_ITEMS) : []) {
      if (!isRecord(row) || !isSourceId(row.id)) continue
      const name = normalizeDepartmentName(row.name)
      const previous = normalizeDepartmentName(row.previous)
      if (name) {
        restored.set(name, row.id)
        labels.set(row.id, name)
      }
      if (previous) restored.set(previous, row.id)
    }
    bindings.value = restored
    lastKnown.value = labels
  }

  function initialize(userId: string | null) {
    storageKey = `notifai-subscriptions:v1:${userId ?? 'guest'}`
    try {
      persisted = window.localStorage.getItem(storageKey) ?? ''
      if (persisted) restore(JSON.parse(persisted))
    } catch {
      // Name-only snapshots are still valid when storage is inaccessible.
    }
  }

  function resolve(input: string) {
    const previous = normalizeDepartmentName(input) ?? input
    const id = bindings.value.get(previous) || available.value.get(previous) || ''
    const name = names.value.get(id) ?? lastKnown.value.get(id) ?? previous
    const currentId = available.value.get(name)
    const active = currentId !== undefined && (!id || !currentId || id === currentId)
    return { previous, id, name, active }
  }

  const rows = computed(() => selected.value.map(resolve))
  const records = computed(() => {
    const result: Selection[] = []
    for (const { id, name, previous } of rows.value) {
      if (id) result.push(name === previous ? { id, name } : { id, name, previous })
    }
    return result
  })

  function persist() {
    if (!storageKey || (!records.value.length && !persisted)) return
    const raw = JSON.stringify(records.value)
    if (persisted === raw) return
    try {
      if (records.value.length) window.localStorage.setItem(storageKey, raw)
      else window.localStorage.removeItem(storageKey)
      persisted = raw
    } catch {
      // The original display names remain available independently.
    }
  }

  function update(entries: readonly CatalogEntry[], replace: boolean) {
    if (live.value && !replace) return
    const next = replace ? new Map<string, string>() : new Map(available.value)
    const byId = replace ? new Map<string, string>() : new Map(names.value)
    // Resolve against the preceding catalog before replacing it. A name may
    // have been reassigned to a different ID and must not silently rebind.
    const known = new Map(bindings.value)
    const labels = new Map(lastKnown.value)
    for (const { id, name, previous } of rows.value) {
      if (!id) continue
      known.set(previous, id)
      known.set(name, id)
      labels.set(id, name)
    }
    for (const entry of entries) {
      const name = normalizeDepartmentName(typeof entry === 'string' ? entry : entry.name)
      if (!name) continue
      const id =
        typeof entry !== 'string' && isSourceId(entry.id)
          ? entry.id
          : (available.value.get(name) ?? '')
      if (id) {
        const old = byId.get(id)
        if (old && old !== name) next.delete(old)
        byId.set(id, name)
      }
      next.set(name, id)
    }
    if (!next.size) return
    if (replace) live.value = true
    bindings.value = known
    lastKnown.value = labels
    names.value = byId
    available.value = next
  }

  update(SOURCE_CATALOG_FALLBACK, false)
  return { initialize, persist, restore, resolve, update, available, live, rows, records }
}
