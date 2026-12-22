import { computed, onBeforeUnmount, ref, watch, type Ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { features } from '../schedule/features'
import {
  directory,
  emptySearch,
  parseSearch,
  searchNotices,
  type Directory,
  type Search,
  type SearchResult,
} from './api'
import { filterText, problem, sourceId } from './boundary'
import { feedModes } from './campus'
import { isPersonalQuery } from './intent'
import { useResource } from './useResource'
import { useSaved } from './saved'
import { visitCache, type VisitState } from './visit'

export const pages = {
  ...feedModes,
  opportunities: '校园机会',
  search: '知识检索',
  services: '服务目录',
  source: '来源状态',
  feeds: '智能订阅',
} as const
type Mode = keyof typeof pages
interface LegacyVisit {
  form: Search
  submitted?: Search
  term: string
  panels: string[]
  services: Record<string, number | undefined>
}
const historyEntry = visitCache<LegacyVisit>()

export function useDiscovery(root: Ref<HTMLElement | null>) {
  const route = useRoute()
  const router = useRouter()
  const mode = ref<Mode>('search')
  const form = ref(emptySearch())
  const term = ref('')
  const source = ref('')
  const validation = ref('')
  const panels = ref<string[]>([])
  const services = ref<Record<string, number | undefined>>({})
  const { owner, saved, message, update, refresh } = useSaved()
  const search = useResource<SearchResult>()
  const catalog = useResource<Directory>()
  const isFeed = computed(
    () =>
      Object.hasOwn(feedModes, mode.value) ||
      (features.search && mode.value === 'search' && route.query.q !== undefined),
  )
  const isSearch = computed(
    () => !isFeed.value && (mode.value === 'search' || mode.value === 'opportunities'),
  )
  const resource = computed(() => (isSearch.value ? search : catalog))
  const pending = computed(() => resource.value.pending.value)
  const error = computed(() => resource.value.error.value)
  const stale = computed(() => !!resource.value.data.value)
  let visit: VisitState<LegacyVisit> | undefined

  function navigate(next: Mode, id = '') {
    void router.push({ path: '/discover', query: { mode: next, ...(id ? { sourceId: id } : {}) } })
  }
  function submit(save = false) {
    validation.value = message.value = ''
    try {
      const text = isSearch.value ? form.value.q : term.value
      if (isPersonalQuery(text)) {
        const q = filterText(text, 160)
        if (isSearch.value) form.value.q = ''
        else term.value = ''
        void router.push({
          path: '/favorites',
          query: { scope: 'personal', q },
          replace: route.query.q !== undefined,
        })
        return
      }
      if (isSearch.value) {
        const options = parseSearch(form.value)
        if (save) update(options)
        else void search.load((signal) => searchNotices(options, signal))
      } else if (mode.value === 'services') {
        const q = term.value
        void catalog.load((signal) => directory(q, signal))
      }
    } catch (reason) {
      validation.value = problem(reason)
    }
  }
  function resetForm() {
    const opportunity = mode.value === 'opportunities'
    form.value = { ...emptySearch(), openOnly: opportunity, q: opportunity ? '报名' : '' }
    search.clear()
    validation.value = message.value = ''
  }
  function preset(q: string) {
    resetForm()
    form.value.q = q
    submit()
  }
  function restore(search: Search) {
    form.value = { ...search }
    submit()
  }
  function leave() {
    visit?.save({
      form: form.value,
      submitted: search.data.value?.search,
      term: term.value,
      panels: panels.value,
      services: services.value,
    })
    visit = undefined
  }
  onBeforeUnmount(leave)
  watch(
    [() => route.fullPath, owner],
    () => {
      leave()
      if (route.path !== '/discover') return
      const { query } = route
      const next: Mode =
        typeof query.mode === 'string' && Object.hasOwn(pages, query.mode)
          ? (query.mode as Mode)
          : query.rule !== undefined
            ? 'all'
            : query.sourceId !== undefined
              ? 'source'
              : query.saved !== undefined || query.mode !== undefined
                ? 'search'
                : features.events
                  ? 'all'
                  : 'notices'
      catalog.clear()
      mode.value = next
      resetForm()
      refresh()
      source.value = ''
      if (isFeed.value) return
      visit = historyEntry(router, owner.value, root)
      const previous = visit.value
      panels.value = previous?.panels ?? []
      services.value = previous?.services ?? {}
      term.value = previous?.term ?? ''
      if (next === 'source' || next === 'feeds') {
        if (query.sourceId !== undefined) {
          try {
            source.value = sourceId(query.sourceId)
          } catch {
            validation.value = '来源标识无效。'
          }
        }
      } else if (query.saved !== undefined && isSearch.value) {
        const item = saved.value.find((row) => row.id === query.saved)
        if (item) restore(item.search)
        else validation.value = '当前账号在本机没有这条订阅。'
      } else if (previous && isSearch.value) {
        if (previous.submitted) restore(previous.submitted)
        form.value = previous.form
      } else if (next === 'search' && query.q !== undefined) {
        try {
          preset(filterText(query.q, 160))
        } catch (reason) {
          validation.value = problem(reason)
        }
      } else if (next !== 'search') submit()
      if (previous) {
        if (pending.value)
          watch(resource.value.pending, visit.restore, { once: true, flush: 'post' })
        else void visit.restore()
      }
    },
    { immediate: true, flush: 'sync' },
  )
  return {
    mode,
    form,
    term,
    source,
    isSearch,
    isFeed,
    resource,
    pending,
    error,
    stale,
    validation,
    navigate,
    submit,
    resetForm,
    preset,
    restore,
    owner,
    saved,
    message,
    panels,
    services,
    result: search.data,
    catalog: catalog.data,
  }
}
