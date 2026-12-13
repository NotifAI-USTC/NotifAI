<script setup lang="ts">
import { computed, onScopeDispose, ref, shallowRef, watch } from 'vue'
import type { NoticeItem } from '../types/notice'
import { useAccountStore } from '../stores/account'
import {
  alertError,
  correct,
  getAlerts,
  getReports,
  reasons,
  statuses,
  updateAlerts,
  type Report,
} from '../utils/alerts'

const props = defineProps<{ notice: NoticeItem }>()
const account = useAccountStore()
const key = computed(() => props.notice.canonicalId || props.notice.id)
const open = ref(false)
const busy = ref(false)
const type = ref<keyof typeof reasons | null>(null)
const description = ref('')
const error = ref('')
const message = ref('')
const reports = shallowRef<Report[]>([])
const muted = ref<boolean>()
const choices = Object.entries(reasons).map(([value, title]) => ({ value, title }))
let generation = 0

watch(
  [key, () => props.notice.revision, () => account.user?.id],
  () => {
    generation++
    open.value = busy.value = false
    reports.value = []
    description.value = message.value = error.value = ''
    type.value = null
    muted.value = undefined
  },
  { flush: 'sync' },
)
onScopeDispose(() => {
  generation++
})

async function run(action: 'read' | 'report' | 'mute') {
  const user = account.user?.id
  const noticeId = key.value
  const revision = props.notice.revision
  if (busy.value || !user || !revision) return
  const current = ++generation
  busy.value = true
  error.value = message.value = ''
  try {
    if (action === 'read') {
      const data = await getReports(user, noticeId)
      if (current !== generation) return
      reports.value = data.filter((r) => r.revision === revision)
      const state = await getAlerts(user)
      if (current === generation)
        muted.value = state.enabled ? state.preferences.mutedIds.includes(noticeId) : undefined
    } else if (action === 'report' && type.value) {
      const data = await correct(user, {
        noticeId,
        revision,
        type: type.value,
        description: description.value.trim() || null,
      })
      if (current !== generation) return
      reports.value = [data, ...reports.value.filter((r) => r.id !== data.id)]
      description.value = ''
      type.value = null
      message.value = '已提交，可在此查看审核状态。'
    } else if (action === 'mute') {
      const state = await getAlerts(user)
      if (current !== generation || !state.enabled) return
      const ids = new Set(state.preferences.mutedIds)
      if (muted.value) ids.delete(noticeId)
      else ids.add(noticeId)
      const result = await updateAlerts(
        user,
        state,
        { ...state.preferences, mutedIds: [...ids] },
        true,
      )
      if (current === generation) {
        muted.value = result.preferences.mutedIds.includes(noticeId)
        message.value = muted.value ? '已停止推送此通知。' : '已恢复此通知的推送。'
      }
    }
  } catch (e) {
    if (current === generation) error.value = alertError(e)
  } finally {
    if (current === generation) busy.value = false
  }
}

function toggleCorrection() {
  open.value = !open.value
  if (open.value) void run('read')
}
</script>

<template>
  <div class="my-3">
    <v-btn variant="text" color="primary" :aria-expanded="open" @click="toggleCorrection"
      >通知纠错</v-btn
    >
    <template v-if="open">
      <p v-if="!account.user" class="text-body-medium">请登录后提交纠错和查看反馈。</p>
      <p v-else-if="!notice.revision" role="status">当前缓存缺少版本号，请联网刷新详情后再试。</p>
      <form v-else class="mt-2" @submit.prevent="run('report')">
        <p class="text-body-small mb-3">
          反馈对应第 {{ notice.revision }} 版，仅供管理员审核。请勿填写个人敏感信息。
        </p>
        <v-select v-model="type" label="错误类型" :items="choices" :disabled="busy" />
        <v-textarea
          v-model="description"
          label="补充说明（选填）"
          :rows="2"
          maxlength="500"
          counter
          :disabled="busy"
        />
        <v-btn
          color="primary"
          type="submit"
          class="me-2 mb-2"
          :disabled="!type || busy || reports.some((r) => r.type === type)"
          >提交纠错</v-btn
        >
        <v-btn
          v-if="muted !== undefined"
          type="button"
          variant="text"
          class="mb-2"
          :disabled="busy"
          @click="run('mute')"
          >{{ muted ? '恢复此通知推送' : '不再推送此通知' }}</v-btn
        >
        <p v-for="r in reports" :key="r.id" class="text-body-medium">
          {{ reasons[r.type] }} · {{ statuses[r.status] }}
        </p>
        <p v-if="message" role="status">{{ message }}</p>
        <div v-if="error" role="alert" class="text-error">
          {{ error }} <v-btn variant="text" :disabled="busy" @click="run('read')">重新读取</v-btn>
        </div>
      </form>
    </template>
  </div>
</template>
