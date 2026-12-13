import { defineStore } from 'pinia'
import { computed, onMounted, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { useAccountStore } from '../stores/account'
import { isRecord } from '../stores/settingsPersistence'
import { useUserSettingsStore } from '../stores/userSettings'
import { isValidNoticeId } from '../utils/validation'
import { isDay, isTask, localMinute, reminderTime, type AgendaTask } from '../utils/agenda'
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
    if (ids.has(task.id) || (task.noticeId && links.has(task.noticeId))) throw new Error('事项重复')
    ids.add(task.id)
    if (task.noticeId) links.add(task.noticeId)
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
      account.startupUnavailable ||
      id !== settings.accountId ||
      (account.user && !account.cloudReady)
    )
      return null
    return `notifai-agenda:v1:${id === null ? 'guest' : `account:${id}`}`
  })
  const snapshot = shallowRef(parseSnapshot(null))
  const error = ref('')
  const writable = ref(false)
  const ready = computed(() => scope.value !== null && writable.value)
  let previous: string | null = null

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
    if (
      (original
        ? index < 0 ||
          (current[index] !== original &&
            JSON.stringify(current[index]) !== JSON.stringify(original))
        : index >= 0) ||
      (task.noticeId &&
        current.some((item) => item.noticeId === task.noticeId && item.id !== task.id))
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
  return { scope, snapshot, ready, error, reload, save, update, remove, commit }
})

/** Front-end only: permission is never requested in a timer and no background delivery is implied. */
export function useAgendaReminders() {
  const agenda = useAgenda()
  const settings = useUserSettingsStore()
  const snackbar = useSnackbar()
  function check() {
    if (!agenda.ready || document.visibilityState === 'hidden') return
    const now = localMinute(new Date())
    const due = agenda.snapshot.tasks.filter(
      (task) =>
        !task.completedAt &&
        !task.hidden &&
        reminderTime(task) &&
        reminderTime(task) <= now &&
        task.notifiedAt !== reminderTime(task),
    )
    if (!due.length) return
    const dueIds = new Set(due.map((task) => task.id))
    const tasks = agenda.snapshot.tasks.map((task) => {
      if (!dueIds.has(task.id)) return task
      // An early snooze must not silently cancel a later scheduled reminder.
      if (task.snoozedUntil && task.remindAt > now)
        return { ...task, snoozedUntil: '', notifiedAt: '' }
      return { ...task, notifiedAt: reminderTime(task) }
    })
    if (!agenda.commit({ ...agenda.snapshot, tasks }, agenda.scope)) return
    const message =
      due.length === 1
        ? `待办提醒：${due[0].title}`
        : `有 ${due.length} 项待办到了提醒时间，请查看校园事务`
    snackbar.showInfo(message)
    if (settings.notificationEnabled)
      sendNotification('校园事务提醒', { body: '有事项到了提醒时间，请打开事务中心查看' })
  }
  let timer: number | undefined
  onMounted(() => {
    check()
    timer = window.setInterval(check, 15000)
    window.addEventListener('focus', check)
    document.addEventListener('visibilitychange', check)
  })
  watch(() => agenda.ready, check)
  onScopeDispose(() => {
    window.clearInterval(timer)
    window.removeEventListener('focus', check)
    document.removeEventListener('visibilitychange', check)
  })
}
