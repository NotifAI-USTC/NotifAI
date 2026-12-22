<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, reactive, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import { useAgenda } from '../composables/useAgenda'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { actionable, fetchSchedule } from '../schedule/api'
import { features } from '../schedule/features'
import { useCalendarSessions, useCalendarToday } from '../schedule/useCalendarSessions'
import {
  calendarEventsFor,
  calendarExport,
  eventLabel,
  eventLocation,
  eventSlot,
  layerLabels,
  type CalendarEvent,
  type Layers,
} from '../schedule/calendar'
import { useUserSettingsStore } from '../stores/userSettings'
import {
  ApiConfigurationError,
  fetchCalendarNotices,
  type FetchCalendarParams,
} from '../utils/request'
import {
  formatLocalDate,
  formatPublishDate,
  getIsoWeek,
  parseLocalDate,
  shiftLocalDays,
  shiftLocalMonth,
} from '../utils/date'
import { deadlinePoints } from '../utils/deadlines'
import { lateReminder } from '../utils/agenda'
import type { CalendarItem, CalendarListResponse } from '../types/notice'
import { useWindowSize } from '../composables/useWindowSize'
import { buildMonthIcs, downloadIcs } from '../utils/ics'
import AppBanner from '../components/AppBanner.vue'

const router = useRouter()
const { isMobile } = useWindowSize()
const filtersOpen = ref<boolean>()
const showFilters = computed(() => filtersOpen.value ?? !isMobile.value)
const PAGE_SIZE = 500
const settings = useUserSettingsStore()
const agenda = useAgenda()
const preferences = useCampusPreferences()
const defaults: Layers = {
  event: features.calendar && features.events,
  deadline: true,
  personal: features.calendar,
  publish: !features.calendar,
}
const layers = reactive({ ...defaults })
const deadlineOnly = computed(
  () => layers.deadline && !layers.publish && !layers.event && !layers.personal,
)
const subscribedOnly = ref(features.calendar && settings.subscriptionMode === 'custom')
const role = ref('')
const filters = computed<FetchCalendarParams>(() => ({
  ...(!layers.publish && { deadlineOnly: true }),
  ...(subscribedOnly.value &&
    settings.subscriptionMode === 'custom' && {
      sources: [...settings.effectiveSubscribedDepts],
    }),
}))
const filterKey = computed(() =>
  layers.publish || layers.deadline ? JSON.stringify(filters.value) : 'no-notices',
)
const visibleLayers = (Object.keys(layerLabels) as (keyof Layers)[]).filter(
  (name) => name !== 'event' || defaults.event,
)
const selectedLayers = computed(() =>
  visibleLayers
    .filter((name) => layers[name])
    .map((name) => layerLabels[name])
    .join('、'),
)
const roles = computed(() => {
  const values = new Set<string>()
  if (role.value) values.add(role.value)
  for (const notice of notices.value) {
    for (const point of deadlinePoints(notice)) values.add(point.audience || '对象未注明')
  }
  const options = [...values].sort((a, b) => a.localeCompare(b, 'zh-CN'))
  return [{ title: '全部角色', value: '' }, ...options.map((value) => ({ title: value, value }))]
})
function toggleDeadlines() {
  Object.assign(
    layers,
    deadlineOnly.value
      ? defaults
      : { deadline: true, event: false, personal: false, publish: false },
  )
}

interface CalendarCell {
  dateStr: string
  dayNumber: number
  weekday: string
  inMonth: boolean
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
const todayStr = useCalendarToday()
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
const activityRange = computed(() =>
  layers.event ||
  (defaults.event &&
    layers.personal &&
    agenda.snapshot.tasks.some(
      (task) => task.actionKind === 'event' && !task.hidden && !task.completedAt,
    ))
    ? visibleRange.value
    : null,
)
const {
  sessions,
  loading: eventsLoading,
  error: eventsError,
  retry: retryEvents,
} = useCalendarSessions(activityRange)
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
    (deadlineInRange || (layers.publish && publishInRange)) &&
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
  if (selectedDate.value) calendarDate.value = selectedDate.value
  viewMode.value = mode
}

const loadedVisibleRange = computed(() => lastLoadedRange.value?.key === visibleRangeKey.value)
function rangeEvents(items: CalendarItem[], start: string, end: string) {
  return calendarEventsFor({
    start,
    end,
    notices: items,
    sessions: sessions.value,
    tasks: agenda.snapshot.tasks,
    layers,
    role: role.value,
    sources: filters.value.sources,
    starred: preferences.starredSources.value,
    blocked: settings.blacklistKeywords,
  })
}
const calendarEvents = computed(() => {
  const range = visibleRange.value
  return range
    ? rangeEvents(loadedVisibleRange.value ? notices.value : [], range.start, range.end)
    : []
})

const canExport = computed(
  () =>
    !loading.value &&
    !(loadError.value && loadedVisibleRange.value) &&
    !eventsLoading.value &&
    !paging.value &&
    !exporting.value &&
    (calendarEvents.value.length > 0 ||
      (loadedVisibleRange.value && !!lastLoadedRange.value?.nextCursor)),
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
const panelDay = computed(
  () => selectedDate.value || (viewMode.value === 'month' ? calendarDate.value : ''),
)
function dayTimeline(date: string, events: CalendarEvent[]) {
  return {
    date,
    notices: new Set(events.filter((e) => e.notice).map((e) => e.noticeId)).size,
    deadlines: events.filter((e) => e.type === 'deadline').length,
    groups: [
      { title: '按时段', items: events.filter((e) => e.time) },
      { title: '具体时段待定', items: events.filter((e) => !e.time && e.type === 'event') },
      { title: '仅注明日期', items: events.filter((e) => !e.time && e.type !== 'event') },
    ].filter((group) => group.items.length),
  }
}
const timeline = computed(() => {
  const day = panelDay.value
  if (!day) return [...eventsByDate.value].map(([date, events]) => dayTimeline(date, events))
  const events =
    dayPages.value && visibleRange.value
      ? rangeEvents(dayPages.value.items, visibleRange.value.start, visibleRange.value.end).filter(
          (event) => event.start === day,
        )
      : (eventsByDate.value.get(day) ?? [])
  return [dayTimeline(day, events)]
})
const panel = ref<HTMLElement>()
function handleDayClick(dateStr: string): void {
  if (
    visibleRange.value &&
    (dateStr < visibleRange.value.start || dateStr > visibleRange.value.end)
  ) {
    calendarDate.value = dateStr
  }
  selectedDate.value = dateStr
  focusDay.value = dateStr
  void nextTick(() => panel.value?.focus())
}

/** 42 格（6 周）月网格，周一开头，覆盖所有月份布局。 */
const monthGrid = computed<CalendarCell[][]>(() => {
  const range = visibleRange.value
  if (!range) return []
  const first = parseLocalDate(range.start)
  if (!first) return []

  if (viewMode.value === 'week') {
    return [
      WEEKDAY_LABELS.map((weekday, i) => {
        const dateStr = shiftLocalDays(range.start, i)!
        return {
          dateStr,
          dayNumber: Number(dateStr.slice(-2)),
          weekday,
          inMonth: true,
          isToday: dateStr === todayStr.value,
          isSelected: dateStr === panelDay.value,
          events: eventsByDate.value.get(dateStr) ?? [],
        }
      }),
    ]
  }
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
      weekday: WEEKDAY_LABELS[index % 7],
      inMonth: date.getMonth() === month && date.getFullYear() === year,
      isToday: dateStr === todayStr.value,
      isSelected: dateStr === panelDay.value,
      events: eventsByDate.value.get(dateStr) ?? [],
    })
  }

  const weeks: CalendarCell[][] = []
  for (let index = 0; index < 42; index += 7) {
    weeks.push(cells.slice(index, index + 7))
  }
  return weeks
})

const focusDay = ref('')
watch(
  visibleRangeKey,
  () => {
    focusDay.value = calendarDate.value
  },
  { immediate: true },
)
const gridClass = computed(() => (viewMode.value === 'month' ? 'month-grid' : 'week-grid'))
const cellClass = computed(() =>
  viewMode.value === 'month' ? 'month-grid__cell' : 'week-grid__day',
)
const listClass = computed(() => (viewMode.value === 'month' ? 'mobile-agenda' : 'week-agenda'))
const mobileDays = computed(() =>
  monthGrid.value
    .flat()
    .filter(
      (d) =>
        d.inMonth &&
        (viewMode.value === 'week' ||
          d.isSelected ||
          d.isToday ||
          d.events.length ||
          lastLoadedRange.value?.nextCursor),
    ),
)

function hasImportantTask(day: CalendarCell) {
  return day.events.some((event) => event.task?.important)
}
function dayAriaLabel(day: CalendarCell): string {
  const priority = hasImportantTask(day) ? '，含重要事项' : ''
  return `${formatPublishDate(day.dateStr)}，周${day.weekday}，${day.events.length} 项日程${priority}`
}
const calendarHeading = ref<HTMLElement>()
function moveFocus(e: KeyboardEvent) {
  if (e.altKey || e.metaKey || e.ctrlKey || e.shiftKey || !(e.target instanceof HTMLElement)) return
  const day = e.target.dataset.date
  if (!day) return
  const offset = (
    { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 } as Record<string, number>
  )[e.key]
  if (!offset) return
  const target = (e.currentTarget as HTMLElement).querySelector<HTMLElement>(
    `[data-date="${shiftLocalDays(day, offset)}"]`,
  )
  if (!target) return
  e.preventDefault()
  target.focus()
}
function goToToday() {
  calendarDate.value = todayStr.value
  handleDayClick(todayStr.value)
}
function goToTask(id: string) {
  void router.push({ path: '/agenda', query: { task: id } })
}
function openEvent(event: CalendarEvent) {
  if (!event.noticeId || (!event.session && !event.notice)) {
    if (event.task) goToTask(event.task.id)
    return
  }
  const session = event.session?.id ?? event.point?.sessionId
  const action = event.action?.id ?? event.point?.occurrenceId
  void router.push({
    name: 'Detail',
    params: { id: event.noticeId },
    ...(session && { query: { session, action } }),
  })
}
const adding = ref('')
const addError = ref('')
let addController: AbortController | null = null
watch([visibleRangeKey, panelDay, () => agenda.scope, layers, role], () => {
  addController?.abort()
  adding.value = addError.value = ''
})
async function addEvent(event: CalendarEvent) {
  if (!event.noticeId || adding.value) return
  adding.value = event.uid
  addError.value = ''
  const controller = new AbortController()
  addController = controller
  try {
    // 轻量日历不含证据，点击时回查场次，防止改期后仍导入旧日期或误加同文的另一项。
    const list = await fetchSchedule(event.noticeId, controller.signal)
    if (controller.signal.aborted) return
    const id = event.action?.id ?? event.point?.occurrenceId
    const session = list.find((s) => s.actions.some((a) => a.id === id))
    const action = session?.actions.find((a) => a.id === id)
    if (
      session?.status !== 'active' ||
      !action ||
      !actionable(action) ||
      action.date !== event.start ||
      action.time !== event.time
    ) {
      addError.value = '日期或场次有变，未加入。请打开详情核对最新依据。'
      return
    }
    const task = agenda.addAction(session, action)
    if (task) goToTask(task)
    else addError.value = agenda.error || '未能保存到本机，请检查待办设置。'
  } catch {
    if (!controller.signal.aborted) addError.value = '无法核对场次，请检查网络后重试。'
  } finally {
    if (controller === addController) adding.value = ''
  }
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
  const key = visibleRangeKey.value
  const scope = agenda.scope
  if (!canExport.value || !visibleRange.value) return
  exporting.value = true
  pagingError.value = ''
  try {
    if (loadedVisibleRange.value && loaded?.nextCursor) await loadMore(true)
    if (
      key !== visibleRangeKey.value ||
      loaded !== lastLoadedRange.value ||
      scope !== agenda.scope ||
      (loadedVisibleRange.value && loaded?.nextCursor) ||
      pagingError.value ||
      eventsLoading.value
    )
      return
    const events = calendarEvents.value.map(calendarExport)
    if (events.length)
      downloadIcs(`notifai-calendar-${visibleRange.value.start}.ics`, buildMonthIcs(events))
    else pagingError.value = '当前筛选没有可导出的日程。'
  } catch {
    pagingError.value = '无法导出日历，请检查浏览器下载权限后重试。'
  } finally {
    if (key === visibleRangeKey.value) exporting.value = false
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
  const status = event.cancelled ? '已取消 · ' : event.conflict ? '时间冲突 · ' : ''
  const slot = event.type === 'event' ? `${eventSlot(event)} · ` : ''
  const priority = event.task?.important ? '重要 · ' : ''
  return `${formatPublishDate(event.start)}${eventLabel(event)}：${priority}${status}${slot}${event.name}`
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
      params.sources?.length === 0 || (!layers.deadline && !layers.publish)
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
    if (
      selectedDate.value &&
      visibleRange.value &&
      (selectedDate.value < visibleRange.value.start || selectedDate.value > visibleRange.value.end)
    )
      selectedDate.value = null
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
  addController?.abort()
  loadController?.abort()
  dayController?.abort()
  loadController = null
})
</script>

<template>
  <div class="calendar-page">
    <header class="page-heading">
      <v-app-bar-title class="calendar-title">
        <h1 class="calendar-bar-title">通知日历</h1>
      </v-app-bar-title>
      <span v-if="!loading && !eventsLoading && !loadError && !eventsError" class="range-count">
        已加载 {{ calendarEvents.length }} 项日程
      </span>
      <v-btn color="primary" variant="flat" prepend-icon="$calendarToday" @click="goToToday">
        回到今天
      </v-btn>
    </header>
    <AppBanner v-if="layers.personal && agenda.error" role="alert" type="warning" class="ma-3">
      {{ agenda.error
      }}<template #append><v-btn variant="text" @click="agenda.reload">重新读取</v-btn></template>
    </AppBanner>
    <AppBanner v-if="eventsError" role="alert" type="warning" class="ma-3">
      {{ eventsError
      }}<template #append><v-btn variant="text" @click="retryEvents">重试活动</v-btn></template>
    </AppBanner>
    <v-progress-linear v-if="eventsLoading" indeterminate aria-label="加载活动" />
    <v-progress-linear v-if="loading" indeterminate color="primary" aria-label="加载日历通知" />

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
      class="d-flex ga-2 align-center flex-wrap px-3 py-2"
    >
      <span role="status">已加载 {{ notices.length }} / {{ lastLoadedRange.total }} 条通知。</span>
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
      tag="section"
      variant="flat"
      class="calendar-wrapper"
      :aria-busy="loading || eventsLoading"
    >
      <header class="calendar-header">
        <div class="range-nav">
          <v-btn
            icon="$chevronLeft"
            variant="text"
            :aria-label="viewMode === 'week' ? '上一周' : '上一个月'"
            :title="viewMode === 'week' ? '上一周' : '上一个月'"
            @click="navigate(-1)"
          />
          <h2 ref="calendarHeading" tabindex="-1" class="header-title" aria-live="polite">
            {{ visibleLabel }}
          </h2>
          <v-btn
            icon="$chevronRight"
            variant="text"
            :aria-label="viewMode === 'week' ? '下一周' : '下一个月'"
            :title="viewMode === 'week' ? '下一周' : '下一个月'"
            @click="navigate(1)"
          />
        </div>
        <div class="view-tools">
          <v-btn-toggle
            :model-value="viewMode"
            mandatory
            rounded="lg"
            variant="text"
            color="primary-darken-1"
            role="group"
            aria-label="日历视图切换"
            @update:model-value="switchView($event as 'month' | 'week')"
          >
            <v-btn value="month" :aria-pressed="viewMode === 'month'">月</v-btn>
            <v-btn value="week" :aria-pressed="viewMode === 'week'">周</v-btn>
          </v-btn-toggle>
          <v-btn
            prepend-icon="$filterVariant"
            :variant="showFilters ? 'tonal' : 'text'"
            :aria-expanded="showFilters"
            aria-controls="calendar-filters"
            @click="filtersOpen = !showFilters"
          >
            {{ showFilters ? '收起筛选' : '筛选' }}
          </v-btn>
        </div>
      </header>
      <v-expand-transition>
        <div v-show="showFilters" role="search" id="calendar-filters" aria-label="日历筛选">
          <div v-if="features.calendar" class="layer-options" role="group" aria-label="日历图层">
            <v-btn
              v-for="name in visibleLayers"
              :key="name"
              :aria-pressed="layers[name]"
              :class="name"
              variant="text"
              rounded="lg"
              @click="layers[name] = !layers[name]"
            >
              <span class="layer-mark" aria-hidden="true">
                <v-icon v-if="layers[name]" icon="$check" size="14" />
              </span>
              {{ layerLabels[name] }}
            </v-btn>
          </div>
          <div class="filter-options">
            <v-btn
              :aria-pressed="deadlineOnly"
              :prepend-icon="deadlineOnly ? '$check' : undefined"
              :variant="deadlineOnly ? 'tonal' : 'text'"
              :color="deadlineOnly ? 'primary-darken-1' : undefined"
              @click="toggleDeadlines"
              >仅看截止</v-btn
            >
            <v-btn
              :aria-pressed="subscribedOnly"
              :prepend-icon="subscribedOnly ? '$check' : undefined"
              :variant="subscribedOnly ? 'tonal' : 'text'"
              :color="subscribedOnly ? 'primary-darken-1' : undefined"
              @click="subscribedOnly = !subscribedOnly"
              >仅看订阅</v-btn
            >
            <v-select
              v-if="features.calendar && layers.deadline"
              v-model="role"
              class="role-filter"
              label="办理角色"
              :items="roles"
              variant="outlined"
              density="comfortable"
              hide-details
            />
          </div>
        </div>
      </v-expand-transition>
      <div class="calendar-context text-body-small text-on-surface-variant">
        <span v-if="filters.sources?.length === 0" role="status">当前没有可用的订阅来源</span>
        <span v-else>{{ filters.sources ? '已订阅来源' : '全校公开信息' }} · 北京时间</span>
        <span v-if="!selectedLayers" role="status">请选择至少一个日历图层。</span>
        <span v-else-if="!showFilters">
          {{ selectedLayers }}{{ layers.deadline && role ? ` · ${role}` : '' }}
        </span>
        <span v-else-if="layers.personal">公开筛选不影响我的安排</span>
      </div>
      <div
        v-if="!isMobile"
        :class="gridClass"
        role="grid"
        :aria-label="viewMode === 'month' ? '月份日历' : '周历'"
        @keydown="moveFocus"
      >
        <div class="grid-row grid-head" role="row">
          <div v-for="label in WEEKDAY_LABELS" :key="label" role="columnheader">周{{ label }}</div>
        </div>
        <div v-for="(week, i) in monthGrid" :key="i" class="grid-row" role="row">
          <div
            v-for="cell in week"
            :key="cell.dateStr"
            :class="[
              cellClass,
              'grid-day',
              {
                outside: !cell.inMonth,
                selected: cell.isSelected,
                [cellClass + '--today']: cell.isToday,
              },
            ]"
            role="gridcell"
            :aria-label="dayAriaLabel(cell)"
            :aria-selected="cell.isSelected"
            :aria-current="cell.isToday ? 'date' : undefined"
            :data-date="cell.dateStr"
            :tabindex="cell.dateStr === focusDay ? 0 : -1"
            @focus.self="focusDay = cell.dateStr"
            @click="handleDayClick(cell.dateStr)"
            @keydown.enter.self.prevent="handleDayClick(cell.dateStr)"
            @keydown.space.self.prevent
            @keyup.space.self.prevent="handleDayClick(cell.dateStr)"
          >
            <div class="day-label">
              <time :datetime="cell.dateStr" class="day-number">{{ cell.dayNumber }}</time>
              <v-icon
                v-if="hasImportantTask(cell)"
                icon="$star"
                color="primary"
                size="16"
                aria-hidden="true"
              />
              <small v-if="cell.events.length">{{ cell.events.length }} 项</small>
            </div>
            <button
              v-for="event in cell.events.slice(0, MAX_EVENTS_PER_CELL)"
              :key="event.uid"
              type="button"
              class="event-chip"
              :class="[event.type, { mine: event.task, important: event.task?.important }]"
              :aria-label="eventAriaLabel(event)"
              :title="`${eventLabel(event)} · ${event.name}`"
              :tabindex="cell.dateStr === focusDay ? 0 : -1"
              @click.stop="openEvent(event)"
            >
              <span v-if="event.cancelled">已取消 · </span
              ><span v-else-if="event.conflict">冲突 · </span
              ><span v-if="event.task">{{ event.task.important ? '重要' : '我的' }} · </span
              ><span v-if="event.type === 'event'">{{ event.time || '时段待定' }} · </span
              >{{ event.name }}
            </button>
            <small v-if="cell.events.length > MAX_EVENTS_PER_CELL" class="more-events">
              另有 {{ cell.events.length - MAX_EVENTS_PER_CELL }} 项
            </small>
          </div>
        </div>
      </div>
      <div v-else :class="listClass">
        <div v-for="day in mobileDays" :key="day.dateStr" class="week-agenda__day">
          <v-btn
            class="day-heading"
            :variant="day.isSelected ? 'tonal' : 'text'"
            :color="day.isSelected ? 'primary-darken-1' : undefined"
            :aria-current="day.isToday ? 'date' : undefined"
            :aria-label="`${dayAriaLabel(day)}${day.isToday ? '，今天' : ''}`"
            :aria-pressed="day.isSelected"
            append-icon="$chevronRight"
            rounded="0"
            block
            @click="handleDayClick(day.dateStr)"
          >
            <time :datetime="day.dateStr" class="mobile-date">
              <span>{{ Number(day.dateStr.slice(5, 7)) }}月</span>
              <span class="day-number">{{ day.dayNumber }}</span>
              <span>日 · 周{{ day.weekday }}{{ day.isToday ? ' · 今天' : '' }}</span>
            </time>
            <span class="text-body-small">{{ day.events.length }} 项</span>
          </v-btn>
          <v-list-item
            v-for="event in day.events.slice(0, MAX_EVENTS_PER_CELL)"
            :key="event.uid"
            tag="button"
            type="button"
            class="event-chip w-100 text-start py-2"
            :class="[event.type, { mine: event.task }]"
            :aria-label="eventAriaLabel(event)"
            @click="openEvent(event)"
          >
            <span class="d-block text-body-small text-on-surface-variant">
              <strong v-if="event.task?.important" class="text-primary">重要 · </strong>
              <strong v-if="event.cancelled" class="text-warning">已取消 · </strong>
              <strong v-else-if="event.conflict" class="text-warning">冲突 · </strong>
              {{ eventLabel(event) }}{{ event.type === 'event' ? ` · ${eventSlot(event)}` : '' }}
            </span>
            <span class="mobile-event-title">{{ event.name }}</span>
          </v-list-item>
          <v-btn
            v-if="day.events.length > MAX_EVENTS_PER_CELL"
            variant="text"
            block
            :aria-label="`查看${formatPublishDate(day.dateStr)}全部 ${day.events.length} 项日程`"
            @click="handleDayClick(day.dateStr)"
            >查看全部 {{ day.events.length }} 项日程</v-btn
          >
        </div>
      </div>
      <v-divider />
      <footer class="calendar-export">
        <div class="d-flex flex-wrap ga-2">
          <v-btn
            variant="tonal"
            prepend-icon="$fileDownload"
            :disabled="!canExport"
            :loading="exporting"
            :aria-label="viewMode === 'week' ? '导出当周日历' : '导出当月日历'"
            aria-describedby="calendar-export-note"
            @click="handleExportIcs"
            >导出 ICS</v-btn
          >
          <v-btn variant="text" prepend-icon="$rss" to="/user/feeds">日历订阅</v-btn>
        </div>
        <div class="text-body-small text-on-surface-variant">
          <p id="calendar-export-note">
            导出所选图层{{ layers.personal ? '（含我的安排）' : '' }}，不会自动更新。
          </p>
          <p v-if="layers.personal">我的安排保存在本设备，网页打开时检查提醒。</p>
        </div>
      </footer>
    </v-card>
    <v-card tag="section" variant="flat" class="selected-panel" :aria-busy="dayLoading">
      <header class="timeline-header">
        <h2 ref="panel" tabindex="-1" class="panel-title">
          <v-icon icon="$calendarClock" size="22" color="primary" aria-hidden="true" />
          {{ panelDay ? '当日时间轴' : '本周时间轴' }}
        </h2>
        <v-btn v-if="viewMode === 'week' && panelDay" variant="tonal" @click="selectedDate = null"
          >查看整周</v-btn
        >
        <v-btn v-if="isMobile" variant="text" @click="calendarHeading?.focus()">返回日历</v-btn>
      </header>
      <v-progress-linear v-if="dayLoading" indeterminate aria-label="加载当日通知" />
      <AppBanner v-if="dayError" role="alert" type="warning" class="ma-3">
        {{ dayError }}
        <template #append><v-btn variant="text" @click="loadSelectedDay">重试</v-btn></template>
      </AppBanner>
      <AppBanner v-if="dayPages?.warning" role="status" type="warning" class="ma-3">{{
        dayPages.warning
      }}</AppBanner>
      <AppBanner v-if="addError" role="alert" type="warning" class="ma-3">{{ addError }}</AppBanner>
      <p
        v-if="!timeline.length && !loading && !eventsLoading && !loadError && !eventsError"
        class="empty-day"
      >
        已加载的日程中没有符合条件的安排。
      </p>
      <div v-for="day in timeline" :key="day.date">
        <header class="timeline-date">
          <h3 class="text-title-medium">
            <time :datetime="day.date">{{ formatPublishDate(day.date) }}</time>
          </h3>
          <span v-if="day.notices" class="text-body-small text-on-surface-variant">
            {{ day.notices }} 条通知 · {{ day.deadlines }} 项截止
          </span>
        </header>
        <p
          class="empty-day"
          v-if="
            !day.groups.length &&
            !loading &&
            !eventsLoading &&
            !dayLoading &&
            !loadError &&
            !dayError &&
            !eventsError
          "
        >
          已加载的日程中没有当天的安排。
        </p>
        <div v-for="group in day.groups" :key="group.title" class="timeline-group">
          <h4 class="text-label-large text-on-surface-variant">{{ group.title }}</h4>
          <ol class="timeline" role="list">
            <li
              v-for="event in group.items"
              :key="event.uid"
              class="timeline-item"
              :class="[event.type, { mine: event.task }]"
            >
              <div class="time-slot">
                <strong v-if="event.time"
                  >{{ eventSlot(event) }}{{ event.point?.before ? '前' : '' }}</strong
                >
                <span>{{ eventLabel(event) }}</span>
                <strong v-if="event.task?.important" class="text-primary">
                  <v-icon icon="$star" size="16" aria-hidden="true" /> 重要
                </strong>
              </div>
              <div class="entry">
                <p v-if="event.cancelled" class="text-warning font-weight-bold">已取消</p>
                <p v-else-if="event.conflict" class="text-warning font-weight-bold">
                  时间冲突 · 与其他活动时段重叠
                </p>
                <v-btn variant="text" class="entry-title px-0" @click="openEvent(event)">
                  {{ event.notice?.title ?? event.name }}
                </v-btn>
                <p>
                  {{
                    [event.source, event.point?.label, event.point?.audience]
                      .filter(Boolean)
                      .join(' · ')
                  }}
                </p>
                <p v-if="event.type === 'event'">
                  {{
                    event.session
                      ? eventLocation(event.session) || '地点待核对'
                      : event.task?.location || '地点待核对'
                  }}
                </p>
                <p v-if="event.action?.previousDate">
                  原定 {{ event.action.previousDate }} {{ event.action.previousTime }}，现为
                  {{ event.start }} {{ event.time }}
                </p>
                <p v-if="event.point?.before && !event.time">
                  {{ event.start }} 前，具体时刻未注明。
                </p>
                <p v-else-if="event.type === 'deadline' && !event.time">具体时刻未注明。</p>
                <p v-if="event.task" class="font-weight-medium">
                  我的安排{{ event.personalDate ? ' · 个人截止' : ''
                  }}{{ event.reminder ? ' · 个人提醒' : ''
                  }}{{ event.task.proposed ? ' · 时间有变，请核对' : '' }}
                </p>
                <p v-if="event.task?.proposed && event.task.deadlines.length">
                  原定
                  {{
                    event.task.deadlines.map((d) => `${d.date} ${d.time}`).join('、')
                  }}，请在个人安排中核对。
                </p>
                <p
                  v-if="
                    event.type === 'deadline' &&
                    event.milestone?.startDate &&
                    event.milestone.startDate !== event.start
                  "
                >
                  办理开始：{{ event.milestone.startDate }} {{ event.milestone.startTime }}
                </p>
                <p v-if="event.task && lateReminder(event.task)">
                  个人提醒不早于当前期限，请核对是否需要调整。
                </p>
                <div class="d-flex flex-wrap ga-2 mt-2">
                  <v-btn
                    v-if="event.task"
                    variant="tonal"
                    prepend-icon="$pencil"
                    @click="goToTask(event.task.id)"
                    >编辑个人安排</v-btn
                  >
                  <v-btn
                    v-else-if="
                      features.calendar &&
                      features.dates &&
                      !event.cancelled &&
                      (event.action || event.point?.occurrenceId)
                    "
                    variant="tonal"
                    color="primary-darken-1"
                    prepend-icon="$plus"
                    :disabled="!!adding"
                    :loading="adding === event.uid"
                    @click="addEvent(event)"
                    >{{ event.type === 'event' ? '加入日历' : '加入待办' }}</v-btn
                  >
                  <v-btn
                    v-if="event.session"
                    variant="text"
                    :to="{ path: '/user/feeds', query: { session: event.session.id } }"
                    >订阅此场</v-btn
                  >
                  <v-btn
                    v-if="event.notice || event.session"
                    variant="text"
                    @click="openEvent(event)"
                    >查看依据{{
                      event.session && event.session.sources.length > 1
                        ? `（${event.session.sources.length} 个来源）`
                        : ''
                    }}</v-btn
                  >
                </div>
              </div>
            </li>
          </ol>
        </div>
      </div>
      <div v-if="dayPages?.nextCursor && !dayError" class="pa-3">
        <v-btn
          block
          variant="tonal"
          :loading="dayLoading"
          :disabled="dayLoading"
          @click="loadSelectedDay"
          >加载更多当日通知（{{ dayPages.items.length }}/{{ dayPages.total }}）</v-btn
        >
      </div>
    </v-card>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .calendar-page {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    align-items: start;
    gap: 16px;
    max-width: var(--page-width);
    margin-inline: auto;
    padding: clamp(18px, 3vw, 32px) var(--page-gutter) 32px;
    overflow-wrap: anywhere;
    font-variant-numeric: tabular-nums;
    --calendar-pad: clamp(12px, 1.6vw, 20px);
  }
  .calendar-page > * {
    grid-column: 1 / -1;
    min-width: 0;
  }
  .page-heading,
  .calendar-header,
  .timeline-header,
  .timeline-date,
  .range-nav,
  .view-tools,
  #calendar-filters,
  .layer-options,
  .filter-options,
  .calendar-context,
  .calendar-export,
  .time-slot {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .page-heading,
  .calendar-header,
  .timeline-header,
  .calendar-context,
  .calendar-export,
  #calendar-filters {
    justify-content: space-between;
  }
  .page-heading .calendar-title {
    flex: 0 1 auto;
    margin: 0;
  }
  .calendar-bar-title {
    font-size: var(--page-heading);
    font-weight: 700;
    line-height: 1.35;
    white-space: normal;
  }
  .range-count {
    margin-inline: 8px auto;
    color: var(--muted-ink);
    font-size: 0.875rem;
  }
  .calendar-wrapper,
  .selected-panel {
    container-type: inline-size;
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
    overflow: hidden;
  }
  .calendar-page :deep(.v-btn:not(.v-btn--icon)) {
    min-height: 44px;
    height: auto;
    max-width: 100%;
    white-space: normal;
    padding-block: 8px;
  }
  .calendar-page :deep(.v-btn__content) {
    white-space: inherit;
    min-width: 0;
  }
  .calendar-page :deep(.v-btn--icon) {
    min-width: 44px;
    min-height: 44px;
  }
  .calendar-header,
  .timeline-header,
  .calendar-export {
    padding: 12px var(--calendar-pad);
  }
  .header-title,
  .panel-title {
    font-size: 1.1875rem;
    font-weight: 650;
    line-height: 1.4;
  }
  .header-title {
    text-wrap: balance;
    text-align: center;
  }
  .range-nav {
    flex-wrap: nowrap;
    justify-content: space-between;
    gap: 4px;
  }
  .view-tools :deep(.v-btn-toggle) {
    height: auto;
    background: rgb(var(--v-theme-background));
  }
  .view-tools :deep(.v-btn-toggle .v-btn) {
    min-width: 3.5rem;
    padding-inline: 8px;
  }
  .view-tools :deep([aria-pressed='true']) {
    background: var(--accent-wash);
    font-weight: 700;
  }
  #calendar-filters {
    padding: 0 var(--calendar-pad) 12px;
    gap: 4px 12px;
  }
  .layer-options,
  .filter-options {
    gap: 4px;
  }
  .layer-options :deep(.v-btn),
  .filter-options :deep(.v-btn),
  .entry :deep(.v-btn) {
    padding-inline: 10px;
  }
  .layer-mark {
    display: inline-grid;
    place-items: center;
    width: 17px;
    height: 17px;
    margin-inline-end: 7px;
    border: 1px solid currentColor;
    border-radius: 5px;
  }
  .layer-options [aria-pressed='true'] .layer-mark {
    background: var(--marker);
    color: rgb(var(--v-theme-surface));
    border-color: var(--marker);
  }
  .event {
    --marker: rgb(var(--v-theme-primary));
  }
  .deadline {
    --marker: rgb(var(--v-theme-warning));
  }
  .publish {
    --marker: rgb(var(--v-theme-on-surface-variant));
  }
  .personal,
  .mine {
    --marker: rgb(var(--v-theme-secondary));
  }
  .filter-options {
    flex: 1 1 21rem;
    justify-content: end;
  }
  .role-filter {
    flex: 1 1 10rem;
    max-width: 15rem;
    min-width: 0;
  }
  .calendar-context {
    padding: 0 var(--calendar-pad) 12px;
    gap: 4px 12px;
  }
  .grid-row {
    display: grid;
    grid-template-columns: repeat(7, minmax(0, 1fr));
    border-block-start: var(--panel-line);
  }
  .grid-head {
    padding-block: 9px;
    background: rgb(var(--v-theme-background));
    color: var(--muted-ink);
    font-size: 0.8125rem;
    font-weight: 600;
    text-align: center;
  }
  .grid-day {
    min-height: 5.25rem;
    padding: 6px;
    cursor: pointer;
  }
  .grid-day + .grid-day {
    border-inline-start: var(--panel-line);
  }
  .grid-day.outside {
    color: var(--muted-ink);
    background: rgba(var(--v-theme-on-surface), 0.025);
  }
  .grid-day.selected {
    background: var(--accent-wash);
    box-shadow: inset 0 0 0 2px rgb(var(--v-theme-primary));
  }
  .grid-day small {
    font-size: 0.75rem;
    color: var(--muted-ink);
  }
  .day-label,
  .mobile-date {
    display: flex;
    align-items: center;
    gap: 4px;
    flex-wrap: wrap;
  }
  .day-label small {
    margin-inline-start: auto;
  }
  .day-number {
    display: grid;
    place-content: center;
    min-width: 2rem;
    min-height: 2rem;
    font-size: 1.125rem;
    font-weight: 650;
  }
  .outside .day-number {
    font-size: 0.9375rem;
    font-weight: 400;
  }
  [aria-current='date'] .day-number {
    background: rgb(var(--v-theme-primary));
    color: rgb(var(--v-theme-on-primary));
    border-radius: 50%;
  }
  .grid-day .event-chip {
    display: block;
    position: relative;
    width: 100%;
    min-height: 28px;
    padding: 3px 3px 3px 10px;
    text-align: start;
    font-size: 0.8125rem;
    line-height: 1.5;
    border-radius: 4px;
    color: rgb(var(--v-theme-on-surface));
    white-space: nowrap;
    text-overflow: ellipsis;
    overflow: hidden;
    cursor: pointer;
  }
  .grid-day .event-chip::before {
    content: '';
    position: absolute;
    inset: 25% auto 25% 1px;
    width: 3px;
    border-radius: 2px;
    background: var(--marker);
  }
  .grid-day .event-chip.publish {
    color: var(--muted-ink);
  }
  .grid-day .event-chip.important {
    font-weight: 700;
    color: rgb(var(--v-theme-primary-darken-1));
  }
  .more-events {
    display: block;
    padding: 3px 6px;
  }
  .week-agenda__day {
    border-block-start: var(--panel-line);
    padding-block-end: 4px;
  }
  .day-heading {
    font-size: 0.9375rem;
    font-weight: 600;
    text-align: start;
    background: rgba(var(--v-theme-on-surface), 0.025);
  }
  .day-heading :deep(.v-btn__content) {
    display: flex;
    justify-content: space-between;
    flex-wrap: wrap;
    gap: 4px 8px;
    width: 100%;
  }
  .mobile-date {
    gap: 2px;
  }
  .week-agenda__day .event-chip {
    min-height: 44px;
    color: rgb(var(--v-theme-on-surface));
    white-space: normal;
    padding-inline: var(--calendar-pad);
  }
  .week-agenda__day .event-chip :deep(.v-list-item__content) {
    border-inline-start: 3px solid var(--marker);
    padding-inline-start: 12px;
  }
  .mobile-event-title {
    font-size: 0.9375rem;
    line-height: 1.55;
    font-weight: 550;
  }
  .grid-day:focus-visible,
  .calendar-page button:focus-visible {
    outline: 3px solid rgb(var(--v-theme-primary));
    outline-offset: -3px;
  }
  .calendar-page :is(button, a, [tabindex]) {
    scroll-margin-block: 96px;
  }
  .timeline-header {
    min-height: 68px;
  }
  .timeline-date {
    padding: 12px var(--calendar-pad);
    background: var(--accent-wash);
    color: rgb(var(--v-theme-primary-darken-1));
    gap: 4px 12px;
    justify-content: space-between;
  }
  .empty-day {
    padding: 28px var(--calendar-pad);
    font-size: 0.875rem;
    color: var(--muted-ink);
  }
  .timeline-group {
    padding: 16px var(--calendar-pad) 4px;
  }
  .timeline-group + .timeline-group,
  .timeline-item + .timeline-item {
    border-block-start: var(--panel-line);
  }
  .timeline {
    list-style: none;
    padding: 0;
  }
  .timeline-item {
    padding-block: 12px 16px;
  }
  .time-slot {
    color: var(--marker);
    font-size: 0.875rem;
    font-weight: 600;
  }
  .time-slot::before {
    content: '';
    width: 8px;
    height: 8px;
    border-radius: 50%;
    background: currentColor;
  }
  .time-slot strong {
    font-size: 1rem;
  }
  .entry-title {
    font-size: 1rem;
    line-height: 1.55;
    font-weight: 650;
    text-align: start;
    justify-content: start;
  }
  .entry-title :deep(.v-btn__content) {
    display: block;
    overflow-wrap: anywhere;
  }
  .entry p {
    color: var(--muted-ink);
    font-size: 0.875rem;
    line-height: 1.6;
    margin-block-start: 4px;
  }
  @media (hover: hover) {
    .grid-day:not(.selected):hover,
    .grid-day .event-chip:hover {
      background: rgba(var(--v-theme-primary), 0.08);
    }
    .entry-title:hover {
      text-decoration: underline;
    }
  }
  @media (any-pointer: coarse) {
    .grid-day .event-chip {
      min-height: 44px;
    }
  }
  @media (min-width: 960px) {
    .calendar-page {
      grid-template-columns: minmax(0, 1fr) minmax(19rem, 31%);
      gap: 20px;
    }
    .calendar-wrapper {
      grid-column: 1;
    }
    .selected-panel {
      grid-column: 2;
      position: sticky;
      top: 84px;
    }
  }
  @media (max-width: 520px) {
    .range-count {
      display: none;
    }
  }
  @container (max-width: 42rem) {
    .range-nav,
    .view-tools,
    .layer-options {
      width: 100%;
      justify-content: space-between;
    }
    .filter-options {
      justify-content: start;
    }
    .role-filter {
      max-width: none;
    }
  }
  @container (max-width: 30rem) {
    .layer-options {
      display: grid;
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
    .layer-options :deep(.v-btn) {
      justify-content: start;
    }
    .view-tools :deep(.v-btn-toggle .v-btn) {
      min-width: max(44px, 2rem);
    }
    .header-title {
      font-size: 1.0625rem;
    }
  }
}
</style>
