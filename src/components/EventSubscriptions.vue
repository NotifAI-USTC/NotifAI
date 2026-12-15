<script setup lang="ts">
import { computed, ref, shallowRef, watch } from 'vue'
import { beijingDay, fetchSessions, sessionFeedUrl, type Session } from '../schedule/api'
import { eventLocation, sessionOpening } from '../schedule/calendar'
import { shiftLocalDays } from '../utils/date'
import { isOccurrenceId } from '../utils/deadlines'

const props = defineProps<{ session?: unknown }>()
const single = computed(() => props.session !== undefined)
const link = computed(() => {
  if (single.value && !isOccurrenceId(props.session)) return ''
  try {
    return sessionFeedUrl(typeof props.session === 'string' ? props.session : undefined)
  } catch {
    return ''
  }
})
const preview = shallowRef<Session[]>()
const pending = ref(false)
const error = ref('')
const message = ref('')
const refresh = ref(0)
const rows = computed(() =>
  preview.value?.flatMap((item) => {
    const event = sessionOpening(item)
    if (!event || (single.value && item.id !== props.session)) return []
    return [{ item, event, cancelled: item.status === 'cancelled' || event.status === 'cancelled' }]
  }),
)
watch(
  [link, refresh],
  async ([url], previous, cleanup) => {
    if (url !== previous[0]) {
      preview.value = undefined
      message.value = ''
    }
    pending.value = false
    error.value = ''
    if (!url || (!single.value && !refresh.value)) return
    const controller = new AbortController()
    cleanup(() => controller.abort())
    pending.value = true
    try {
      const id = props.session
      const today = beijingDay()
      const params =
        typeof id === 'string'
          ? { id, limit: 1 }
          : { from: today, to: shiftLocalDays(today, 365)!, limit: 3 }
      const { items } = await fetchSessions(params, controller.signal)
      if (!controller.signal.aborted) preview.value = items
    } catch {
      if (!controller.signal.aborted) error.value = '未能刷新活动预览，请检查网络后重试。'
    } finally {
      if (!controller.signal.aborted) pending.value = false
    }
  },
  { immediate: true },
)
async function copy() {
  const url = link.value
  if (!url) return
  try {
    await navigator.clipboard.writeText(url)
    if (url === link.value)
      message.value = '已复制活动订阅链接，请在日历客户端中选择「通过网址订阅」。'
  } catch {
    if (url === link.value) message.value = '复制失败，请长按或右键复制活动 ICS 链接。'
  }
}
</script>

<template>
  <v-card class="mb-4">
    <v-card-title tag="h2" class="text-wrap"
      >活动日程订阅 · {{ single ? '单场' : '全校公开活动' }}</v-card-title
    >
    <v-card-text class="event-subscription">
      <p v-if="!link" role="alert">
        {{
          single
            ? '场次链接无效或服务不可用，请从活动详情重新进入。'
            : '活动订阅地址不可用，请检查服务配置。'
        }}
      </p>
      <template v-else>
        <p>
          {{
            single
              ? '仅订阅此场活动。'
              : '包含过去 90 天至未来 365 天的全校活动，不使用通知订阅的来源、分类和关键词。'
          }}公开链接不包含个人身份、待办或备注。
        </p>
        <p class="my-2">
          字段预览：活动名称、开场、已知的结束时间、地点和取消状态。按北京时间显示，改期沿用同一日程标识；更新频率由客户端决定。
        </p>
        <article
          v-for="{ item, event, cancelled } in rows"
          :key="item.id"
          class="border rounded-lg pa-3 my-2"
        >
          <strong v-if="cancelled">已取消 · </strong>
          <RouterLink
            :to="{
              path: `/detail/${item.noticeId}`,
              query: { session: item.id, action: event.id },
            }"
            class="text-primary-darken-1"
            >{{ item.title }}</RouterLink
          >
          <p>
            {{ event.date }} {{ event.time || '具体时段待定'
            }}<template v-if="event.endTime">
              – {{ event.endDate && event.endDate !== event.date ? event.endDate : '' }}
              {{ event.endTime }}</template
            >
          </p>
          <p>{{ eventLocation(item) || '地点待核对' }}</p>
        </article>
        <p v-if="error" role="alert">{{ error }}</p>
        <p v-else-if="rows && !rows.length" role="status">
          {{ single ? '此场次没有可订阅的已确认开场。' : '暂无近期活动可预览。' }}
        </p>
        <div class="d-flex flex-wrap align-center ga-3 my-3">
          <v-btn variant="text" :loading="pending" @click="refresh++">{{
            error ? '重试' : single ? '刷新场次' : '预览近期活动'
          }}</v-btn>
          <template v-if="!single || rows?.length">
            <a :href="link" target="_blank" rel="noopener noreferrer" class="text-primary-darken-1"
              >活动 ICS</a
            >
            <v-btn color="primary" variant="tonal" prepend-icon="$contentCopy" @click="copy"
              >复制活动订阅链接</v-btn
            >
          </template>
        </div>
        <p>直接下载的文件不会自动更新。</p>
        <p role="status">{{ message }}</p>
      </template>
    </v-card-text>
  </v-card>
</template>

<style scoped>
.event-subscription {
  overflow-wrap: anywhere;
}
.event-subscription :deep(.v-btn) {
  max-inline-size: 100%;
  block-size: auto;
  min-block-size: 44px;
}
.event-subscription :deep(.v-btn__content) {
  white-space: normal;
  min-inline-size: 0;
}
</style>
