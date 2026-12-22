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
  <section v-if="noticeId && (pending || error || shown)" class="related">
    <header class="related-heading">
      <h2>关联事件</h2>
      <v-btn
        variant="text"
        color="primary"
        prepend-icon="$refresh"
        min-height="44"
        :disabled="pending"
        @click="retry"
        >{{ error ? '重试关联查询' : '刷新关联结果' }}</v-btn
      >
    </header>
    <p v-if="pending" role="status" class="note">正在查找相关通知…</p>
    <p v-if="error" role="alert" class="text-error">
      {{ error }} {{ data ? '仍展示上次结果。' : '' }}
    </p>
    <template v-if="shown && data">
      <p v-if="data.truncated" role="status" class="note">只显示部分关联通知。</p>
      <ol v-if="data.timeline.length" class="timeline" role="list">
        <li
          v-for="hit in data.timeline"
          :key="hit.id"
          :class="{ current: hit.id === data.notice.id }"
        >
          <EvidenceCard :hit="hit" :current="hit.id === data.notice.id" />
        </li>
      </ol>
      <p v-if="data.timeline.length === 1" class="note">没有找到其他相关发布。</p>

      <section v-if="data.history.length" class="history">
        <h3>年度时间对比</h3>
        <p class="note">往年样本 {{ data.history.length }} 条，按标题相似度匹配。</p>
        <div class="history-table" tabindex="0" role="region" aria-label="年度时间对比">
          <table>
            <caption class="sr-only">
              本条通知与往年通知的发布日期和截止线索
            </caption>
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
                  <strong v-if="row.id === data.notice.id">本条</strong>
                  <RouterLink v-else :to="'/detail/' + row.id">{{ row.title }}</RouterLink>
                  <a
                    v-if="row.originUrl"
                    class="original-link"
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
          </table>
        </div>
        <p v-for="(pattern, i) in data.patterns" :key="i" class="observation">{{ pattern }}</p>
        <details>
          <summary>往年原文与匹配依据</summary>
          <EvidenceCard v-for="row in data.history" :key="row.id" :hit="row" class="mb-3" />
        </details>
      </section>
      <section v-if="data.differences.length" class="differences">
        <h3>差异线索</h3>
        <p v-for="(difference, i) in data.differences" :key="i" class="observation">
          {{ difference }}
        </p>
      </section>
    </template>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .related {
    overflow-wrap: anywhere;
    line-height: 1.65;
    margin-block-start: var(--reader-gap);
  }
  .related-heading {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    margin-block-end: 12px;
  }
  h2 {
    font-size: 1.125rem;
  }
  h3 {
    font-size: 1rem;
  }
  .note {
    color: var(--muted-ink);
    font-size: 0.875rem;
    margin-block: 6px 12px;
  }
  .timeline {
    list-style: none;
    padding-inline-start: 6px;
  }
  .timeline li {
    position: relative;
    padding-inline-start: 20px;
  }
  .timeline li:not(:last-child) {
    padding-block-end: 12px;
  }
  .timeline li::before,
  .timeline li:not(:last-child)::after {
    content: '';
    position: absolute;
    inset-block-start: 24px;
    inset-inline-start: 0;
  }
  .timeline li::before {
    inset-inline-start: -5px;
    inline-size: 12px;
    block-size: 12px;
    background: rgb(var(--v-theme-surface));
    border: 2px solid rgb(var(--v-theme-primary));
    border-radius: 50%;
  }
  .timeline li.current::before {
    background: rgb(var(--v-theme-primary));
  }
  .timeline li:not(:last-child)::after {
    inset-block: 36px -24px;
    border-inline-start: var(--panel-line);
  }
  .history,
  .differences {
    margin-block-start: var(--reader-gap);
  }
  .history-table {
    max-inline-size: 100%;
    overflow-x: auto;
    border: var(--panel-line);
    border-radius: 12px;
    background: rgb(var(--v-theme-surface));
    margin-block: 12px;
  }
  table {
    inline-size: 100%;
    border-collapse: collapse;
    font-size: 0.9375rem;
  }
  th,
  td {
    text-align: start;
    padding: 10px 14px;
    vertical-align: top;
  }
  thead {
    background: var(--accent-wash);
  }
  tbody tr {
    border-block-start: var(--panel-line);
  }
  th[scope='row'] {
    min-inline-size: 11em;
    font-weight: 500;
  }
  td {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  a,
  summary {
    color: rgb(var(--v-theme-primary));
    text-underline-offset: 0.2em;
  }
  .original-link {
    display: block;
    inline-size: fit-content;
    padding-block: 4px;
    font-size: 0.875rem;
  }
  summary {
    cursor: pointer;
    min-block-size: 44px;
    padding-block: 10px;
    font-weight: 600;
  }
  summary:hover {
    text-decoration: underline;
  }
  .observation {
    border-inline-start: 3px solid rgb(var(--v-theme-primary));
    padding-inline-start: 12px;
    margin-block: 8px;
  }
}
</style>
