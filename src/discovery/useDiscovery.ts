import { computed, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import {
  directory,
  emptySearch,
  parseSearch,
  searchNotices,
  type Directory,
  type Search,
  type SearchResult,
} from './api'
import { problem, sourceId } from './boundary'
import { useResource } from './useResource'
import { useSaved } from './saved'
import { fetchSourceDetail, type SourceDetail } from './sources'

export const pages = {
  search: '知识检索',
  opportunities: '校园机会',
  places: '讲座地图',
  services: '服务目录',
  source: '来源详情',
  feeds: '智能订阅',
} as const
type Mode = keyof typeof pages

export function useDiscovery() {
  const route = useRoute()
  const router = useRouter()
  const mode = ref<Mode>('search')
  const form = ref(emptySearch())
  const term = ref('')
  const selected = ref(0)
  const onlyLectures = ref(false)
  const source = ref('')
  const validation = ref('')
  const { owner, saved, message, update, refresh } = useSaved()
  const search = useResource<SearchResult>()
  const catalog = useResource<Directory>()
  const detail = useResource<SourceDetail>()
  const isSearch = computed(() => mode.value === 'search' || mode.value === 'opportunities')
  const resource = computed(() =>
    isSearch.value ? search : mode.value === 'source' ? detail : catalog,
  )
  const pending = computed(() => resource.value.pending.value)
  const error = computed(() => resource.value.error.value)
  const stale = computed(() => !!resource.value.data.value)
  const place = computed(() => {
    const data = catalog.data.value
    return data?.kind === 'places' ? data.items[selected.value] : undefined
  })
  const mentions = computed(
    () =>
      place.value?.notices.filter(
        (hit) =>
          !onlyLectures.value ||
          hit.categories.includes('academic_lecture') ||
          /讲座|报告会|研讨会|学术报告/.test(hit.title),
      ) ?? [],
  )

  function navigate(next: Mode, id = '') {
    void router.push({ path: '/discover', query: { mode: next, ...(id ? { sourceId: id } : {}) } })
  }
  function submit(save = false) {
    validation.value = message.value = ''
    try {
      if (isSearch.value) {
        const options = parseSearch(form.value)
        if (save) update(options)
        else void search.load((signal) => searchNotices(options, signal))
      } else if (mode.value === 'places' || mode.value === 'services') {
        const kind = mode.value
        const q = term.value
        void catalog.load((signal) => directory(kind, q, signal))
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
  watch(catalog.data, (data) => {
    selected.value =
      data?.kind === 'places'
        ? Math.max(
            0,
            data.items.findIndex((item) => item.notices.length),
          )
        : 0
  })
  watch(
    [() => route.fullPath, owner],
    ([, user], previous) => {
      if (route.path !== '/discover') return
      const { query } = route
      validation.value = ''
      const next =
        typeof query.mode === 'string' && Object.hasOwn(pages, query.mode)
          ? (query.mode as Mode)
          : query.sourceId
            ? 'source'
            : 'search'
      if (previous[1] !== user || mode.value !== next || query.saved) {
        catalog.clear()
        detail.clear()
        term.value = ''
        onlyLectures.value = false
        mode.value = next
        resetForm()
      }
      refresh()
      source.value = ''
      if (next === 'source' || next === 'feeds') {
        detail.clear()
        if (query.sourceId !== undefined) {
          try {
            const id = sourceId(query.sourceId)
            source.value = id
            validation.value = ''
            if (next === 'source') void detail.load((signal) => fetchSourceDetail(id, signal))
          } catch {
            validation.value = '来源标识无效。'
          }
        }
      } else if (query.saved !== undefined && isSearch.value) {
        const item = saved.value.find((row) => row.id === query.saved)
        if (item) restore(item.search)
        else validation.value = '当前账号在本机没有这条订阅。'
      } else if (next !== 'search') submit()
    },
    { immediate: true, flush: 'sync' },
  )
  return {
    mode,
    form,
    term,
    source,
    place,
    selected,
    mentions,
    onlyLectures,
    isSearch,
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
    result: search.data,
    catalog: catalog.data,
    detail: detail.data,
  }
}
