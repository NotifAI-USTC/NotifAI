import { computed, shallowRef, ref, onScopeDispose } from 'vue'
import { normalizeNoticeSource, type DeadlineItem } from '../types/notice'
import { fetchDeadlineNotices } from '../utils/request'
import { features } from '../schedule/features'
import { useUserSettingsStore } from '../stores/userSettings'
const DEADLINE_PAGE_SIZE = 100
export function useHomeDeadlines() {
  const store = useUserSettingsStore()
  const urgentDeadlines = shallowRef<DeadlineItem[]>([])
  let deadlinesController: AbortController | null = null
  const deadlineLoading = ref(false)
  const deadlineError = ref('')
  const moreDeadlines = ref(false)
  let deadlinePage = 1

  const visibleUrgentDeadlines = computed(() => {
    if (store.blacklistKeywords.length === 0) return urgentDeadlines.value
    const keywords = store.blacklistKeywords.map((keyword) => keyword.toLocaleLowerCase())
    return urgentDeadlines.value.filter((notice) => {
      const searchableText =
        `${notice.title} ${normalizeNoticeSource(notice.source)} ${notice.aiSummary}`.toLocaleLowerCase()
      return !keywords.some((keyword) => searchableText.includes(keyword))
    })
  })

  async function loadUrgentDeadlines(more = false): Promise<void> {
    if (!features.dates) return
    deadlinesController?.abort()
    const sources =
      store.subscriptionMode === 'custom' && store.subscribedDepts.length
        ? Array.from(new Set(store.effectiveSubscribedDepts.map(normalizeNoticeSource)))
        : undefined
    if (sources?.length === 0) {
      deadlineLoading.value = false
      return
    }
    const sourceIds = store.effectiveSubscribedSourceIds
    const useIds = sourceIds?.length && sourceIds.length === sources?.length
    const page = more ? deadlinePage + 1 : 1
    const controller = new AbortController()
    deadlinesController = controller
    deadlineLoading.value = true
    try {
      const result = await fetchDeadlineNotices(
        {
          days: 7,
          sources: useIds ? undefined : sources,
          sourceIds: useIds ? sourceIds : undefined,
          page,
          pageSize: DEADLINE_PAGE_SIZE,
        },
        controller.signal,
      )
      if (controller.signal.aborted) return
      const inScope = sources
        ? result.items.filter((item) =>
            useIds && item.sourceId
              ? sourceIds.includes(item.sourceId)
              : sources.includes(normalizeNoticeSource(item.source)),
          )
        : result.items
      urgentDeadlines.value = more ? urgentDeadlines.value.concat(inScope) : inScope
      deadlinePage = page
      deadlineError.value = ''
      moreDeadlines.value = page * DEADLINE_PAGE_SIZE < result.total
    } catch {
      if (controller.signal.aborted) return
      deadlineError.value = urgentDeadlines.value.length
        ? '截止项更新失败，正在显示上次加载的安排。'
        : '近期截止项暂时无法加载。'
    } finally {
      if (deadlinesController === controller) {
        deadlineLoading.value = false
        deadlinesController = null
      }
    }
  }

  function resetDeadlines() {
    urgentDeadlines.value = []
    deadlineError.value = ''
    moreDeadlines.value = false
    deadlinePage = 0
  }
  onScopeDispose(() => deadlinesController?.abort())
  return {
    visibleUrgentDeadlines,
    deadlineLoading,
    moreDeadlines,
    deadlineError,
    loadUrgentDeadlines,
    resetDeadlines,
  }
}
