import { onScopeDispose, ref, shallowRef } from 'vue'
import { problem } from './boundary'

export function useResource<T>() {
  const data = shallowRef<T>()
  const error = ref('')
  const pending = ref(false)
  let active: AbortController | undefined
  let last: ((signal: AbortSignal) => Promise<T>) | undefined

  function clear() {
    active?.abort()
    last = undefined
    pending.value = false
    data.value = undefined
    error.value = ''
  }
  onScopeDispose(clear)

  async function load(fetch: (signal: AbortSignal) => Promise<T>) {
    active?.abort()
    active = new AbortController()
    const { signal } = active
    last = fetch
    pending.value = true
    error.value = ''
    try {
      const result = await fetch(signal)
      if (!signal.aborted) data.value = result
    } catch (reason) {
      if (!signal.aborted) error.value = problem(reason)
    } finally {
      if (!signal.aborted) pending.value = false
    }
  }
  function retry() {
    if (last) void load(last)
  }
  return { load, clear, data, pending, error, retry }
}
