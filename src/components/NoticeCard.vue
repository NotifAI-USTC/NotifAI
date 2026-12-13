<script setup lang="ts">
import { ref, computed } from 'vue'
import { useUserSettingsStore } from '../stores/userSettings'
import { getNoticeCategoryName, getNoticeContentTypeName } from '../types/notice'
import type { NoticeItem } from '../types/notice'
import type { RecommendationReason } from '../utils/accountApi'
import { deadlinePoints, deadlineText } from '../utils/deadlines'
import { isUrgent, formatRemaining } from '../utils/date'
import { useToday } from '../composables/useToday'
import { hapticStar, hapticRead, hapticMedium } from '../utils/haptics'
import { getTagColor } from '../utils/tags'
import ShareDialog from './ShareDialog.vue'
import FolderDialog from './FolderDialog.vue'

const props = defineProps<{
  notice: NoticeItem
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

const today = useToday()
const deadlines = computed(() => deadlinePoints(props.notice))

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
  <v-card :class="cardClasses" :elevation="isRead ? 1 : 2" :data-notice-id="notice.id">
    <!-- 置顶标记 -->
    <v-chip v-if="isPinned" size="x-small" color="primary" variant="tonal" class="pin-badge">
      <v-icon size="12">$pin</v-icon>
    </v-chip>

    <div
      class="notice-card__open"
      :aria-label="`打开通知：${notice.title}`"
      role="link"
      tabindex="0"
      @click="handleClick"
      @keydown.enter.prevent="handleClick"
      @keydown.space.prevent="handleClick"
    >
      <!-- 标题 -->
      <v-card-title class="text-body-large font-weight-bold pa-0 mb-2 line-clamp-2">
        {{ notice.title }}
      </v-card-title>

      <!-- AI 摘要 -->
      <v-card-subtitle class="notice-summary text-body-medium pa-0 mb-3">
        {{
          notice.matchSnippet ||
          notice.aiSummary ||
          (notice.analysisStatus === 'pending' ? '待分析 · 可直接阅读原文' : '暂无 AI 摘要')
        }}
      </v-card-subtitle>
    </div>

    <v-card-text class="pt-0">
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
      <div class="d-flex flex-wrap ga-2">
        <v-chip size="small" color="primary-darken-1" variant="tonal">
          {{ notice.source }}
        </v-chip>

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
          color="secondary"
          variant="outlined"
        >
          {{ getNoticeCategoryName(category) }}
        </v-chip>

        <v-chip
          v-for="point in deadlines"
          :key="point.occurrenceId ?? point.date"
          :title="deadlineText(point)"
          class="deadline-chip"
          size="small"
          :color="isUrgent(point.date, 3, today) ? 'error' : 'default'"
          :variant="isUrgent(point.date, 3, today) ? 'flat' : 'outlined'"
        >
          <v-icon start size="small">$clockOutline</v-icon>
          {{
            [point.label, point.time, formatRemaining(point.date, today)]
              .filter(Boolean)
              .join(' · ')
          }}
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
    </v-card-text>

    <!-- 操作按钮 -->
    <v-card-actions class="card-actions">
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
    transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
    position: relative;
  }

  .deadline-chip {
    max-width: 100%;
  }
  .deadline-chip :deep(.v-chip__content) {
    display: block;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .notice-summary {
    opacity: 1;
  }

  .notice-card:hover {
    transform: translateY(-2px);
  }

  .notice-card__open {
    cursor: pointer;
    padding: 16px 16px 0;
  }

  .notice-card__open:focus-visible {
    outline: 2px solid rgb(var(--v-theme-primary));
    outline-offset: -2px;
  }

  .notice-card--read {
    opacity: 0.65;
  }

  .notice-card--pinned {
    border-left: 3px solid rgb(var(--v-theme-primary));
  }

  .pin-badge {
    position: absolute;
    top: 8px;
    right: 8px;
    background: rgba(var(--v-theme-primary), 0.1);
    border-radius: 50%;
    padding: 4px;
  }

  .line-clamp-2 {
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }

  .card-actions {
    opacity: 0;
    transition: opacity 0.2s ease;
  }

  .notice-card:hover .card-actions,
  .notice-card:focus-within .card-actions {
    opacity: 1;
  }

  /* 移动端始终显示操作按钮 */
  @media (max-width: 960px) {
    .card-actions {
      opacity: 1;
    }
  }
}
</style>
