<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { SOURCE_CATALOG_FALLBACK, type StatsResponse } from '../types/notice'
import { fetchStats } from '../utils/request'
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
const {
  data: stats,
  pending: loadingStats,
  error: statsError,
  load: loadStats,
  clear: clearStats,
  retry: retryStats,
} = useResource<StatsResponse>()

function refresh() {
  if (!props.sourceId && !loadingStats.value && (!error.value || statsError.value)) retryStats()
  retry()
}

const filter = ref('')
watch(
  () => props.sourceId,
  (id) => {
    clear()
    clearStats()
    void load(async (signal) =>
      id ? [await fetchSourceDetail(id, signal)] : fetchSourceHealth(signal),
    )
    if (!id) void loadStats(fetchStats)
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
  const groups = new Map<string, { due: number; checked: number; unknown: number }>()
  for (const row of data.value ?? []) {
    if (!row.scheduled) continue
    const group = groups.get(row.channel) ?? { due: 0, checked: 0, unknown: 0 }
    group.due++
    if (row.onTime) group.checked++
    if (row.onTime === null) group.unknown++
    groups.set(row.channel, group)
  }
  return Array.from(groups, ([label, group]) => {
    const known = group.due - group.unknown
    if (!known) return `${label} ${group.unknown} 个时间未知`
    const note = group.unknown ? `（另有 ${group.unknown} 个时间未知）` : ''
    return `${label} ${group.checked}/${known}${note}`
  }).join(' · ')
})
</script>

<template>
  <section class="source-health" aria-label="来源状态">
    <div class="heading">
      <h2 class="text-title-medium">{{ sourceId ? '来源详情' : '来源状态' }}</h2>
      <v-btn v-if="sourceId" variant="text" :to="{ path: '/discover', query: { mode: 'source' } }"
        >全部来源</v-btn
      >
      <v-btn variant="text" :loading="pending" :disabled="pending" min-height="44" @click="refresh">
        {{ error ? '重试' : '刷新状态' }}
      </v-btn>
    </div>
    <div v-if="!sourceId" class="overview">
      <h3 class="text-title-medium">全站运行概览</h3>
      <p v-if="loadingStats" role="status">正在读取公开统计…</p>
      <div v-if="statsError" role="alert">
        公开统计暂不可用。{{ stats ? '仍展示上次加载的统计。' : '' }}{{ statsError }}
        <v-btn variant="text" min-height="44" @click="retryStats">重试统计</v-btn>
      </div>
      <template v-if="stats">
        <dl>
          <div>
            <dt>在库通知</dt>
            <dd>{{ stats.total }}</dd>
          </div>
          <div>
            <dt>通知来源</dt>
            <dd>{{ stats.sourceCount }}</dd>
          </div>
          <div>
            <dt>近 24 小时新增</dt>
            <dd>{{ stats.last24hNew }}</dd>
          </div>
          <div>
            <dt>未来 7 天截止</dt>
            <dd>{{ stats.last7DaysDdl }}</dd>
          </div>
        </dl>
        <p>
          全站最近抓取（北京时间）：
          <time v-if="stats.lastCrawlAt" :datetime="stats.lastCrawlAt">{{
            displayTime(stats.lastCrawlAt)
          }}</time>
          <span v-else>未知</span>
        </p>
      </template>
    </div>
    <div v-if="data?.length" class="text-body-medium">
      <p>来源状态统计于 {{ data[0]?.generatedAt }}（北京时间）</p>
      <p v-if="!sourceId && summary">
        最近一个计划周期内检查成功的来源数 / 时间已知的来源数：{{ summary }}
      </p>
    </div>
    <template v-if="!sourceId">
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
        <p :class="{ 'text-error': row.failed }">
          <strong>{{ row.status }}</strong>{{ row.delayed ? ' · 更新可能延迟' : '' }}
        </p>
        <p v-if="row.failed">本次未能完整抓取，可能漏收新通知。请核对原始发布渠道。</p>
        <p>更新周期：{{ row.interval }}</p>
        <p>
          最近尝试：<time v-if="row.attempt" :datetime="row.attempt">{{ displayTime(row.attempt) }}</time>
          <span v-else>暂无记录</span>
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
        <p v-if="row.partialAnalysis" class="text-body-medium">部分通知尚未完成分析。</p>
        <div class="links">
          <a
            v-if="row.homepage"
            :href="row.homepage"
            :aria-label="`访问官网 · ${row.name}（新窗口）`"
            target="_blank"
            rel="noopener noreferrer"
            >访问官网</a
          >
          <span v-else>暂无可核实的官网链接</span>
          <router-link
            v-if="!sourceId"
            :aria-label="`查看在库通知 · ${row.name}`"
            :to="{ path: '/discover', query: { mode: 'notices', sourceId: row.sourceId } }"
            >查看在库通知</router-link
          >
        </div>
        <details>
          <summary :aria-label="`维护信息 · ${row.name}`">维护信息</summary>
          <p v-if="row.alerts.length">{{ row.alerts.join(' · ') }}</p>
          <dl>
            <div v-for="(value, label) in row.metrics" :key="label">
              <dt>{{ label }}</dt>
              <dd>{{ value ?? '未知' }}</dd>
            </div>
          </dl>
          <p>
            分析覆盖率为已处理通知的占比。独立场次按已确认开场时间的有效活动去重统计。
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
.overview {
  padding: 1rem;
  background: var(--accent-wash);
  border-radius: var(--panel-radius);
  line-height: 1.65;
}
.overview dl {
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 8rem), 1fr));
}
.overview dd {
  font-size: 1.375rem;
}
.overview p {
  font-size: 0.875rem;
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
