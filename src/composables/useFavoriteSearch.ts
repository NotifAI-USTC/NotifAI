import { computed, onBeforeUnmount, ref, shallowReactive, shallowRef, watch, type Ref } from 'vue'
import { readFavoriteCards, readNoticeDetailCache } from '../utils/noticeFeedCache'
import type { NoticeItem } from '../types/notice'
import { useUserSettingsStore } from '../stores/userSettings'
import { isUrgent } from '../utils/date'
import { comparePoints, deadlinePoints, type DeadlinePoint } from '../utils/deadlines'
import { useToday } from './useToday'
import { loadBatchNotices } from './useBatchNoticeLoader'
import { FAVORITE_PAGE_SIZE } from './useFavoritePack'

// The personal route must never post a list of IDs or any search text. Read only
// local public card fields, falling back to offline details in small batches.
export function useLocalFavoriteCards(ids: Ref<string[]>) {
  const store = useUserSettingsStore()
  const cards = shallowRef(new Map<string, NoticeItem>())
  const loading = ref(false)
  const revision = ref(0)
  watch(
    [ids, revision],
    async ([requested], _, cleanup) => {
      let cancelled = false
      cleanup(() => {
        cancelled = true
      })
      loading.value = true
      const found = new Map<string, NoticeItem>()
      for (let i = 0; i < requested.length; i += FAVORITE_PAGE_SIZE) {
        const chunk = requested.slice(i, i + FAVORITE_PAGE_SIZE)
        const missing = chunk.filter((id) => {
          const card = store.getCachedNotice(id)
          if (!card) return true
          found.set(id, card)
          return false
        })
        if (!missing.length) continue
        const cached = await readFavoriteCards(missing)
        if (cancelled) return
        const absent = missing.filter((id) => {
          const card = cached.get(id)
          if (!card) return true
          found.set(id, card)
          return false
        })
        for (let j = 0; j < absent.length; j += 5) {
          await Promise.all(
            absent.slice(j, j + 5).map(async (id) => {
              const detail = await readNoticeDetailCache(id)
              if (detail)
                found.set(id, {
                  ...detail.notice,
                  cleanContent: '',
                  attachments: [],
                  analysisDetails: null,
                })
            }),
          )
          if (cancelled) return
        }
      }
      cards.value = found
      loading.value = false
    },
    { immediate: true },
  )
  return { cards, loading, retry: () => revision.value++ }
}

// Never fetch the whole account on mount or on each keystroke. Explicitly scan
// up to four pages at a time. Retain only light cards, even on offline fallback.
export function useFavoriteSearch(ids: Ref<string[]>, notes: Ref<Record<string, string>>) {
  const store = useUserSettingsStore()
  const today = useToday()
  const index = shallowReactive(new Map<string, NoticeItem>())
  const keyword = ref('')
  const mode = ref<'list' | 'search' | 'due' | 'export'>('list')
  const active = computed(() => mode.value !== 'list')
  const query = ref('')
  const scanned = ref(0)
  const stale = ref(0)
  const scanning = ref(false)
  let controller: AbortController | null = null

  const matches = computed(() => {
    const result: NoticeItem[] = []
    const due: { card: NoticeItem; point: DeadlinePoint }[] = []
    for (const id of ids.value) {
      const card = index.get(id)
      if (!card) continue
      if (mode.value === 'due') {
        const point = deadlinePoints(card).find((item) => isUrgent(item.date, 7, today.value))
        if (point) due.push({ card, point })
        continue
      } else if (mode.value === 'search' && query.value) {
        const tags =
          store.customTags && Object.hasOwn(store.customTags, id) ? store.customTags[id] : []
        const fields = [
          card.title,
          card.source,
          card.aiSummary,
          card.coreAction,
          notes.value[`notice:${id}`],
          ...(tags ?? []),
        ]
        if (!fields.some((field) => field?.toLowerCase().includes(query.value))) continue
      }
      result.push(card)
    }
    if (mode.value === 'due')
      return due.sort((a, b) => comparePoints(a.point, b.point)).map(({ card }) => card)
    return result
  })

  function cancel() {
    controller?.abort()
    controller = null
    scanning.value = false
  }

  function reset() {
    cancel()
    mode.value = 'list'
    scanned.value = stale.value = 0
    index.clear()
  }

  async function scan() {
    if (scanning.value) return
    const ctrl = new AbortController()
    controller = ctrl
    scanning.value = true
    const stop = Math.min(ids.value.length, scanned.value + FAVORITE_PAGE_SIZE * 4)
    try {
      while (scanned.value < stop) {
        const page = ids.value.slice(scanned.value, scanned.value + FAVORITE_PAGE_SIZE)
        try {
          const result = await loadBatchNotices(page, { signal: ctrl.signal, light: true })
          if (ctrl.signal.aborted) return
          const allowed = new Set(page)
          for (const notice of result.items) {
            if (allowed.has(notice.id))
              index.set(notice.id, {
                ...notice,
                cleanContent: '',
                attachments: [],
                analysisDetails: null,
              })
          }
          stale.value += result.staleFallbackCount || 0
        } catch {
          if (ctrl.signal.aborted) return
          // Failed pages remain visible in the missing count; never claim a complete export.
        }
        scanned.value += page.length
      }
    } finally {
      if (controller === ctrl) {
        controller = null
        scanning.value = false
      }
    }
  }

  function start(next: 'search' | 'due' | 'export') {
    reset()
    query.value = keyword.value.trim().toLowerCase()
    mode.value = next
    void scan()
  }

  watch(() => ids.value.join(','), reset)
  onBeforeUnmount(cancel)
  return {
    active,
    keyword,
    query,
    mode,
    matches,
    scanning,
    scanned,
    stale,
    index,
    scan,
    start,
    cancel,
    reset,
  }
}
