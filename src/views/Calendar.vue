<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import { getActivePinia } from 'pinia'
import { useUserSettingsStore } from '../stores/userSettings'
import {
  ApiConfigurationError,
  fetchCalendarNotices,
  type FetchCalendarParams,
} from '../utils/request'
import {
  formatLocalDate,
  formatPublishDate,
  formatRemaining,
  getIsoWeek,
  isUrgent,
  parseLocalDate,
  shiftLocalDays,
  shiftLocalMonth,
} from '../utils/date'
import {
  comparePoints,
  deadlinePoints,
  deadlineText,
  deadlineUid,
  type DeadlinePoint,
} from '../utils/deadlines'
import { getSourceColor } from '../types/notice'
import { getContrastTextColor } from '../utils/color'
import type { CalendarItem, CalendarListResponse } from '../types/notice'
import { useWindowSize } from '../composables/useWindowSize'
import { useToday } from '../composables/useToday'
import { buildMonthIcs, downloadIcs } from '../utils/ics'
import AppBanner from '../components/AppBanner.vue'

const router = useRouter()
const { isMobile } = useWindowSize()
const PAGE_SIZE = 500
const settings = getActivePinia() ? useUserSettingsStore() : null
const deadlineOnly = ref(false)
const subscribedOnly = ref(false)
const filters = computed<FetchCalendarParams>(() => ({
  ...(deadlineOnly.value && { deadlineOnly: true }),
  ...(subscribedOnly.value &&
    settings?.subscriptionMode === 'custom' && {
      sources: [...settings.effectiveSubscribedDepts],
    }),
}))
const filterKey = computed(() => JSON.stringify(filters.value))

interface CalendarEvent {
  name: string
  start: string
  color: string
  textColor: string
  uid: string
  point: DeadlinePoint | null
  source: string
  type: 'publish' | 'deadline'
  notice: CalendarItem
}

interface CalendarCell {
  dateStr: string
  dayNumber: number
  inMonth: boolean
  isToday: boolean
  isSelected: boolean
  events: CalendarEvent[]
}

interface WeekDay {
  dateStr: string
  dayNumber: number
  weekdayLabel: string
  isToday: boolean
  isSelected: boolean
  events: CalendarEvent[]
}

const MAX_EVENTS_PER_CELL = 3
const WEEKDAY_LABELS = ['一', '二', '三', '四', '五', '六', '日']

const loading = ref(true)
const loadError = ref('')
const pagingError = ref('')
const paging = ref(false)
const exporting = ref(false)
const dayLoading = ref(false)
const dayError = ref('')
let dayController: AbortController | null = null

interface CalendarPages {
  items: CalendarItem[]
  nextCursor: string | null
  total: number
  warning: string
  seenCursors: Set<string>
  seenIds: Set<string>
}
interface LoadedRange extends CalendarPages {
  params: FetchCalendarParams
  filterKey: string
  key: string
  label: string
  date: string
  mode: 'month' | 'week'
}

const lastLoadedRange = ref<LoadedRange | null>(null)
const notices = computed(() => lastLoadedRange.value?.items ?? [])
const dayPages = ref<CalendarPages | null>(null)
const failedTarget = ref<{ date: string; mode: 'month' | 'week'; label: string } | null>(null)
const today = useToday()
const todayStr = computed(() => formatLocalDate(today.value))
const calendarDate = ref(todayStr.value)
const selectedDate = ref<string | null>(null)
let loadRequestId = 0
let loadController: AbortController | null = null
let restoredRangeKey: string | null = null

const viewMode = ref<'month' | 'week'>('month')

watch(todayStr, (current, previous) => {
  // 跟随今天跨周/月，但不把用户正在浏览的历史范围切走。
  if (calendarDate.value === previous && (!selectedDate.value || selectedDate.value === previous)) {
    calendarDate.value = current
    if (selectedDate.value === previous) selectedDate.value = current
  }
})

function getMonthRange(dateStr: string): { start: string; end: string } | null {
  const date = parseLocalDate(dateStr)
  if (!date) return null

  return {
    start: formatLocalDate(new Date(date.getFullYear(), date.getMonth(), 1)),
    end: formatLocalDate(new Date(date.getFullYear(), date.getMonth() + 1, 0)),
  }
}

/** 返回 dateStr 所在周的周一 ~ 周日（周一开头）。 */
function getWeekRange(dateStr: string): { start: string; end: string } | null {
  const date = parseLocalDate(dateStr)
  if (!date) return null
  const monday = new Date(
    date.getFullYear(),
    date.getMonth(),
    date.getDate() - ((date.getDay() + 6) % 7),
  )
  const sunday = new Date(monday.getFullYear(), monday.getMonth(), monday.getDate() + 6)
  return {
    start: formatLocalDate(monday),
    end: formatLocalDate(sunday),
  }
}

const visibleRange = computed(() =>
  viewMode.value === 'week' ? getWeekRange(calendarDate.value) : getMonthRange(calendarDate.value),
)
const visibleRangeKey = computed(() => {
  const range = visibleRange.value
  return range ? `${viewMode.value}:${range.start}:${filterKey.value}` : ''
})

const visibleLabel = computed(() => {
  const range = visibleRange.value
  if (!range) return ''
  const start = parseLocalDate(range.start)
  const end = parseLocalDate(range.end)
  if (!start || !end) return ''
  if (viewMode.value === 'week') {
    const endShort = `${end.getMonth() + 1}月${end.getDate()}日`
    return `${formatPublishDate(range.start)} - ${endShort}`
  }
  return `${start.getFullYear()}年${start.getMonth() + 1}月`
})

function noticeTouchesRange(notice: CalendarItem, start: string, end: string): boolean {
  const publishInRange = Boolean(
    notice.publishDate && notice.publishDate >= start && notice.publishDate <= end,
  )
  const deadlineInRange = deadlinePoints(notice).some(
    (point) => point.date >= start && point.date <= end,
  )
  return (
    (deadlineInRange || (!deadlineOnly.value && publishInRange)) &&
    (!filters.value.sources || filters.value.sources.includes(notice.source))
  )
}

function navigate(delta: number): void {
  const nextDate =
    viewMode.value === 'week'
      ? shiftLocalDays(calendarDate.value, delta * 7)
      : shiftLocalMonth(calendarDate.value, delta)
  if (nextDate) calendarDate.value = nextDate
}

function switchView(mode: 'month' | 'week'): void {
  if (viewMode.value === mode) return
  viewMode.value = mode
  selectedDate.value = null
}

const loadedVisibleRange = computed(() => lastLoadedRange.value?.key === visibleRangeKey.value)
function rangeEvents(items: CalendarItem[], start: string, end: string) {
  const events: CalendarEvent[] = []
  for (const notice of items) {
    function add(date: string, point: DeadlinePoint | null) {
      if (date < start || date > end) return
      const color = !point
        ? getSourceColor(notice.source)
        : isUrgent(date, 3, today.value)
          ? '#ef4444'
          : '#f59e0b'
      events.push({
        name: [point?.time, point?.label, point?.audience, notice.title]
          .filter(Boolean)
          .join(' · '),
        start: date,
        color,
        textColor: getContrastTextColor(color),
        uid: point ? deadlineUid(notice.id, point.occurrenceId) : `${notice.id}-publish`,
        point,
        source: notice.source,
        type: point ? 'deadline' : 'publish',
        notice,
      })
    }
    const points = deadlinePoints(notice)
    for (const point of points) add(point.date, point)
    const published = notice.publishDate
    if (published && !deadlineOnly.value && !points.some((point) => point.date === published)) {
      add(published, null)
    }
  }
  return events.sort((a, b) => {
    const dateOrder = a.start.localeCompare(b.start)
    if (dateOrder !== 0) return dateOrder
    if (a.type !== b.type) return a.point ? -1 : 1
    const order = a.point && b.point ? comparePoints(a.point, b.point) : 0
    return order || a.name.localeCompare(b.name) || a.uid.localeCompare(b.uid)
  })
}

const calendarEvents = computed(() => {
  const range = visibleRange.value
  return range && loadedVisibleRange.value ? rangeEvents(notices.value, range.start, range.end) : []
})

const canExport = computed(
  () =>
    !loading.value &&
    !paging.value &&
    !exporting.value &&
    !loadError.value &&
    loadedVisibleRange.value &&
    (calendarEvents.value.length > 0 || !!lastLoadedRange.value?.nextCursor),
)

// 同日发布和截止只计截止，和导出一致；统计仅覆盖已经加载的页。
const eventsByDate = computed(() => {
  const grouped = new Map<string, CalendarEvent[]>()
  for (const event of calendarEvents.value) {
    const bucket = grouped.get(event.start)
    if (bucket) bucket.push(event)
    else grouped.set(event.start, [event])
  }
  return grouped
})
const selectedEvents = computed(() => {
  const day = selectedDate.value
  if (!day) return []
  return dayPages.value
    ? rangeEvents(dayPages.value.items, day, day)
    : (eventsByDate.value.get(day) ?? [])
})
const selectedNoticeCount = computed(
  () => new Set(selectedEvents.value.map((event) => event.notice.id)).size,
)
const selectedDeadlineCount = computed(
  () => selectedEvents.value.filter((event) => event.point).length,
)

const selectedDateLabel = computed(() => {
  if (!selectedDate.value) return ''
  return formatPublishDate(selectedDate.value)
})

function handleDayClick(dateStr: string): void {
  if (
    visibleRange.value &&
    (dateStr < visibleRange.value.start || dateStr > visibleRange.value.end)
  ) {
    calendarDate.value = dateStr
  }
  selectedDate.value = selectedDate.value === dateStr ? null : dateStr
}

/** 42 格（6 周）月网格，周一开头，覆盖所有月份布局。 */
const monthGrid = computed<CalendarCell[][]>(() => {
  const range = visibleRange.value
  if (!range) return []
  const first = parseLocalDate(range.start)
  if (!first) return []

  const year = first.getFullYear()
  const month = first.getMonth()
  const leadingOffset = (first.getDay() + 6) % 7 // 周一=0 ... 周日=6

  const cells: CalendarCell[] = []
  const startDate = new Date(year, month, 1 - leadingOffset)
  for (let index = 0; index < 42; index += 1) {
    const date = new Date(
      startDate.getFullYear(),
      startDate.getMonth(),
      startDate.getDate() + index,
    )
    const dateStr = formatLocalDate(date)
    cells.push({
      dateStr,
      dayNumber: date.getDate(),
      inMonth: date.getMonth() === month && date.getFullYear() === year,
      isToday: dateStr === todayStr.value,
      isSelected: dateStr === selectedDate.value,
      events: eventsByDate.value.get(dateStr) ?? [],
    })
  }

  const weeks: CalendarCell[][] = []
  for (let index = 0; index < 42; index += 7) {
    weeks.push(cells.slice(index, index + 7))
  }
  return weeks
})

/** 当前周的 7 天数据（周一开头）。 */
const weekGrid = computed<WeekDay[]>(() => {
  const range = visibleRange.value
  if (!range) return []
  const start = parseLocalDate(range.start)
  if (!start) return []

  const days: WeekDay[] = []
  for (let index = 0; index < 7; index += 1) {
    const date = new Date(start.getFullYear(), start.getMonth(), start.getDate() + index)
    const dateStr = formatLocalDate(date)
    days.push({
      dateStr,
      dayNumber: date.getDate(),
      weekdayLabel: WEEKDAY_LABELS[index],
      isToday: dateStr === todayStr.value,
      isSelected: dateStr === selectedDate.value,
      events: eventsByDate.value.get(dateStr) ?? [],
    })
  }
  return days
})

function dayAriaLabel(day: WeekDay | CalendarCell): string {
  const deadlines = day.events.filter((event) => event.type === 'deadline').length
  const eventSummary =
    day.events.length > 0
      ? `，${new Set(day.events.map((event) => event.notice.id)).size} 项通知，${deadlines} 项截止`
      : ''
  return `${formatPublishDate(day.dateStr)}${eventSummary}`
}

function goToToday() {
  calendarDate.value = todayStr.value
  selectedDate.value = todayStr.value
}

function goToDetail(id: string) {
  void router.push({ name: 'Detail', params: { id } })
}

function collectPage(
  response: CalendarListResponse,
  start: string,
  end: string,
  previous?: CalendarPages,
): CalendarPages {
  if (response.items.length > PAGE_SIZE) throw new Error('通知数量超过日历单页上限')
  const pages: CalendarPages = previous ?? {
    items: [],
    nextCursor: null,
    total: response.total,
    warning: '',
    seenCursors: new Set<string>(),
    seenIds: new Set<string>(),
  }
  const next = response.nextCursor ?? null
  if (next && pages.seenCursors.has(next)) throw new Error('日历游标重复')
  if (next && pages.seenCursors.size >= pages.total) throw new Error('日历页数超过通知总数')
  const before = pages.items.length
  for (const item of response.items) {
    if (pages.seenIds.has(item.id) || !noticeTouchesRange(item, start, end)) continue
    pages.seenIds.add(item.id)
    pages.items.push(item)
  }
  if (previous && next && before === pages.items.length) throw new Error('日历翻页未取得新数据')
  if (next) pages.seenCursors.add(next)
  pages.nextCursor = next
  if (response.invalidItemCount) pages.warning = '部分通知格式无效，已跳过'
  if (!next && response.truncated) pages.warning = '当前范围通知超过服务端单次上限'
  else if (!next && pages.items.length < pages.total && !pages.warning)
    pages.warning = '当前范围的通知未完整加载'
  return pages
}

async function loadMore(exportAll = false): Promise<void> {
  const loaded = lastLoadedRange.value
  const range = visibleRange.value
  if (!loadedVisibleRange.value || !loaded?.nextCursor || !range || paging.value || loading.value)
    return
  const controller = new AbortController()
  loadController = controller
  paging.value = true
  pagingError.value = ''
  try {
    // 保留成功的页；失败后从同一游标重试，不重新下载整个范围。
    while (loaded.nextCursor) {
      const response = await fetchCalendarNotices(
        { ...loaded.params, cursor: loaded.nextCursor },
        controller.signal,
      )
      if (controller.signal.aborted || loaded.key !== visibleRangeKey.value) return
      collectPage(response, range.start, range.end, loaded)
      if (!exportAll) break
    }
  } catch {
    if (!controller.signal.aborted) {
      pagingError.value = exportAll
        ? '部分通知加载失败，未导出 ICS，请重试导出。'
        : '部分通知加载失败，请重试。'
    }
  } finally {
    if (loadController === controller) {
      paging.value = false
      loadController = null
    }
  }
}

async function handleExportIcs(): Promise<void> {
  const loaded = lastLoadedRange.value
  if (!canExport.value || !visibleRange.value || !loaded) return
  exporting.value = true
  try {
    if (loaded.nextCursor) await loadMore(true)
    if (
      loaded !== lastLoadedRange.value ||
      !loadedVisibleRange.value ||
      loaded.nextCursor ||
      pagingError.value
    )
      return
    const events = calendarEvents.value.map((event) => ({
      uid: event.uid,
      beijingTime: event.point?.time,
      revision: event.notice.revision,
      updatedAt: event.notice.updatedAt,
      start: event.start,
      title: `${event.type === 'deadline' ? '截止' : '发布'} · ${event.name}`,
      description: `来源: ${event.source}\n${event.point ? '截止日期: ' + deadlineText(event.point) : '发布日期: ' + event.start}`,
    }))
    if (events.length)
      downloadIcs(`notifai-calendar-${visibleRange.value.start}.ics`, buildMonthIcs(events))
  } finally {
    if (loaded === lastLoadedRange.value) exporting.value = false
  }
}

async function loadSelectedDay(): Promise<void> {
  const day = selectedDate.value
  if (!day || dayLoading.value || !loadedVisibleRange.value) return
  const controller = new AbortController()
  dayController = controller
  dayLoading.value = true
  dayError.value = ''
  try {
    const response = await fetchCalendarNotices(
      {
        ...filters.value,
        day,
        pageSize: PAGE_SIZE,
        cursor: dayPages.value?.nextCursor ?? undefined,
      },
      controller.signal,
    )
    if (controller.signal.aborted || day !== selectedDate.value || !loadedVisibleRange.value) return
    dayPages.value = collectPage(response, day, day, dayPages.value ?? undefined)
  } catch {
    if (!controller.signal.aborted) dayError.value = '当日通知加载失败，当前仅显示已加载的通知。'
  } finally {
    if (dayController === controller) {
      dayLoading.value = false
      dayController = null
    }
  }
}

// 完整范围直接读本地统计；只在范围尚未载全且用户点选日期后才查单日。
watch(
  [selectedDate, visibleRangeKey, lastLoadedRange, () => !!lastLoadedRange.value?.nextCursor],
  () => {
    dayController?.abort()
    dayController = null
    dayLoading.value = false
    dayError.value = ''
    dayPages.value = null
    if (selectedDate.value && lastLoadedRange.value?.nextCursor) void loadSelectedDay()
  },
)

function eventAriaLabel(event: CalendarEvent): string {
  const type = event.type === 'deadline' ? '截止' : '发布'
  return `${formatPublishDate(event.start)}${type}：${event.name}`
}

async function loadVisibleRange() {
  const range = visibleRange.value
  if (!range) {
    loadRequestId += 1
    loadController?.abort()
    loadController = null
    loadError.value = '日历日期无效'
    loading.value = false
    return
  }

  const key = visibleRangeKey.value
  const requestId = ++loadRequestId
  loadController?.abort()
  const controller = new AbortController()
  loadController = controller
  loading.value = true
  loadError.value = ''
  paging.value = false
  exporting.value = false
  pagingError.value = ''

  try {
    // 首屏只取一页。不要枚举日期，也不要预取未浏览的范围。
    let params: FetchCalendarParams
    if (viewMode.value === 'week') {
      const week = getIsoWeek(calendarDate.value)
      if (!week) throw new Error('日历周无效')
      params = { week }
    } else {
      params = { month: range.start.slice(0, 7) }
    }

    params = { ...params, ...filters.value, pageSize: PAGE_SIZE }
    const response =
      params.sources?.length === 0
        ? { items: [], total: 0, truncated: false }
        : await fetchCalendarNotices(params, controller.signal)
    if (controller.signal.aborted || requestId !== loadRequestId || key !== visibleRangeKey.value) {
      return
    }

    const pages = collectPage(response, range.start, range.end)
    loadError.value = ''
    failedTarget.value = null
    lastLoadedRange.value = {
      ...pages,
      params,
      filterKey: filterKey.value,
      key,
      label: visibleLabel.value,
      date: calendarDate.value,
      mode: viewMode.value,
    }
  } catch (error) {
    if (controller.signal.aborted || requestId !== loadRequestId || key !== visibleRangeKey.value) {
      return
    }
    failedTarget.value = {
      date: calendarDate.value,
      mode: viewMode.value,
      label: visibleLabel.value,
    }
    // 网络失败时恢复上一次成功加载的范围，确保旧事件仍可见；导航和重试
    // 仍使用 failedTarget，避免用户被困在旧范围。
    const previous = lastLoadedRange.value
    if (
      previous &&
      previous.filterKey === filterKey.value &&
      previous.key !== key &&
      notices.value.length > 0
    ) {
      restoredRangeKey = previous.key
      calendarDate.value = previous.date
      viewMode.value = previous.mode
    }
    loadError.value =
      error instanceof ApiConfigurationError
        ? error.message
        : '无法加载当前范围通知，请检查网络后重试'
  } finally {
    if (loadController === controller) loadController = null
    if (requestId === loadRequestId) loading.value = false
  }
}

watch(
  visibleRangeKey,
  () => {
    const restoring = restoredRangeKey === visibleRangeKey.value
    restoredRangeKey = null
    if (restoring) return
    if (selectedDate.value !== calendarDate.value) selectedDate.value = null
    void loadVisibleRange()
  },
  { immediate: typeof window !== 'undefined' },
)

/** 失败后显示的旧范围不能作为下一次导航起点；重试则回到失败的目标范围。 */
function retryVisibleRange(): void {
  const target = failedTarget.value
  failedTarget.value = null
  if (!target) {
    void loadVisibleRange()
    return
  }
  if (target.date === calendarDate.value && target.mode === viewMode.value) {
    void loadVisibleRange()
    return
  }
  calendarDate.value = target.date
  viewMode.value = target.mode
}

onBeforeUnmount(() => {
  loadRequestId += 1
  loadController?.abort()
  dayController?.abort()
  loadController = null
})
</script>

<template>
  <div class="calendar-page">
    <h1 class="sr-only">通知日历</h1>
    <v-app-bar color="surface" elevation="1">
      <v-app-bar-title>通知日历</v-app-bar-title>
      <v-spacer />
      <v-btn size="small" variant="tonal" prepend-icon="$calendarToday" @click="goToToday">
        回到今天
      </v-btn>
      <v-btn
        size="small"
        variant="tonal"
        prepend-icon="$fileDownload"
        class="ml-2"
        :disabled="!canExport"
        :loading="exporting"
        :aria-label="viewMode === 'week' ? '导出当周日历' : '导出当月日历'"
        @click="handleExportIcs"
      >
        导出 ICS
      </v-btn>
    </v-app-bar>

    <div class="d-flex ga-2 flex-wrap align-center px-3 py-2" role="group" aria-label="日历筛选">
      <v-btn
        :aria-pressed="deadlineOnly"
        :variant="deadlineOnly ? 'flat' : 'outlined'"
        color="primary"
        @click="deadlineOnly = !deadlineOnly"
        >仅看截止</v-btn
      >
      <v-btn
        :aria-pressed="subscribedOnly"
        :variant="subscribedOnly ? 'flat' : 'outlined'"
        color="primary"
        @click="subscribedOnly = !subscribedOnly"
        >仅看订阅</v-btn
      >
      <span v-if="filters.sources?.length === 0" role="status">当前没有可用的订阅来源</span>
    </div>

    <!-- 首次加载遮罩；已有数据时只显示轻量进度条，不遮挡旧日历。 -->
    <v-card
      v-if="loading && notices.length === 0"
      flat
      class="d-flex justify-center pa-8 bg-transparent"
      aria-live="polite"
    >
      <v-progress-circular indeterminate color="primary" />
    </v-card>
    <v-progress-linear v-else-if="loading" indeterminate color="primary" />

    <AppBanner
      v-if="loadError"
      type="error"
      variant="tonal"
      density="compact"
      class="ma-3"
      role="alert"
    >
      {{ loadError }}
      <template #append>
        <v-btn prepend-icon="$refresh" variant="text" @click="retryVisibleRange"> 重试 </v-btn>
      </template>
    </AppBanner>

    <AppBanner
      v-if="loadError && loadedVisibleRange && lastLoadedRange && failedTarget"
      type="warning"
      variant="tonal"
      density="compact"
      class="ma-3"
      role="status"
    >
      当前显示的是 {{ lastLoadedRange.label }} 的旧数据，加载 {{ failedTarget.label }} 失败。
    </AppBanner>

    <AppBanner
      v-if="loadedVisibleRange && lastLoadedRange?.warning && !loading"
      type="warning"
      variant="tonal"
      density="compact"
      class="ma-3"
      role="status"
    >
      {{ lastLoadedRange.warning }}，日历和导出的 ICS 仅包含已加载的 {{ notices.length }} 条通知。
    </AppBanner>

    <div
      v-if="loadedVisibleRange && lastLoadedRange?.nextCursor"
      class="d-flex ga-2 align-center flex-wrap px-3 pb-2"
    >
      <span role="status"
        >已加载 {{ notices.length }} /
        {{ lastLoadedRange.total }} 条，按日统计仅含已加载通知。</span
      >
      <v-btn
        variant="tonal"
        :loading="paging"
        :disabled="paging || !!loadError"
        @click="loadMore()"
      >
        {{ pagingError ? '重试加载更多' : '加载更多' }}
      </v-btn>
    </div>
    <AppBanner v-if="pagingError" class="ma-3" type="warning" role="alert">{{
      pagingError
    }}</AppBanner>

    <v-card
      v-if="loadError && notices.length === 0 && !loading"
      flat
      class="text-center pa-8 bg-transparent"
    >
      <v-icon size="48" color="grey">$calendarRemoveOutline</v-icon>
      <v-card-title class="text-medium-emphasis">当前范围暂无可用日历数据</v-card-title>
    </v-card>

    <template v-if="!loadError || notices.length > 0">
      <!-- VCalendar 月视图 -->
      <div class="calendar-wrapper" :aria-busy="loading">
        <!-- 月份导航 -->
        <div class="calendar-header">
          <v-btn
            icon
            variant="text"
            size="small"
            :aria-label="viewMode === 'week' ? '上一周' : '上一个月'"
            :title="viewMode === 'week' ? '上一周' : '上一个月'"
            @click="navigate(-1)"
          >
            <v-icon>$chevronLeft</v-icon>
          </v-btn>
          <div class="calendar-header__center">
            <h2 class="header-title" aria-live="polite">{{ visibleLabel }}</h2>
            <v-btn-toggle
              :model-value="viewMode"
              mandatory
              density="compact"
              variant="tonal"
              aria-label="日历视图切换"
              @update:model-value="switchView($event as 'month' | 'week')"
            >
              <v-btn value="month" :aria-pressed="viewMode === 'month'">月</v-btn>
              <v-btn value="week" :aria-pressed="viewMode === 'week'">周</v-btn>
            </v-btn-toggle>
          </div>
          <v-btn
            icon
            variant="text"
            size="small"
            :aria-label="viewMode === 'week' ? '下一周' : '下一个月'"
            :title="viewMode === 'week' ? '下一周' : '下一个月'"
            @click="navigate(1)"
          >
            <v-icon>$chevronRight</v-icon>
          </v-btn>
        </div>

        <template v-if="viewMode === 'month'">
          <!-- 自研月网格（替代弃用的 v-calendar） -->
          <div v-if="!isMobile" class="month-grid" role="grid" aria-label="月份日历">
            <div class="month-grid__head" role="row">
              <div
                v-for="label in WEEKDAY_LABELS"
                :key="label"
                class="month-grid__weekday"
                role="columnheader"
              >
                {{ label }}
              </div>
            </div>
            <div
              v-for="(week, weekIndex) in monthGrid"
              :key="weekIndex"
              class="month-grid__row"
              role="row"
            >
              <div
                v-for="cell in week"
                :key="cell.dateStr"
                class="month-grid__cell"
                :class="{
                  'month-grid__cell--outside': !cell.inMonth,
                  'month-grid__cell--today': cell.isToday,
                  'month-grid__cell--selected': cell.isSelected,
                }"
                role="gridcell"
                :aria-label="dayAriaLabel(cell)"
                :aria-current="cell.isToday ? 'date' : undefined"
                :aria-selected="cell.isSelected"
                tabindex="0"
                @click="handleDayClick(cell.dateStr)"
                @keydown.enter.self.prevent="handleDayClick(cell.dateStr)"
                @keydown.space.self.prevent="handleDayClick(cell.dateStr)"
              >
                <div class="d-flex align-center ga-1">
                  <span class="month-grid__date">{{ cell.dayNumber }}</span>
                  <small v-if="cell.events.length">{{ cell.events.length }} 项</small>
                </div>
                <div class="month-grid__events">
                  <template
                    v-for="event in cell.events.slice(0, MAX_EVENTS_PER_CELL)"
                    :key="event.uid"
                  >
                    <button
                      type="button"
                      class="event-chip"
                      :class="{ 'event-chip--deadline': event.type === 'deadline' }"
                      :style="{ backgroundColor: event.color, color: event.textColor }"
                      :aria-label="eventAriaLabel(event)"
                      :title="event.name"
                      @click.stop="goToDetail(event.notice.id)"
                    >
                      <v-icon v-if="event.type === 'deadline'" size="10" class="mr-1">
                        $clockAlert
                      </v-icon>
                      <span class="event-text">{{ event.name }}</span>
                    </button>
                  </template>
                  <button
                    v-if="cell.events.length > MAX_EVENTS_PER_CELL"
                    type="button"
                    class="month-grid__more"
                    :aria-label="`查看 ${formatPublishDate(cell.dateStr)} 更多通知`"
                    @click.stop="handleDayClick(cell.dateStr)"
                  >
                    +{{ cell.events.length - MAX_EVENTS_PER_CELL }} 项
                  </button>
                </div>
              </div>
            </div>
          </div>

          <div v-else class="mobile-agenda" aria-label="当月议程">
            <v-list v-if="calendarEvents.length > 0 || lastLoadedRange?.nextCursor" lines="two">
              <v-list-subheader>当月议程</v-list-subheader>
              <template v-for="cell in monthGrid.flat()" :key="cell.dateStr">
                <v-list-item
                  v-if="cell.inMonth && (cell.events.length || lastLoadedRange?.nextCursor)"
                  :title="formatPublishDate(cell.dateStr)"
                  :subtitle="`${cell.events.length} 项`"
                  :aria-label="dayAriaLabel(cell)"
                  :active="cell.isSelected"
                  @click="handleDayClick(cell.dateStr)"
                />
                <v-list-item
                  v-for="event in cell.events"
                  :key="event.uid"
                  :title="event.name"
                  :aria-label="eventAriaLabel(event)"
                  :subtitle="`${formatPublishDate(event.start)} · ${event.source}`"
                  @click="goToDetail(event.notice.id)"
                >
                  <template #prepend>
                    <v-icon :color="event.color">
                      {{ event.type === 'deadline' ? '$clockAlertOutline' : '$bullhornOutline' }}
                    </v-icon>
                  </template>
                  <template #append>
                    <v-chip
                      size="x-small"
                      :color="event.type === 'deadline' ? 'warning' : 'primary'"
                      variant="tonal"
                    >
                      {{ event.type === 'deadline' ? '截止' : '发布' }}
                    </v-chip>
                  </template>
                </v-list-item>
              </template>
            </v-list>
            <div v-else-if="!loading" class="mobile-agenda-empty">
              <v-icon size="36" color="grey">$calendarBlankOutline</v-icon>
              <span>当月暂无通知</span>
            </div>
          </div>
        </template>

        <!-- 周视图 -->
        <template v-else>
          <div v-if="!isMobile" class="week-grid" role="grid" aria-label="周历">
            <div class="week-grid__row" role="row">
              <div
                v-for="day in weekGrid"
                :key="day.dateStr"
                class="week-grid__day"
                :class="{
                  'week-grid__day--today': day.isToday,
                  'week-grid__day--selected': day.isSelected,
                }"
                role="gridcell"
                :aria-label="dayAriaLabel(day)"
                :aria-selected="day.isSelected"
                :aria-current="day.isToday ? 'date' : undefined"
                tabindex="0"
                @click="handleDayClick(day.dateStr)"
                @keydown.enter.self.prevent="handleDayClick(day.dateStr)"
                @keydown.space.self.prevent="handleDayClick(day.dateStr)"
              >
                <div class="week-grid__date">
                  <span class="week-grid__weekday">{{ day.weekdayLabel }}</span>
                  <small v-if="day.events.length">{{ day.events.length }} 项</small>
                  <span
                    class="week-grid__daynum"
                    :class="{ 'week-grid__daynum--today': day.isToday }"
                  >
                    {{ day.dayNumber }}
                  </span>
                </div>
                <div class="week-grid__events">
                  <template v-if="day.events.length > 0">
                    <button
                      v-for="event in day.events"
                      :key="event.uid"
                      type="button"
                      class="event-chip"
                      :class="{ 'event-chip--deadline': event.type === 'deadline' }"
                      :style="{ backgroundColor: event.color, color: event.textColor }"
                      :aria-label="eventAriaLabel(event)"
                      :title="event.name"
                      @click.stop="goToDetail(event.notice.id)"
                    >
                      <v-icon v-if="event.type === 'deadline'" size="10" class="mr-1">
                        $clockAlert
                      </v-icon>
                      <span class="event-text">{{ event.name }}</span>
                    </button>
                  </template>
                  <div v-else class="week-grid__empty">—</div>
                </div>
              </div>
            </div>
          </div>

          <div v-else class="week-agenda" aria-label="本周议程">
            <div v-for="day in weekGrid" :key="day.dateStr" class="week-agenda__day">
              <div
                class="week-agenda__header"
                :class="{ 'week-agenda__header--today': day.isToday }"
                role="button"
                tabindex="0"
                :aria-label="dayAriaLabel(day)"
                :aria-current="day.isToday ? 'date' : undefined"
                :aria-pressed="day.isSelected"
                @click="handleDayClick(day.dateStr)"
                @keydown.enter.self.prevent="handleDayClick(day.dateStr)"
                @keydown.space.self.prevent="handleDayClick(day.dateStr)"
              >
                <span class="week-agenda__weekday">{{ day.weekdayLabel }}</span>
                <span class="week-agenda__date">{{ formatPublishDate(day.dateStr) }}</span>
                <v-chip v-if="day.events.length > 0" size="x-small" color="primary" variant="tonal">
                  {{ day.events.length }} 项
                </v-chip>
              </div>
              <div v-if="day.events.length > 0" class="week-agenda__events">
                <div
                  v-for="event in day.events"
                  :key="event.uid"
                  class="week-agenda__event"
                  role="button"
                  tabindex="0"
                  :aria-label="eventAriaLabel(event)"
                  @click="goToDetail(event.notice.id)"
                  @keydown.enter.prevent="goToDetail(event.notice.id)"
                  @keydown.space.prevent="goToDetail(event.notice.id)"
                >
                  <v-icon size="14" :color="event.color">
                    {{ event.type === 'deadline' ? '$clockAlert' : '$bullhornOutline' }}
                  </v-icon>
                  <span class="week-agenda__event-title">{{ event.name }}</span>
                  <v-chip
                    size="x-small"
                    :color="event.type === 'deadline' ? 'warning' : 'primary'"
                    variant="tonal"
                  >
                    {{ event.type === 'deadline' ? '截止' : '发布' }}
                  </v-chip>
                </div>
              </div>
              <div v-else class="week-agenda__empty">暂无通知</div>
            </div>
          </div>
        </template>
      </div>

      <!-- 图例 -->
      <div class="d-flex justify-center ga-3 pa-3">
        <v-chip size="small" variant="tonal" color="primary">
          <template #prepend>
            <v-icon size="12" start>$circle</v-icon>
          </template>
          发布通知
        </v-chip>
        <v-chip size="small" variant="tonal" color="error">
          <template #prepend>
            <v-icon size="12" start>$circle</v-icon>
          </template>
          紧急截止
        </v-chip>
        <v-chip size="small" variant="tonal" color="warning">
          <template #prepend>
            <v-icon size="12" start>$circle</v-icon>
          </template>
          即将截止
        </v-chip>
      </div>

      <!-- 选中日期的通知面板 -->
      <v-progress-linear v-if="dayLoading" indeterminate aria-label="加载当日通知" />
      <AppBanner v-if="dayError" role="alert" type="warning" class="ma-3">
        {{ dayError }}
        <template #append><v-btn variant="text" @click="loadSelectedDay">重试</v-btn></template>
      </AppBanner>
      <AppBanner v-if="dayPages?.warning" role="status" type="warning" class="ma-3">{{
        dayPages.warning
      }}</AppBanner>
      <v-expand-transition>
        <div v-if="selectedDate && selectedEvents.length > 0" class="selected-panel">
          <div class="selected-header">
            <span class="selected-label">{{ selectedDateLabel }}</span>
            <v-chip size="small" color="primary" variant="tonal">
              {{ selectedNoticeCount }} 条通知 · {{ selectedDeadlineCount }} 项截止
            </v-chip>
          </div>
          <v-list density="compact" class="selected-list">
            <v-list-item
              v-for="event in selectedEvents"
              :key="event.uid"
              @click="goToDetail(event.notice.id)"
              rounded="lg"
              class="selected-item"
            >
              <template #prepend>
                <div class="source-bar" :style="{ background: getSourceColor(event.source) }" />
              </template>
              <v-list-item-title class="text-body-medium font-weight-medium text-wrap">
                {{ event.name }}
              </v-list-item-title>
              <v-list-item-subtitle class="d-flex align-center ga-2 mt-1">
                <span>{{ event.source }}</span>
                <v-chip
                  v-if="event.point"
                  size="x-small"
                  :color="isUrgent(event.start, 3, today) ? 'error' : 'default'"
                  variant="flat"
                  density="compact"
                >
                  {{ formatRemaining(event.start, today) }}
                </v-chip>
              </v-list-item-subtitle>
              <template #append>
                <v-icon size="small" color="grey">$chevronRight</v-icon>
              </template>
            </v-list-item>
          </v-list>
        </div>
      </v-expand-transition>

      <v-btn
        v-if="dayPages?.nextCursor && !dayError"
        class="mx-3"
        :loading="dayLoading"
        :disabled="dayLoading"
        @click="loadSelectedDay"
        >加载更多当日通知（{{ dayPages.items.length }}/{{ dayPages.total }}）</v-btn
      >

      <!-- 选中日期无通知 -->
      <v-expand-transition>
        <v-card
          v-if="selectedDate && !loading && !dayLoading && !dayError && selectedEvents.length === 0"
          flat
          class="mx-3 mt-2 text-center pa-4 bg-transparent"
        >
          <v-icon size="32" color="grey">$calendarCheck</v-icon>
          <v-card-subtitle>{{ selectedDateLabel }} 暂无通知</v-card-subtitle>
        </v-card>
      </v-expand-transition>
    </template>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .calendar-page {
    min-height: 100vh;
    background: rgb(var(--v-theme-background));
    padding-bottom: 24px;
  }

  .calendar-wrapper {
    margin: 0 12px;
    border-radius: 8px;
    overflow: hidden;
    background: rgb(var(--v-theme-surface));
  }

  /* ---- 自研月网格 ---- */
  .month-grid {
    display: block;
    user-select: none;
  }

  .month-grid__head,
  .month-grid__row {
    display: grid;
    grid-template-columns: repeat(7, minmax(0, 1fr));
  }

  .month-grid__head {
    background: rgba(var(--v-theme-primary), 0.04);
    border-bottom: 1px solid rgb(var(--v-theme-surface-variant));
  }

  .month-grid__weekday {
    font-size: 12px;
    font-weight: 600;
    color: rgb(var(--v-theme-on-surface-variant));
    padding: 8px 0;
    text-align: center;
  }

  .month-grid__cell {
    min-height: 84px;
    border-right: 1px solid rgb(var(--v-theme-surface-variant));
    border-bottom: 1px solid rgb(var(--v-theme-surface-variant));
    padding: 2px;
    cursor: pointer;
    outline: none;
    overflow: hidden;
    display: flex;
    flex-direction: column;
  }

  .month-grid__cell:nth-child(7n) {
    border-right: none;
  }

  .month-grid__cell--outside {
    background: rgba(var(--v-theme-surface-variant), 0.45);
  }

  .month-grid__cell--selected {
    background: rgba(var(--v-theme-primary), 0.1);
    box-shadow: inset 0 0 0 2px rgb(var(--v-theme-primary));
  }

  .month-grid__cell:focus-visible {
    box-shadow: inset 0 0 0 2px rgb(var(--v-theme-primary));
  }

  .month-grid__date {
    width: 24px;
    height: 24px;
    margin: 2px 0 2px 2px;
    font-size: 13px;
    font-weight: 600;
    color: rgb(var(--v-theme-on-surface));
    display: flex;
    align-items: center;
    justify-content: center;
  }

  .month-grid__cell--today .month-grid__date {
    background: rgb(var(--v-theme-primary));
    color: rgb(var(--v-theme-on-primary));
    border-radius: 50%;
  }

  .month-grid__cell--outside .month-grid__date {
    color: rgb(var(--v-theme-on-surface));
    opacity: 1;
    background: transparent;
  }

  .month-grid__events {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-height: 0;
    overflow: hidden;
  }

  .month-grid__more {
    border: none;
    background: transparent;
    color: rgb(var(--v-theme-on-surface-variant));
    font-size: 11px;
    font-weight: 600;
    text-align: left;
    padding: 0 4px;
    cursor: pointer;
    font-family: inherit;
    text-decoration: underline;
    text-underline-offset: 2px;
  }

  /* ---- 事件条 ---- */
  .event-chip {
    display: flex;
    align-items: center;
    width: 100%;
    border: 0;
    font-family: inherit;
    padding: 1px 6px;
    border-radius: 4px;
    font-size: 11px;
    cursor: pointer;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    margin-bottom: 1px;
    line-height: 1.5;
    transition: opacity 0.15s;
  }

  .event-chip:hover {
    opacity: 0.85;
  }

  .event-chip--deadline {
    font-weight: 600;
  }

  .event-text {
    overflow: hidden;
    text-overflow: ellipsis;
  }

  /* ---- 头部导航 ---- */
  .calendar-header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    padding: 12px 16px;
    background: rgb(var(--v-theme-surface));
  }

  .calendar-header__center {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }

  .header-title {
    margin: 0;
    font-size: 17px;
    font-weight: 600;
    min-width: 120px;
    text-align: center;
  }

  .mobile-agenda {
    display: block;
  }

  /* ---- 周视图：桌面 7 列 ---- */
  .week-grid__row {
    display: grid;
    grid-template-columns: repeat(7, minmax(0, 1fr));
  }

  .week-grid__day {
    min-height: 320px;
    border-right: 1px solid rgb(var(--v-theme-surface-variant));
    border-bottom: 1px solid rgb(var(--v-theme-surface-variant));
    padding: 4px;
    cursor: pointer;
    outline: none;
    display: flex;
    flex-direction: column;
    overflow: hidden;
  }

  .week-grid__day:nth-child(7n) {
    border-right: none;
  }

  .week-grid__day--selected {
    background: rgba(var(--v-theme-primary), 0.1);
    box-shadow: inset 0 0 0 2px rgb(var(--v-theme-primary));
  }

  .week-grid__day:focus-visible {
    box-shadow: inset 0 0 0 2px rgb(var(--v-theme-primary));
  }

  .week-grid__date {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 4px 6px;
    border-bottom: 1px solid rgb(var(--v-theme-surface-variant));
    margin-bottom: 4px;
  }

  .week-grid__weekday {
    font-size: 11px;
    font-weight: 600;
    color: rgb(var(--v-theme-on-surface-variant));
  }

  .week-grid__daynum {
    width: 24px;
    height: 24px;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 13px;
    font-weight: 600;
    color: rgb(var(--v-theme-on-surface));
    border-radius: 50%;
  }

  .week-grid__daynum--today {
    background: rgb(var(--v-theme-primary));
    color: rgb(var(--v-theme-on-primary));
  }

  .week-grid__events {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-height: 0;
    overflow: hidden;
  }

  .week-grid__empty {
    color: rgb(var(--v-theme-on-surface-variant));
    font-size: 12px;
    text-align: center;
    padding: 8px 0;
  }

  /* ---- 周视图：移动端按天分组列表 ---- */
  .week-agenda {
    display: block;
  }

  .week-agenda__day {
    border-bottom: 1px solid rgb(var(--v-theme-surface-variant));
    padding: 8px 12px;
  }

  .week-agenda__header {
    display: flex;
    align-items: center;
    gap: 8px;
    cursor: pointer;
    padding: 4px 0;
  }

  .week-agenda__header--today .week-agenda__date {
    color: rgb(var(--v-theme-primary-darken-1));
    font-weight: 700;
  }

  .week-agenda__weekday {
    width: 20px;
    font-size: 12px;
    font-weight: 600;
    color: rgb(var(--v-theme-on-surface-variant));
  }

  .week-agenda__date {
    font-size: 13px;
    color: rgb(var(--v-theme-on-surface));
  }

  .week-agenda__events {
    display: flex;
    flex-direction: column;
    gap: 6px;
    margin-top: 6px;
  }

  .week-agenda__event {
    display: flex;
    align-items: center;
    gap: 8px;
    cursor: pointer;
    padding: 6px 8px;
    border-radius: 8px;
    background: rgba(var(--v-theme-surface-variant), 0.4);
  }

  .week-agenda__event-title {
    flex: 1;
    min-width: 0;
    font-size: 13px;
    color: rgb(var(--v-theme-on-surface));
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .week-agenda__empty {
    color: rgb(var(--v-theme-on-surface-variant));
    font-size: 12px;
    padding: 6px 8px;
  }

  .mobile-agenda-empty {
    min-height: 160px;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 8px;
    color: rgb(var(--v-theme-on-surface-variant));
    font-size: 14px;
  }

  /* ---- 选中日期面板 ---- */
  .selected-panel {
    margin: 8px 12px 0;
    padding: 12px;
    background: rgb(var(--v-theme-surface));
    border-radius: 8px;
    box-shadow: 0 1px 4px rgba(0, 0, 0, 0.08);
  }

  .selected-header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin-bottom: 8px;
    padding: 0 4px;
  }

  .selected-label {
    font-size: 14px;
    font-weight: 600;
  }

  .selected-list {
    background: transparent;
  }

  .selected-item {
    margin-bottom: 2px;
  }

  .source-bar {
    width: 3px;
    height: 28px;
    border-radius: 2px;
    margin-right: 8px;
    flex-shrink: 0;
  }

  /* ---- 移动端适配 ---- */
  @media (max-width: 600px) {
    .calendar-wrapper {
      margin: 0 8px;
    }

    .calendar-header {
      justify-content: space-between;
      padding: 10px 8px;
    }

    .selected-panel {
      margin-inline: 8px;
    }
  }
}
</style>
