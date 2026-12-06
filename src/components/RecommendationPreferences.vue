<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, useId } from 'vue'
import {
  getRecommendationSettings,
  putRecommendationSettings,
  type RecommendationSettings,
} from '../utils/accountApi'
import AppBanner from './AppBanner.vue'

const props = defineProps<{ userId: string }>()
const descriptionId = useId()
const settings = ref<RecommendationSettings | null>(null)
const busy = ref(false)
const error = ref<'load' | 'save' | null>(null)
const visible = computed(() => error.value || settings.value?.available || settings.value?.enabled)
let controller: AbortController | undefined

async function update(enabled?: boolean) {
  if (busy.value) return
  const request = new AbortController()
  controller = request
  busy.value = true
  error.value = null
  try {
    const confirmed = enabled === undefined
      ? await getRecommendationSettings(props.userId, request.signal)
      : await putRecommendationSettings(props.userId, enabled, request.signal)
    if (!request.signal.aborted) settings.value = confirmed
  } catch {
    if (!request.signal.aborted) error.value = enabled === undefined ? 'load' : 'save'
  } finally {
    if (!request.signal.aborted) {
      controller = undefined
      busy.value = false
    }
  }
}

function restoreConfirmed(event: Event) {
  // A native checkbox toggles before the request settles, even with a controlled model.
  if (event.target instanceof HTMLInputElement) event.target.checked = settings.value?.enabled === true
}

onMounted(() => void update())
onBeforeUnmount(() => controller?.abort())
</script>

<template>
  <v-card v-if="visible" class="mb-4">
    <v-card-title tag="h2">隐私与个性化</v-card-title>
    <v-divider />
    <v-card-text @change="restoreConfirmed">
      <AppBanner v-if="error === 'load'" type="error" role="status">
        无法读取推荐设置，请重试。
        <template #append>
          <v-btn variant="text" @click="update()">重试</v-btn>
        </template>
      </AppBanner>
      <template v-if="settings">
        <p :id="descriptionId" class="text-body-medium">
          根据标记为「感兴趣」的通知和已同步的收藏寻找相似通知；标记为「不感兴趣」的通知不会再推荐。订阅用于补充推荐，不将点击或已读历史用于推荐。关闭后会清除兴趣反馈。
        </p>
        <v-switch
          label="个性化通知推荐"
          role="switch"
          :aria-describedby="descriptionId"
          :model-value="settings.enabled"
          :disabled="busy"
          :loading="busy"
          color="primary"
          hide-details
          @update:model-value="update($event === true)"
        />
        <AppBanner v-if="error === 'save'" type="error" role="status">
          无法保存推荐设置，请重试。
        </AppBanner>
      </template>
    </v-card-text>
  </v-card>
</template>
