<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from 'vue'
import { useAccountStore } from '../stores/account'
import {
  AccountApiError,
  getRecommendationFeedback,
  putRecommendationFeedback,
  type RecommendationInterest,
} from '../utils/accountApi'

const props = defineProps<{ userId: string; noticeId: string }>()
const account = useAccountStore()
const options = [
  { value: 'interested', label: '感兴趣' },
  { value: 'not_interested', label: '不感兴趣' },
] as const
const interest = ref<RecommendationInterest>(null)
const enabled = ref(false)
const busy = ref(false)
const loadFailed = ref(false)
const status = ref('')
const lifetime = new AbortController()

async function load() {
  if (busy.value) return
  busy.value = true
  loadFailed.value = false
  try {
    const result = await getRecommendationFeedback(props.userId, props.noticeId, lifetime.signal)
    if (lifetime.signal.aborted) return
    enabled.value = result?.enabled ?? false
    interest.value = result?.interest ?? null
  } catch (error) {
    loadFailed.value = !lifetime.signal.aborted && !(error instanceof AccountApiError &&
      (error.code === 'AUTH_REQUIRED' || error.code === 'ACCOUNT_CHANGED'))
  } finally {
    busy.value = false
  }
}

async function choose(value: NonNullable<RecommendationInterest>) {
  if (!enabled.value || busy.value) return
  const next = value === interest.value ? null : value
  busy.value = true
  status.value = ''
  try {
    // Let the write finish on navigation so a retained Home can refresh on confirmation.
    await putRecommendationFeedback(props.userId, props.noticeId, next)
    if (account.user?.id === props.userId && !account.transitioning) {
      account.recommendationFeedbackRevision++
    }
    if (lifetime.signal.aborted) return
    interest.value = next
    status.value = next === null ? '已撤销兴趣反馈。' : '已保存兴趣反馈。'
  } catch (error) {
    if (lifetime.signal.aborted) return
    if (error instanceof AccountApiError && ['RECOMMENDATIONS_DISABLED', 'AUTH_REQUIRED', 'ACCOUNT_CHANGED'].includes(error.code)) {
      enabled.value = false
      status.value = '当前无法提交兴趣反馈。'
    } else {
      status.value = '未能保存兴趣反馈，请重试。'
    }
  } finally {
    busy.value = false
  }
}

onMounted(() => void load())
onBeforeUnmount(() => lifetime.abort())
</script>

<template>
  <v-card-text v-if="enabled || loadFailed || status" class="pt-0">
    <div v-if="enabled" role="group" aria-label="推荐反馈" class="d-flex flex-wrap ga-2">
      <v-btn
        v-for="option in options"
        :key="option.value"
        type="button"
        :aria-pressed="interest === option.value"
        :aria-disabled="busy || undefined"
        :variant="interest === option.value ? 'tonal' : 'outlined'"
        :color="interest === option.value ? 'primary' : undefined"
        @click="choose(option.value)"
      >{{ option.label }}</v-btn>
    </div>
    <div v-if="loadFailed">
      <span role="status">无法读取兴趣反馈。</span>
      <v-btn variant="text" type="button" @click="load">重试</v-btn>
    </div>
    <p role="status" class="text-body-small" :class="{ 'mt-2': status }">{{ status }}</p>
  </v-card-text>
</template>
