<script setup lang="ts">
import { computed, onMounted } from 'vue'
import AppBanner from '../components/AppBanner.vue'
import TaskEditor from '../components/TaskEditor.vue'
import { useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import { fetchNoticeById } from '../utils/request'
import { sanitizeNoticeContent } from '../utils/sanitizeNoticeContent'
import { DiscoveryError } from './boundary'
import type { FeedHit } from './campus'
import { useResource } from './useResource'

const props = defineProps<{ hit: FeedHit }>()
const store = useUserSettingsStore()
const { data, pending, error, retry, load } = useResource<NoticeItem>()
const content = computed(() => (data.value ? sanitizeNoticeContent(data.value).html : ''))
onMounted(
  () =>
    void load(async (signal) => {
      const notice = await fetchNoticeById(props.hit.id, signal).catch(() => {
        throw new DiscoveryError('未能载入正文，请重试或打开原文。')
      })
      if (!signal.aborted) {
        store.cacheNotice(notice)
        store.markRead(notice.id)
      }
      return notice
    }),
)
</script>

<template>
  <v-card-text class="preview">
    <p class="byline">
      <RouterLink :to="{ path: '/discover', query: { sourceId: hit.sourceId } }">{{ hit.source }}</RouterLink>
      <span>发布：{{ hit.publishDate || '未知' }}</span>
    </p>
    <p class="summary"><strong>摘要：</strong>{{ data?.aiSummary || hit.summary || '暂无摘要' }}</p>
    <TaskEditor v-if="data" :notice="data" />
    <p v-if="pending" role="status">正在加载正文…</p>
    <AppBanner v-if="error" type="error" role="alert">
      {{ error }} <v-btn variant="text" prepend-icon="$refresh" @click="retry">重试</v-btn>
    </AppBanner>
    <div v-if="content" class="body mt-4" v-html="content" />
    <p v-else-if="data">正文暂不可用。</p>
  </v-card-text>
</template>

<style scoped>
@layer notifai-components {
  .preview {
    overflow-wrap: anywhere;
    line-height: 1.75;
  }
  .byline {
    display: flex;
    gap: 0 12px;
    flex-wrap: wrap;
    align-items: center;
    color: var(--muted-ink);
    font-size: 0.875rem;
  }
  .byline a {
    display: inline-flex;
    align-items: center;
    min-height: 44px;
  }
  .summary {
    background: var(--accent-wash);
    padding: 12px 16px;
    border-radius: 12px;
    margin-block: 4px 16px;
  }
  .body {
    line-height: 1.85;
    font-size: 1rem;
    overflow-x: auto;
  }
  .body :deep(img) {
    max-width: 100%;
    height: auto;
  }
  .preview :deep(a) {
    color: rgb(var(--v-theme-primary-darken-1));
    text-underline-offset: 3px;
  }
  .body :deep(:is(ul, ol)) {
    padding-inline-start: 1.4em;
  }
  .body :deep(p + p) {
    margin-block-start: 0.8em;
  }
}
</style>
