import { computed, onBeforeUnmount, onMounted, ref, shallowRef, watch, type Ref } from 'vue'
import { shiftLocalDays } from '../utils/date'
import { beijingDay, fetchSessions, type Session } from './api'

export function useCalendarToday() {
  const day = ref(beijingDay())
  let timer: number | undefined
  function refresh() {
    window.clearTimeout(timer)
    day.value = beijingDay()
    const next = Date.parse(`${shiftLocalDays(day.value, 1)}T00:00:00+08:00`)
    timer = window.setTimeout(refresh, Math.max(0, next - Date.now()))
  }
  onMounted(() => {
    refresh()
    window.addEventListener('focus', refresh)
    window.addEventListener('pageshow', refresh)
    document.addEventListener('visibilitychange', refresh)
  })
  onBeforeUnmount(() => {
    window.clearTimeout(timer)
    window.removeEventListener('focus', refresh)
    window.removeEventListener('pageshow', refresh)
    document.removeEventListener('visibilitychange', refresh)
  })
  return day
}

/** 场次接口独立于旧通知接口；失败不丢失已经加载的日程，也不把发布日充作开场。 */
export function useCalendarSessions(range: Readonly<Ref<{ start: string; end: string } | null>>) {
  const cache = shallowRef<{ start: string; end: string; items: Session[] }>()
  const sessions = computed(() =>
    range.value &&
    cache.value &&
    cache.value.start === range.value.start &&
    cache.value.end === range.value.end
      ? cache.value.items
      : [],
  )
  const loading = ref(false)
  const error = ref('')
  const refresh = ref(0)
  watch(
    [range, refresh],
    async ([dates], _, cleanup) => {
      loading.value = false
      error.value = ''
      if (!dates) return
      const controller = new AbortController()
      cleanup(() => controller.abort())
      loading.value = true
      const items: Session[] = []
      const ids = new Set<string>()
      try {
        let total: number | undefined
        do {
          const page = await fetchSessions(
            { from: dates.start, to: dates.end, limit: 100, offset: items.length },
            controller.signal,
          )
          if (controller.signal.aborted) return
          total ??= page.total
          if (
            total !== page.total ||
            (items.length < total && !page.items.length) ||
            items.length + page.items.length > total
          )
            throw new Error('场次列表有变')
          for (const session of page.items) {
            if (ids.has(session.id)) throw new Error('重复场次')
            ids.add(session.id)
            items.push(session)
          }
        } while (items.length < total)
        cache.value = { ...dates, items }
      } catch {
        if (!controller.signal.aborted) {
          error.value = sessions.value.length
            ? '活动刷新失败，正在显示原有活动。'
            : '活动暂未加载，当前日历与导出不含公开活动。'
        }
      } finally {
        if (!controller.signal.aborted) loading.value = false
      }
    },
    { immediate: typeof window !== 'undefined' },
  )
  return { sessions, loading, error, retry: () => refresh.value++ }
}
