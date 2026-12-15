import { onScopeDispose, ref, shallowRef, watch, type Ref } from 'vue'
import { useAccountStore } from '../stores/account'
import { SessionError, problem } from './boundary'
import { createFeed, listFeeds, revokeFeed, type Feed, type Scope, type FeedOptions } from './feeds'

export function usePrivateCalendar(owner: Readonly<Ref<string | null>>) {
  const account = useAccountStore()
  const feeds = shallowRef<Feed[]>()
  const pending = ref(false)
  const error = ref('')
  const message = ref('')
  const issued = ref('')
  const manual = ref('')
  // Keep the capability out of the list, store, links, and page history.
  // Expose plain text only when the user asks to copy and the clipboard fails.
  let secret = ''
  let lifetime = new AbortController()

  function forget() {
    secret = ''
    manual.value = ''
    issued.value = ''
  }
  function reset() {
    lifetime.abort()
    forget()
    feeds.value = undefined
    error.value = message.value = ''
    pending.value = false
  }
  async function copy() {
    const url = secret
    if (!url) return
    try {
      await navigator.clipboard.writeText(url)
      if (url === secret) {
        forget()
        message.value = '已复制私密链接，请粘贴到可信日历中。'
      }
    } catch {
      if (url === secret) manual.value = url
    }
  }

  type Action =
    | { type: 'list' }
    | { type: 'create'; scope: Scope; options: FeedOptions }
    | { type: 'revoke'; id: string }
  async function run(action: Action) {
    const id = owner.value
    const { signal } = lifetime
    if (!id || id === 'guest' || pending.value || signal.aborted) return
    pending.value = true
    error.value = message.value = ''
    try {
      if (action.type === 'create') {
        const { item, url } = await createFeed(id, action.scope, action.options, signal)
        if (signal.aborted) return
        secret = url
        issued.value = item.id
        feeds.value = [item, ...(feeds.value ?? [])]
      } else if (action.type === 'revoke') {
        await revokeFeed(id, action.id, signal)
        if (signal.aborted) return
        if (issued.value === action.id) forget()
        feeds.value = feeds.value?.filter((item) => item.id !== action.id)
        message.value = '已撤销，旧链接不再返回新数据。请从日历客户端移除旧订阅和已导入的副本。'
      } else {
        const items = await listFeeds(id, signal)
        if (signal.aborted) return
        if (!items.some((item) => item.id === issued.value)) forget()
        feeds.value = items
      }
    } catch (reason) {
      if (signal.aborted) return
      if (reason instanceof SessionError) {
        reset()
        void account.checkSession()
      }
      error.value = problem(reason) + (action.type === 'list' ? '' : ' 请先刷新列表核对结果。')
    } finally {
      if (!signal.aborted) pending.value = false
    }
  }
  function reload() {
    if (lifetime.signal.aborted) lifetime = new AbortController()
    return run({ type: 'list' })
  }
  watch(
    owner,
    () => {
      reset()
      void reload()
    },
    { immediate: true, flush: 'sync' },
  )
  onScopeDispose(reset)
  function restore(event: PageTransitionEvent) {
    if (event.persisted) void reload()
  }
  window.addEventListener('pagehide', reset)
  window.addEventListener('pageshow', restore)
  onScopeDispose(() => {
    window.removeEventListener('pagehide', reset)
    window.removeEventListener('pageshow', restore)
  })
  return { feeds, pending, error, message, issued, manual, forget, copy, run, reload }
}
