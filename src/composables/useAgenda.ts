import { defineStore } from 'pinia'
import { computed, onMounted, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { useAccountStore } from '../stores/account'
import { isRecord } from '../stores/settingsPersistence'
import { useUserSettingsStore } from '../stores/userSettings'
import { isValidNoticeId } from '../utils/validation'
import type { NoticeItem } from '../types/notice'
import {
  actionable,
  beijingMinute,
  fetchSchedule,
  type Action,
  type Session,
} from '../schedule/api'
import { features } from '../schedule/features'
import {
  actionTask,
  activeDates,
  appendMaterials,
  materialKey,
  missingMaterials,
  newTask,
  noticeMaterials,
  olderMaterials,
  reconcileMaterials,
  expired,
  isDay,
  isTask,
  localMinute,
  reconcileAction,
  reminderTime,
  taskLink,
  type AgendaTask,
} from '../utils/agenda'
import { sendNotification } from '../utils/notification'
import { useSnackbar } from './useSnackbar'

interface AgendaSnapshot {
  tasks: AgendaTask[]
  cursor: number
  updates: { day: string; ids: string[] } | null
}
function parseSnapshot(raw: string | null): AgendaSnapshot {
  if (raw === null) return { tasks: [], cursor: 0, updates: null }
  const data: unknown = JSON.parse(raw)
  if (
    !isRecord(data) ||
    !Array.isArray(data.tasks) ||
    !data.tasks.every(isTask) ||
    typeof data.cursor !== 'number' ||
    !Number.isSafeInteger(data.cursor) ||
    data.cursor < 0 ||
    (data.updates !== null &&
      (!isRecord(data.updates) ||
        !isDay(data.updates.day) ||
        !Array.isArray(data.updates.ids) ||
        !data.updates.ids.every(isValidNoticeId)))
  ) {
    throw new Error('无效的本机事务数据')
  }
  const ids = new Set<string>()
  const links = new Set<string>()
  for (const task of data.tasks) {
    const link = taskLink(task)
    if (ids.has(task.id) || (link && links.has(link))) throw new Error('事项重复')
    ids.add(task.id)
    if (link) links.add(link)
  }
  return {
    tasks: data.tasks,
    cursor: data.cursor,
    updates: data.updates as AgendaSnapshot['updates'],
  }
}

export const useAgenda = defineStore('agenda', () => {
  const account = useAccountStore()
  const settings = useUserSettingsStore()
  const scope = computed(() => {
    const id = account.user?.id ?? null
    if (
      !settings.scopeReady ||
      account.transitioning ||
      account.loggingOut ||
      id !== settings.accountId ||
      (account.user && (account.startupUnavailable || !account.cloudReady))
    )
      return null
    return `notifai-agenda:v1:${id === null ? 'guest' : `account:${id}`}`
  })
  const snapshot = shallowRef(parseSnapshot(null))
  const error = ref('')
  const writable = ref(false)
  const ready = computed(() => scope.value !== null && writable.value)
  let previous: string | null = null
  const pendingActions = shallowRef(new Set<string>())
  let controller = new AbortController()
  const checking = new Map<string, Promise<Session[]>>()
  onScopeDispose(() => controller.abort())

  function reload() {
    if (!scope.value) return
    try {
      const raw = localStorage.getItem(scope.value)
      snapshot.value = parseSnapshot(raw)
      previous = raw
      writable.value = true
      error.value = ''
    } catch {
      writable.value = false
      error.value = '无法读取本机事项。为保留原数据，已暂停写入，请检查浏览器存储。'
    }
  }
  watch(
    scope,
    () => {
      controller.abort()
      controller = new AbortController()
      checking.clear()
      pendingActions.value = new Set()
      snapshot.value = parseSnapshot(null)
      writable.value = false
      error.value = ''
      previous = null
      reload()
    },
    { immediate: true, flush: 'sync' },
  )
  function onStorage(event: StorageEvent) {
    if (event.key === scope.value || event.key === null) reload()
  }
  if (typeof window !== 'undefined') {
    window.addEventListener('storage', onStorage)
    onScopeDispose(() => window.removeEventListener('storage', onStorage))
  }

  // Commit to memory only after the complete snapshot has been persisted successfully.
  function commit(next: AgendaSnapshot, owner: string | null) {
    if (!owner || owner !== scope.value || !ready.value) return false
    try {
      if (previous !== localStorage.getItem(owner)) {
        reload()
        if (writable.value) error.value = '其他页面已修改事项，请核对后重试'
        return false
      }
      const raw = JSON.stringify(next)
      const checked = parseSnapshot(raw)
      localStorage.setItem(owner, raw)
      previous = raw
      snapshot.value = checked
      error.value = ''
      return true
    } catch {
      error.value = '保存失败，请检查日期、内容长度和浏览器存储空间后重试'
      return false
    }
  }

  function save(task: AgendaTask, owner: string | null, original?: AgendaTask) {
    if (!ready.value || owner !== scope.value) return false
    const current = snapshot.value.tasks
    const index = current.findIndex((item) => item.id === task.id)
    const link = taskLink(task)
    if (
      (original
        ? index < 0 ||
          (current[index] !== original &&
            JSON.stringify(current[index]) !== JSON.stringify(original))
        : index >= 0) ||
      (link && current.some((item) => taskLink(item) === link && item.id !== task.id))
    ) {
      error.value = '事项已发生变化，请重新打开后编辑'
      return false
    }
    const next = { ...task, title: task.title.trim(), updatedAt: new Date().toISOString() }
    if (!original || reminderTime(original) !== reminderTime(next)) next.notifiedAt = ''
    const tasks = current.slice()
    if (index < 0) tasks.push(next)
    else tasks[index] = next
    return commit({ ...snapshot.value, tasks }, owner)
  }
  function checkMaterials(notice: NoticeItem) {
    if (!ready.value) return
    const current = snapshot.value
    if (!current.tasks.some((task) => task.noticeId === notice.id)) return
    const tasks = current.tasks.map((task) => reconcileMaterials(task, notice))
    if (tasks.some((task, i) => task !== current.tasks[i]))
      commit({ ...current, tasks }, scope.value)
  }

  function importMaterials(notice: NoticeItem, selected: string[], original?: AgendaTask) {
    if (!ready.value || !selected.length) return null
    if (
      original &&
      (original.noticeId !== notice.id || original.cancelled || olderMaterials(original, notice))
    ) {
      error.value = '原安排已失效或材料版本过旧，请刷新后核对。'
      return null
    }
    const { names } = noticeMaterials(notice)
    const chosen = new Set(selected.map(materialKey))
    const items = names.filter((name) => chosen.has(materialKey(name)))
    if (chosen.size !== items.length) {
      error.value = '材料已变化，请重新勾选。'
      return null
    }
    const task = original
      ? reconcileMaterials(original, notice)
      : { ...newTask(notice), manualOnly: true, deadlines: [], materials: [] }
    const materials = appendMaterials(task, items)
    if (!materials) {
      error.value = '每个事项最多保存 100 份材料，请先整理清单。'
      return null
    }
    const saved = { ...task, materials }
    if (task.materialProposal?.length) {
      // A partial import must not dismiss a removal or any unreviewed addition.
      const base = task.materialBase ?? []
      const added = missingMaterials(items, base)
      if (base.length + added.length <= 100) {
        saved.materialBase = base.concat(added)
        if (
          saved.materialBase.length === task.materialProposal.length &&
          !missingMaterials(task.materialProposal, saved.materialBase).length
        )
          saved.materialProposal = undefined
      }
    }
    if (!save(saved, scope.value, original)) return null
    return { id: task.id, count: materials.length - task.materials.length }
  }

  function addAction(
    session: Session,
    action: Action,
    personalConfirm = false,
    notice?: NoticeItem,
    selectedMaterials?: string[],
  ): string | null {
    if (!ready.value) return null
    const existing = snapshot.value.tasks.find((item) => item.actionId === action.id)
    if (existing) {
      if (selectedMaterials) {
        error.value = '待办已变化，请重新选择目标清单。'
        return null
      }
      // Opening a fresh detail may reveal a revision before the next foreground check.
      if (
        session.id !== existing.sessionId ||
        session.noticeId !== existing.noticeId ||
        action.version < existing.version!
      )
        return existing.id
      const latest = reconcileAction(existing, [session])
      if (latest !== existing && !save(latest, scope.value, existing)) return null
      return existing.id
    }
    const inferred = personalConfirm && action.verification === 'inferred' && isDay(action.date)
    if (
      !features.dates ||
      session.status !== 'active' ||
      action.status !== 'active' ||
      action.sessionId !== session.id ||
      action.noticeId !== session.noticeId ||
      !session.actions.some((a) => a.id === action.id && a.version === action.version) ||
      (!actionable(action) && !inferred)
    ) {
      error.value = '日期尚未核实或安排已失效，请核对原文后手动新建事项。'
      return null
    }
    const materialSource =
      notice?.id === session.noticeId ? notice : settings.noticeCache.get(session.noticeId)
    const task = actionTask(session, action, personalConfirm, materialSource)
    if (selectedMaterials) {
      const chosen = new Set(selectedMaterials.map(materialKey))
      task.materials = task.materials.filter((item) => chosen.has(materialKey(item.text)))
      if (!chosen.size || task.materials.length !== chosen.size) {
        error.value = '材料已变化，请重新勾选。'
        return null
      }
    }
    // A previous single-phase task has an unambiguous identity. Preserve its personal fields.
    const old = snapshot.value.tasks.find(
      (item) =>
        !item.actionId &&
        item.noticeId === session.noticeId &&
        item.deadlines.length === 1 &&
        item.deadlines[0].occurrenceId === action.id,
    )
    if (old) {
      const migrated = {
        ...old,
        actionId: action.id,
        sessionId: session.id,
        actionKind: action.kind,
        originUrl: task.originUrl,
        location: task.location,
        version: action.version,
        autoRemind: false,
      }
      const next = reconcileAction(migrated, [session])
      if (selectedMaterials) {
        const materials = appendMaterials(
          old,
          task.materials.map((item) => item.text),
        )
        if (!materials) {
          error.value = '每个事项最多保存 100 份材料，请先整理清单。'
          return null
        }
        next.materials = materials
      }
      return save(next, scope.value, old) ? old.id : null
    }
    return save(task, scope.value) ? task.id : null
  }

  /** Re-read the exact linked actions; a failed lookup must never authorize an old reminder. */
  async function refreshActions(only?: Set<string>) {
    const owner = scope.value
    const { signal } = controller
    const ids = new Set<string>()
    const requested = new Set<string>()
    for (const task of snapshot.value.tasks) {
      if (
        task.actionId &&
        task.noticeId &&
        !task.completedAt &&
        !task.hidden &&
        (!only || only.has(task.noticeId))
      ) {
        ids.add(task.noticeId)
        requested.add(task.id)
      }
    }
    const verified = new Map<string, Session[]>()
    if (!ready.value || !ids.size) {
      if (!only && pendingActions.value.size) pendingActions.value = new Set()
      return verified
    }
    const remaining = ids.values()
    async function load() {
      for (const id of remaining) {
        if (signal.aborted || !features.dates) return
        let request = checking.get(id)
        if (!request) {
          request = fetchSchedule(id, signal)
          checking.set(id, request)
        }
        try {
          verified.set(id, await request)
        } catch {
          // Kept out of verified so that the local arrangement survives and delivery is paused.
        } finally {
          if (checking.get(id) === request) checking.delete(id)
        }
      }
    }
    await Promise.all(Array.from({ length: Math.min(ids.size, 4) }, load))
    if (signal.aborted || owner !== scope.value || !ready.value) return new Map<string, Session[]>()
    const current = snapshot.value
    // A newly joined action may not exist in the older response. Reject that whole notice
    // before either reconciling its siblings or authorizing delivery.
    for (const task of current.tasks) {
      if (!task.actionId || !task.noticeId || task.completedAt || task.hidden) continue
      const sessions = verified.get(task.noticeId)
      if (!sessions) continue
      const latest = sessions
        .find((s) => s.id === task.sessionId)
        ?.actions.find((a) => a.id === task.actionId)
      if (!requested.has(task.id) || (latest && latest.version < task.version!))
        verified.delete(task.noticeId)
    }
    const tasks = current.tasks.map((task) => {
      const sessions = task.noticeId && verified.get(task.noticeId)
      if (!sessions || !requested.has(task.id) || task.completedAt || task.hidden) return task
      return reconcileAction(task, sessions)
    })
    if (tasks.some((task, i) => task !== current.tasks[i]) && !commit({ ...current, tasks }, owner))
      verified.clear()
    const failed = only ? new Set(pendingActions.value) : new Set<string>()
    for (const id of ids) {
      if (verified.has(id)) failed.delete(id)
      else failed.add(id)
    }
    if (failed.size || pendingActions.value.size) pendingActions.value = failed
    return verified
  }
  function update(task: AgendaTask, patch: Partial<AgendaTask>) {
    return save({ ...task, ...patch }, scope.value, task)
  }
  function remove(task: AgendaTask) {
    if (!snapshot.value.tasks.includes(task)) return false
    return commit(
      { ...snapshot.value, tasks: snapshot.value.tasks.filter((item) => item !== task) },
      scope.value,
    )
  }
  return {
    scope,
    snapshot,
    ready,
    error,
    reload,
    save,
    update,
    remove,
    commit,
    checkMaterials,
    importMaterials,
    addAction,
    refreshActions,
    pendingActions,
  }
})

/** Front-end only: permission is never requested in a timer and no background delivery is implied. */
export function useAgendaReminders() {
  const agenda = useAgenda()
  const settings = useUserSettingsStore()
  const snackbar = useSnackbar()
  let disposed = false
  let lastCheck = 0
  function isDue(task: AgendaTask, now: string) {
    if (task.completedAt || task.hidden || task.cancelled) return false
    const when = reminderTime(task)
    if (!when || when > now || task.notifiedAt === when) return false
    if (
      !task.snoozedUntil &&
      !task.remindAt &&
      activeDates(task).some((point) => expired(point, beijingMinute()))
    )
      return false
    return true
  }
  function deliver(verified?: Map<string, Session[]>) {
    if (disposed || !agenda.ready || document.visibilityState === 'hidden') return
    const now = localMinute(new Date())
    const due = agenda.snapshot.tasks.filter(
      (task) =>
        (task.actionId ? !!task.noticeId && verified?.has(task.noticeId) : !verified) &&
        isDue(task, now),
    )
    if (!due.length) return
    const dueIds = new Set(due.map((task) => task.id))
    const tasks = agenda.snapshot.tasks.map((task) => {
      if (!dueIds.has(task.id)) return task
      // An early snooze must not silently cancel a later scheduled reminder.
      if (task.snoozedUntil && reminderTime({ ...task, snoozedUntil: '' }) > now)
        return { ...task, snoozedUntil: '', notifiedAt: '' }
      return { ...task, notifiedAt: reminderTime(task) }
    })
    if (!agenda.commit({ ...agenda.snapshot, tasks }, agenda.scope)) return
    const message =
      due.length === 1
        ? `待办提醒：${[due[0].title, activeDates(due[0])[0]?.label].filter(Boolean).join(' · ')}`
        : `有 ${due.length} 项待办到了提醒时间，请查看校园事务`
    snackbar.showInfo(message)
    if (settings.notificationEnabled)
      sendNotification('校园事务提醒', { body: '有事项到了提醒时间，请打开事务中心查看' })
  }
  async function check(event?: Event) {
    if (!agenda.ready || document.visibilityState === 'hidden') return
    deliver()
    const now = localMinute(new Date())
    const full = !!event || Date.now() - lastCheck >= 5 * 60_000
    const ids = new Set<string>()
    if (!full) {
      for (const task of agenda.snapshot.tasks) {
        if (task.actionId && task.noticeId && isDue(task, now)) ids.add(task.noticeId)
      }
      if (!ids.size) return
    } else lastCheck = Date.now()
    const owner = agenda.scope
    const checked = await agenda.refreshActions(full ? undefined : ids)
    if (owner === agenda.scope && checked.size) deliver(checked)
  }
  let timer: number | undefined
  onMounted(() => {
    void check()
    timer = window.setInterval(check, 15000)
    window.addEventListener('online', check)
    window.addEventListener('focus', check)
    document.addEventListener('visibilitychange', check)
  })
  watch([() => agenda.scope, () => agenda.ready], () => {
    lastCheck = 0
    void check()
  })
  onScopeDispose(() => {
    disposed = true
    window.removeEventListener('online', check)
    window.clearInterval(timer)
    window.removeEventListener('focus', check)
    document.removeEventListener('visibilitychange', check)
  })
}
