import { nextTick, type Ref } from 'vue'
import type { Router } from 'vue-router'

export interface VisitState<T> {
  save(value: T): void
  restore(): Promise<void>
  value?: T
}

/** Keep private drafts in this tab's memory only, keyed by the router's history entry. */
export function visitCache<T>() {
  type Visit = { value: T; top: number; focus: string }
  const cache = new WeakMap<Router, Map<string, Visit>>()
  return (router: Router, owner: string | null, root: Ref<HTMLElement | null>) => {
    const key = `${owner}:${router.options.history.state.position}:${router.currentRoute.value.fullPath}`
    let entries = cache.get(router)
    if (!entries) {
      entries = new Map()
      cache.set(router, entries)
    }
    const visit = entries.get(key)
    entries.delete(key)
    function save(value: T) {
      if (!owner) return
      const active = document.activeElement
      const focus = active instanceof HTMLElement && root.value?.contains(active) ? active.id : ''
      entries!.set(key, { value, top: window.scrollY, focus })
      if (entries!.size > 8) entries!.delete(entries!.keys().next().value!)
    }
    async function restore() {
      if (!visit) return
      await nextTick()
      if (!root.value?.isConnected) return
      const active = document.getElementById(visit.focus)
      if (active && root.value.contains(active)) active.focus({ preventScroll: true })
      if (visit.top) window.scrollTo({ top: visit.top, behavior: 'instant' })
    }
    return { save, restore, value: visit?.value }
  }
}
