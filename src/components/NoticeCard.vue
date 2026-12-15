<script setup lang="ts">
import { ref, computed, watch } from 'vue'
import { mdiOpenInNew } from '@mdi/js'
import { useUserSettingsStore } from '../stores/userSettings'
import { getNoticeCategoryName, getNoticeContentTypeName } from '../types/notice'
import type { NoticeItem } from '../types/notice'
import type { RecommendationReason } from '../utils/accountApi'
import { deadlinePoints, type DeadlinePoint } from '../utils/deadlines'
import { buildNoticeUrl } from '../utils/appUrl'
import { normalizeTrustedNoticeUrl } from '../utils/validation'
import { beijingMinute } from '../schedule/api'
import { features } from '../schedule/features'
import HomeTaskButton from './HomeTaskButton.vue'
import { hapticStar, hapticRead, hapticMedium } from '../utils/haptics'
import { getTagColor } from '../utils/tags'
import ShareDialog from './ShareDialog.vue'
import FolderDialog from './FolderDialog.vue'

const props = defineProps<{
  notice: NoticeItem
  compact?: boolean
  now?: string
  sourceStarred?: boolean
  isRead?: boolean
  /** 首页不提供手动标记已读：打开详情即自动标记。 */
  showReadAction?: boolean
  feedbackEnabled?: boolean
  recommendationReason?: RecommendationReason
  interest?: 'interested' | 'not_interested' | null
}>()

const emit = defineEmits<{
  click: [id: string]
  read: [id: string]
  star: [id: string]
  sourceStar: [sourceId: string]
  interest: [id: string, value: 'interested' | 'not_interested']
}>()

const reasonLabels: Record<RecommendationReason, string> = {
  similar: '与你感兴趣的通知相似',
  source: '来自你订阅的来源',
  topic: '符合你订阅的分类',
  deadline: '即将截止',
  recent: '近期发布',
}

const store = useUserSettingsStore()

const origin = computed(() => normalizeTrustedNoticeUrl(props.notice.originUrl))
const url = computed(() => buildNoticeUrl(props.notice.id))
const expanded = ref(false)
const titleLink = ref<HTMLAnchorElement>()
const clipped = ref(false)
watch(
  [titleLink, () => props.notice.title, expanded],
  ([link, , open], _, cleanup) => {
    if (!link || open || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(() => {
      if (link.clientHeight) clipped.value = link.scrollHeight > link.clientHeight + 1
    })
    observer.observe(link)
    cleanup(() => observer.disconnect())
  },
  { flush: 'post' },
)
const allDates = ref(false)
const deadlines = computed(() =>
  features.dates ? deadlinePoints(props.notice).filter((point) => point.occurrenceId) : [],
)
const actionLabel = computed(() =>
  props.notice.coreAction && props.notice.coreAction !== '无' ? props.notice.coreAction : '',
)
function hasPassed(point: DeadlinePoint, now: string) {
  const day = now.slice(0, 10)
  return (
    point.date < day ||
    (point.date === day && (point.time ? point.time <= now.slice(11) : point.before))
  )
}
const visibleDates = computed(() => {
  const points = deadlines.value
  if (allDates.value || points.length < 2) return points
  const now = props.now || beijingMinute()
  return [points.find((point) => !hasPassed(point, now)) ?? points[points.length - 1]!]
})
function dueText(point: DeadlinePoint) {
  const now = props.now || beijingMinute()
  const time = point.time ? ` ${point.time}` : ''
  const date = point.date === now.slice(0, 10) ? '今天' : point.date
  return `${date}${time}${point.before ? '前' : '截止'}${hasPassed(point, now) ? ' · 已截止' : point.time ? '（北京时间）' : '，具体时刻请核对'}`
}

const showShare = ref(false)
const showFolder = ref(false)

const isPinned = computed(() => store.isPinned(props.notice.id))
const isStarred = computed(() => store.isStarred(props.notice.id))
const noticeTags = computed(() =>
  Object.hasOwn(store.customTags, props.notice.id) ? store.customTags[props.notice.id] : [],
)

const cardClasses = computed(() => ({
  'notice-card': true,
  'notice-card--read': props.isRead,
  'notice-card--compact': props.compact,
  'notice-card--pinned': isPinned.value,
}))

function handleClick() {
  emit('click', props.notice.id)
}

function handleRead() {
  hapticRead()
  emit('read', props.notice.id)
}

function handleFolderSelected() {
  hapticStar()
}

function handleRemoveFavorite() {
  hapticStar()
  emit('star', props.notice.id)
}

function handlePin() {
  hapticMedium()
  store.togglePin(props.notice.id)
}

function removeTag(tag: string) {
  store.removeCustomTag(props.notice.id, tag)
}
</script>

<template>
  <v-card tag="article" :class="cardClasses" flat border rounded="lg" :data-notice-id="notice.id">
    <div class="notice-body">
      <header
        class="card-header d-flex align-center flex-wrap ga-1 text-body-small px-4 text-on-surface-variant"
      >
        <v-icon v-if="isPinned" icon="$pin" color="primary" size="16" aria-label="已置顶" />
        <router-link
          v-if="notice.sourceId"
          class="notice-source font-weight-medium"
          :to="{ path: '/discover', query: { sourceId: notice.sourceId } }"
          >{{ notice.source }}</router-link
        >
        <span v-else class="notice-source">{{ notice.source }}</span>
        <v-btn
          v-if="notice.sourceId && now"
          icon
          variant="text"
          size="small"
          min-width="44"
          min-height="44"
          :color="sourceStarred ? 'primary' : 'on-surface-variant'"
          :aria-pressed="sourceStarred"
          :aria-label="`${sourceStarred ? '取消星标来源' : '星标来源'}：${notice.source}`"
          @click="emit('sourceStar', notice.sourceId)"
        >
          <v-icon aria-hidden="true">{{ sourceStarred ? '$star' : '$starOutline' }}</v-icon>
          <v-tooltip activator="parent" location="top">{{
            sourceStarred ? '取消星标来源' : '星标来源'
          }}</v-tooltip>
        </v-btn>
        <span v-if="(notice.revision ?? 0) > 1" class="text-primary">已更新</span>
        <v-spacer />
        <span class="text-on-surface-variant">{{ notice.publishDate || '未知' }}</span>
      </header>
      <div class="card-main px-4">
        <h3 class="text-body-large font-weight-bold">
          <a
            ref="titleLink"
            class="notice-card__open"
            :class="{ 'line-clamp-2': !expanded }"
            :href="url"
            :aria-label="`打开通知：${notice.title}`"
            @click.exact.prevent="handleClick"
            >{{ notice.title }}</a
          >
        </h3>
        <v-btn
          v-if="clipped || expanded"
          variant="text"
          color="primary"
          size="small"
          min-height="44"
          class="px-1"
          :append-icon="expanded ? '$collapse' : '$expand'"
          :aria-expanded="expanded"
          @click="expanded = !expanded"
          >{{ expanded ? '收起标题' : '展开标题' }}</v-btn
        >
        <p
          v-if="notice.targetAudience || actionLabel"
          class="text-body-small my-1 text-on-surface-variant"
        >
          {{ [notice.targetAudience, actionLabel].filter(Boolean).join(' · ') }}
        </p>
        <p
          v-if="
            notice.analysisStatus === 'needs_review' ||
            notice.analysisStatus === 'failed' ||
            (notice.deadline && !deadlines.length)
          "
          class="text-body-small text-warning my-1"
        >
          <v-icon icon="$clockAlertOutline" size="16" /> 时间待核对，请查看原文
        </p>
        <p
          v-if="
            notice.matchSnippet ||
            (!compact && (notice.aiSummary || notice.analysisStatus === 'pending'))
          "
          class="notice-summary text-body-medium text-on-surface-variant my-2"
        >
          {{ notice.matchSnippet || notice.aiSummary || '待分析 · 可直接阅读原文' }}
        </p>
      </div>
      <v-card-text class="card-meta pt-1 pb-2">
        <p v-if="notice.matchSnippet && notice.matchField" class="text-body-small mb-2">
          匹配{{
            { title: '标题', source: '来源', aiSummary: '摘要', cleanContent: '正文' }[
              notice.matchField
            ]
          }}
        </p>
        <p v-if="recommendationReason" class="text-body-small text-primary mb-2">
          推荐理由：{{ reasonLabels[recommendationReason] }}
        </p>
        <!-- 标签 -->
        <!-- Display labels do not need the selectable group's resize/scroll machinery. -->
        <div class="d-flex flex-wrap ga-1 card-labels">
          <v-chip
            v-if="notice.contentType !== null"
            size="small"
            color="on-surface-variant"
            variant="tonal"
            :aria-label="`内容类型：${getNoticeContentTypeName(notice.contentType)}`"
          >
            {{ getNoticeContentTypeName(notice.contentType) }}
          </v-chip>

          <v-chip
            v-for="category in notice.categories"
            :key="category"
            size="small"
            color="on-surface-variant"
            variant="tonal"
            rounded="lg"
          >
            {{ getNoticeCategoryName(category) }}
          </v-chip>

          <v-chip v-if="isRead" size="small" color="on-surface-variant" variant="outlined">
            已读
          </v-chip>

          <!-- 自定义标签 -->
          <v-chip
            v-for="tag in noticeTags"
            :key="tag"
            size="small"
            :color="getTagColor(tag)"
            variant="tonal"
            closable
            @click:close.stop="removeTag(tag)"
          >
            {{ tag }}
          </v-chip>
        </div>
        <div
          v-for="point in visibleDates"
          :key="point.occurrenceId ?? point.date"
          class="notice-action d-flex flex-wrap align-center ga-2 mt-2"
        >
          <router-link
            class="text-body-small"
            :to="{
              name: 'Detail',
              params: { id: notice.id },
              query: { action: point.occurrenceId, session: point.sessionId ?? undefined },
            }"
          >
            <span class="d-block font-weight-bold">{{
              [point.label, point.audience].filter(Boolean).join(' · ')
            }}</span>
            <span class="text-primary-darken-1">{{ dueText(point) }}</span>
          </router-link>
          <HomeTaskButton
            v-if="now"
            :notice="notice"
            :action-id="point.occurrenceId"
            :date="point.date"
            :time="point.time"
          />
        </div>
        <v-btn
          v-if="deadlines.length > 1"
          :aria-expanded="allDates"
          class="px-1"
          min-height="44"
          variant="text"
          size="small"
          :append-icon="allDates ? '$collapse' : '$expand'"
          @click="allDates = !allDates"
        >
          {{ allDates ? '收起截止项' : `查看全部 ${deadlines.length} 个截止项` }}
        </v-btn>
      </v-card-text>
    </div>

    <!-- 操作按钮 -->
    <v-divider class="mx-4" />
    <v-card-actions class="card-actions text-on-surface-variant ga-0 px-2 flex-wrap">
      <HomeTaskButton v-if="now && !deadlines.length" :notice="notice" />
      <v-btn
        v-if="origin"
        variant="text"
        :href="origin"
        target="_blank"
        rel="noopener noreferrer"
        :aria-label="`看原文：${notice.title}`"
        >看原文 <v-icon :icon="mdiOpenInNew" size="15" class="ms-1"
      /></v-btn>
      <v-btn
        v-if="feedbackEnabled"
        icon
        size="small"
        variant="text"
        :color="interest === 'interested' ? 'primary' : 'default'"
        :aria-pressed="interest === 'interested'"
        aria-label="感兴趣"
        @click.stop="emit('interest', notice.id, 'interested')"
      >
        <v-icon aria-hidden="true">{{
          interest === 'interested' ? '$thumbUp' : '$thumbUpOutline'
        }}</v-icon>
        <v-tooltip activator="parent" location="top">感兴趣</v-tooltip>
      </v-btn>
      <v-btn
        v-if="feedbackEnabled"
        icon
        size="small"
        variant="text"
        :color="interest === 'not_interested' ? 'error' : 'default'"
        :aria-pressed="interest === 'not_interested'"
        aria-label="不感兴趣"
        aria-haspopup="dialog"
        @click.stop="emit('interest', notice.id, 'not_interested')"
      >
        <v-icon aria-hidden="true">{{
          interest === 'not_interested' ? '$thumbDown' : '$thumbDownOutline'
        }}</v-icon>
        <v-tooltip activator="parent" location="top">不感兴趣</v-tooltip>
      </v-btn>
      <v-spacer />
      <v-btn
        v-if="showReadAction !== false && !isRead"
        icon
        size="small"
        variant="text"
        aria-label="标记通知为已读"
        @click.stop="handleRead"
      >
        <v-icon>$checkCircleOutline</v-icon>
        <v-tooltip activator="parent" location="top">标记已读</v-tooltip>
      </v-btn>
      <v-btn
        icon
        size="small"
        variant="text"
        :color="isPinned ? 'primary' : 'default'"
        :aria-label="isPinned ? '取消置顶通知' : '置顶通知'"
        @click.stop="handlePin"
      >
        <v-icon>{{ isPinned ? '$pin' : '$pinOutline' }}</v-icon>
        <v-tooltip activator="parent" location="top">{{
          isPinned ? '取消置顶' : '置顶'
        }}</v-tooltip>
      </v-btn>
      <v-btn
        icon
        size="small"
        variant="text"
        :color="isStarred ? 'amber' : 'default'"
        :aria-label="isStarred ? '管理通知收藏' : '收藏通知'"
        @click.stop="showFolder = true"
      >
        <v-icon>{{ isStarred ? '$star' : '$starOutline' }}</v-icon>
        <v-tooltip activator="parent" location="top">
          {{ isStarred ? '管理收藏' : '收藏' }}
        </v-tooltip>
      </v-btn>
      <v-btn icon size="small" variant="text" aria-label="分享通知" @click.stop="showShare = true">
        <v-icon>$shareVariant</v-icon>
        <v-tooltip activator="parent" location="top">分享</v-tooltip>
      </v-btn>
    </v-card-actions>
  </v-card>

  <!-- 分享对话框 -->
  <ShareDialog v-if="showShare" :notice="notice" @close="showShare = false" />

  <!-- 收藏夹对话框 -->
  <FolderDialog
    v-if="showFolder"
    :notice="notice"
    mode="select"
    @select="handleFolderSelected"
    @remove="handleRemoveFavorite"
    @close="showFolder = false"
  />
</template>

<style scoped>
@layer notifai-components {
  .notice-card {
    display: flex;
    flex-direction: column;
    flex: 1 1 auto;
    min-width: 0;
    transition: border-color 150ms;
    overflow-wrap: anywhere;
    container-type: inline-size;
  }
  .card-header {
    min-height: 44px;
    font-variant-numeric: tabular-nums;
  }
  .notice-body {
    flex: 1;
    display: flex;
    flex-direction: column;
  }
  .card-meta {
    flex: 0 0 auto;
    margin-block-start: auto;
  }
  .card-labels :deep(.v-chip) {
    max-width: 100%;
    height: auto;
    min-height: 24px;
    white-space: normal;
  }
  .card-labels :deep(.v-chip__content) {
    min-width: 0;
    white-space: normal;
  }
  .notice-source,
  .notice-action a {
    min-inline-size: 0;
    color: inherit;
    text-decoration: none;
  }
  .notice-source {
    display: inline-flex;
    align-items: center;
    min-block-size: 44px;
  }
  .notice-action a {
    flex: 1 1 min(8rem, 100%);
    display: grid;
    align-content: center;
    min-height: 44px;
    font-variant-numeric: tabular-nums;
  }
  a.notice-source:is(:hover, :focus-visible),
  .notice-action a:is(:hover, :focus-visible) {
    text-decoration: underline;
  }
  .notice-card .notice-summary {
    -webkit-line-clamp: 2;
    line-clamp: 2;
    line-height: 1.6;
  }

  .notice-card:is(:hover, :focus-within) {
    border-color: rgb(var(--v-theme-primary));
  }

  .notice-card__open {
    display: block;
    text-decoration: none;
    color: inherit;
    overflow-wrap: anywhere;
  }

  .notice-card__open:focus-visible {
    outline: 2px solid rgb(var(--v-theme-primary));
    outline-offset: -2px;
  }

  .notice-card--read .line-clamp-2 {
    color: rgb(var(--v-theme-on-surface-variant));
  }

  .notice-card--pinned {
    border-left: 3px solid rgb(var(--v-theme-primary));
  }

  .notice-card .line-clamp-2,
  .notice-card .notice-summary {
    white-space: normal;
    display: -webkit-box;
    -webkit-box-orient: vertical;
    overflow: hidden;
    overflow-wrap: anywhere;
  }
  .line-clamp-2 {
    -webkit-line-clamp: 2;
    line-clamp: 2;
  }
  @container (min-width: 44rem) {
    .notice-card--compact .notice-body {
      display: grid;
      grid-template-columns: minmax(0, 1fr) minmax(18rem, 35%);
      grid-template-rows: auto 1fr;
      padding-block-end: 8px;
    }
    .notice-card--compact .card-meta {
      grid-column: 2;
      grid-row: 1 / 3;
      margin-block: auto;
    }
  }
  @container (max-width: 20rem) {
    .card-actions :deep(.task-button) {
      width: 44px;
    }
    .card-actions :deep(.task-button .task-label) {
      display: none;
    }
  }
  .notice-card .card-actions {
    padding-block: 4px;
    min-height: 52px;
  }
  .card-actions :deep(.v-btn) {
    min-height: 44px;
    min-width: 44px;
    padding-inline: 6px;
  }
}
</style>
