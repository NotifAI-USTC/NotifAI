import { computed, onBeforeUnmount, onMounted, reactive, ref, watch, type Ref } from 'vue'
import { useRouter } from 'vue-router'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { useUserSettingsStore } from '../stores/userSettings'
import { features } from '../schedule/features'
import { emptySearch, searchNotices, type SearchResult } from './api'
import { check, filterText, problem } from './boundary'
import {
  fetchFeed,
  keys,
  limit,
  parseFilters,
  type FeedMode,
  type FeedQuery,
  type FeedResult,
  type Filters,
} from './campus'
import { readQuery } from './rules'
import { isPersonalQuery } from './intent'
import { useResource } from './useResource'
import { visitCache } from './visit'

interface FeedVisit {
  request: FeedQuery
  draft: Filters
  q: string
  columns: number
  expanded: string[]
}
const cache = visitCache<FeedVisit>()
export const groups = [
  { key: 'items', title: '符合条件', count: 'total', offset: 'offset' },
  { key: 'pending', title: '待核对', count: 'pendingTotal', offset: 'pendingOffset' },
  { key: 'expanded', title: '同义词扩展', count: 'expandedTotal', offset: 'expandedOffset' },
] as const

type Offset = (typeof groups)[number]['offset']
export function useCampusFeed(root: Ref<HTMLElement | null>, owner: string | null) {
  const router = useRouter()
  const preferences = useCampusPreferences()
  const store = useUserSettingsStore()
  const visit = cache(router, owner, root)
  const view = visit.value
  const q = ref(view?.q ?? '')
  const draft = ref<Filters>(view?.draft ?? {})
  const expanded = reactive(new Set(view?.expanded))
  const columns = ref(view?.columns ?? 3)
  const validation = ref('')
  const resource = useResource<FeedResult>()
  const fallback = useResource<SearchResult>()
  const result = resource.data
  const last = ref<FeedQuery>()
  const current = computed(() => result.value?.submitted ?? last.value)
  const mode = computed<FeedMode>(() => {
    const value = result.value?.mode ?? last.value?.mode
    return value === 'notices' || value === 'activities' ? value : 'all'
  })
  const scope = computed(() => ({
    followed: store.effectiveSubscribedSourceIds,
    starred: preferences.starredSources.value,
    blocked: store.blacklistKeywords,
    read: store.readIds,
  }))

  function run(query: FeedQuery, preserveDraft = false) {
    validation.value = ''
    try {
      const submitted = {
        ...query,
        mode: features.events ? query.mode : ('notices' as const),
        q: filterText(query.q, 160),
        literal: !features.search || query.literal,
        filters: parseFilters(query.filters),
      }
      const personal = [submitted.q, submitted.filters.keyword].find(
        (value) => value && isPersonalQuery(value),
      )
      if (personal) {
        q.value = ''
        delete draft.value.keyword
        void router.push({
          path: '/favorites',
          query: { scope: 'personal', q: personal },
          replace: !last.value,
        })
        return
      }
      const { followed, blocked, starred } = scope.value
      check(blocked.length <= 100, '屏蔽词超过 100 个，请在订阅与屏蔽中调整后再试。')
      check(
        followed.length <= 500 && starred.length <= 500,
        '关注或星标来源超过 500 个，请调整后再试。',
      )
      last.value = submitted
      fallback.clear()
      if (!preserveDraft) {
        q.value = submitted.q || submitted.filters.keyword || ''
        draft.value = { ...submitted.filters }
      }
      void resource.load(async (signal) => {
        const data = await fetchFeed(submitted, scope.value, signal)
        if (!signal.aborted && !preserveDraft) draft.value = { ...data.filters }
        return data
      })
    } catch (reason) {
      validation.value = problem(reason)
    }
  }

  function initial() {
    try {
      const query = readQuery(router.currentRoute.value.query, preferences.searches.value)
      if (view) run(view.request, true)
      else run(query)
    } catch (reason) {
      validation.value = problem(reason)
    }
  }
  if (view) watch(result, visit.restore, { flush: 'post', once: true })
  onMounted(initial)
  onBeforeUnmount(() => {
    if (last.value)
      visit.save({
        request: last.value,
        q: isPersonalQuery(q.value) ? last.value.q : q.value,
        draft: isPersonalQuery(draft.value.keyword || '') ? last.value.filters : draft.value,
        expanded: [...expanded],
        columns: columns.value,
      })
  })
  // A fallback directory may have resolved only part of the followed sources.
  watch(
    () => [scope.value.followed, scope.value.starred, scope.value.blocked],
    () => {
      if (last.value) run(last.value, true)
    },
    { deep: true },
  )

  function fresh(mode: FeedQuery['mode'], q = '', filters: Filters = {}) {
    run({ mode, q, filters, exact: false, literal: false })
  }
  function submit(changes: Filters = {}, target?: FeedMode) {
    const prior = last.value
    const changed = q.value.trim() !== (prior?.q || prior?.filters.keyword || '')
    const filters = { ...prior?.filters }
    const baseline =
      resource.error.value || resource.pending.value ? prior?.filters : result.value?.filters
    for (const key of keys) {
      if ((draft.value[key] || '') !== (baseline?.[key] || '')) {
        filters[key] = draft.value[key] || ''
      }
      // Removals suppress the parser for this sentence, never for the next one.
      if (changed && (!filters[key] || key === 'keyword')) delete filters[key]
    }
    const nextMode =
      target ??
      (changed && mode.value === 'all' && q.value.trim() ? 'search' : (prior?.mode ?? 'all'))
    run({
      mode: nextMode,
      q: changed ? q.value : prior?.q || '',
      filters: { ...filters, ...changes },
      literal: !changed && !!prior?.literal,
      exact: !!prior?.exact,
    })
  }
  function amend(changes: Filters, target = mode.value) {
    const previous = current.value
    if (!previous) return
    run({
      mode: target,
      q: previous.q,
      exact: previous.exact,
      literal: previous.literal,
      filters: { ...previous.filters, ...changes },
    })
  }
  function changeMatching(literal: boolean, exact: boolean) {
    const prior = current.value
    if (!prior) return
    const filters = { ...prior.filters }
    if (prior.q && literal !== prior.literal) delete filters.keyword
    run({ mode: prior.mode, q: prior.q, filters, literal, exact })
  }
  function paginate(key: Offset, delta: number) {
    const prior = current.value
    if (!prior) return
    run({ ...prior, [key]: Math.max(0, (prior[key] || 0) + limit * delta) }, true)
  }
  function keywordFallback() {
    const raw = last.value
    if (!raw) return
    const options = {
      ...emptySearch(),
      q: raw.q || raw.filters.keyword || '',
      audience: raw.filters.audience || '',
      sourceId: raw.filters.sourceId || '',
    }
    void fallback.load((signal) => searchNotices(options, signal))
  }
  return {
    q,
    draft,
    expanded,
    columns,
    mode,
    validation,
    result,
    last,
    current,
    scope,
    error: resource.error,
    pending: resource.pending,
    retry: resource.retry,
    fallback: fallback.data,
    fallbackError: fallback.error,
    fallbackPending: fallback.pending,
    fresh,
    submit,
    amend,
    changeMatching,
    paginate,
    keywordFallback,
  }
}
