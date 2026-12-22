import { defineStore } from 'pinia'
import { computed, hasInjectionContext, inject, onScopeDispose, ref, watch } from 'vue'
import type { InjectionKey, Ref } from 'vue'
import type { NoticeCategoryKey, NoticeItem } from '../types/notice'
import { isNoticeCategoryKey } from '../types/notice'
import { useSourceSubscriptions } from './sourceSubscriptions'
import { isValidNoticeId } from '../utils/validation'
import { writeFavoriteCards } from '../utils/noticeFeedCache'
import type { Folder } from '../types/folder'
import { projectCloudSettings, type CloudSettings } from '../utils/cloudSettings'
import { useAccountStore } from './account'
import {
  FUTURE_SCHEMA_ERROR,
  MAX_JOURNAL_BYTES,
  MAX_JOURNAL_RECORDS,
  MAX_NOTICE_CACHE_ITEMS,
  MAX_SYNC_CLIENTS,
  MAX_STORED_ITEMS,
  MAX_TAGS_PER_NOTICE,
  SETTINGS_WRITE_LOCK_NAME,
  USER_FOLDER_LIMIT,
  USER_SETTINGS_JOURNAL_NAMESPACE,
  USER_SETTINGS_JOURNAL_PREFIX,
  USER_SETTINGS_SCHEMA_VERSION,
  USER_SETTINGS_STORAGE_KEY,
  VALID_CATEGORY_ORDER,
  appendOperationToJournal,
  clockStrictlyDominates,
  clocksEqual,
  cloneSettingsJournal,
  cloneStoredSettings,
  compareCheckpointCandidates,
  compareSyncClientIds,
  createDefaultSettings,
  createSettingsJournal,
  createSyncClientId,
  getDirtyFields,
  isRecord,
  isSettingsJournalEmpty,
  journalDependencyClock,
  loadSettings,
  materializeSettingsJournal,
  mergeStoredSettings,
  mergeSyncClocks,
  normalizeDepartmentName,
  normalizeFolderIcon,
  normalizeStoredSettings,
  parseSettingsValue,
  pruneSettingsJournal,
  readStoredSettingsJournals,
  rebaseSettingsJournal,
  settingsJournalKey,
  settingsJournalSequence,
  settingsSnapshotAcknowledges,
  supportsSettingsWriteLock,
  syncSequence,
} from './settingsPersistence'
import type {
  DarkMode,
  ParsedSettings,
  PendingSettingsOperation,
  SettingsJournalRecord,
  SettingsJournalScan,
  StoredSettings,
  SubscriptionMode,
} from './settingsPersistence'

// 对外兼容导出（由 settingsPersistence 提供实现）
export {
  USER_FOLDER_LIMIT,
  USER_SETTINGS_JOURNAL_PREFIX,
  USER_SETTINGS_SCHEMA_VERSION,
  USER_SETTINGS_STORAGE_KEY,
}
export type { DarkMode } from './settingsPersistence'

export type OnboardingIdentity = 'freshman' | 'undergraduate' | 'postgraduate' | 'custom'

export interface OnboardingConfig {
  identity: OnboardingIdentity
  channels: string[]
  categories: NoticeCategoryKey[]
  keywords: string[]
}

export const ACCOUNT_STARTUP_READY: InjectionKey<Ref<boolean>> = Symbol('accountStartupReady')

export const STAGE_THEMES = [
  {
    id: 'freshman',
    name: '新生',
    categories: [
      'enrollment',
      'logistics',
      'course_selection',
      'exam',
      'scholarship',
      'campus_event',
    ],
  },
  {
    id: 'graduation',
    name: '毕业季',
    categories: ['graduation', 'internship_job', 'admin', 'logistics'],
  },
  {
    id: 'research',
    name: '科研',
    categories: ['research', 'academic_lecture', 'competition', 'abroad'],
  },
] as const satisfies readonly {
  id: string
  name: string
  categories: readonly NoticeCategoryKey[]
}[]

export const ONBOARDING_FLAG_STORAGE_KEY = 'notifai_has_onboarded'
export const ONBOARDING_IDENTITY_STORAGE_KEY = 'notifai_user_identity'
export const ONBOARDING_CHANNELS_STORAGE_KEY = 'notifai_subscribed_channels'
export const ONBOARDING_CATEGORIES_STORAGE_KEY = 'notifai_subscribed_categories'
export const ONBOARDING_KEYWORDS_STORAGE_KEY = 'notifai_black_keywords'

function readOnboardingFlag(): boolean {
  if (typeof window === 'undefined') return false
  try {
    return window.localStorage.getItem(ONBOARDING_FLAG_STORAGE_KEY) === 'true'
  } catch {
    return false
  }
}

function readOnboardingIdentity(): OnboardingIdentity {
  if (typeof window === 'undefined') return 'freshman'
  try {
    const value = window.localStorage.getItem(ONBOARDING_IDENTITY_STORAGE_KEY)
    if (
      value === 'freshman' ||
      value === 'undergraduate' ||
      value === 'postgraduate' ||
      value === 'custom'
    ) {
      return value
    }
  } catch {
    // 使用默认身份
  }
  return 'freshman'
}

function writeOnboardingItem(key: string, value: string): boolean {
  if (typeof window === 'undefined') return false
  try {
    window.localStorage.setItem(key, value)
    return true
  } catch {
    return false
  }
}

function removeOnboardingItem(key: string): boolean {
  if (typeof window === 'undefined') return false
  try {
    window.localStorage.removeItem(key)
    return true
  } catch {
    return false
  }
}

function loadDeviceSettings(storageKey: string): StoredSettings {
  try {
    const raw = window.localStorage.getItem(storageKey)
    const value: unknown = raw ? JSON.parse(raw) : null
    if (isRecord(value)) {
      return normalizeStoredSettings({
        readIds: value.readIds,
        darkMode: value.darkMode,
        notificationEnabled: value.notificationEnabled,
      })
    }
  } catch {
    // A missing or corrupt device snapshot does not affect cloud preferences.
  }
  return createDefaultSettings()
}

export const useUserSettingsStore = defineStore('userSettings', () => {
  const account = useAccountStore()
  const startup = hasInjectionContext()
    ? inject<Ref<boolean> | null>(ACCOUNT_STARTUP_READY, null)
    : null
  const scopeReady = ref(false)
  const accountId = ref<string | null>(null)
  let deviceKey: string | null = null
  let awaitingCloud = false
  const pendingReadIds = new Set<string>()
  const saved = createDefaultSettings()
  const syncClientId = createSyncClientId()
  let lastSyncedSettings = cloneStoredSettings(saved)
  let stableViewSettings = cloneStoredSettings(saved)
  let currentSyncClock = saved.syncClock
  let currentSyncWriter = ''
  let localSequence = 0
  let localJournal = createSettingsJournal(syncClientId)
  let localJournalNeedsWrite = false
  let persistedLocalJournalKey: string | null = null
  let persistedLocalJournalRaw: string | null = null
  const supersededLocalJournalKeys = new Map<string, string>()
  let unflushedBaseline: StoredSettings | null = null
  let storageReadOnly = false
  let needsMigration = false
  let folderIdSequence = 0
  let holdsSettingsWriteLock = false
  let checkpointRequested = false
  let checkpointRevision = 0
  let checkpointAttemptedRevision = 0
  let storeDisposed = false
  let journalCleanupBlocked = false
  let pendingCheckpointCandidate: StoredSettings | null = null

  // ---- 状态 ----
  const subscriptionMode = ref<SubscriptionMode>(saved.subscriptionMode)
  const subscribedDepts = ref<string[]>(saved.subscribedDepts)
  const categoryMode = ref<SubscriptionMode>(saved.categoryMode)
  const subscribedCategories = ref<NoticeCategoryKey[]>(saved.subscribedCategories)
  const blacklistKeywords = ref<string[]>(saved.blacklistKeywords)
  const starredIds = ref<string[]>(saved.starredIds)
  const starredFolderMap = ref<Record<string, string>>(saved.starredFolderMap)
  const readIds = ref<string[]>(saved.readIds)
  const pinnedIds = ref<string[]>(saved.pinnedIds)
  const customTags = ref<Record<string, string[]>>(saved.customTags)
  const darkMode = ref<DarkMode>(saved.darkMode)
  const folders = ref<Folder[]>(saved.folders)
  const notificationEnabled = ref<boolean>(saved.notificationEnabled)
  const persistenceError = ref('')
  const systemPrefersDark = ref(false)
  const hasOnboarded = ref(false)
  const userIdentity = ref<OnboardingIdentity>('freshman')

  // Onboarding uses the same canonical preference arrays as the rest of the
  // app. These aliases keep the onboarding contract descriptive without
  // creating a second source of truth.
  const blackKeywords = blacklistKeywords
  const catalog = useSourceSubscriptions(subscribedDepts)
  const subscribedChannels = computed({
    get: () => [...new Set(catalog.rows.value.map(({ name }) => name))],
    set: (value: string[]) => {
      subscribedDepts.value = value
    },
  })
  const unavailableSubscriptions = computed(() =>
    catalog.rows.value.filter(({ active }) => !active).map(({ name }) => name),
  )
  const effectiveSources = computed(() =>
    subscriptionMode.value === 'custom' ? catalog.rows.value.filter(({ active }) => active) : [],
  )
  const effectiveSubscribedDepts = computed(() => [
    ...new Set(effectiveSources.value.map(({ name }) => name)),
  ])
  const effectiveSubscribedSourceIds = computed(() => [
    ...new Set(effectiveSources.value.map(({ id }) => id).filter(Boolean)),
  ])
  const subscribedSourceIds = computed(() => [
    ...new Set(catalog.records.value.map(({ id }) => id)),
  ])

  // Temporary overlays never enter the guest journal, export or cloud draft.
  const stageTheme = ref<(typeof STAGE_THEMES)[number] | null>(null)
  const visibleCategoryMode = computed(() => (stageTheme.value ? 'custom' : categoryMode.value))
  const visibleCategories = computed(() =>
    stageTheme.value
      ? ([...stageTheme.value.categories] as NoticeCategoryKey[])
      : subscribedCategories.value,
  )
  function setStageTheme(id: (typeof STAGE_THEMES)[number]['id'] | null) {
    if (!scopeReady.value || awaitingCloud || account.transitioning) return
    stageTheme.value = STAGE_THEMES.find((theme) => theme.id === id) ?? null
  }

  /** 已拉取通知的内存缓存 */
  const noticeCache = ref<Map<string, NoticeItem>>(new Map())

  // ---- 查询 ----
  const isSubscribed = computed(() => (dept: string) => {
    const normalizedDept = normalizeDepartmentName(dept)
    return (
      subscriptionMode.value === 'all' ||
      (normalizedDept !== null && effectiveSubscribedDepts.value.includes(normalizedDept))
    )
  })
  const isCategorySubscribed = computed(
    () => (category: NoticeCategoryKey) =>
      visibleCategoryMode.value === 'all' || visibleCategories.value.includes(category),
  )
  // 保留数组的持久化顺序；原地修改和跨标签页整体替换都会使索引失效。
  const starredSet = computed(() => new Set(starredIds.value))
  const readSet = computed(() => new Set(readIds.value))
  const pinnedSet = computed(() => new Set(pinnedIds.value))
  const isStarred = computed(() => (id: string) => starredSet.value.has(id))
  const isRead = computed(() => (id: string) => readSet.value.has(id))
  const isPinned = computed(() => (id: string) => pinnedSet.value.has(id))

  /** 实际是否处于深色模式 */
  const isDark = computed(() => {
    if (darkMode.value === 'dark') return true
    if (darkMode.value === 'light') return false
    return systemPrefersDark.value
  })

  /** 所有自定义标签 */
  const allCustomTags = computed(() => {
    const tags = new Set<string>()
    Object.values(customTags.value).forEach((tagList) => {
      tagList.forEach((tag) => tags.add(tag))
    })
    return Array.from(tags)
  })

  // ---- 内部：持久化（debounce 300ms）----
  let persistTimer: ReturnType<typeof setTimeout> | null = null

  function currentSettings(): StoredSettings {
    return {
      schemaVersion: USER_SETTINGS_SCHEMA_VERSION,
      syncClock: currentSyncClock,
      syncWriter: currentSyncWriter,
      subscriptionMode: subscriptionMode.value,
      subscribedDepts: subscribedDepts.value,
      categoryMode: categoryMode.value,
      subscribedCategories: subscribedCategories.value,
      blacklistKeywords: blacklistKeywords.value,
      starredIds: starredIds.value,
      starredFolderMap: starredFolderMap.value,
      readIds: readIds.value,
      pinnedIds: pinnedIds.value,
      customTags: customTags.value,
      darkMode: darkMode.value,
      folders: folders.value,
      notificationEnabled: notificationEnabled.value,
    }
  }

  function createSnapshot(): StoredSettings {
    return cloneStoredSettings(currentSettings())
  }

  let deviceBaseline = ''

  function serializeDeviceSettings(): string {
    return JSON.stringify({
      readIds: readIds.value,
      darkMode: darkMode.value,
      notificationEnabled: notificationEnabled.value,
    })
  }

  function persistAccountSettings(deviceOnly = false): boolean {
    if (!deviceKey || account.transitioning || account.user?.id !== accountId.value) return false
    if (!deviceOnly)
      account.scheduleSave(
        projectCloudSettings({ ...currentSettings(), subscribedDepts: subscribedChannels.value }),
      )
    const raw = serializeDeviceSettings()
    if (raw === deviceBaseline) return true
    try {
      window.localStorage.setItem(deviceKey, raw)
      deviceBaseline = raw
      return true
    } catch {
      persistenceError.value = '本机存储写入失败，本次设置变更可能无法保留'
      return false
    }
  }

  function stageUnflushedOperation(): void {
    if (!unflushedBaseline) return

    const baseline = unflushedBaseline
    const localSettings = createSnapshot()
    const dirtyFields = getDirtyFields(localSettings, baseline)
    if (dirtyFields.size === 0) {
      unflushedBaseline = null
      stableViewSettings = cloneStoredSettings(localSettings)
      return
    }

    const nextSequence = Math.max(localSequence, syncSequence(currentSyncClock, syncClientId)) + 1
    localSettings.syncClock = mergeSyncClocks(localSettings.syncClock, currentSyncClock)
    localSettings.syncClock[syncClientId] = nextSequence
    localSettings.syncWriter = syncClientId
    const dependencyClock = journalDependencyClock(baseline.syncClock, syncClientId)
    if (
      !isSettingsJournalEmpty(localJournal) &&
      !clocksEqual(localJournal.dependencyClock, dependencyClock)
    ) {
      localJournal = rebaseSettingsJournal(localJournal, baseline, nextSequence, dependencyClock)
    }
    localJournal = appendOperationToJournal(localJournal, {
      sequence: nextSequence,
      baseline: cloneStoredSettings(baseline),
      settings: cloneStoredSettings(localSettings),
      dirtyFields,
    })
    localJournalNeedsWrite = true
    localSequence = nextSequence
    unflushedBaseline = null
    currentSyncClock = Object.assign(
      Object.create(null) as Record<string, number>,
      localSettings.syncClock,
    )
    currentSyncWriter = syncClientId
    stableViewSettings = cloneStoredSettings(localSettings)
  }

  function inspectStorageForWrite(preserveCleanupBlock = false): {
    parsed: ParsedSettings
    scan: SettingsJournalScan
  } | null {
    const parsed = readSettingsForWrite()
    if (parsed.readOnly) {
      enterReadOnly(parsed.settings)
      return null
    }
    const scan = readStoredSettingsJournals()
    journalCleanupBlocked = (preserveCleanupBlock && journalCleanupBlocked) || scan.invalid
    if (scan.future) {
      enterReadOnly(parsed.settings)
      return null
    }
    return { parsed, scan }
  }

  function cleanupSupersededLocalJournals(): boolean {
    if (supersededLocalJournalKeys.size === 0) return true
    if (!inspectStorageForWrite(true)) return false

    for (const [key, expectedRaw] of supersededLocalJournalKeys) {
      try {
        if (window.localStorage.getItem(key) !== expectedRaw) {
          supersededLocalJournalKeys.delete(key)
          continue
        }
        window.localStorage.removeItem(key)
        supersededLocalJournalKeys.delete(key)
      } catch {
        // The replacement is already durable; a later persistence attempt retries cleanup.
      }
    }
    return true
  }

  function persistLocalJournal(): boolean {
    if (!localJournalNeedsWrite) return cleanupSupersededLocalJournals()
    if (isSettingsJournalEmpty(localJournal)) {
      localJournalNeedsWrite = false
      return cleanupSupersededLocalJournals()
    }

    const inspection = inspectStorageForWrite(true)
    if (!inspection) return false
    const serialized = JSON.stringify(localJournal)
    if (serialized.length > MAX_JOURNAL_BYTES) throw new RangeError('设置同步日志过大')
    const key = settingsJournalKey(syncClientId, settingsJournalSequence(localJournal))
    const supersededKey = persistedLocalJournalKey
    const supersededRaw = persistedLocalJournalRaw
    const canSupersedeCurrent = Boolean(
      supersededKey &&
      supersededRaw &&
      window.localStorage.getItem(supersededKey) === supersededRaw,
    )
    if (inspection.scan.records.length >= MAX_JOURNAL_RECORDS && !canSupersedeCurrent) {
      throw new RangeError('设置同步日志已满，已停止写入以保留现有恢复记录')
    }

    window.localStorage.setItem(key, serialized)
    if (window.localStorage.getItem(key) !== serialized) {
      throw new Error('设置同步日志写入后校验失败')
    }
    if (supersededKey && supersededRaw && supersededKey !== key) {
      supersededLocalJournalKeys.set(supersededKey, supersededRaw)
    }
    persistedLocalJournalKey = key
    persistedLocalJournalRaw = serialized
    localJournalNeedsWrite = false
    return cleanupSupersededLocalJournals()
  }

  function availableSettingsJournals(): SettingsJournalScan {
    const scan = readStoredSettingsJournals()
    const { records } = scan
    const storedLocalJournalRaw = persistedLocalJournalKey
      ? window.localStorage.getItem(persistedLocalJournalKey)
      : null
    const localJournalIsPersisted = Boolean(
      persistedLocalJournalKey &&
      persistedLocalJournalRaw &&
      records.some(
        (record) =>
          record.key === persistedLocalJournalKey && record.raw === persistedLocalJournalRaw,
      ),
    )
    if (
      persistedLocalJournalKey &&
      storedLocalJournalRaw !== null &&
      storedLocalJournalRaw !== persistedLocalJournalRaw
    ) {
      scan.invalid = true
    }
    if (!isSettingsJournalEmpty(localJournal) && !localJournalIsPersisted) {
      const journal = cloneSettingsJournal(localJournal)
      const sequence = settingsJournalSequence(journal)
      records.push({
        key: settingsJournalKey(syncClientId, sequence),
        raw: JSON.stringify(journal),
        sequence,
        journal,
      })
    }
    records.sort((first, second) => {
      const clientOrder = compareSyncClientIds(first.journal.clientId, second.journal.clientId)
      if (clientOrder !== 0) return clientOrder
      return first.sequence - second.sequence
    })
    return scan
  }

  function supportedSettingsJournals(settings: StoredSettings): SettingsJournalScan | null {
    const scan = availableSettingsJournals()
    journalCleanupBlocked = scan.invalid
    if (scan.future) {
      enterReadOnly(settings)
      return null
    }
    return scan
  }

  function replaySettingsJournals(
    remoteSettings: StoredSettings,
    journals: SettingsJournalRecord[],
  ): { settings: StoredSettings; applied: SettingsJournalRecord[]; blocked: boolean } {
    const remoteClock = Object.assign(
      Object.create(null) as Record<string, number>,
      remoteSettings.syncClock,
    )
    let mergedSettings = cloneStoredSettings(remoteSettings)
    const applied: SettingsJournalRecord[] = []
    let blocked = false
    const pending = journals
      .map((record) => ({
        record,
        operation: materializeSettingsJournal(
          record.journal,
          syncSequence(remoteClock, record.journal.clientId),
          record.sequence,
        ),
      }))
      .filter(
        (
          candidate,
        ): candidate is {
          record: SettingsJournalRecord
          operation: PendingSettingsOperation
        } => candidate.operation !== null,
      )

    while (pending.length > 0) {
      const readyIndex = pending.findIndex(({ record }) =>
        Object.entries(record.journal.dependencyClock).every(
          ([clientId, sequence]) =>
            clientId === record.journal.clientId ||
            syncSequence(mergedSettings.syncClock, clientId) >= sequence,
        ),
      )
      if (readyIndex < 0) {
        journalCleanupBlocked = true
        blocked = true
        const acknowledgedClock = Object.assign(
          Object.create(null) as Record<string, number>,
          mergedSettings.syncClock,
        )
        const acknowledgedWriter = mergedSettings.syncWriter
        for (const { operation } of pending) {
          mergedSettings = mergeStoredSettings(
            mergedSettings,
            operation.settings,
            operation.baseline,
            operation.dirtyFields,
          )
          mergedSettings.syncClock = Object.assign(
            Object.create(null) as Record<string, number>,
            acknowledgedClock,
          )
          mergedSettings.syncWriter = acknowledgedWriter
        }
        break
      }

      const candidate = pending.splice(readyIndex, 1)[0]
      const { record, operation } = candidate
      mergedSettings = mergeStoredSettings(
        mergedSettings,
        operation.settings,
        operation.baseline,
        operation.dirtyFields,
      )
      applied.push(record)
    }
    return { settings: mergedSettings, applied, blocked }
  }

  function replaySettingsJournalsWithLocalCheckpoint(
    remoteSettings: StoredSettings,
    initialScan: SettingsJournalScan,
  ): {
    scan: SettingsJournalScan
    replayed: ReturnType<typeof replaySettingsJournals>
  } | null {
    let scan = initialScan
    let replayed = replaySettingsJournals(remoteSettings, scan.records)
    if (!replayed.blocked && !isSettingsJournalEmpty(localJournal)) {
      const dependencyClock = journalDependencyClock(replayed.settings.syncClock, syncClientId)
      if (!clocksEqual(localJournal.dependencyClock, dependencyClock)) {
        const nextSequence =
          Math.max(localSequence, syncSequence(replayed.settings.syncClock, syncClientId)) + 1
        localJournal = rebaseSettingsJournal(
          localJournal,
          replayed.settings,
          nextSequence,
          dependencyClock,
        )
        localSequence = nextSequence
        localJournalNeedsWrite = true
        replayed.settings.syncClock[syncClientId] = nextSequence
        replayed.settings.syncWriter = syncClientId
        if (!persistLocalJournal()) return null

        const rescanned = supportedSettingsJournals(remoteSettings)
        if (!rescanned) return null
        scan = rescanned
        replayed = replaySettingsJournals(remoteSettings, scan.records)
      }
    }
    return { scan, replayed }
  }

  function cleanupAcknowledgedJournals(settings: StoredSettings): boolean {
    const inspection = inspectStorageForWrite(true)
    if (!inspection) return false
    if (journalCleanupBlocked) return true

    for (const record of inspection.scan.records) {
      const { journal, sequence } = record
      if (sequence > syncSequence(settings.syncClock, journal.clientId)) {
        continue
      }
      const dependenciesSatisfied = Object.entries(journal.dependencyClock).every(
        ([clientId, sequence]) => syncSequence(settings.syncClock, clientId) >= sequence,
      )
      if (!dependenciesSatisfied) {
        journalCleanupBlocked = true
        return true
      }
    }

    for (const record of inspection.scan.records) {
      if (record.sequence > syncSequence(settings.syncClock, record.journal.clientId)) {
        continue
      }
      try {
        if (window.localStorage.getItem(record.key) === record.raw) {
          window.localStorage.removeItem(record.key)
          supersededLocalJournalKeys.delete(record.key)
          if (record.key === persistedLocalJournalKey) {
            persistedLocalJournalKey = null
            persistedLocalJournalRaw = null
          }
        }
      } catch {
        // A stale acknowledged journal is harmless because its sequence is already in the snapshot.
      }
    }
    const localAcknowledgedSequence = syncSequence(settings.syncClock, syncClientId)
    if (localAcknowledgedSequence > 0) {
      localJournal = pruneSettingsJournal(localJournal, localAcknowledgedSequence)
      if (isSettingsJournalEmpty(localJournal)) localJournalNeedsWrite = false
    }
    return true
  }

  function enterReadOnly(settings: StoredSettings): void {
    storageReadOnly = true
    needsMigration = false
    localJournal = createSettingsJournal(syncClientId)
    localJournalNeedsWrite = false
    persistedLocalJournalKey = null
    persistedLocalJournalRaw = null
    supersededLocalJournalKeys.clear()
    pendingCheckpointCandidate = null
    unflushedBaseline = null
    lastSyncedSettings = cloneStoredSettings(settings)
    applySettings(settings)
    stableViewSettings = cloneStoredSettings(settings)
    persistenceError.value = FUTURE_SCHEMA_ERROR
  }

  function readSettingsForWrite(): ParsedSettings {
    const raw = window.localStorage.getItem(USER_SETTINGS_STORAGE_KEY)
    if (!raw) {
      return { settings: createDefaultSettings(), readOnly: false, needsMigration: false }
    }
    try {
      return parseSettingsValue(raw)
    } catch {
      return {
        settings: cloneStoredSettings(lastSyncedSettings),
        readOnly: false,
        needsMigration: false,
      }
    }
  }

  function writeSnapshot(settings: StoredSettings): boolean {
    let snapshot = cloneStoredSettings(settings)
    if (supportsSettingsWriteLock() && !holdsSettingsWriteLock) {
      if (
        pendingCheckpointCandidate &&
        compareCheckpointCandidates(pendingCheckpointCandidate, snapshot) >= 0
      ) {
        snapshot = cloneStoredSettings(pendingCheckpointCandidate)
      }
      pendingCheckpointCandidate = cloneStoredSettings(snapshot)
      applySettings(snapshot)
      stableViewSettings = cloneStoredSettings(snapshot)
      persistenceError.value = journalCleanupBlocked
        ? '设置同步日志损坏或依赖不完整，已停止清理并保留最后合法状态'
        : ''
      scheduleSettingsCheckpoint()
      return true
    }

    const serialized = JSON.stringify(snapshot)
    if (!inspectStorageForWrite(true)) return false
    window.localStorage.setItem(USER_SETTINGS_STORAGE_KEY, serialized)
    const snapshotReadBack = window.localStorage.getItem(USER_SETTINGS_STORAGE_KEY) === serialized
    if (!snapshotReadBack) throw new Error('设置主快照写入后校验失败')
    if (!inspectStorageForWrite(true)) return false
    lastSyncedSettings = cloneStoredSettings(snapshot)
    applySettings(snapshot)
    stableViewSettings = cloneStoredSettings(snapshot)
    if (holdsSettingsWriteLock && !journalCleanupBlocked && snapshotReadBack) {
      if (!cleanupAcknowledgedJournals(snapshot)) return false
    }
    if (
      snapshotReadBack &&
      pendingCheckpointCandidate &&
      settingsSnapshotAcknowledges(snapshot, pendingCheckpointCandidate)
    ) {
      pendingCheckpointCandidate = null
    }
    needsMigration = false
    persistenceError.value = journalCleanupBlocked
      ? '设置同步日志损坏或依赖不完整，已停止清理并保留最后合法状态'
      : ''
    return true
  }

  function scheduleSettingsCheckpoint(): void {
    if (!supportsSettingsWriteLock() || storageReadOnly || storeDisposed) return
    checkpointRevision += 1
    requestSettingsCheckpoint()
  }

  function requestSettingsCheckpoint(): void {
    if (!supportsSettingsWriteLock() || checkpointRequested || storageReadOnly || storeDisposed) {
      return
    }
    checkpointRequested = true
    let callbackStarted = false
    void navigator.locks
      .request(SETTINGS_WRITE_LOCK_NAME, async () => {
        callbackStarted = true
        const attemptedRevision = checkpointRevision
        if (storageReadOnly) {
          checkpointAttemptedRevision = attemptedRevision
          return
        }
        holdsSettingsWriteLock = true
        try {
          writeSettings()
        } finally {
          checkpointAttemptedRevision = attemptedRevision
          holdsSettingsWriteLock = false
        }
      })
      .catch(() => {
        persistenceError.value = '本机设置已写入恢复日志，主快照将在下次操作时重试'
      })
      .finally(() => {
        checkpointRequested = false
        if (
          callbackStarted &&
          !storeDisposed &&
          !storageReadOnly &&
          checkpointRevision > checkpointAttemptedRevision
        ) {
          requestSettingsCheckpoint()
        }
      })
  }

  function writeSettings(): boolean {
    if (typeof window === 'undefined') return true
    if (storageReadOnly) {
      persistenceError.value = FUTURE_SCHEMA_ERROR
      return false
    }
    try {
      const initialParsed = readSettingsForWrite()
      if (initialParsed.readOnly) {
        enterReadOnly(initialParsed.settings)
        return false
      }
      const initialJournalScan = readStoredSettingsJournals()
      journalCleanupBlocked = initialJournalScan.invalid
      if (initialJournalScan.future) {
        enterReadOnly(initialParsed.settings)
        return false
      }

      stageUnflushedOperation()
      if (!persistLocalJournal()) return false

      const parsed = readSettingsForWrite()
      if (parsed.readOnly) {
        enterReadOnly(parsed.settings)
        return false
      }
      const checkpointCandidate = holdsSettingsWriteLock ? pendingCheckpointCandidate : null
      const candidateWinsCheckpoint = Boolean(
        checkpointCandidate &&
        (clockStrictlyDominates(checkpointCandidate.syncClock, parsed.settings.syncClock) ||
          (clocksEqual(checkpointCandidate.syncClock, parsed.settings.syncClock) &&
            compareCheckpointCandidates(checkpointCandidate, parsed.settings) > 0)),
      )
      const settingsForReplay =
        checkpointCandidate && candidateWinsCheckpoint
          ? cloneStoredSettings(checkpointCandidate)
          : parsed.settings
      const initialScan = supportedSettingsJournals(settingsForReplay)
      if (!initialScan) return false
      const reconciliation = replaySettingsJournalsWithLocalCheckpoint(
        settingsForReplay,
        initialScan,
      )
      if (!reconciliation) return false
      const { scan, replayed } = reconciliation
      if (replayed.applied.length === 0 && !needsMigration) {
        if (
          holdsSettingsWriteLock &&
          !replayed.blocked &&
          (scan.records.length > 0 || candidateWinsCheckpoint)
        ) {
          return writeSnapshot(settingsForReplay)
        }
        lastSyncedSettings = cloneStoredSettings(parsed.settings)
        applySettings(replayed.settings)
        stableViewSettings = cloneStoredSettings(replayed.settings)
        persistenceError.value = journalCleanupBlocked
          ? '设置同步日志损坏或依赖不完整，已停止清理并保留最后合法状态'
          : ''
        if (scan.records.length > 0) scheduleSettingsCheckpoint()
        if (
          holdsSettingsWriteLock &&
          pendingCheckpointCandidate &&
          settingsSnapshotAcknowledges(parsed.settings, pendingCheckpointCandidate)
        ) {
          pendingCheckpointCandidate = null
        }
        return true
      }

      return writeSnapshot(replayed.settings)
    } catch {
      if (storageReadOnly) return false
      persistenceError.value = '本机存储写入失败，本次设置变更可能无法保留'
      return false
    }
  }

  function persist(deviceOnly = false): void {
    if (!scopeReady.value || awaitingCloud) {
      applySettings(stableViewSettings)
      return
    }
    if (deviceKey) {
      persistAccountSettings(deviceOnly)
      return
    }
    if (storageReadOnly) {
      applySettings(stableViewSettings)
      persistenceError.value = FUTURE_SCHEMA_ERROR
      return
    }
    if (!unflushedBaseline) unflushedBaseline = cloneStoredSettings(stableViewSettings)
    if (persistTimer) clearTimeout(persistTimer)
    persistTimer = setTimeout(() => {
      persistTimer = null
      writeSettings()
    }, 300)
  }

  /**
   * 标记一次绕过 debounce 的设置变更。
   *
   * 入门引导会一次性修改多个 ref，然后直接调用 persistImmediate。若没有
   * 先创建基线，persistImmediate 会误以为没有待写入的设置日志并提前返回。
   */
  function markSettingsDirtyForImmediatePersistence(): void {
    if (!unflushedBaseline) unflushedBaseline = cloneStoredSettings(stableViewSettings)
  }

  /**
   * 写入一份新的 canonical 快照并确认当前客户端的旧同步日志。
   *
   * “重置入门引导”包含“从自定义订阅切回全部来源”这一语义，无法用普通
   * 集合增量日志无歧义地表达（“全部来源”不是一个真实的来源列表）。因此
   * 重置时使用带递增同步时钟的快照，避免旧日志在下次启动时把设置恢复回来。
   */
  function forcePersistCurrentSnapshot(): boolean {
    if (typeof window === 'undefined') return true
    if (storageReadOnly) {
      persistenceError.value = FUTURE_SCHEMA_ERROR
      return false
    }
    if (persistTimer) {
      clearTimeout(persistTimer)
      persistTimer = null
    }

    const oldJournalKeys = new Set<string>([
      ...(persistedLocalJournalKey ? [persistedLocalJournalKey] : []),
      ...supersededLocalJournalKeys.keys(),
    ])
    const snapshot = createSnapshot()
    const nextSequence = Math.max(localSequence, syncSequence(currentSyncClock, syncClientId)) + 1
    snapshot.syncClock = mergeSyncClocks(snapshot.syncClock, currentSyncClock)
    snapshot.syncClock[syncClientId] = nextSequence
    snapshot.syncWriter = syncClientId

    localSequence = nextSequence
    currentSyncClock = Object.assign(
      Object.create(null) as Record<string, number>,
      snapshot.syncClock,
    )
    currentSyncWriter = syncClientId
    localJournal = createSettingsJournal(syncClientId)
    localJournalNeedsWrite = false
    persistedLocalJournalKey = null
    persistedLocalJournalRaw = null
    supersededLocalJournalKeys.clear()
    unflushedBaseline = null
    pendingCheckpointCandidate = null

    const stored = writeSnapshot(snapshot)
    if (!stored) return false

    for (const key of oldJournalKeys) {
      try {
        window.localStorage.removeItem(key)
      } catch {
        // 快照已包含重置后的状态；旧日志清理失败不会阻止本次重置生效。
      }
    }
    return true
  }

  /** 立即持久化（页面卸载前调用） */
  function persistImmediate(): boolean {
    if (!scopeReady.value || awaitingCloud || account.transitioning) return false
    if (!storageReadOnly) catalog.persist()
    if (deviceKey) return persistAccountSettings()
    if (persistTimer) {
      clearTimeout(persistTimer)
      persistTimer = null
    }
    if (storageReadOnly) {
      persistenceError.value = FUTURE_SCHEMA_ERROR
      return false
    }
    if (
      !unflushedBaseline &&
      !needsMigration &&
      materializeSettingsJournal(
        localJournal,
        syncSequence(lastSyncedSettings.syncClock, syncClientId),
      ) === null &&
      supersededLocalJournalKeys.size === 0
    ) {
      if (pendingCheckpointCandidate && supportsSettingsWriteLock()) {
        scheduleSettingsCheckpoint()
      }
      return true
    }
    return writeSettings()
  }

  function applySettings(settings: StoredSettings): void {
    currentSyncClock = Object.assign(
      Object.create(null) as Record<string, number>,
      settings.syncClock,
    )
    currentSyncWriter = settings.syncWriter
    applyPreferenceFields(settings)
    readIds.value = [...settings.readIds]
    darkMode.value = settings.darkMode
    notificationEnabled.value = settings.notificationEnabled
  }

  function applyPreferenceFields(settings: CloudSettings): void {
    subscriptionMode.value = settings.subscriptionMode
    subscribedDepts.value = [...settings.subscribedDepts]
    categoryMode.value = settings.categoryMode
    subscribedCategories.value = [...settings.subscribedCategories]
    blacklistKeywords.value = [...settings.blacklistKeywords]
    starredIds.value = [...settings.starredIds]
    starredFolderMap.value = Object.assign(Object.create(null), settings.starredFolderMap)
    pinnedIds.value = [...settings.pinnedIds]
    const tags: Record<string, string[]> = Object.create(null)
    for (const [id, list] of Object.entries(settings.customTags)) tags[id] = [...list]
    customTags.value = tags
    folders.value = settings.folders.map((folder) => ({ ...folder }))
  }

  function applyCloudSettings(settings: CloudSettings): void {
    if (
      !deviceKey ||
      awaitingCloud ||
      account.transitioning ||
      account.user?.id !== accountId.value
    )
      return
    if (!catalog.live.value) registerSources(settings.subscribedDepts)
    applyPreferenceFields(settings)
  }

  let mediaQuery: MediaQueryList | null = null
  const onSystemThemeChange = (event: MediaQueryListEvent) => {
    systemPrefersDark.value = event.matches
  }
  const onStorage = (event: StorageEvent) => {
    if (event.key?.startsWith(USER_SETTINGS_JOURNAL_NAMESPACE)) {
      if (storageReadOnly) return
      if (persistTimer) {
        clearTimeout(persistTimer)
        persistTimer = null
      }
      writeSettings()
      return
    }
    if (event.key !== USER_SETTINGS_STORAGE_KEY) return
    try {
      const parsed =
        event.newValue === null
          ? { settings: createDefaultSettings(), readOnly: false, needsMigration: false }
          : parseSettingsValue(event.newValue)
      if (parsed.readOnly) {
        if (persistTimer) {
          clearTimeout(persistTimer)
          persistTimer = null
        }
        enterReadOnly(parsed.settings)
        return
      }

      const remoteSettings = parsed.settings
      const compatibilityScan = readStoredSettingsJournals()
      journalCleanupBlocked = compatibilityScan.invalid
      if (compatibilityScan.future) {
        enterReadOnly(remoteSettings)
        return
      }
      if (
        event.newValue !== null &&
        clockStrictlyDominates(currentSyncClock, remoteSettings.syncClock)
      ) {
        const currentRaw = window.localStorage.getItem(USER_SETTINGS_STORAGE_KEY)
        if (currentRaw === event.newValue) {
          stageUnflushedOperation()
          if (!persistLocalJournal()) return
          const currentSettings = createSnapshot()
          const initialScan = supportedSettingsJournals(currentSettings)
          if (!initialScan) return
          const reconciliation = replaySettingsJournalsWithLocalCheckpoint(
            currentSettings,
            initialScan,
          )
          if (!reconciliation) return
          writeSnapshot(reconciliation.replayed.settings)
        }
        return
      }
      if (persistTimer) {
        clearTimeout(persistTimer)
        persistTimer = null
      }
      storageReadOnly = false
      needsMigration = parsed.needsMigration
      stageUnflushedOperation()
      if (!persistLocalJournal()) return
      const initialScan = supportedSettingsJournals(remoteSettings)
      if (!initialScan) return
      const reconciliation = replaySettingsJournalsWithLocalCheckpoint(remoteSettings, initialScan)
      if (!reconciliation) return
      const { replayed } = reconciliation

      if (
        replayed.applied.length === 0 &&
        clocksEqual(currentSyncClock, remoteSettings.syncClock) &&
        compareSyncClientIds(currentSyncWriter, remoteSettings.syncWriter) > 0
      ) {
        const currentRaw = window.localStorage.getItem(USER_SETTINGS_STORAGE_KEY)
        if (currentRaw === event.newValue) writeSnapshot(createSnapshot())
        return
      }

      lastSyncedSettings = cloneStoredSettings(remoteSettings)
      applySettings(replayed.settings)
      stableViewSettings = cloneStoredSettings(replayed.settings)
      persistenceError.value = replayed.blocked
        ? '设置同步日志损坏或依赖不完整，已停止清理并保留最后合法状态'
        : ''
      if (replayed.applied.length > 0 || needsMigration) {
        writeSnapshot(replayed.settings)
      }
    } catch {
      if (storageReadOnly) return
      if (!inspectStorageForWrite()) return
      const currentRaw = window.localStorage.getItem(USER_SETTINGS_STORAGE_KEY)
      try {
        stageUnflushedOperation()
        if (!persistLocalJournal()) return
        const initialScan = supportedSettingsJournals(lastSyncedSettings)
        if (!initialScan) return
        const reconciliation = replaySettingsJournalsWithLocalCheckpoint(
          lastSyncedSettings,
          initialScan,
        )
        if (!reconciliation) return
        const { replayed: repaired } = reconciliation
        const localSaved = currentRaw === event.newValue ? writeSnapshot(repaired.settings) : true
        if (localSaved) {
          persistenceError.value = '其他页签传来的设置无效，已保留当前设置并修复本机存储'
        }
      } catch {
        if (storageReadOnly) return
        persistenceError.value = '本机存储写入失败，本次设置变更可能无法保留'
      }
    }
  }

  if (typeof window !== 'undefined') {
    if (typeof window.matchMedia === 'function') {
      mediaQuery = window.matchMedia('(prefers-color-scheme: dark)')
      systemPrefersDark.value = mediaQuery.matches
      mediaQuery.addEventListener('change', onSystemThemeChange)
    }
  }

  function startGuestPersistence(saved: StoredSettings): void {
    if (typeof window === 'undefined') return
    window.addEventListener('beforeunload', persistImmediate)
    window.addEventListener('pagehide', persistImmediate)
    window.addEventListener('storage', onStorage)

    if (!storageReadOnly) {
      try {
        const scan = supportedSettingsJournals(saved)
        if (scan) {
          const recovered = replaySettingsJournals(saved, scan.records)
          if (recovered.blocked) {
            persistenceError.value = '设置同步日志损坏或依赖不完整，已停止清理并保留最后合法状态'
            applySettings(recovered.settings)
            stableViewSettings = cloneStoredSettings(recovered.settings)
          }
          if (recovered.applied.length > 0 || needsMigration) {
            writeSnapshot(recovered.settings)
          }
        }
      } catch {
        if (!storageReadOnly) {
          persistenceError.value = '本机设置恢复失败，部分未同步变更可能无法保留'
        }
      }
    }
  }

  onScopeDispose(() => {
    storeDisposed = true
    if (persistTimer) clearTimeout(persistTimer)
    mediaQuery?.removeEventListener('change', onSystemThemeChange)
    if (typeof window !== 'undefined' && scopeReady.value && !deviceKey) {
      window.removeEventListener('beforeunload', persistImmediate)
      window.removeEventListener('pagehide', persistImmediate)
      window.removeEventListener('storage', onStorage)
    }
  })

  // ---- 操作 ----
  function completeOnboarding(config: OnboardingConfig): void {
    if (!scopeReady.value || deviceKey) return
    const identity: OnboardingIdentity =
      config.identity === 'freshman' ||
      config.identity === 'undergraduate' ||
      config.identity === 'postgraduate' ||
      config.identity === 'custom'
        ? config.identity
        : 'custom'
    const channels = Array.from(
      new Set(
        (Array.isArray(config.channels) ? config.channels : [])
          .map(normalizeDepartmentName)
          .filter((channel): channel is string => channel !== null),
      ),
    ).slice(0, MAX_STORED_ITEMS)
    const keywords = Array.from(
      new Set(
        (Array.isArray(config.keywords) ? config.keywords : [])
          .filter((keyword): keyword is string => typeof keyword === 'string')
          .map((keyword) => keyword.trim())
          .filter((keyword) => keyword.length > 0 && keyword.length <= 200),
      ),
    ).slice(0, MAX_STORED_ITEMS)
    const categories = Array.from(
      new Set(
        (Array.isArray(config.categories) ? config.categories : []).filter(
          (category): category is NoticeCategoryKey => isNoticeCategoryKey(category),
        ),
      ),
    )

    if (!catalog.live.value) registerSources(channels)
    markSettingsDirtyForImmediatePersistence()
    subscriptionMode.value = channels.length === 0 ? 'all' : 'custom'
    subscribedDepts.value = channels
    categoryMode.value = categories.length === 0 ? 'all' : 'custom'
    subscribedCategories.value = categories
    blacklistKeywords.value = keywords
    userIdentity.value = identity
    hasOnboarded.value = true

    const onboardingStored = [
      writeOnboardingItem(ONBOARDING_FLAG_STORAGE_KEY, 'true'),
      writeOnboardingItem(ONBOARDING_IDENTITY_STORAGE_KEY, identity),
      writeOnboardingItem(ONBOARDING_CHANNELS_STORAGE_KEY, JSON.stringify(channels)),
      writeOnboardingItem(ONBOARDING_CATEGORIES_STORAGE_KEY, JSON.stringify(categories)),
      writeOnboardingItem(ONBOARDING_KEYWORDS_STORAGE_KEY, JSON.stringify(keywords)),
    ].every(Boolean)
    const settingsStored = persistImmediate()
    if ((!onboardingStored || !settingsStored) && !persistenceError.value) {
      persistenceError.value = '入门设置保存失败，请检查浏览器存储权限'
    }
  }

  function resetOnboarding(): void {
    if (!scopeReady.value || deviceKey) return
    hasOnboarded.value = false
    userIdentity.value = 'freshman'

    // 重置入门引导应同时清除它管理的 canonical 偏好，不能只删除显示标记。
    // 收藏、已读、置顶和收藏夹属于独立的用户数据，必须保留。
    subscriptionMode.value = 'all'
    subscribedDepts.value = []
    categoryMode.value = 'all'
    subscribedCategories.value = []
    blacklistKeywords.value = []

    const onboardingCleared = [
      ONBOARDING_FLAG_STORAGE_KEY,
      ONBOARDING_IDENTITY_STORAGE_KEY,
      ONBOARDING_CHANNELS_STORAGE_KEY,
      ONBOARDING_CATEGORIES_STORAGE_KEY,
      ONBOARDING_KEYWORDS_STORAGE_KEY,
    ]
      .map(removeOnboardingItem)
      .every(Boolean)
    const settingsStored = forcePersistCurrentSnapshot()
    if ((!onboardingCleared || !settingsStored) && !persistenceError.value) {
      persistenceError.value = '无法重置入门引导，请检查浏览器存储权限'
    }
  }

  type SourceEntries = Parameters<typeof catalog.update>[0]
  function registerSources(entries: SourceEntries): void {
    catalog.update(entries, false)
  }

  function replaceAvailableSources(entries: SourceEntries): void {
    catalog.update(entries, true)
  }

  function toggleDepartment(dept: string): void {
    const normalizedDept = normalizeDepartmentName(dept)
    if (!normalizedDept) return

    // Unavailable subscriptions are not toggleable from the catalog, but the
    // subscription page must still let the user remove them.
    if (subscriptionMode.value === 'custom' && subscribedChannels.value.includes(normalizedDept)) {
      subscribedDepts.value = subscribedDepts.value.filter(
        (source) => catalog.resolve(source).name !== normalizedDept,
      )
      if (subscribedDepts.value.length === 0) subscriptionMode.value = 'all'
      persist()
      return
    }

    if (!catalog.available.value.has(normalizedDept)) return
    if (subscriptionMode.value === 'all') {
      subscriptionMode.value = 'custom'
      subscribedDepts.value = [...catalog.available.value.keys()].filter(
        (name) => name !== normalizedDept,
      )
      if (!subscribedDepts.value.length) subscriptionMode.value = 'all'
      persist()
      return
    }

    subscribedDepts.value.push(normalizedDept)
    persist()
  }

  function subscribeAllSources(): void {
    if (
      !scopeReady.value ||
      awaitingCloud ||
      account.transitioning ||
      subscriptionMode.value === 'all'
    )
      return
    subscriptionMode.value = 'all'
    subscribedDepts.value = []
    persist()
  }

  function toggleCategory(category: NoticeCategoryKey): void {
    if (stageTheme.value || !isNoticeCategoryKey(category)) return
    if (categoryMode.value === 'all') {
      categoryMode.value = 'custom'
      subscribedCategories.value = VALID_CATEGORY_ORDER.filter((item) => item !== category)
      persist()
      return
    }

    const index = subscribedCategories.value.indexOf(category)
    if (index >= 0) {
      if (subscribedCategories.value.length === 1) return
      subscribedCategories.value.splice(index, 1)
    } else subscribedCategories.value.push(category)

    if (subscribedCategories.value.length === VALID_CATEGORY_ORDER.length) {
      categoryMode.value = 'all'
      subscribedCategories.value = []
    }
    persist()
  }

  function subscribeAllCategories(): void {
    if (stageTheme.value || categoryMode.value === 'all') return
    categoryMode.value = 'all'
    subscribedCategories.value = []
    persist()
  }

  function addKeyword(keyword: string): void {
    const kw = keyword.trim()
    if (!kw || kw.length > 200 || blacklistKeywords.value.includes(kw)) return
    if (blacklistKeywords.value.length >= MAX_STORED_ITEMS) {
      persistenceError.value = `关键词最多保存 ${MAX_STORED_ITEMS} 项`
      return
    }
    if (kw) {
      blacklistKeywords.value.push(kw)
      persist()
    }
  }

  function removeKeyword(keyword: string): void {
    const idx = blacklistKeywords.value.indexOf(keyword)
    if (idx >= 0) {
      blacklistKeywords.value.splice(idx, 1)
      persist()
    }
  }

  function addStar(id: string): boolean {
    if (starredIds.value.length >= MAX_STORED_ITEMS) {
      persistenceError.value = `收藏最多保存 ${MAX_STORED_ITEMS} 条`
      return false
    }
    starredIds.value.push(id)
    const notice = noticeCache.value.get(id)
    if (notice) void writeFavoriteCards([notice])
    return true
  }

  function toggleStar(id: string, folderId?: string): void {
    if (!isValidNoticeId(id)) return
    const idx = starredIds.value.indexOf(id)
    if (idx >= 0) {
      starredIds.value.splice(idx, 1)
      delete starredFolderMap.value[id]
    } else {
      if (!addStar(id)) return
      starredFolderMap.value[id] =
        folderId && folders.value.some((folder) => folder.id === folderId) ? folderId : 'default'
    }
    persist()
  }

  function togglePin(id: string): void {
    if (!isValidNoticeId(id)) return
    const idx = pinnedIds.value.indexOf(id)
    if (idx >= 0) {
      pinnedIds.value.splice(idx, 1)
    } else {
      if (pinnedIds.value.length >= MAX_STORED_ITEMS) {
        persistenceError.value = `置顶最多保存 ${MAX_STORED_ITEMS} 条`
        return
      }
      pinnedIds.value.push(id)
    }
    persist()
  }

  function addCustomTag(id: string, tag: string): void {
    const normalizedTag = tag.trim()
    if (!isValidNoticeId(id) || normalizedTag.length === 0 || normalizedTag.length > 50) {
      return
    }
    if (!Object.hasOwn(customTags.value, id)) {
      if (Object.keys(customTags.value).length >= MAX_STORED_ITEMS) {
        persistenceError.value = `自定义标签最多关联 ${MAX_STORED_ITEMS} 条通知`
        return
      }
      customTags.value[id] = []
    }
    if (
      customTags.value[id].length < MAX_TAGS_PER_NOTICE &&
      !customTags.value[id].includes(normalizedTag)
    ) {
      customTags.value[id].push(normalizedTag)
      persist()
    }
  }

  function removeCustomTag(id: string, tag: string): void {
    const tags = Object.hasOwn(customTags.value, id) ? customTags.value[id] : undefined
    if (tags) {
      const idx = tags.indexOf(tag)
      if (idx >= 0) {
        tags.splice(idx, 1)
        if (tags.length === 0) {
          delete customTags.value[id]
        }
        persist()
      }
    }
  }

  function moveToFolder(id: string, folderId: string): void {
    if (!isValidNoticeId(id)) return
    const targetFolderId = folders.value.some((folder) => folder.id === folderId)
      ? folderId
      : 'default'
    if (!starredSet.value.has(id) && !addStar(id)) return
    starredFolderMap.value[id] = targetFolderId
    persist()
  }

  function getStarredInFolder(folderId: string): string[] {
    return starredIds.value.filter((id) => starredFolderMap.value[id] === folderId)
  }

  function addFolder(name: string, icon: string): Folder | null {
    if (!scopeReady.value || awaitingCloud) return null
    if (storageReadOnly) {
      persistenceError.value = FUTURE_SCHEMA_ERROR
      return null
    }
    if (folders.value.length >= USER_FOLDER_LIMIT) {
      persistenceError.value = `最多只能创建 ${USER_FOLDER_LIMIT} 个收藏夹`
      return null
    }
    const createdAt = Date.now()
    folderIdSequence += 1
    let id = `folder-${syncClientId}-${folderIdSequence.toString(36)}`
    while (folders.value.some((folder) => folder.id === id)) {
      folderIdSequence += 1
      id = `folder-${syncClientId}-${folderIdSequence.toString(36)}`
    }
    const folder: Folder = {
      id,
      name: name.trim().slice(0, 100) || '未命名收藏夹',
      icon: normalizeFolderIcon(icon),
      createdAt,
    }
    folders.value.push(folder)
    persist()
    return folder
  }

  function removeFolder(folderId: string): void {
    if (folderId === 'default') return
    starredIds.value.forEach((id) => {
      if (starredFolderMap.value[id] === folderId) {
        starredFolderMap.value[id] = 'default'
      }
    })
    folders.value = folders.value.filter((f) => f.id !== folderId)
    persist()
  }

  function renameFolder(folderId: string, newName: string): void {
    const folder = folders.value.find((f) => f.id === folderId)
    const normalizedName = newName.trim().slice(0, 100)
    if (folder && normalizedName) {
      folder.name = normalizedName
      persist()
    }
  }

  function markRead(id: string): void {
    if (!isValidNoticeId(id)) return
    if (!scopeReady.value) {
      if (pendingReadIds.size >= MAX_STORED_ITEMS) {
        const oldest = pendingReadIds.values().next().value
        if (oldest !== undefined) pendingReadIds.delete(oldest)
      }
      pendingReadIds.add(id)
      return
    }
    if (!readIds.value.includes(id)) {
      readIds.value.push(id)
      if (readIds.value.length > MAX_STORED_ITEMS) readIds.value.shift()
      persist(true)
    }
  }

  function markCachedNoticesRead(): void {
    const unread = Array.from(noticeCache.value.keys()).filter((id) => !readSet.value.has(id))
    if (!unread.length) return
    readIds.value = readIds.value.concat(unread).slice(-MAX_STORED_ITEMS)
    persist(true)
  }

  function setDarkMode(mode: DarkMode): void {
    if (darkMode.value === mode) return
    darkMode.value = mode
    persist(true)
  }

  function setNotificationEnabled(enabled: boolean): void {
    if (notificationEnabled.value === enabled) return
    notificationEnabled.value = enabled
    persist(true)
  }

  /** 导出全部用户偏好为 JSON 字符串（含版本号，便于重新导入）。 */
  function exportSettings(): string {
    const payload: Record<string, unknown> = {
      schemaVersion: USER_SETTINGS_SCHEMA_VERSION,
      exportedAt: new Date().toISOString(),
      subscriptionMode: subscriptionMode.value,
      subscribedDepts: [...subscribedChannels.value],
      sourceSelections: catalog.records.value,
      categoryMode: categoryMode.value,
      subscribedCategories: [...subscribedCategories.value],
      blacklistKeywords: [...blacklistKeywords.value],
      starredIds: [...starredIds.value],
      starredFolderMap: Object.assign({}, starredFolderMap.value),
      readIds: [...readIds.value],
      pinnedIds: [...pinnedIds.value],
      customTags: Object.fromEntries(
        Object.entries(customTags.value).map(([id, tags]) => [id, [...tags]]),
      ),
      darkMode: darkMode.value,
      folders: folders.value.map((folder) => ({ ...folder })),
      notificationEnabled: notificationEnabled.value,
    }
    return JSON.stringify(payload, null, 2)
  }

  /** 导入偏好 JSON：校验后作为新的本地基线快照写入并应用。 */
  function importSettings(json: string): { ok: boolean; message: string } {
    if (!scopeReady.value) return { ok: false, message: '请等待账号状态确认后再导入本机偏好备份' }
    if (deviceKey) return { ok: false, message: '请退出账号后再导入本机偏好备份' }
    try {
      const parsed = parseSettingsValue(json)
      if (parsed.readOnly) return { ok: false, message: FUTURE_SCHEMA_ERROR }
      if (storageReadOnly || typeof window === 'undefined') {
        return { ok: false, message: FUTURE_SCHEMA_ERROR }
      }

      const stored = readSettingsForWrite()
      if (stored.readOnly) {
        enterReadOnly(stored.settings)
        return { ok: false, message: FUTURE_SCHEMA_ERROR }
      }
      const scan = readStoredSettingsJournals()
      if (scan.future) {
        enterReadOnly(stored.settings)
        return { ok: false, message: FUTURE_SCHEMA_ERROR }
      }

      // 导入是“替换”而不是普通的增量修改。先让新快照确认所有已存在的
      // 合法日志，再删除这些日志；即使清理失败，旧操作也不会在重载时复活。
      const settings = cloneStoredSettings(parsed.settings)
      let acknowledgedClock = mergeSyncClocks(settings.syncClock, currentSyncClock)
      acknowledgedClock = mergeSyncClocks(acknowledgedClock, stored.settings.syncClock)
      for (const { journal, sequence } of scan.records) {
        acknowledgedClock = mergeSyncClocks(acknowledgedClock, journal.dependencyClock)
        acknowledgedClock[journal.clientId] = Math.max(
          syncSequence(acknowledgedClock, journal.clientId),
          sequence,
        )
      }
      if (!Object.hasOwn(acknowledgedClock, syncClientId)) {
        acknowledgedClock[syncClientId] = 0
      }
      if (Object.keys(acknowledgedClock).length > MAX_SYNC_CLIENTS) {
        throw new RangeError('设置同步记录过多，无法安全导入')
      }
      const acknowledgedLocalSequence = Math.max(
        localSequence,
        syncSequence(acknowledgedClock, syncClientId),
      )
      if (acknowledgedLocalSequence >= Number.MAX_SAFE_INTEGER) {
        throw new RangeError('设置同步序号已达到上限，无法安全导入')
      }
      const nextSequence = acknowledgedLocalSequence + 1
      acknowledgedClock[syncClientId] = nextSequence
      settings.syncClock = acknowledgedClock
      settings.syncWriter = syncClientId

      const serialized = JSON.stringify(settings)
      window.localStorage.setItem(USER_SETTINGS_STORAGE_KEY, serialized)
      if (window.localStorage.getItem(USER_SETTINGS_STORAGE_KEY) !== serialized) {
        throw new Error('导入设置写入后校验失败')
      }

      if (persistTimer) {
        clearTimeout(persistTimer)
        persistTimer = null
      }
      applySettings(settings)
      catalog.restore(parsed.sourceSelections)
      if (!catalog.live.value) registerSources(settings.subscribedDepts)
      stageTheme.value = null
      // 重置本地同步状态，使导入内容成为新的基线。
      localSequence = nextSequence
      lastSyncedSettings = cloneStoredSettings(settings)
      stableViewSettings = cloneStoredSettings(settings)
      localJournal = createSettingsJournal(syncClientId)
      localJournalNeedsWrite = false
      persistedLocalJournalKey = null
      persistedLocalJournalRaw = null
      supersededLocalJournalKeys.clear()
      unflushedBaseline = null
      pendingCheckpointCandidate = null
      needsMigration = false
      journalCleanupBlocked = scan.invalid
      persistenceError.value = scan.invalid
        ? '设置同步日志损坏，已保留损坏记录并导入新的设置快照'
        : ''

      for (const record of scan.records) {
        try {
          if (window.localStorage.getItem(record.key) === record.raw) {
            window.localStorage.removeItem(record.key)
          }
        } catch {
          // 新快照已经确认该日志；残留记录不会再次被回放。
        }
      }
      return {
        ok: true,
        message: parsed.needsMigration ? '已导入并迁移到当前版本' : '偏好设置已导入',
      }
    } catch (error) {
      return {
        ok: false,
        message: error instanceof Error ? error.message : '偏好导入失败',
      }
    }
  }

  /** 清空全部已读记录。 */
  function clearReadHistory(): void {
    if (readIds.value.length === 0) return
    readIds.value = []
    persist(true)
  }

  /** 缓存通知数据供跨页面使用 */
  function cacheNotice(notice: NoticeItem): void {
    noticeCache.value.delete(notice.id)
    noticeCache.value.set(notice.id, notice)
    if (noticeCache.value.size > MAX_NOTICE_CACHE_ITEMS) {
      const oldestId = noticeCache.value.keys().next().value
      if (oldestId !== undefined) noticeCache.value.delete(oldestId)
    }
  }

  function cacheNotices(notices: NoticeItem[]): void {
    for (const notice of notices) cacheNotice(notice)
  }

  function getCachedNotice(id: string): NoticeItem | undefined {
    const notice = noticeCache.value.get(id)
    if (notice) {
      noticeCache.value.delete(id)
      noticeCache.value.set(id, notice)
    }
    return notice
  }

  function clearPersistenceError(): void {
    persistenceError.value = storageReadOnly ? FUTURE_SCHEMA_ERROR : ''
  }

  function initializeScope(): void {
    if (account.transitioning) return
    // Only a completed startup may activate persistent settings. Later account
    // changes retire this page; they must not repurpose its existing store.
    accountId.value = account.user?.id ?? null
    deviceKey = accountId.value ? `notifai-account-device:${accountId.value}` : null
    awaitingCloud = deviceKey !== null && !account.cloudReady
    const loaded = deviceKey
      ? {
          settings: {
            ...loadDeviceSettings(deviceKey),
            ...(account.cloudReady ? account.initialSettings : null),
          },
          error: '',
          readOnly: false,
          needsMigration: false,
        }
      : loadSettings()

    const settings = loaded.settings
    lastSyncedSettings = cloneStoredSettings(settings)
    stableViewSettings = cloneStoredSettings(settings)
    localSequence = syncSequence(settings.syncClock, syncClientId)
    storageReadOnly = loaded.readOnly
    needsMigration = loaded.needsMigration
    persistenceError.value = loaded.error
    applySettings(settings)
    catalog.initialize(accountId.value)
    if (!catalog.live.value) registerSources(settings.subscribedDepts)
    hasOnboarded.value = deviceKey !== null || readOnboardingFlag()
    userIdentity.value = deviceKey ? 'custom' : readOnboardingIdentity()
    if (deviceKey) deviceBaseline = serializeDeviceSettings()
    else startGuestPersistence(settings)

    scopeReady.value = true
    if (!awaitingCloud) {
      if (!storageReadOnly) catalog.persist()
      for (const id of pendingReadIds) markRead(id)
    }
    pendingReadIds.clear()
  }

  watch(catalog.records, () => {
    if (scopeReady.value && !awaitingCloud && !storageReadOnly && !account.transitioning)
      catalog.persist()
  })

  if (startup && !startup.value) watch(startup, initializeScope, { once: true })
  else initializeScope()

  return {
    // 状态
    accountId,
    scopeReady,
    subscriptionMode,
    subscribedDepts: subscribedChannels,
    subscribedSourceIds,
    effectiveSubscribedSourceIds,
    resolveSourceName: (name: string) => catalog.resolve(name).name,
    effectiveSubscribedDepts,
    unavailableSubscriptions,
    stageTheme,
    setStageTheme,
    categoryMode: visibleCategoryMode,
    subscribedCategories: visibleCategories,
    blacklistKeywords,
    starredIds,
    starredFolderMap,
    readIds,
    pinnedIds,
    customTags,
    darkMode,
    folders,
    notificationEnabled,
    persistenceError,
    hasOnboarded,
    userIdentity,
    subscribedChannels,
    blackKeywords,
    noticeCache,
    // 查询
    isSubscribed,
    isCategorySubscribed,
    isStarred,
    isRead,
    isPinned,
    isDark,
    allCustomTags,
    // 操作
    applyCloudSettings,
    completeOnboarding,
    resetOnboarding,
    registerSources,
    replaceAvailableSources,
    toggleDepartment,
    subscribeAllSources,
    toggleCategory,
    subscribeAllCategories,
    addKeyword,
    removeKeyword,
    toggleStar,
    togglePin,
    addCustomTag,
    removeCustomTag,
    moveToFolder,
    getStarredInFolder,
    addFolder,
    removeFolder,
    renameFolder,
    markRead,
    markCachedNoticesRead,
    setDarkMode,
    setNotificationEnabled,
    exportSettings,
    importSettings,
    clearReadHistory,
    persistImmediate,
    cacheNotice,
    cacheNotices,
    getCachedNotice,
    clearPersistenceError,
  }
})
