<script setup lang="ts">
import { computed, watch } from 'vue'
import { relatedNotices, type Related } from '../discovery/api'
import { EvidenceCard } from '../discovery/EvidenceCard'
import { useResource } from '../discovery/useResource'

const props = defineProps<{ noticeId: string }>()
const { data, load, error, pending, clear, retry } = useResource<Related>()
// Nothing related is the common case: leave the page free of an empty section.
const shown = computed(
  () =>
    !!data.value &&
    (data.value.timeline.length > 1 ||
      data.value.history.length > 0 ||
      data.value.differences.length > 0),
)
watch(
  () => props.noticeId,
  (id) => {
    clear()
    if (id) void load((signal) => relatedNotices(id, signal))
  },
  { immediate: true, flush: 'sync' },
)
</script>

<template>
  <section v-if="noticeId && (error || shown)" class="mt-6 related">
    <div class="d-flex align-center flex-wrap ga-2">
      <h2 class="text-title-large">关联事件</h2>
      <v-btn v-if="data || error" variant="text" :disabled="pending" @click="retry">{{
        error ? '重试关联查询' : '刷新关联结果'
      }}</v-btn>
    </div>
    <p role="status">{{ pending ? '正在查找相关通知…' : '' }}</p>
    <p v-if="error" role="alert" class="text-error">
      {{ error }} {{ data ? '仍展示上次结果。' : '' }}
    </p>
    <template v-if="data">
      <p v-if="data.truncated" role="status" class="text-body-small mt-2">只显示部分关联通知。</p>
      <v-timeline
        v-if="data.timeline.length"
        side="end"
        density="compact"
        align="start"
        truncate-line="both"
        class="my-4"
      >
        <v-timeline-item
          v-for="hit in data.timeline"
          :key="hit.id"
          size="x-small"
          :dot-color="hit.id === data.notice.id ? 'primary' : 'secondary'"
          width="100%"
        >
          <EvidenceCard :hit="hit" :current="hit.id === data.notice.id" />
        </v-timeline-item>
      </v-timeline>
      <p v-if="data.timeline.length === 1">没有找到其他相关发布。</p>
      <template v-if="data.history.length">
        <h3 class="text-title-medium mt-5 mb-2">年度时间对比</h3>
        <p>
          往年样本
          {{ data.history.length }} 条，按标题相似度匹配。
        </p>
        <v-table density="comfortable" class="my-3 rounded-lg">
          <thead>
            <tr>
              <th scope="col">通知</th>
              <th scope="col">发布日期</th>
              <th scope="col">截止线索（需核对）</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="row in [data.notice, ...data.history]" :key="row.id">
              <th scope="row">
                <span v-if="row.id === data.notice.id">本条</span>
                <RouterLink v-else :to="'/detail/' + row.id" class="text-primary-darken-1">{{
                  row.title
                }}</RouterLink>
                <a
                  v-if="row.originUrl"
                  class="d-block text-primary"
                  :href="row.originUrl"
                  target="_blank"
                  rel="noopener noreferrer"
                  :aria-label="`${row.title}的原文`"
                  >查看原文</a
                >
              </th>
              <td>{{ row.publishDate || '未知' }}</td>
              <td>{{ row.deadline ?? '未标注' }}</td>
            </tr>
          </tbody>
        </v-table>
        <p v-for="(pattern, i) in data.patterns" :key="i">{{ pattern }}</p>
        <v-expansion-panels flat class="my-3">
          <v-expansion-panel title="往年原文与匹配依据">
            <v-expansion-panel-text>
              <EvidenceCard v-for="row in data.history" :key="row.id" :hit="row" class="mb-3" />
            </v-expansion-panel-text>
          </v-expansion-panel>
        </v-expansion-panels>
      </template>
      <h3 v-if="data.differences.length" class="text-title-medium mt-5 mb-2">差异线索</h3>
      <p v-for="(difference, i) in data.differences" :key="i" class="mb-2">{{ difference }}</p>
    </template>
  </section>
</template>
<style scoped>
.related {
  overflow-wrap: anywhere;
}
td {
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
th:first-child {
  min-width: 7em;
}
</style>
