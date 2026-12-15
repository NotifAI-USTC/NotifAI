/** 同一账号、通知、阶段和截止时刻只提醒一次。 */
import { onBeforeUnmount, onMounted, watch } from 'vue'
import { useRouter } from 'vue-router'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore } from '../stores/userSettings'
import { normalizeNoticeSource, type DeadlineItem } from '../types/notice'
import { compareDeadlineItems, deadlineItemKey, deadlineItemTitle } from '../utils/deadlines'
import { shiftLocalDays } from '../utils/date'
import { beijingDay, beijingMinute } from '../schedule/api'
import { features } from '../schedule/features'
import { useAgenda } from './useAgenda'
import { isNotificationSupported, sendNotification } from '../utils/notification'
import { fetchDeadlineNotices } from '../utils/request'
import { useToday } from './useToday'

const CHECK_INTERVAL_MS = 30 * 60 * 1000
const REMINDER_WINDOW_DAYS = 1
const PAGE_SIZE = 50
const MAX_PAGES = 10
const TRACKING_STORAGE_KEY = 'notifai-ddl-reminders'
// 至少容纳完整一轮扫描，避免下一轮逐条挤掉尚未检查的记录。
const TRACKING_LIMIT = PAGE_SIZE * MAX_PAGES * (REMINDER_WINDOW_DAYS + 1)

function loadTrackedReminders(storageKey: string, day: string): Set<string> {
  const tracked = new Set<string>()
  try {
    const raw = window.localStorage.getItem(storageKey)
    if (!raw) return tracked
    const parsed: unknown = JSON.parse(raw)
    if (!Array.isArray(parsed)) return tracked
    for (const key of parsed.slice(-TRACKING_LIMIT)) {
      if (typeof key === 'string' && key.length <= 256 && key.slice(-10) >= day) tracked.add(key)
    }
  } catch {
    // 存储不可访问时仍使用本页的成功记录和浏览器通知 tag。
  }
  return tracked
}

export function useForegroundDdlReminder(): void {
  const store = useUserSettingsStore()
  const agenda = useAgenda()
  const account = useAccountStore()
  const router = useRouter()
  const today = useToday()
  let timer: number | undefined
  let controller: AbortController | null = null
  let permission: PermissionStatus | undefined
  let mounted = false
  let memoryKey = ''
  let unsaved: string[] = []

  function canSend(accountId: string | null): boolean {
    return (
      features.dates &&
      !account.transitioning &&
      !account.startupUnavailable &&
      !account.loggingOut &&
      store.scopeReady &&
      (account.user?.id ?? null) === accountId &&
      store.accountId === accountId &&
      (!account.user || account.cloudReady) &&
      store.notificationEnabled &&
      isNotificationSupported() &&
      Notification.permission === 'granted'
    )
  }

  function subscribedSources(): string[] | undefined {
    if (store.subscriptionMode !== 'custom' || !store.subscribedDepts.length) return undefined
    return [...new Set(store.effectiveSubscribedDepts.map(normalizeNoticeSource))]
  }

  async function check(): Promise<void> {
    controller?.abort()
    const accountId = store.accountId
    if (!mounted || !canSend(accountId)) return
    const sources = subscribedSources()
    if (sources?.length === 0) return
    const day = beijingDay()
    const through = shiftLocalDays(day, REMINDER_WINDOW_DAYS)!
    const storageKey = accountId ? `${TRACKING_STORAGE_KEY}:${accountId}` : TRACKING_STORAGE_KEY
    if (memoryKey !== storageKey) {
      memoryKey = storageKey
      unsaved = []
    }
    const request = new AbortController()
    const { signal } = request
    controller = request

    function deliver(items: DeadlineItem[]): void {
      if (signal.aborted || !canSend(accountId) || day !== beijingDay()) return
      const minute = beijingMinute().slice(11)
      const personal = new Set(agenda.snapshot.tasks.map((task) => task.actionId))
      // 必须在锁内重读；另一个标签页可能已在网络请求期间完成发送。
      const tracked = loadTrackedReminders(storageKey, day)
      for (const key of unsaved) tracked.add(key)
      const previousSize = tracked.size
      const allowed = subscribedSources()
      const blocked = store.blacklistKeywords.map((kw) => kw.toLocaleLowerCase())
      for (const notice of items.slice().sort(compareDeadlineItems)) {
        if (signal.aborted || !canSend(accountId)) break
        const source = normalizeNoticeSource(notice.source)
        if (allowed && !allowed.includes(source)) continue
        // The legacy primary date alone is not a verified action. Linked actions use the personal schedule.
        if (
          !notice.occurrenceId ||
          personal.has(notice.occurrenceId) ||
          notice.deadline < day ||
          notice.deadline > through ||
          (notice.deadline === day &&
            (notice.deadlineTime ? notice.deadlineTime <= minute : notice.before))
        )
          continue
        const time = notice.deadlineTime ? `:${notice.deadlineTime}` : ''
        const key = `${deadlineItemKey(notice)}${time}:${notice.deadline}`
        if (tracked.has(key)) continue
        const text = `${notice.title} ${source} ${notice.aiSummary}`.toLocaleLowerCase()
        if (blocked.some((kw) => text.includes(kw))) continue

        const notification = sendNotification('NotifAI · DDL 提醒', {
          body: `${deadlineItemTitle(notice)}\n截止日期：${notice.deadline}${notice.before ? '前' : ''}${notice.deadlineTime ? '（北京时间）' : '，具体时刻请核对'}`,
          tag: `${storageKey}:${key}`,
          onClick() {
            if (account.transitioning || (account.user?.id ?? null) !== accountId) return
            void router.push({
              name: 'Detail',
              params: { id: notice.id },
              query: { action: notice.occurrenceId, session: notice.sessionId },
            })
          },
        })
        if (notification) tracked.add(key)
      }
      if (tracked.size === previousSize && !unsaved.length) return
      const next = Array.from(tracked).slice(-TRACKING_LIMIT)
      try {
        window.localStorage.setItem(storageKey, JSON.stringify(next))
        unsaved = []
      } catch {
        unsaved = next
      }
    }

    try {
      for (let page = 1; page <= MAX_PAGES; page++) {
        const { items, total } = await fetchDeadlineNotices(
          { days: REMINDER_WINDOW_DAYS, sources, page, pageSize: PAGE_SIZE },
          signal,
        )
        if (signal.aborted || !canSend(accountId) || day !== beijingDay() || !items.length) break
        const batch = items.length > PAGE_SIZE ? items.slice(0, PAGE_SIZE) : items
        // 不在网络请求期间持锁；无 Web Locks 时退化为同步重读、写入和同 tag 替换。
        if (typeof navigator.locks?.request === 'function') {
          await navigator.locks.request(storageKey, { signal }, () => deliver(batch))
        } else {
          deliver(batch)
        }
        if (page * PAGE_SIZE >= total || signal.aborted || !canSend(accountId)) break
      }
    } catch (error) {
      if (!signal.aborted && !(error instanceof Error && error.name === 'AbortError')) {
        console.warn('[NotifAI] 前台 DDL 检查失败', error)
      }
    } finally {
      if (controller === request) controller = null
    }
  }

  // 同一批设置变更立即撤销旧轮询，等账号和偏好都应用完成后只启动一次新检查。
  let queued = false
  function restart(): void {
    controller?.abort()
    if (!mounted || queued) return
    queued = true
    void Promise.resolve().then(() => {
      queued = false
      if (mounted) void check()
    })
  }

  watch(
    () => [
      today.value,
      account.transitioning,
      account.loggingOut,
      account.cloudReady,
      account.user?.id,
      store.scopeReady,
      store.accountId,
      store.notificationEnabled,
      store.subscriptionMode,
      subscribedSources(),
      store.blacklistKeywords.slice(),
    ],
    restart,
    { flush: 'sync' },
  )

  onMounted(() => {
    mounted = true
    void check()
    timer = window.setInterval(() => void check(), CHECK_INTERVAL_MS)
    if (typeof navigator.permissions?.query === 'function' && isNotificationSupported()) {
      void navigator.permissions
        .query({ name: 'notifications' })
        .then((status) => {
          if (!mounted) return
          permission = status
          permission.addEventListener('change', restart)
        })
        .catch(() => {
          // 部分浏览器不支持查询通知权限；发送前仍逐条检查 Notification.permission。
        })
    }
  })

  onBeforeUnmount(() => {
    mounted = false
    window.clearInterval(timer)
    permission?.removeEventListener('change', restart)
    controller?.abort()
  })
}
