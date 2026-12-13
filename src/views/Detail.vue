<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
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

defineProps<{ actionTarget?: HTMLElement | null }>()

const route = useRoute()
const router = useRouter()
const store = useUserSettingsStore()
const account = useAccountStore()
const feedback = useRecommendationFeedbackStore()
const snackbar = useSnackbar()

const notice = ref<NoticeItem | null>(null)
const article = ref<HTMLElement | null>(null)

function locateEvidence(text: string) {
  const root = article.value
  if (!root) return
  const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
  for (let node = nodes.nextNode(); node; node = nodes.nextNode()) {
    const start = node.textContent?.indexOf(text) ?? -1
    if (start < 0) continue
    const range = document.createRange()
    range.setStart(node, start)
    range.setEnd(node, start + text.length)
    root.focus({ preventScroll: true })
    node.parentElement?.scrollIntoView({ block: 'center' })
    const selection = window.getSelection()
    selection?.removeAllRanges()
    selection?.addRange(range)
    return
  }
  snackbar.showInfo('原文排版与摘录不同，请在下方核对原文。')
  root.focus()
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

function formatCrawlTime(value: string | null | undefined): string {
  return formatLocalTimestamp(value)
}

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

  try {
    const id = route.params.id
    if (typeof id !== 'string') {
      throw new DataValidationError('通知 ID 格式无效')
    }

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
    <h1 class="sr-only">通知详情</h1>
    <!-- 顶部导航 -->
    <v-app-bar color="surface" elevation="1">
      <v-btn icon aria-label="返回上一页" @click="goBack">
        <v-icon>$arrowLeft</v-icon>
      </v-btn>
      <v-app-bar-title>通知详情</v-app-bar-title>
    </v-app-bar>

    <!-- 加载状态 -->
    <SkeletonLoader v-if="loading && !notice" type="detail" />

    <!-- 错误状态 -->
    <v-container v-else-if="loadError && !notice" fluid>
      <v-row class="justify-center">
        <v-col :cols="12" :md="8" :lg="8">
          <v-card class="pa-4 text-center">
            <v-icon size="48" color="error" class="mb-2">$alertCircleOutline</v-icon>
            <v-card-title>无法加载通知</v-card-title>
            <v-card-text>{{ loadError }}</v-card-text>
            <v-card-actions class="justify-center">
              <v-btn color="primary" prepend-icon="$refresh" @click="loadNotice"> 重试 </v-btn>
            </v-card-actions>
          </v-card>
        </v-col>
      </v-row>
    </v-container>

    <!-- 内容区 -->
    <v-container v-else-if="notice" fluid>
      <v-row class="justify-center">
        <v-col :cols="12" :md="8" :lg="8">
          <v-progress-linear v-if="refreshing" indeterminate color="primary" class="mb-4" />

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
              <v-btn variant="text" size="small" prepend-icon="$refresh" @click="loadNotice">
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

          <v-card class="mb-6" variant="flat">
            <v-card-title class="detail-title text-headline-small text-wrap">{{
              notice.title
            }}</v-card-title>
            <v-card-subtitle class="pb-2">
              {{ notice.source }} · {{ notice.publishDate ?? '未知' }}
              <span v-if="formatCrawlTime(notice.lastCrawl)" class="text-medium-emphasis">
                · 最近抓取于 {{ formatCrawlTime(notice.lastCrawl) }}
              </span>
            </v-card-subtitle>
            <v-card-text
              v-if="notice.contentType !== null || notice.categories.length"
              class="d-flex flex-wrap ga-2 pt-2"
            >
              <v-chip
                v-if="notice.contentType !== null"
                color="on-surface-variant"
                variant="tonal"
                size="small"
                :aria-label="`内容类型：${getNoticeContentTypeName(notice.contentType)}`"
              >
                {{ getNoticeContentTypeName(notice.contentType) }}
              </v-chip>
              <v-chip
                v-for="category in notice.categories"
                :key="category"
                color="secondary"
                variant="tonal"
                size="small"
              >
                {{ getNoticeCategoryName(category) }}
              </v-chip>
            </v-card-text>
          </v-card>

          <AnalysisPanel :notice="notice" @locate="locateEvidence" />
          <div class="mb-4 d-flex flex-wrap ga-2">
            <TaskEditor :key="'task-' + notice.id" :notice="notice" />
            <NoticeCorrection :key="'correction-' + notice.id" :notice="notice" />
          </div>

          <!-- 原文渲染区 -->
          <v-card class="mb-6">
            <v-card-title class="d-flex align-center">
              <v-icon class="mr-2">$fileDocumentOutline</v-icon>
              通知原文
              <v-spacer />
              <v-btn
                v-if="notice.originUrl"
                :href="notice.originUrl"
                target="_blank"
                rel="noopener noreferrer"
                size="small"
                variant="text"
              >
                查看来源页面
              </v-btn>
            </v-card-title>
            <v-divider />
            <v-card-text>
              <div
                v-if="safeContent"
                class="clean-content"
                ref="article"
                tabindex="-1"
                @click="handleContentClick"
                @keydown="handleContentKeydown"
                v-html="safeContent"
              />
              <div v-else class="text-center text-medium-emphasis pa-4">
                <v-icon size="32" color="grey" class="mb-2">$fileDocumentOutline</v-icon>
                <div>暂无原文内容，可前往官网查看</div>
              </div>
            </v-card-text>
          </v-card>

          <!-- 附件列表 -->
          <v-card v-if="notice.attachments.length > 0" class="mb-6">
            <v-card-title>
              <v-icon class="mr-2">$attachment</v-icon>
              附件列表
            </v-card-title>
            <v-divider />
            <v-list>
              <v-list-item
                v-for="(att, idx) in notice.attachments"
                :key="idx"
                :title="att.name"
                :prepend-icon="getAttachmentIcon(att.name, att.url)"
                @click="copyAttachmentUrl(att.url)"
              >
                <template #append>
                  <v-btn
                    icon
                    variant="text"
                    size="small"
                    :aria-label="`复制附件链接：${att.name}`"
                    @click.stop="copyAttachmentUrl(att.url)"
                  >
                    <v-icon>$contentCopy</v-icon>
                    <v-tooltip activator="parent" location="top">复制链接</v-tooltip>
                  </v-btn>
                </template>
              </v-list-item>
            </v-list>
          </v-card>

          <v-card v-else flat class="text-center pa-4 bg-transparent">
            <v-icon size="32" color="grey" class="mb-2">$attachment</v-icon>
            <v-card-subtitle>暂无附件</v-card-subtitle>
          </v-card>
          <RelatedNotices :notice-id="notice.id" />
        </v-col>
      </v-row>
    </v-container>

    <Teleport v-if="notice && actionTarget" :to="actionTarget">
      <div class="detail-actions">
        <div class="detail-actions__group">
          <template v-if="feedbackUserId && feedback.enabled">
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
          </template>
        </div>
        <div class="detail-actions__group" role="group" aria-label="通知操作">
          <v-btn
            icon
            size="44"
            variant="text"
            :color="isPinned ? 'primary' : 'default'"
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
            :color="isStarred ? 'amber' : 'default'"
            :aria-label="isStarred ? '管理通知收藏' : '收藏通知'"
            :title="isStarred ? '管理收藏' : '收藏'"
            @click="showFolder = true"
          >
            <v-icon aria-hidden="true">{{ isStarred ? '$star' : '$starOutline' }}</v-icon>
          </v-btn>
          <v-btn
            icon
            size="44"
            variant="text"
            aria-label="分享通知"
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
    <ShareDialog v-if="showShare && notice" :notice="notice" @close="showShare = false" />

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
  .summary-text {
    line-height: 1.8;
  }

  .detail-title {
    line-height: 1.45;
  }

  .detail-page {
    min-height: 100vh;
    background: rgb(var(--v-theme-background));
  }

  .detail-actions,
  .detail-actions__group {
    display: flex;
    flex-direction: var(--detail-action-direction, column);
    align-items: center;
  }

  .detail-actions {
    justify-content: space-between;
    flex: 1;
    min-height: 100%;
    gap: 8px;
  }

  .detail-actions__group {
    gap: 4px;
  }

  .ai-card {
    animation: fadeIn 0.5s ease-out;
  }

  @keyframes fadeIn {
    from {
      opacity: 0;
      transform: translateY(10px);
    }
    to {
      opacity: 1;
      transform: translateY(0);
    }
  }

  .clean-content {
    font-size: 15px;
    line-height: 1.8;
    color: rgb(var(--v-theme-on-surface));
    overflow-wrap: break-word;
  }

  .clean-content :deep(img) {
    max-width: 100%;
    height: auto;
    border-radius: 8px;
    margin: 8px 0;
    cursor: pointer;
    transition: transform 0.2s;
  }

  .clean-content :deep(img:hover) {
    transform: scale(1.02);
  }

  .clean-content :deep(table) {
    max-width: 100%;
    display: block;
    overflow-x: auto;
    border-collapse: collapse;
    margin: 16px 0;
  }

  .clean-content :deep(td),
  .clean-content :deep(th) {
    border: 1px solid rgb(var(--v-border-color));
    padding: 8px 12px;
  }

  .clean-content :deep(a) {
    color: rgb(var(--v-theme-primary));
    text-decoration: none;
  }

  .clean-content :deep(a:hover) {
    text-decoration: underline;
  }

  /* ---- Markdown 渲染样式 ---- */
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
    margin: 10px 0;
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
    border-left: 4px solid rgb(var(--v-theme-primary));
    background: rgba(var(--v-theme-primary), 0.06);
    color: rgb(var(--v-theme-on-surface-variant));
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
