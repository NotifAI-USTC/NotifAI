<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { SOURCE_CATALOG_FALLBACK } from '../types/notice'
import {
  displayTime,
  fetchSourceDetail,
  fetchSourceHealth,
  type SourceDetail,
} from '../discovery/sources'
import { useResource } from '../discovery/useResource'
import ReportIssue from './ReportIssue.vue'

const props = defineProps<{ sourceId?: string }>()
const { data, error, pending, retry, clear, load } = useResource<SourceDetail[]>()
const filter = ref('')
watch(
  () => props.sourceId,
  (id) => {
    clear()
    void load(async (signal) =>
      id ? [await fetchSourceDetail(id, signal)] : fetchSourceHealth(signal),
    )
  },
  { immediate: true },
)
const shown = computed(() => {
  const term = filter.value.trim().toLowerCase()
  return !term || props.sourceId
    ? data.value
    : data.value?.filter((row) =>
        [row.name, row.sourceId, row.scope, row.channel, row.group].some((part) =>
          part.toLowerCase().includes(term),
        ),
      )
})
const fallback = computed(() =>
  SOURCE_CATALOG_FALLBACK.filter((item) =>
    props.sourceId ? item.id === props.sourceId : item.name.includes(filter.value.trim()),
  ),
)
const summary = computed(() => {
  const groups = new Map<string, { due: number; checked: number }>()
  for (const row of data.value ?? []) {
    if (!row.scheduled) continue
    const group = groups.get(row.channel) ?? { due: 0, checked: 0 }
    group.due++
    if (row.onTime) group.checked++
    groups.set(row.channel, group)
  }
  return Array.from(groups, ([label, group]) => `${label} ${group.checked}/${group.due}`).join(
    ' · ',
  )
})
</script>

<template>
  <section class="source-health" aria-label="来源状态">
    <div class="heading">
      <h2 class="text-title-medium">{{ sourceId ? '来源详情' : '来源状态' }}</h2>
      <v-btn v-if="sourceId" variant="text" :to="{ path: '/discover', query: { mode: 'source' } }"
        >全部来源</v-btn
      >
      <v-btn variant="text" :loading="pending" :disabled="pending" min-height="44" @click="retry">{{
        error ? '重试' : '刷新状态'
      }}</v-btn>
    </div>
    <p v-if="data?.length" class="text-body-small">北京时间 · 统计于 {{ data[0]?.generatedAt }}</p>
    <template v-if="!sourceId">
      <p v-if="summary" class="text-body-medium">
        最近一个计划周期内检查成功：{{ summary }}（不含不定期供稿）
      </p>
      <v-text-field
        :model-value="filter"
        type="search"
        label="筛选来源、内容或渠道"
        hide-details
        clearable
        @update:model-value="filter = $event ?? ''"
      />
    </template>
    <ReportIssue link />
    <p v-if="error" role="alert">
      {{ error }}{{ data ? ' 仍展示上次加载的结果。' : ' 可先查看本地来源目录。' }}
    </p>
    <p v-if="pending" role="status">正在加载来源状态…</p>
    <div v-if="error && !data" class="links">
      <router-link
        v-for="source in fallback"
        :key="source.id"
        :to="{ path: '/discover', query: { sourceId: source.id } }"
        >{{ source.name }}</router-link
      >
    </div>
    <p v-if="shown && !shown.length" role="status">
      {{ filter ? '没有匹配的来源，请调整筛选。' : '暂无公开来源。' }}
    </p>
    <div :class="{ directory: !sourceId }">
      <article v-for="row in shown" :key="row.sourceId">
        <header class="heading">
          <h3 class="text-title-medium">
            <template v-if="sourceId">{{ row.name }}</template>
            <router-link v-else :to="{ path: '/discover', query: { sourceId: row.sourceId } }">{{
              row.name
            }}</router-link>
          </h3>
          <span>{{ row.channel }} · {{ row.group }}</span>
        </header>
        <p>{{ row.scope }}</p>
        <p>
          <strong>{{ row.delayed ? '更新可能延迟 · ' : '' }}{{ row.status }}</strong> ·
          {{ row.interval }}
        </p>
        <p>
          最近成功：<time v-if="row.success" :datetime="row.success">{{
            displayTime(row.success)
          }}</time
          ><span v-else>暂无记录</span>
        </p>
        <p>
          最近文章：<time v-if="row.latest" :datetime="row.latest">{{ row.latest }}</time
          ><span v-else>日期未知</span>
        </p>
        <p v-if="row.partialAnalysis" class="text-body-medium">部分通知暂缺摘要，请查看原文。</p>
        <div class="links">
          <a v-if="row.homepage" :href="row.homepage" target="_blank" rel="noopener noreferrer"
            >访问官网</a
          >
          <span v-else>暂无可核实的官网链接</span>
          <router-link
            v-if="!sourceId"
            :to="{ path: '/discover', query: { mode: 'notices', sourceId: row.sourceId } }"
            >查看在库通知</router-link
          >
        </div>
        <details>
          <summary>维护信息</summary>
          <p v-if="row.alerts.length">{{ row.alerts.join(' · ') }}</p>
          <dl>
            <div v-for="(value, label) in row.metrics" :key="label">
              <dt>{{ label }}</dt>
              <dd>{{ value ?? '—' }}</dd>
            </div>
          </dl>
          <p>
            分析覆盖率只表示处理进度，不代表日期准确率。独立场次仅计开场已确认、有效且未在其他来源出现的活动。
          </p>
        </details>
      </article>
    </div>
  </section>
</template>

<style scoped>
.source-health,
.directory {
  display: grid;
  gap: 1rem;
  grid-template-columns: minmax(0, 1fr);
  overflow-wrap: anywhere;
}
.directory {
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 21rem), 1fr));
  align-items: start;
}
.heading,
.links {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 0.5rem 1rem;
}
.heading > :first-child {
  margin-inline-end: auto;
}
article {
  border: 1px solid rgba(var(--v-border-color), var(--v-border-opacity));
  border-radius: 1rem;
  padding: 1rem;
  line-height: 1.65;
}
article > p {
  margin-block: 0.35rem;
}
summary {
  cursor: pointer;
  padding-block: 0.7rem;
}
.links a {
  display: inline-flex;
  align-items: center;
  min-height: 44px;
}
a {
  color: rgb(var(--v-theme-primary));
  text-underline-offset: 0.2em;
}
details {
  border-block-start: 1px solid rgba(var(--v-border-color), var(--v-border-opacity));
}
dl {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 10rem), 1fr));
  gap: 0.65rem;
  margin-block: 0.75rem;
}
dt,
details p {
  font-size: 0.875rem;
}
dd {
  font-variant-numeric: tabular-nums;
  font-weight: 600;
}
</style>
