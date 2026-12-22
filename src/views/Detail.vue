<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { mdiBookmark, mdiBookmarkOutline } from '@mdi/js'
import { useUserSettingsStore } from '../stores/userSettings'
import { useAccountStore } from '../stores/account'
import { useRecommendationFeedbackStore } from '../stores/recommendationFeedback'
import { ApiConfigurationError, fetchNoticeById } from '../utils/request'
import { getNoticeCategoryName, getNoticeContentTypeName } from '../types/notice'
import type { NoticeItem } from '../types/notice'
import ShareDialog from '../components/ShareDialog.vue'
import RecommendationDismissalDialog from '../components/RecommendationDismissalDialog.vue'
import FolderDialog from '../components/FolderDialog.vue'
import ImagePreview from '../components/ImagePreview.vue'
import SkeletonLoader from '../components/SkeletonLoader.vue'
import { useSnackbar } from '../composables/useSnackbar'
import { copyText } from '../utils/share'
import { DataValidationError, normalizeHttpUrl } from '../utils/validation'
import { sanitizeNoticeContent } from '../utils/sanitizeNoticeContent'
import { getAttachmentIcon } from '../utils/attachmentIcon'
import { formatLocalTimestamp } from '../utils/date'
import { readNoticeDetailCache, writeNoticeDetailCache } from '../utils/noticeFeedCache'
import AppBanner from '../components/AppBanner.vue'
import AnalysisPanel from '../components/AnalysisPanel.vue'
import TaskEditor from '../components/TaskEditor.vue'
import RelatedNotices from '../components/RelatedNotices.vue'
import NoticeCorrection from '../components/NoticeCorrection.vue'
import ReportIssue from '../components/ReportIssue.vue'
import SessionActions from '../components/SessionActions.vue'
import { statusLabels } from '../components/detailSchedule'
import { useResource } from '../discovery/useResource'
import { actionable, beijingMinute, fetchSchedule, type Session } from '../schedule/api'
import { features } from '../schedule/features'

defineProps<{ actionTarget?: HTMLElement | null }>()

const route = useRoute()
const router = useRouter()
const store = useUserSettingsStore()
const account = useAccountStore()
const feedback = useRecommendationFeedbackStore()
const snackbar = useSnackbar()

const notice = ref<NoticeItem | null>(null)
const article = ref<HTMLElement | null>(null)
const overview = ref<HTMLElement>()
const timetable = ref<HTMLElement>()
const original = ref<HTMLElement>()
const attachments = ref<HTMLElement>()
const showIssue = ref(false)
function jumpTo(section?: HTMLElement) {
  section?.focus({ preventScroll: true })
  section?.scrollIntoView({ block: 'start' })
}
const schedule = useResource<Session[]>()
const now = ref(beijingMinute())
const sessions = computed(() => schedule.data.value ?? [])
const selected = computed(() => {
  const { session, action } = route.query
  if (!session && !action) return undefined
  return sessions.value.find(
    (item) =>
      (!session || item.id === session) &&
      (!action || item.actions.some((entry) => entry.id === action)),
  )
})
// The extractor labels unclassified ranges (e.g. a database trial) 办理时段.
// Only show windows with a specific action, even for previously indexed notices.
const schedules = computed(() =>
  sessions.value.flatMap((session) => {
    const actions = session.actions.filter(
      (a) =>
        a.kind !== 'other' &&
        a.kind !== 'publication' &&
        !(a.kind === 'window' && (!a.label || a.label === '办理时段')),
    )
    if (!session.category && !actions.some((a) => a.kind !== 'result')) return []
    return [actions.length === session.actions.length ? session : { ...session, actions }]
  }),
)
const ordered = computed(() => {
  const rows = schedules.value.map((session, i) => ({
    session,
    ordinal: schedules.value.length > 1 ? i + 1 : 0,
  }))
  const index = rows.findIndex(({ session }) => session.id === selected.value?.id)
  if (index > 0) rows.unshift(...rows.splice(index, 1))
  return rows
})
const current = computed(
  () => selected.value || (sessions.value.length === 1 ? sessions.value[0] : undefined),
)
const hasActions = computed(() => schedules.value.some((item) => item.actions.length > 0))
// Do not reintroduce an unclassified range as a legacy deadline in the summary.
const hasSchedule = computed(() => sessions.value.some((item) => item.actions.length > 0))
// Share only the server's verified projection, never a single legacy deadline.
const shareNotice = computed(() => {
  const item = notice.value
  if (!item) return null
  const phases = item.deadlineOccurrences?.filter(
    (phase) =>
      !sessions.value.length ||
      sessions.value.some(
        (s) =>
          s.status === 'active' &&
          s.actions.some(
            (a) =>
              a.id === phase.occurrenceId &&
              actionable(a) &&
              a.date === phase.date &&
              a.time === (phase.time || ''),
          ),
      ),
  )
  return { ...item, deadline: phases?.[0]?.date ?? null, deadlineOccurrences: phases ?? [] }
})

watch(hasActions, (enabled, _, cleanup) => {
  if (!enabled) return
  let timer: number
  function update() {
    window.clearTimeout(timer)
    now.value = beijingMinute()
    timer = window.setTimeout(update, 60000 - (Date.now() % 60000))
  }
  update()
  document.addEventListener('visibilitychange', update)
  cleanup(() => {
    window.clearTimeout(timer)
    document.removeEventListener('visibilitychange', update)
  })
})

function locateEvidence(text: string) {
  const root = article.value
  if (!root) {
    jumpTo(original.value)
    return
  }
  // A single quoted sentence can span emphasis, links and table cells.
  const body = root.textContent?.replace(/\s/g, '') || ''
  let quote = text.replace(/\s/g, '')
  let start = body.indexOf(quote)
  if (start < 0) {
    quote = quote.replace(/\[([^\]]+)\]\([^)]+\)/g, '$1').replace(/[*_`#|]/g, '')
    start = body.indexOf(quote)
  }
  if (start >= 0 && quote) {
    const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
    const range = document.createRange()
    let offset = 0
    for (let node = nodes.nextNode(); node; node = nodes.nextNode()) {
      const content = node.textContent || ''
      for (let i = 0; i < content.length; i++) {
        if (/\s/.test(content[i]!)) continue
        if (offset === start) range.setStart(node, i)
        if (++offset !== start + quote.length) continue
        range.setEnd(node, i + 1)
        const target = range.startContainer.parentElement
        for (let parent = target; parent && parent !== root; parent = parent.parentElement) {
          if (parent instanceof HTMLDetailsElement) parent.open = true
        }
        root.focus({ preventScroll: true })
        target?.scrollIntoView({ block: 'center', inline: 'nearest' })
        // A single paragraph with line breaks can span several screens.
        const bounds = range.getBoundingClientRect?.()
        if (bounds && bounds.height > 0) {
          const center = bounds.top + Math.min(bounds.height, window.innerHeight / 2) / 2
          window.scrollBy({ top: center - window.innerHeight / 2 })
        }
        const selection = window.getSelection()
        selection?.removeAllRanges()
        selection?.addRange(range)
        return
      }
    }
  }
  snackbar.showInfo('原文排版与摘录不同，请在通知原文中核对。')
  jumpTo(original.value)
}
const loading = ref(true)
const refreshing = ref(false)
const loadError = ref('')
const detailCacheStale = ref(false)
const dismissalDialog = ref<InstanceType<typeof RecommendationDismissalDialog> | null>(null)
const showShare = ref(false)
const showFolder = ref(false)
const showImagePreview = ref(false)
const previewImages = ref<string[]>([])
const previewIndex = ref(0)
let loadSequence = 0
let loadController: AbortController | null = null

const noticeId = computed(() => notice.value?.id ?? null)
const feedbackUserId = computed(() =>
  store.scopeReady && account.cloudReady && !account.transitioning && !account.loggingOut
    ? (account.user?.id ?? null)
    : null,
)
const interest = computed(() =>
  noticeId.value ? (feedback.interests[noticeId.value] ?? null) : null,
)
const isPinned = computed(() => (noticeId.value ? store.isPinned(noticeId.value) : false))
const isStarred = computed(() => (noticeId.value ? store.isStarred(noticeId.value) : false))

watch(
  [noticeId, feedbackUserId],
  ([id, userId], _, onCleanup) => {
    if (!id || !userId) return
    const controller = new AbortController()
    onCleanup(() => controller.abort())
    void feedback.load(userId, [id], controller.signal)
  },
  { immediate: true },
)

function toggleInterest(): void {
  const id = noticeId.value
  if (id && feedbackUserId.value) void feedback.toggle(feedbackUserId.value, id, 'interested')
}

function togglePin(): void {
  if (noticeId.value) store.togglePin(noticeId.value)
}

function getLoadErrorMessage(error: unknown): string {
  if (error instanceof ApiConfigurationError) return error.message
  if (error instanceof DataValidationError) return `通知数据校验失败：${error.message}`
  if (error instanceof Error && error.message === '通知不存在') return error.message
  return '加载通知详情失败，请检查网络后重试'
}

const crawlTime = computed(() => formatLocalTimestamp(notice.value?.lastCrawl))

async function loadNotice(): Promise<void> {
  const sequence = ++loadSequence
  loadController?.abort()
  const controller = new AbortController()
  loadController = controller
  loading.value = true
  refreshing.value = false
  notice.value = null
  loadError.value = ''
  detailCacheStale.value = false
  schedule.clear()

  try {
    const id = route.params.id
    if (typeof id !== 'string') {
      throw new DataValidationError('通知 ID 格式无效')
    }

    if (features.dates) void schedule.load((signal) => fetchSchedule(id, signal))

    // 详情页优先展示内存缓存，再读取 IndexedDB 持久缓存；两者都只作为
    // 首屏/离线兜底，仍然会请求最新详情。
    let cachedNotice = store.getCachedNotice(id)
    // 首页列表可能只缓存轻量字段；此时优先使用持久化的完整详情，
    // 避免刷新页面时用空正文覆盖已知的本地正文。
    if (!cachedNotice || cachedNotice.cleanContent.trim().length === 0) {
      const cachedDetail = await readNoticeDetailCache(id)
      if (controller.signal.aborted || sequence !== loadSequence) return
      cachedNotice = cachedDetail?.notice ?? cachedNotice
      detailCacheStale.value = cachedDetail?.stale ?? false
      if (cachedNotice) store.cacheNotice(cachedNotice)
    }
    notice.value = cachedNotice ?? null
    loading.value = cachedNotice === undefined
    refreshing.value = cachedNotice !== undefined
    if (cachedNotice) store.markRead(cachedNotice.id)

    const loadedNotice = await fetchNoticeById(id, controller.signal)
    if (controller.signal.aborted || sequence !== loadSequence) return

    notice.value = loadedNotice
    loadError.value = ''
    detailCacheStale.value = false
    store.cacheNotice(loadedNotice)
    void writeNoticeDetailCache(loadedNotice)
    store.markRead(loadedNotice.id)
  } catch (error) {
    if (controller.signal.aborted || sequence !== loadSequence) return
    const errorMessage = getLoadErrorMessage(error)
    if (notice.value) {
      // 已有缓存时保留正文，把失败降级为可重试的提示，而不是覆盖整个详情页。
      loadError.value = `${errorMessage}，当前显示缓存数据；可点击重试。`
    } else {
      loadError.value = errorMessage
    }
  } finally {
    if (loadController === controller) loadController = null
    if (sequence === loadSequence) {
      loading.value = false
      refreshing.value = false
    }
  }
}

watch(
  () => route.params.id,
  () => {
    showShare.value = false
    showFolder.value = false
    showImagePreview.value = false
    showIssue.value = false
    void loadNotice()
  },
  { immediate: true },
)

onBeforeUnmount(() => {
  loadSequence += 1
  loadController?.abort()
  loadController = null
})

const safeContentBundle = computed(() => {
  return notice.value ? sanitizeNoticeContent(notice.value) : { html: '', images: [] }
})

const safeContent = computed(() => safeContentBundle.value.html)
const contentImages = computed(() => safeContentBundle.value.images)

// Match only rendered text. A URL, attribute or removed node is not evidence.
const articleText = ref('')
watch(
  [article, safeContent],
  ([root]) => {
    articleText.value = root ? (root.innerText ?? root.textContent ?? '') : ''
  },
  { flush: 'post' },
)

async function copyAttachmentUrl(url: string): Promise<void> {
  const safeUrl = normalizeHttpUrl(url)
  if (!safeUrl) {
    snackbar.showError('附件链接无效，无法复制')
    return
  }

  if (await copyText(safeUrl)) {
    snackbar.showSuccess('附件链接已复制')
  } else {
    snackbar.showError('复制失败，请检查浏览器剪贴板权限')
  }
}

function goBack(): void {
  if (router.options.history.state.back) router.back()
  else void router.replace({ name: 'Home' })
}

function openImagePreview(src: string): void {
  const index = contentImages.value.indexOf(src)
  if (index < 0) return
  previewIndex.value = index
  previewImages.value = contentImages.value
  showImagePreview.value = true
}

function handleContentClick(event: MouseEvent): void {
  if (!(event.target instanceof Element)) return
  const image = event.target.closest('img')
  if (!image || !(event.currentTarget instanceof HTMLElement)) return
  if (!event.currentTarget.contains(image)) return

  event.preventDefault()
  event.stopPropagation()
  const src = normalizeHttpUrl(image.getAttribute('src'))
  if (src) openImagePreview(src)
}

function handleContentKeydown(event: KeyboardEvent): void {
  if (!['Enter', ' '].includes(event.key) || !(event.target instanceof HTMLImageElement)) return
  event.preventDefault()
  event.stopPropagation()
  const src = normalizeHttpUrl(event.target.getAttribute('src'))
  if (src) openImagePreview(src)
}
</script>

<template>
  <div class="detail-page">
    <h1 v-if="!notice" class="sr-only">通知详情</h1>
    <v-app-bar class="detail-toolbar" color="surface" elevation="0" height="56">
      <div class="reader-bar">
        <v-btn icon="$arrowLeft" variant="text" aria-label="返回上一页" @click="goBack" />
        <v-app-bar-title>通知详情</v-app-bar-title>
        <nav v-if="notice" aria-label="通知内跳转">
          <v-btn variant="text" class="overview-link" @click="jumpTo(overview)">摘要</v-btn>
          <v-btn v-if="ordered.length" variant="text" @click="jumpTo(timetable)">事项</v-btn>
          <v-btn variant="text" @click="jumpTo(original)">正文</v-btn>
          <v-btn
            v-if="notice.attachments.length"
            prepend-icon="$attachment"
            color="primary"
            variant="tonal"
            @click="jumpTo(attachments)"
          >
            附件 {{ notice.attachments.length }}
          </v-btn>
        </nav>
      </div>
    </v-app-bar>

    <SkeletonLoader v-if="loading && !notice" type="detail" />
    <section v-else-if="loadError && !notice" class="load-failure" role="alert">
      <v-icon size="40" color="error" icon="$alertCircleOutline" />
      <h2>无法加载通知</h2>
      <p>{{ loadError }}</p>
      <v-btn color="primary" variant="flat" prepend-icon="$refresh" @click="loadNotice">重试</v-btn>
    </section>

    <div v-else-if="notice" class="detail-container">
      <v-progress-linear
        v-if="refreshing"
        indeterminate
        color="primary"
        aria-label="正在更新通知"
      />

      <AppBanner
        v-if="loadError"
        type="warning"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="status"
      >
        {{ loadError }}
        <template #append>
          <v-btn variant="text" min-height="44" prepend-icon="$refresh" @click="loadNotice">
            重试
          </v-btn>
        </template>
      </AppBanner>

      <AppBanner
        v-else-if="detailCacheStale"
        type="info"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="status"
      >
        当前显示较旧的本地详情，正在同步最新内容。
      </AppBanner>

      <header class="masthead">
        <ul v-if="notice.contentType !== null || notice.categories.length" class="classification">
          <li
            v-if="notice.contentType !== null"
            :aria-label="`内容类型：${getNoticeContentTypeName(notice.contentType)}`"
          >
            {{ getNoticeContentTypeName(notice.contentType) }}
          </li>
          <li v-for="category in notice.categories" :key="category">
            {{ getNoticeCategoryName(category) }}
          </li>
        </ul>
        <h1 class="detail-title">
          <span v-if="current && current.status !== 'active'" class="text-error"
            >【{{ statusLabels[current.status] }}】</span
          >{{ notice.title }}
        </h1>
        <p class="byline">
          <v-icon icon="$domain" size="18" />
          <RouterLink
            v-if="notice.sourceId"
            :to="{ path: '/discover', query: { sourceId: notice.sourceId } }"
            >{{ notice.source }}</RouterLink
          ><strong v-else>{{ notice.source }}</strong> ·
          <time v-if="notice.publishDate" :datetime="notice.publishDate">{{
            notice.publishDate
          }}</time>
          <span v-else>未知</span>
          <span v-if="crawlTime"> · 最近抓取于 {{ crawlTime }}</span>
        </p>
      </header>

      <div class="reader-layout">
        <div ref="overview" class="detail-section reading-notes" tabindex="-1">
          <AnalysisPanel
            :key="notice.id"
            :notice="notice"
            :has-schedule="hasSchedule"
            :sessions="schedules"
            :selected-action="typeof route.query.action === 'string' ? route.query.action : ''"
            :article-text="articleText"
            :fresh="!refreshing && !loadError && !detailCacheStale"
            @locate="locateEvidence"
          />
          <AppBanner v-if="schedule.error.value" type="warning" role="alert" class="ma-3">
            暂时无法核对办理时间。{{ schedule.error.value }}
            <v-btn variant="text" min-height="44" @click="schedule.retry">重新核对</v-btn>
          </AppBanner>
          <p
            v-else-if="
              schedule.data.value && (route.query.session || route.query.action) && !selected
            "
            class="pa-4"
            role="status"
          >
            {{
              ordered.length ? '未找到该场次，以下为最新记录。' : '未找到该场次，请核对通知原文。'
            }}
          </p>
          <div v-if="ordered.length" ref="timetable" class="detail-section" tabindex="-1">
            <SessionActions
              v-for="{ session, ordinal } in ordered"
              :key="session.id"
              :session="session"
              :notice="notice"
              :ordinal="ordinal"
              :now="now"
              :selected="
                session.id === selected?.id && typeof route.query.action === 'string'
                  ? route.query.action
                  : ''
              "
              @locate="locateEvidence"
            />
          </div>
        </div>

        <div class="reader-column">
          <div class="paper">
            <section ref="original" tabindex="-1" class="detail-section" aria-label="通知原文">
              <div class="section-heading">
                <h2>通知原文</h2>
                <v-btn
                  v-if="notice.originUrl"
                  :href="notice.originUrl"
                  target="_blank"
                  rel="noopener noreferrer"
                  min-height="44"
                  variant="text"
                  color="primary"
                  append-icon="$link"
                >
                  查看来源页面
                </v-btn>
              </div>
              <div
                v-if="safeContent"
                ref="article"
                class="clean-content"
                tabindex="-1"
                @click="handleContentClick"
                @keydown="handleContentKeydown"
                v-html="safeContent"
              />
              <p v-else class="empty-article" role="status">
                <template v-if="refreshing">正在加载原文…</template>
                <template v-else-if="notice.originUrl">暂无原文内容，可前往官网查看。</template>
                <template v-else-if="notice.attachments.length"
                  >暂无原文内容，请查看下方附件。</template
                >
                <template v-else>暂无原文内容，也没有可用的来源链接。</template>
              </p>
            </section>
            <section
              v-if="notice.attachments.length"
              ref="attachments"
              tabindex="-1"
              class="detail-section attachments"
              aria-label="附件列表"
            >
              <div class="section-heading">
                <h2>附件列表</h2>
                <span>{{ notice.attachments.length }} 个文件</span>
              </div>
              <v-list class="attachment-list">
                <v-list-item
                  v-for="(att, idx) in notice.attachments"
                  :key="idx"
                  :title="att.name"
                  :prepend-icon="getAttachmentIcon(att.name, att.url)"
                >
                  <template #title
                    ><span class="attachment-name">{{ att.name }}</span></template
                  >
                  <a
                    v-if="normalizeHttpUrl(att.url)"
                    :href="att.url"
                    target="_blank"
                    rel="noopener noreferrer"
                    class="attachment-link"
                    :aria-label="`打开附件：${att.name}`"
                    >打开附件</a
                  >
                  <span v-else>链接不可用，请到官网查看</span>
                  <template v-if="normalizeHttpUrl(att.url)" #append>
                    <v-btn
                      icon
                      variant="text"
                      size="44"
                      :aria-label="`复制附件链接：${att.name}`"
                      @click.stop="copyAttachmentUrl(att.url)"
                    >
                      <v-icon>$contentCopy</v-icon>
                      <v-tooltip activator="parent" location="top">复制链接</v-tooltip>
                    </v-btn>
                  </template>
                </v-list-item>
              </v-list>
            </section>
          </div>
          <RelatedNotices :notice-id="notice.id" :current-notice="notice" />
          <NoticeCorrection :key="'correction-' + notice.id" :notice="notice" />
        </div>
      </div>
    </div>

    <Teleport v-if="notice && actionTarget" :to="actionTarget">
      <div class="detail-actions">
        <div
          v-if="feedbackUserId && feedback.enabled"
          class="detail-actions__group"
          role="group"
          aria-label="推荐反馈"
        >
          <v-btn
            icon
            size="44"
            variant="text"
            :color="interest === 'interested' ? 'primary' : 'default'"
            :aria-pressed="interest === 'interested'"
            aria-label="感兴趣"
            title="感兴趣"
            @click="toggleInterest"
          >
            <v-icon aria-hidden="true">{{
              interest === 'interested' ? '$thumbUp' : '$thumbUpOutline'
            }}</v-icon>
          </v-btn>
          <v-btn
            icon
            size="44"
            variant="text"
            :color="interest === 'not_interested' ? 'error' : 'default'"
            :aria-pressed="interest === 'not_interested'"
            aria-label="不感兴趣"
            aria-haspopup="dialog"
            title="不感兴趣"
            @click="dismissalDialog?.open(notice)"
          >
            <v-icon aria-hidden="true">{{
              interest === 'not_interested' ? '$thumbDown' : '$thumbDownOutline'
            }}</v-icon>
          </v-btn>
        </div>
        <div class="detail-actions__group" role="group" aria-label="通知操作">
          <TaskEditor :key="'task-' + notice.id" :notice="notice" icon-only />
          <v-dialog
            :key="notice.id"
            v-model="showIssue"
            max-width="500"
            eager
            scrollable
            aria-label="反馈问题"
            :aria-hidden="!showIssue"
          >
            <template #activator="{ props }">
              <v-btn
                v-bind="props"
                icon="$alertCircleOutline"
                size="44"
                variant="text"
                aria-label="反馈问题"
                title="反馈问题"
              />
            </template>
            <template #default>
              <v-card>
                <v-card-title class="d-flex align-center">
                  反馈问题
                  <v-spacer />
                  <v-btn
                    icon="$close"
                    variant="text"
                    aria-label="关闭反馈"
                    @click="showIssue = false"
                  />
                </v-card-title>
                <v-card-text>
                  <ReportIssue :notice-id="notice.id" :version="notice.revision ?? undefined" />
                </v-card-text>
              </v-card>
            </template>
          </v-dialog>
          <v-btn
            icon
            size="44"
            variant="text"
            :color="isPinned ? 'primary' : 'default'"
            :aria-pressed="isPinned"
            :aria-label="isPinned ? '取消置顶通知' : '置顶通知'"
            :title="isPinned ? '取消置顶' : '置顶'"
            @click="togglePin"
          >
            <v-icon aria-hidden="true">{{ isPinned ? '$pin' : '$pinOutline' }}</v-icon>
          </v-btn>
          <v-btn
            icon
            size="44"
            variant="text"
            :color="isStarred ? 'primary' : 'default'"
            aria-haspopup="dialog"
            :aria-label="isStarred ? '管理通知收藏' : '收藏通知'"
            :title="isStarred ? '管理收藏' : '收藏'"
            @click="showFolder = true"
          >
            <v-icon aria-hidden="true" :icon="isStarred ? mdiBookmark : mdiBookmarkOutline" />
          </v-btn>
          <v-btn
            icon
            size="44"
            variant="text"
            aria-label="分享通知"
            aria-haspopup="dialog"
            title="分享"
            @click="showShare = true"
          >
            <v-icon aria-hidden="true">$shareVariant</v-icon>
          </v-btn>
        </div>
      </div>
    </Teleport>

    <RecommendationDismissalDialog
      v-if="notice && feedbackUserId && feedback.enabled"
      :key="notice.id"
      ref="dismissalDialog"
      :user-id="feedbackUserId"
    />

    <!-- 分享对话框 -->
    <ShareDialog v-if="showShare && shareNotice" :notice="shareNotice" @close="showShare = false" />

    <!-- 收藏夹对话框 -->
    <FolderDialog
      v-if="showFolder && notice"
      :notice="notice"
      mode="select"
      @remove="store.toggleStar(notice.id)"
      @close="showFolder = false"
    />

    <!-- 图片预览 -->
    <ImagePreview
      v-if="showImagePreview"
      :images="previewImages"
      :initial-index="previewIndex"
      @close="showImagePreview = false"
    />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .reader-bar,
  .detail-container {
    inline-size: 100%;
    max-inline-size: var(--page-width);
    margin-inline: auto;
    padding-inline: var(--page-gutter);
  }
  .reader-bar,
  .reader-bar nav,
  .section-heading {
    display: flex;
    align-items: center;
  }
  .reader-bar :deep(.v-app-bar-title) {
    margin-inline-start: 6px;
    font-size: 1.125rem;
  }
  .reader-bar nav :deep(.v-btn) {
    min-inline-size: 44px;
    min-block-size: 44px;
    padding-inline: 12px;
  }
  .load-failure {
    max-inline-size: 32rem;
    margin: 12svh auto;
    padding: var(--page-gutter);
    display: grid;
    justify-items: center;
    gap: 16px;
    text-align: center;
    overflow-wrap: anywhere;
  }
  .detail-container {
    --reader-gap: clamp(16px, 2vw, 28px);
    padding-block-end: var(--reader-gap);
    overflow-wrap: anywhere;
  }
  .detail-container :deep(:focus-visible),
  .detail-section {
    scroll-margin-block: calc(var(--v-layout-top, 56px) + 12px)
      calc(var(--v-layout-bottom, 0px) + 12px);
  }
  .masthead {
    padding-block: clamp(20px, 3vw, 40px) var(--reader-gap);
  }
  .classification {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 12px;
    align-items: center;
    list-style: none;
    font-size: 0.875rem;
    font-weight: 650;
    color: rgb(var(--v-theme-primary));
    margin-block-end: 10px;
  }
  .classification li:first-child {
    padding-inline-start: 10px;
    border-inline-start: 3px solid;
  }
  .classification li + li {
    padding-inline-start: 12px;
    border-inline-start: var(--panel-line);
  }
  .detail-title {
    font-size: var(--page-heading);
    line-height: 1.4;
    font-weight: 750;
    text-wrap: pretty;
  }
  .byline {
    margin-block-start: 12px;
    line-height: 1.8;
    font-size: 0.9375rem;
    font-variant-numeric: tabular-nums;
    color: var(--muted-ink);
  }
  .byline .v-icon {
    margin-inline-end: 6px;
  }
  .byline a,
  .attachment-link,
  .clean-content :deep(a[href]) {
    color: rgb(var(--v-theme-primary));
    text-underline-offset: 0.2em;
  }
  .byline a {
    font-weight: 650;
    text-decoration: none;
  }
  .byline a:hover {
    text-decoration: underline;
  }
  .reader-layout {
    display: grid;
    align-items: start;
    grid-template-columns: minmax(0, 1fr);
    gap: var(--reader-gap);
  }
  .reading-notes,
  .paper {
    background: rgb(var(--v-theme-surface));
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
  }
  .paper {
    padding: 0 clamp(16px, 3vw, 40px) var(--reader-gap);
  }
  .section-heading {
    flex-wrap: wrap;
    justify-content: space-between;
    gap: 4px;
    padding-block: 10px;
    min-block-size: 64px;
    border-block-end: var(--panel-line);
    font-size: 0.875rem;
    color: var(--muted-ink);
  }
  .section-heading h2 {
    font-size: 1.125rem;
    color: rgb(var(--v-theme-on-surface));
  }
  .section-heading .v-btn {
    padding-inline: 8px;
  }
  .empty-article {
    padding-block: var(--reader-gap);
    color: var(--muted-ink);
  }
  .attachments {
    margin-block-start: var(--reader-gap);
    border-block-start: var(--panel-line);
  }
  .attachment-list :deep(.v-list-item) {
    padding: 10px 4px;
  }
  .attachment-list :deep(.v-list-item + .v-list-item) {
    border-block-start: var(--panel-line);
  }
  .attachment-list :deep(.v-list-item__prepend .v-icon) {
    opacity: 1;
    color: rgb(var(--v-theme-primary));
  }
  .attachment-name {
    white-space: normal;
    overflow-wrap: anywhere;
    font-weight: 600;
  }
  .attachment-link {
    display: inline-block;
    padding-block: 6px;
    font-size: 0.875rem;
  }
  .detail-actions,
  .detail-actions__group {
    display: flex;
    flex-direction: var(--detail-action-direction, column);
    align-items: center;
  }
  .detail-actions {
    justify-content: center;
    flex: 1;
    min-block-size: 100%;
    gap: 12px;
  }
  .detail-actions__group {
    gap: 4px;
  }
  .detail-actions :deep(.v-btn[aria-pressed='true']) {
    background: var(--accent-wash);
  }
  @media (min-width: 960px) {
    .reader-layout {
      grid-template-columns: minmax(20rem, 34%) minmax(0, 1fr);
    }
    .detail-actions {
      justify-content: start;
    }
    .detail-actions__group + .detail-actions__group {
      padding-block-start: 12px;
      border-block-start: var(--panel-line);
    }
  }
  @media (max-width: 599px) {
    .reader-bar {
      padding-inline: 4px 8px;
    }
    .reader-bar :deep(.v-app-bar-title) {
      margin-inline-start: 0;
      font-size: 1rem;
    }
    .reader-bar nav :deep(.v-btn) {
      padding-inline: 6px;
    }
    .reader-bar nav :deep(.v-btn__prepend) {
      display: none;
    }
    .byline {
      font-size: 0.875rem;
    }
  }
  @media (max-width: 359px) {
    .overview-link {
      display: none;
    }
    .detail-actions,
    .detail-actions__group {
      gap: 0;
    }
    .detail-actions :deep(.v-btn--icon) {
      max-width: calc((100vw - 16px) / 7);
      min-width: 0;
    }
  }
  .clean-content {
    margin-block-start: var(--reader-gap);
    font-size: clamp(1rem, 0.9rem + 0.22vw, 1.0625rem);
    line-height: 1.9;
    color: rgb(var(--v-theme-on-surface));
    overflow-wrap: anywhere;
  }
  .clean-content :deep(img) {
    max-inline-size: 100%;
    block-size: auto;
    border-radius: 8px;
    margin-block: 8px;
    cursor: zoom-in;
  }
  .clean-content :deep(table) {
    max-inline-size: 100%;
    display: block;
    overflow-x: auto;
    border-collapse: collapse;
    margin-block: 16px;
    font-size: 0.9375rem;
    line-height: 1.6;
  }
  .clean-content :deep(td),
  .clean-content :deep(th) {
    border: var(--panel-line);
    padding: 8px 12px;
    min-inline-size: 5em;
  }
  .clean-content :deep(th) {
    background: var(--accent-wash);
  }
  .clean-content :deep(h1),
  .clean-content :deep(h2),
  .clean-content :deep(h3),
  .clean-content :deep(h4) {
    margin: 20px 0 10px;
    font-weight: 600;
    line-height: 1.4;
  }

  .clean-content :deep(h1) {
    font-size: 22px;
  }

  .clean-content :deep(h2) {
    font-size: 19px;
  }

  .clean-content :deep(h3) {
    font-size: 17px;
  }

  .clean-content :deep(h4) {
    font-size: 15px;
  }

  .clean-content :deep(p) {
    margin-block: 0.85em;
  }

  .clean-content :deep(ul),
  .clean-content :deep(ol) {
    margin: 10px 0;
    padding-left: 24px;
  }

  .clean-content :deep(li) {
    margin: 4px 0;
  }

  .clean-content :deep(blockquote) {
    margin: 12px 0;
    padding: 4px 16px;
    border-inline-start: 3px solid rgb(var(--v-theme-primary));
    background: var(--accent-wash);
    color: var(--muted-ink);
  }

  .clean-content :deep(pre) {
    margin: 12px 0;
    padding: 12px 16px;
    border-radius: 8px;
    background: rgba(var(--v-theme-on-surface), 0.06);
    overflow-x: auto;
    font-size: 13px;
    line-height: 1.6;
  }

  .clean-content :deep(code) {
    font-family: 'SFMono-Regular', Consolas, 'Liberation Mono', Menlo, monospace;
    background: rgba(var(--v-theme-on-surface), 0.08);
    border-radius: 4px;
    padding: 1px 4px;
    font-size: 0.92em;
  }

  .clean-content :deep(pre code) {
    background: transparent;
    padding: 0;
  }

  .clean-content :deep(hr) {
    border: none;
    border-top: 1px solid rgb(var(--v-theme-surface-variant));
    margin: 16px 0;
  }
}
</style>
