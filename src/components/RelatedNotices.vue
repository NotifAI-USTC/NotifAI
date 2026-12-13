<script setup lang="ts">
import { watch } from 'vue'
import { relatedNotices, type Related } from '../discovery/api'
import { EvidenceCard } from '../discovery/EvidenceCard'
import { useResource } from '../discovery/useResource'

const props = defineProps<{ noticeId: string }>()
const { data, load, error, pending, clear, retry } = useResource<Related>()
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
  <section v-if="noticeId" class="mt-6 related">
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
      <p class="text-body-medium my-3">
        按发布日期排列。相似通知可能是转载或补充，请对照官网原文。
      </p>
      <p v-if="data.truncated" role="status">已达到检索上限，可能有遗漏。</p>
      <ol class="timeline">
        <li v-for="hit in data.timeline" :key="hit.id">
          <EvidenceCard :hit="hit" :current="hit.id === data.notice.id" />
        </li>
      </ol>
      <p v-if="data.timeline.length === 1">没有找到其他相关发布。</p>
      <h3 class="text-title-medium mt-5 mb-2">年度时间对比</h3>
      <template v-if="data.history.length">
        <p>往年仅按标题相似度匹配，不代表同一政策，也不能预测下一次日期。</p>
        <table class="my-3">
          <thead>
            <tr>
              <th scope="col">通知</th>
              <th scope="col">发布日期</th>
              <th scope="col">截止日期</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="row in [data.notice, ...data.history]" :key="row.id">
              <th scope="row">
                <span v-if="row.id === data.notice.id">本条</span>
                <RouterLink v-else :to="'/detail/' + row.id" class="text-primary-darken-1">{{
                  row.title
                }}</RouterLink>
              </th>
              <td>{{ row.publishDate || '未知' }}</td>
              <td>{{ row.deadline ?? '未标注' }}</td>
            </tr>
          </tbody>
        </table>
        <p v-for="(pattern, i) in data.patterns" :key="i">{{ pattern }}</p>
        <details class="my-3">
          <summary>往年原文与匹配依据</summary>
          <EvidenceCard v-for="row in data.history" :key="row.id" :hit="row" class="mb-3" />
        </details>
      </template>
      <p v-else>暂无往年相似通知。</p>
      <h3 v-if="data.differences.length" class="text-title-medium my-2">差异线索</h3>
      <p v-for="(difference, i) in data.differences" :key="i" class="mb-2">{{ difference }}</p>
    </template>
  </section>
</template>
<style scoped>
.related {
  overflow-wrap: anywhere;
}
.timeline {
  list-style: none;
  border-inline-start: 2px solid rgb(var(--v-theme-outline));
  margin-inline-start: 6px;
  padding-inline-start: 16px;
}
.timeline li {
  position: relative;
  margin-block: 12px;
}
.timeline li::before {
  content: '';
  position: absolute;
  inset-inline-start: -23px;
  top: 22px;
  width: 12px;
  height: 12px;
  border-radius: 50%;
  background: rgb(var(--v-theme-primary));
}
table {
  width: 100%;
  border-collapse: collapse;
}
th,
td {
  text-align: left;
  padding: 8px 4px;
  border-bottom: 1px solid rgba(var(--v-border-color), var(--v-border-opacity));
}
td {
  font-variant-numeric: tabular-nums;
  min-width: 6.5em;
}
summary {
  cursor: pointer;
  padding-block: 12px;
}
@media (max-width: 480px) {
  table {
    font-size: 0.85rem;
  }
  td {
    min-width: 5em;
  }
}
</style>
