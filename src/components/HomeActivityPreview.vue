<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { fetchFeed } from '../discovery/campus'

const props = defineProps<{ day: string; refresh: number; blocked: string[] }>()
const collapsed = ref(false)
const count = ref<number | null>(null)
const error = ref(false)
const filters = computed(() => ({ date: props.day, after: '18:00' }))
const partial = ref(false)
const noEvents = computed(() => !error.value && !partial.value && count.value === 0)
let controller: AbortController | undefined

async function load() {
  controller?.abort()
  if (collapsed.value || props.blocked.length > 100) return
  const request = new AbortController()
  controller = request
  error.value = false
  try {
    // 与“按时段看”复用同一次分组逻辑，只取主命中数，不把待核对、同义扩展或转发算作活动。
    const result = await fetchFeed(
      { mode: 'activities', filters: filters.value, q: '', literal: false, exact: false },
      { followed: [], starred: [], blocked: props.blocked, read: [] },
      request.signal,
    )
    if (request.signal.aborted) return
    count.value = result.total
    partial.value = result.truncated
  } catch {
    if (!request.signal.aborted) error.value = true
  }
}
const scope = computed(() => JSON.stringify([props.day, props.blocked]))
watch(scope, () => {
  count.value = null
})
watch([scope, () => props.refresh, collapsed], load, { immediate: true })
onBeforeUnmount(() => controller?.abort())
</script>

<template>
  <div class="activity-preview text-body-medium">
    <template v-if="!collapsed">
      <v-icon icon="$compass" size="20" aria-hidden="true" />
      <span v-if="blocked.length > 100" role="status"
        >活动预览最多支持 100 个屏蔽词，请先调整。</span
      >
      <span v-else-if="error" role="status">
        {{ count === null ? '今晚活动暂时无法加载' : `上次加载：今晚有 ${count} 场活动，更新失败` }}
      </span>
      <span v-else-if="count === null">正在查询今晚活动…</span>
      <span v-else-if="partial">已查到今晚 {{ count }} 场活动（部分结果）</span>
      <span v-else>{{ count ? `今晚有 ${count} 场活动` : '今晚暂无活动' }}</span>
      <v-btn v-if="error && blocked.length <= 100" variant="text" @click="load">重试</v-btn>
      <v-btn
        v-if="blocked.length <= 100"
        variant="text"
        color="primary"
        append-icon="$chevronRight"
        :to="{ path: '/discover', query: { mode: 'activities', ...(noEvents ? {} : filters) } }"
        >{{ noEvents ? '浏览活动' : '按时段看' }}</v-btn
      >
    </template>
    <v-btn
      variant="text"
      :icon="collapsed ? false : '$close'"
      :size="collapsed ? 'small' : 44"
      :aria-expanded="!collapsed"
      :aria-label="collapsed ? '显示活动预览' : '收起活动预览'"
      @click="collapsed = !collapsed"
    >
      <span v-if="collapsed">显示活动预览</span>
      <v-icon v-else icon="$close" size="18" />
    </v-btn>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .activity-preview {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.25rem;
    min-inline-size: 0;
    overflow-wrap: anywhere;
  }
  .activity-preview :deep(.v-btn) {
    min-height: 44px;
    padding-inline: 0.625rem;
  }
}
</style>
