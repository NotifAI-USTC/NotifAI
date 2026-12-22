import { computed, onMounted, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import { comparePoints, deadlinePoints, deadlineUid } from '../utils/deadlines'
import { shiftLocalDays } from '../utils/date'
import { beijingDay } from '../schedule/api'
import { getAgendaChanges } from '../utils/agendaChanges'
import {
  activeDates,
  needsReview,
  noticeDates,
  reconcileMaterials,
  sameDates,
} from '../utils/agenda'
import { fetchNotices, fetchNoticesByIds } from '../utils/request'
import { useAgenda } from './useAgenda'

function localDay(timestamp?: string | null) {
  return timestamp ? beijingDay(new Date(timestamp)) : ''
}

/** Reconcile against current batch data, never against an intermediate historical event. */
export function useAgendaBrief() {
  const agenda = useAgenda()
  const settings = useUserSettingsStore()
  const today = ref(beijingDay())
  let dayTimer: number | undefined
  function syncDay() {
    today.value = beijingDay()
  }
  const loading = ref(false)
  const error = ref('')
  const more = ref(false)
  const recent = shallowRef<NoticeItem[]>([])
  const deadlines = shallowRef<NoticeItem[]>([])
  const linked = shallowRef<NoticeItem[]>([])
  const pendingChecks = shallowRef(new Set<string>())
  let controller: AbortController | undefined

  const active = computed(() =>
    agenda.snapshot.tasks.filter((task) => !task.hidden && !task.completedAt),
  )
  const due = computed(() =>
    active.value
      .flatMap((task) => {
        const end = shiftLocalDays(today.value, 1)!
        const rows = activeDates(task).flatMap((point, index) =>
          point.date <= end
            ? [
                {
                  task,
                  key: `${task.id}:due:${point.occurrenceId ?? index}`,
                  point,
                },
              ]
            : [],
        )
        if (!task.cancelled && task.personalDate && task.personalDate <= end)
          rows.push({
            task,
            key: `${task.id}:personal`,
            point: {
              date: task.personalDate,
              label: '个人截止',
              time: '',
              audience: '',
              evidence: '',
            },
          })
        return rows
      })
      .sort(
        (a, b) =>
          a.point.date.localeCompare(b.point.date) ||
          (a.point.time || '24:00').localeCompare(b.point.time || '24:00') ||
          a.key.localeCompare(b.key),
      ),
  )
  const changed = computed(() => active.value.filter(needsReview))
  // A light batch may carry a new revision but no extraction. Ask for a full
  // detail check rather than treating absent material data as an empty list.
  const materialChecks = computed(() => {
    const notices = new Map(linked.value.map((notice) => [notice.id, notice]))
    const pending = new Set<string>()
    for (const task of active.value) {
      if (!task.noticeId || (!task.materialBase && !task.materials.length)) continue
      const notice = notices.get(task.noticeId)
      if (!notice) continue
      if (
        (notice.revision != null &&
          task.materialRevision !== undefined &&
          notice.revision > task.materialRevision) ||
        (notice.analysisUpdatedAt &&
          task.materialAnalyzedAt &&
          Date.parse(notice.analysisUpdatedAt) > Date.parse(task.materialAnalyzedAt))
      )
        pending.add(task.id)
    }
    return pending
  })
  const followed = computed(() => {
    const notices = new Map<string, NoticeItem>()
    const exclusions = settings.blacklistKeywords.map((word) => word.toLocaleLowerCase())
    const tasks = new Set(
      agenda.snapshot.tasks.filter((task) => !task.actionId).map((task) => task.noticeId),
    )
    for (const list of [
      settings.noticeCache.values(),
      recent.value,
      deadlines.value,
      linked.value,
    ]) {
      for (const notice of list) {
        const id = notice.id
        if (tasks.has(id)) continue
        if (
          !settings.isStarred(notice.id) &&
          (!settings.isSubscribed(notice.source) ||
            (settings.categoryMode === 'custom' &&
              notice.categories.length > 0 &&
              !notice.categories.some((key) => settings.isCategorySubscribed(key))))
        )
          continue
        const searchable =
          `${notice.title} ${notice.source} ${notice.aiSummary}`.toLocaleLowerCase()
        if (!exclusions.some((word) => searchable.includes(word))) notices.set(id, notice)
      }
    }
    return [...notices.values()]
  })
  const news = computed(() =>
    followed.value.filter((n) =>
      n.firstSeen ? localDay(n.firstSeen) === today.value : n.publishDate === today.value,
    ),
  )
  const upcoming = computed(() => {
    const end = shiftLocalDays(today.value, 1)!
    const actions = new Set(agenda.snapshot.tasks.map((task) => task.actionId))
    return followed.value
      .flatMap((notice) =>
        deadlinePoints(notice)
          .filter(
            (point) =>
              point.occurrenceId &&
              !actions.has(point.occurrenceId) &&
              point.date >= today.value &&
              point.date <= end,
          )
          .map((point) => ({
            id: notice.id,
            title: notice.title,
            point,
            key: deadlineUid(notice.id, point.occurrenceId),
          })),
      )
      .sort((a, b) => comparePoints(a.point, b.point) || a.id.localeCompare(b.id))
  })
  const updates = computed(() => {
    const stored = agenda.snapshot.updates
    const ids = new Set(stored?.day === today.value ? stored.ids : [])
    for (const notice of [...followed.value, ...linked.value]) {
      if (
        localDay(notice.firstSeen) !== today.value &&
        [notice.analysisUpdatedAt, notice.metadataUpdatedAt, notice.contentUpdatedAt].some(
          (time) => localDay(time) === today.value,
        )
      ) {
        ids.add(notice.id)
      }
    }
    const items = new Map<string, string>()
    for (const notice of followed.value) {
      const id = notice.id
      if (ids.has(id)) items.set(id, notice.title)
    }
    for (const task of active.value) {
      if (task.noticeId && (ids.has(task.noticeId) || needsReview(task)))
        items.set(task.noticeId, task.title)
    }
    return [...items].map(([id, title]) => ({ id, title }))
  })

  async function refresh() {
    controller?.abort()
    if (!agenda.ready) return
    const owner = agenda.scope
    const day = today.value
    const ctrl = new AbortController()
    controller = ctrl
    const { signal } = ctrl
    loading.value = true
    const warnings: string[] = []
    const previous = agenda.snapshot.updates
    const updatesToday = new Set(previous?.day === day ? previous.ids : [])
    const related = new Set(active.value.flatMap((task) => (task.noticeId ? [task.noticeId] : [])))
    const ids = new Set(related)
    for (const id of settings.starredIds.slice(-100)) ids.add(id)
    let cursor = agenda.snapshot.cursor
    const latest = new Map<string, NoticeItem>()
    const unverified = new Set<string>()
    const sourceFilters =
      settings.subscriptionMode === 'custom' ? { sources: settings.effectiveSubscribedDepts } : {}
    const filters = {
      ...sourceFilters,
      light: true,
      pageSize: 100,
      includeTotal: false,
      includeUnanalyzed: true,
    }
    async function loadList(mode: 'news' | 'deadlines') {
      try {
        if (sourceFilters.sources?.length === 0) return
        const result = await fetchNotices(
          mode === 'news'
            ? { ...filters, since: new Date(`${day}T00:00:00+08:00`).toISOString() }
            : {
                ...filters,
                sort: 'deadline',
                hasDeadline: true,
                rangeFrom: day,
                rangeTo: shiftLocalDays(day, 1)!,
              },
          signal,
        )
        if (signal.aborted) return
        const target = mode === 'news' ? recent : deadlines
        if (result.invalidItemCount) {
          warnings.push('部分简报记录解析失败')
          const merged = new Map(target.value.map((n) => [n.id, n]))
          for (const n of result.items) merged.set(n.id, n)
          target.value = [...merged.values()]
        } else target.value = result.items
      } catch {
        warnings.push(mode === 'news' ? '关注通知暂不可用' : '截止通知暂不可用')
      }
    }
    async function loadChanges() {
      try {
        // The first cursor can predate the user's tasks by years. Limit work per interaction;
        // batch all current tasks separately so even an unfinished scan finds changed dates.
        for (let page = 0; page < 5; page++) {
          const result = await getAgendaChanges(cursor, signal)
          if (signal.aborted) return
          for (const item of result.items) {
            if (item.kind !== 'created' && localDay(item.changedAt) === day)
              updatesToday.add(item.noticeId)
          }
          cursor = result.nextCursor
          more.value = result.hasMore
          if (!result.hasMore) break
        }
      } catch {
        warnings.push('通知变更流暂不可用')
      }
    }
    async function loadLinked(requested: string[]) {
      for (let start = 0; start < requested.length; start += 500) {
        const batch = requested.slice(start, start + 500)
        try {
          const result = await fetchNoticesByIds(batch, signal, { light: true })
          if (signal.aborted) return
          const missing = new Set(result.missing)
          const allowed = new Set(batch)
          for (const n of result.items)
            if (allowed.has(n.id) && !missing.has(n.id)) latest.set(n.id, n)
        } catch {
          if (signal.aborted) return
          warnings.push('关联通知加载失败')
        }
        for (const id of batch) if (!latest.has(id)) unverified.add(id)
      }
    }
    try {
      async function loadUpdates() {
        await loadChanges()
        if (signal.aborted) return
        const extra = [...updatesToday].slice(-100).filter((id) => !ids.has(id))
        for (const id of extra) ids.add(id)
        await loadLinked(extra)
      }
      await Promise.all([
        loadList('news'),
        loadList('deadlines'),
        loadLinked([...ids]),
        loadUpdates(),
        agenda.refreshActions(),
      ])
      if (signal.aborted || owner !== agenda.scope || day !== today.value || !agenda.ready) return
      const merged = new Map(linked.value.filter((n) => ids.has(n.id)).map((n) => [n.id, n]))
      for (const [key, n] of latest) merged.set(key, n)
      linked.value = [...merged.values()]
      // Merge into the newest snapshot: a foreground reminder or an edit can finish mid-request.
      const current = agenda.snapshot
      const tasks = current.tasks.map((saved) => {
        const id = saved.noticeId
        if (!id || saved.hidden || saved.completedAt || !related.has(id)) return saved
        const notice = latest.get(id)
        if (!notice) return saved
        const task = reconcileMaterials(saved, notice)
        if (task.actionId || task.manualOnly) return task
        const { dates, reliable } = noticeDates(notice)
        const confirmedEmpty =
          notice.analysisStatus === 'completed' &&
          (notice.deadlineOccurrences?.length === 0 ||
            (Array.isArray(notice.analysisDetails?.deadlines) &&
              notice.analysisDetails.deadlines.length === 0))
        // Older light responses cannot prove the removal of any known phase.
        const missingStages =
          notice.deadlineOccurrences === undefined &&
          (task.deadlines.some((point) => point.occurrenceId) ||
            task.proposed?.some((point) => point.occurrenceId))
        if (
          !reliable ||
          missingStages ||
          (!dates.length && !confirmedEmpty && (task.deadlines.length || task.proposed))
        ) {
          unverified.add(id)
          return task
        }
        const proposed = sameDates(task.deadlines, dates) ? null : dates
        if (
          task.proposed === proposed ||
          (task.proposed && proposed && sameDates(task.proposed, proposed))
        )
          return task
        return {
          ...task,
          proposed,
          keptDates: undefined,
          reviewLater: undefined,
          personalConfirm: false,
        }
      })
      if (agenda.pendingActions.size) warnings.push('部分场次未能核对，相关提醒暂停')
      pendingChecks.value = unverified
      if (unverified.size) warnings.push(`${unverified.size} 条通知缺失或分析未确认，保留原安排`)
      if (cursor > current.cursor || tasks.some((task, i) => task !== current.tasks[i])) {
        agenda.commit(
          {
            tasks,
            cursor: Math.max(cursor, current.cursor),
            updates: { day, ids: [...updatesToday].slice(-1000) },
          },
          owner,
        )
      }
    } finally {
      if (!signal.aborted) {
        loading.value = false
        error.value = [...new Set(warnings)].join('；')
      }
    }
  }
  watch(
    [() => agenda.scope, () => agenda.ready, today],
    () => {
      controller?.abort()
      loading.value = false
      recent.value = []
      deadlines.value = []
      linked.value = []
      pendingChecks.value = new Set()
      error.value = ''
      more.value = false
      if (agenda.ready) void refresh()
    },
    { immediate: true },
  )
  onMounted(() => {
    dayTimer = window.setInterval(syncDay, 60_000)
    window.addEventListener('focus', syncDay)
    window.addEventListener('online', refresh)
  })
  onScopeDispose(() => {
    window.clearInterval(dayTimer)
    window.removeEventListener('focus', syncDay)
    controller?.abort()
    window.removeEventListener('online', refresh)
  })
  return {
    loading,
    error,
    more,
    today,
    refresh,
    due,
    changed,
    materialChecks,
    news,
    upcoming,
    updates,
    pendingChecks,
  }
}
