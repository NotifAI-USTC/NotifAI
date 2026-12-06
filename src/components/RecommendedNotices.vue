<script setup lang="ts">
import { useId } from 'vue'
import { useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import type { Recommendations } from '../utils/accountApi'
import AppBanner from './AppBanner.vue'
import NoticeCard from './NoticeCard.vue'

defineProps<{
  items: NoticeItem[]
  source: Recommendations['source']
  loading: boolean
  failed: boolean
}>()
const emit = defineEmits<{
  open: [id: string]
  read: [id: string]
  star: [id: string]
  retry: []
}>()
const store = useUserSettingsStore()
const headingId = useId()
</script>

<template>
  <section :aria-labelledby="headingId" class="pb-6">
    <h2 :id="headingId" class="text-title-large mb-2">为你推荐</h2>
    <p v-if="loading" role="status" class="text-body-medium">正在加载推荐通知…</p>
    <AppBanner v-else-if="failed" type="error" role="status">
      推荐暂时无法加载。
      <template #append>
        <v-btn variant="text" @click="emit('retry')">重试</v-btn>
      </template>
    </AppBanner>
    <p v-else-if="!items.length" role="status" class="text-body-medium">暂无可推荐通知</p>
    <template v-else>
      <p v-if="source === 'fallback'" class="text-body-medium mb-2">
        暂未找到相似通知，先看看近期通知。
      </p>
      <v-row tag="ol" class="recommendation-list">
        <v-col v-for="notice in items" :key="notice.id" tag="li" cols="12" md="4" class="d-flex">
          <NoticeCard
            :notice="notice"
            :is-read="store.isRead(notice.id)"
            @click="emit('open', $event)"
            @read="emit('read', $event)"
            @star="emit('star', $event)"
          />
        </v-col>
      </v-row>
    </template>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .recommendation-list {
    list-style: none;
    padding: 0;
  }
}
</style>
