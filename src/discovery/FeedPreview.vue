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
    <p class="text-body-medium text-on-surface-variant">
      {{ hit.source }} · 发布：{{ hit.publishDate || '未知' }}
    </p>
    <p class="my-3"><strong>摘要：</strong>{{ data?.aiSummary || hit.summary || '暂无摘要' }}</p>
    <TaskEditor v-if="data" :notice="data" />
    <p v-if="pending" role="status">正在加载正文…</p>
    <AppBanner v-if="error" type="error" role="alert">
      {{ error }} <v-btn variant="text" prepend-icon="$refresh" @click="retry">重试</v-btn>
    </AppBanner>
    <div v-if="content" class="body mt-4" v-html="content" />
    <p v-else-if="data">正文暂不可用，请查看原文。</p>
  </v-card-text>
</template>

<style scoped>
.preview {
  overflow-wrap: anywhere;
}
.body {
  line-height: 1.8;
  overflow-x: auto;
}
.body :deep(img) {
  max-width: 100%;
  height: auto;
}
.body :deep(a) {
  color: rgb(var(--v-theme-primary-darken-1));
}
.body :deep(:is(ul, ol)) {
  padding-inline-start: 1.4em;
}
</style>
