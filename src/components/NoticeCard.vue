<script setup lang="ts">
import { ref, computed, nextTick } from 'vue'
import { mdiBookmark, mdiBookmarkOutline, mdiOpenInNew, mdiDotsHorizontal } from '@mdi/js'
import MatchText from '../discovery/MatchText.vue'
import { useUserSettingsStore } from '../stores/userSettings'
import { getNoticeCategoryName, getNoticeContentTypeName } from '../types/notice'
import type { NoticeItem } from '../types/notice'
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
  detailHref?: string
  titleId?: string
  query?: string
  isUpdated?: boolean
  compact?: boolean
  now?: string
  sourceStarred?: boolean
  isRead?: boolean
  /** 首页不提供手动标记已读：打开详情即自动标记。 */
  showReadAction?: boolean
  feedbackEnabled?: boolean
  interest?: 'interested' | 'not_interested' | null
}>()

const emit = defineEmits<{
  click: [id: string]
  read: [id: string]
  star: [id: string]
  sourceStar: [sourceId: string]
  interest: [id: string, value: 'interested' | 'not_interested']
}>()

const store = useUserSettingsStore()

const origin = computed(() =>
  props.now ? null : normalizeTrustedNoticeUrl(props.notice.originUrl),
)
const url = computed(() => buildNoticeUrl(props.notice.id))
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
  return `${date}${time}${point.before ? '前' : '截止'}${hasPassed(point, now) ? ' · 已截止' : point.time ? '（北京时间）' : '，具体时刻未注明'}`
}

const optionsOpen = ref(false)
const moreButton = ref<{ $el: HTMLElement }>()
const shortened = ref(true)
const lengthy = computed(() => props.notice.title.length > 96)
function closeOptions() {
  optionsOpen.value = false
  void nextTick(() => moreButton.value?.$el.focus({ preventScroll: true }))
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
  closeOptions()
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
  closeOptions()
  hapticMedium()
  store.togglePin(props.notice.id)
}

async function shareNotice() {
  closeOptions()
  await nextTick()
  showShare.value = true
}
function removeTag(tag: string) {
  store.removeCustomTag(props.notice.id, tag)
}
</script>

<template>
  <v-card tag="article" :class="cardClasses" flat :data-notice-id="notice.id">
    <div class="notice-body">
      <header
        class="card-header d-flex align-center flex-wrap ga-1 text-body-small px-4 text-on-surface-variant"
      >
        <v-icon v-if="isPinned" icon="$pin" color="primary" size="16" aria-label="已置顶" />
        <v-icon v-else icon="$domain" size="16" aria-hidden="true" />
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
        <span v-if="isUpdated || (notice.revision ?? 0) > 1" class="text-primary">已更新</span>
        <v-spacer />
        <span class="published">{{ notice.publishDate || '未知' }}</span>
      </header>
      <div class="card-main px-4">
        <slot name="cover" />
        <h3>
          <a
            class="notice-card__open"
            :id="titleId"
            :href="detailHref || url"
            :title="notice.title"
            :aria-label="`打开通知：${notice.title}`"
            @click.exact.prevent="handleClick"
            :class="{ clamped: lengthy && shortened }"
            ><MatchText v-if="query" :text="notice.title" :query="query" /><template v-else>{{
              notice.title
            }}</template></a
          >
        </h3>
        <v-btn
          v-if="lengthy"
          :aria-expanded="!shortened"
          variant="text"
          min-height="44"
          class="px-0"
          color="primary"
          @click="shortened = !shortened"
          >{{ shortened ? '展开完整标题' : '收起标题' }}</v-btn
        >
        <p v-if="notice.targetAudience || actionLabel" class="action-summary">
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
          <v-icon icon="$clockAlertOutline" size="16" /> 时间待核对
        </p>
        <p v-if="notice.matchSnippet || (!compact && notice.aiSummary)" class="notice-summary">
          <MatchText v-if="query" :text="notice.matchSnippet || notice.aiSummary" :query="query" />
          <template v-else>{{ notice.matchSnippet || notice.aiSummary }}</template>
        </p>
      </div>
      <slot />
      <v-card-text
        v-if="
          notice.matchSnippet ||
          $slots.tags ||
          notice.contentType ||
          notice.categories.length ||
          isRead ||
          noticeTags?.length ||
          visibleDates.length
        "
        class="card-meta"
      >
        <p v-if="notice.matchSnippet && notice.matchField" class="text-body-small mb-2">
          匹配{{
            { title: '标题', source: '来源', aiSummary: '摘要', cleanContent: '正文' }[
              notice.matchField
            ]
          }}
        </p>
        <!-- 标签 -->
        <!-- Display labels do not need the selectable group's resize/scroll machinery. -->
        <div class="d-flex flex-wrap ga-1 card-labels">
          <slot name="tags" />
          <v-chip
            v-if="notice.contentType !== null"
            size="small"
            :color="notice.contentType === 'notice' ? 'primary' : 'on-surface-variant'"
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
            variant="text"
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
          :class="{ 'notice-action--past': hasPassed(point, now || beijingMinute()) }"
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
            <span>{{ dueText(point) }}</span>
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
      <slot name="task">
        <HomeTaskButton v-if="now && !deadlines.length" :notice="notice" />
      </slot>
      <slot name="actions" />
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
        icon
        size="small"
        variant="text"
        :color="isStarred ? 'primary' : 'default'"
        :aria-label="isStarred ? '管理通知收藏' : '收藏通知'"
        @click.stop="showFolder = true"
      >
        <v-icon :icon="isStarred ? mdiBookmark : mdiBookmarkOutline" />
        <v-tooltip activator="parent" location="top">
          {{ isStarred ? '管理收藏' : '收藏' }}
        </v-tooltip>
      </v-btn>
      <div
        class="more-actions"
        @keydown.esc="optionsOpen && closeOptions()"
        @focusout="
          (event) => {
            if (!(event.currentTarget as HTMLElement).contains(event.relatedTarget as Node | null))
              optionsOpen = false
          }
        "
      >
        <v-btn
          ref="moreButton"
          aria-label="更多通知操作"
          :aria-expanded="optionsOpen"
          variant="text"
          size="44"
          :icon="mdiDotsHorizontal"
          @click="optionsOpen = !optionsOpen"
        />
        <div v-if="optionsOpen" role="group" aria-label="更多通知操作" class="action-sheet">
          <v-btn
            v-if="showReadAction !== false && !isRead"
            variant="text"
            prepend-icon="$checkCircleOutline"
            @click="handleRead"
            >标记通知为已读</v-btn
          >
          <v-btn
            variant="text"
            :prepend-icon="isPinned ? '$pin' : '$pinOutline'"
            @click="handlePin"
            >{{ isPinned ? '取消置顶通知' : '置顶通知' }}</v-btn
          >
          <v-btn
            v-if="!$slots.share"
            variant="text"
            prepend-icon="$shareVariant"
            @click="shareNotice"
            >分享通知</v-btn
          >
        </div>
      </div>
      <slot name="share" />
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
    border: var(--panel-line);
    box-shadow: var(--panel-shadow);
    transition:
      border-color 150ms,
      box-shadow 150ms;
    overflow-wrap: anywhere;
    container-type: inline-size;
  }
  .card-header {
    min-height: 48px;
    padding-top: 4px;
  }
  .published {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .card-main:last-child {
    padding-bottom: 16px;
  }
  .card-main h3 {
    font-size: 1.075rem;
    line-height: 1.55;
    font-weight: 700;
    letter-spacing: 0.005em;
  }
  .action-summary {
    margin-block-start: 7px;
    font-size: 0.85rem;
    color: rgb(var(--v-theme-secondary));
    font-weight: 550;
  }
  .notice-body {
    flex: 1;
    display: flex;
    flex-direction: column;
  }
  .card-meta {
    flex: 0 0 auto;
    margin-block-start: auto;
    padding: 12px 16px;
  }
  .card-labels :deep(.v-chip--variant-text) {
    padding-inline: 5px;
    background: rgb(var(--v-theme-background));
    border-radius: 6px;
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
  .notice-action {
    padding: 8px 10px;
    background: var(--accent-wash);
    color: rgb(var(--v-theme-primary-darken-1));
    border-radius: 12px;
  }
  .notice-action--past {
    background: rgb(var(--v-theme-background));
    color: var(--muted-ink);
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
    font-size: 0.9rem;
    color: var(--muted-ink);
    margin-top: 6px;
    -webkit-line-clamp: 3;
    line-clamp: 3;
    line-height: 1.65;
  }

  .notice-card:is(:hover, :focus-within) {
    border-color: rgba(var(--v-theme-primary), 0.5);
    box-shadow: 0 6px 24px rgba(var(--v-theme-primary), 0.09);
  }
  .notice-card__open:hover {
    color: rgb(var(--v-theme-primary));
    text-decoration: underline;
    text-underline-offset: 4px;
  }

  .notice-card__open {
    display: block;
    text-decoration: none;
    color: inherit;
    overflow-wrap: anywhere;
  }

  .notice-card__open.clamped {
    display: -webkit-box;
    -webkit-line-clamp: 4;
    line-clamp: 4;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .notice-card__open:focus {
    text-decoration: underline;
    text-underline-offset: 4px;
  }
  .more-actions {
    position: relative;
    display: inline-flex;
  }
  .action-sheet {
    position: absolute;
    inset-inline-end: 0;
    bottom: 100%;
    z-index: 1;
    display: grid;
    padding: 4px;
    min-width: 152px;
    border: var(--panel-line);
    border-radius: 12px;
    color: rgb(var(--v-theme-on-surface));
    background: rgb(var(--v-theme-surface));
    box-shadow: 0 8px 24px rgba(var(--v-theme-on-surface), 0.12);
  }
  .action-sheet .v-btn {
    justify-content: start;
  }
  .notice-card__open:focus-visible {
    background: var(--accent-wash);
    outline: 2px solid rgb(var(--v-theme-primary));
    outline-offset: -2px;
  }

  .notice-card--read .notice-card__open {
    color: rgb(var(--v-theme-on-surface-variant));
  }

  .notice-card--pinned {
    border-left: 3px solid rgb(var(--v-theme-primary));
  }

  .notice-card .notice-summary {
    white-space: normal;
    display: -webkit-box;
    -webkit-box-orient: vertical;
    overflow: hidden;
    overflow-wrap: anywhere;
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
