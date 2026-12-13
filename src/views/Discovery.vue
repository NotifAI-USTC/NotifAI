<script setup lang="ts">
import { computed, onMounted } from 'vue'
import FeedSubscriptions from '../components/FeedSubscriptions.vue'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { EvidenceCard } from '../discovery/EvidenceCard'
import { pages, useDiscovery } from '../discovery/useDiscovery'
import { NOTICE_CATEGORY_DEFINITIONS, NOTICE_CONTENT_TYPE_DEFINITIONS } from '../types/notice'

const {
  mode,
  form,
  term,
  source,
  place,
  selected,
  mentions,
  onlyLectures,
  isSearch,
  resource,
  pending,
  error,
  stale,
  validation,
  navigate,
  submit,
  resetForm,
  preset,
  restore,
  owner,
  saved,
  message,
  result,
  catalog,
  detail,
} = useDiscovery()
const { sourceItems, loadSources, error: sourceError } = useSourceCatalog()
onMounted(() => void loadSources())
const sources = computed(() => [{ id: '', name: '全部来源' }, ...sourceItems.value])
const categories = [{ key: '', name: '全部分类' }, ...NOTICE_CATEGORY_DEFINITIONS]
const types = [{ key: '', name: '全部文体' }, ...NOTICE_CONTENT_TYPE_DEFINITIONS]
const examples = computed(() =>
  mode.value === 'opportunities'
    ? ['竞赛', '科研项目', '实习', '志愿者', '交换生']
    : ['本科生 奖学金', '本周 讲座', '研究生 推免', '选课'],
)
const dates = {
  dateFrom: '发布起始日',
  dateTo: '发布结束日',
  deadlineFrom: '截止起始日',
  deadlineTo: '截止结束日',
} as const
</script>

<template>
  <v-container class="discover py-5">
    <h1 class="text-headline-medium mb-4">校园发现</h1>
    <nav aria-label="校园发现" class="d-flex flex-wrap ga-2 mb-5">
      <v-btn
        v-for="(name, key) in pages"
        :key="key"
        :variant="mode === key ? 'flat' : 'text'"
        :color="mode === key ? 'primary' : undefined"
        :aria-current="mode === key ? 'page' : undefined"
        @click="navigate(key)"
        >{{ name }}</v-btn
      >
    </nav>
    <FeedSubscriptions v-if="mode === 'feeds'" :source-id="source" />
    <v-card v-else class="pa-4 mb-4">
      <template v-if="mode === 'source'">
        <div class="row">
          <v-select
            :model-value="source || null"
            label="选择通知来源"
            :items="sourceItems"
            item-title="name"
            item-value="id"
            hide-details
            @update:model-value="navigate('source', $event)"
          />
          <v-btn
            v-if="source"
            variant="tonal"
            color="primary"
            prepend-icon="$rss"
            @click="navigate('feeds', source)"
            >订阅此来源</v-btn
          >
          <v-btn v-if="source" variant="text" :disabled="pending" @click="resource.retry"
            >刷新</v-btn
          >
        </div>
      </template>
      <form v-else-if="isSearch" role="search" @submit.prevent="submit()">
        <p v-if="mode === 'opportunities'" class="mb-3">
          默认筛选截止日为今天或以后的机会。索引可能不完整，报名资格和时间以原文为准。
        </p>
        <div class="row">
          <v-text-field
            v-model="form.q"
            type="search"
            label="检索校园通知"
            placeholder="例如：下周截止的奖学金"
            maxlength="160"
            prepend-inner-icon="$magnify"
            hide-details
          />
          <v-btn type="submit" color="primary" height="48">搜索</v-btn>
        </div>
        <div class="d-flex flex-wrap ga-1 my-2">
          <v-btn
            v-for="example in examples"
            :key="example"
            type="button"
            variant="text"
            @click="preset(example)"
            >{{ example }}</v-btn
          >
        </div>
        <details>
          <summary>更多筛选 · 来源、对象与日期</summary>
          <div class="fields">
            <v-select
              v-model="form.sourceId"
              label="来源"
              :items="sources"
              item-title="name"
              item-value="id"
              hide-details
            />
            <v-select
              v-model="form.category"
              label="分类"
              :items="categories"
              item-title="name"
              item-value="key"
              hide-details
            />
            <v-select
              v-model="form.contentType"
              label="文体"
              :items="types"
              item-title="name"
              item-value="key"
              hide-details
            />
            <v-text-field v-model="form.audience" maxlength="48" label="适用对象" hide-details />
            <v-text-field
              v-for="(label, key) in dates"
              :key="key"
              v-model="form[key]"
              type="date"
              :label="label"
              hide-details
            />
            <v-text-field
              v-model.number="form.limit"
              label="结果上限（1–50）"
              type="number"
              min="1"
              max="50"
              step="1"
              hide-details
            />
          </div>
          <p>日期范围含首尾两日，按北京时间计算。</p>
        </details>
        <div class="d-flex flex-wrap align-center ga-2">
          <v-checkbox v-model="form.openOnly" label="仅看未截止" hide-details />
          <v-btn type="button" variant="text" @click="resetForm">重置</v-btn>
          <v-btn
            type="button"
            color="primary"
            variant="tonal"
            prepend-icon="$bellPlusOutline"
            :disabled="!owner"
            @click="submit(true)"
            >保存为智能订阅</v-btn
          >
        </div>
        <p role="status">{{ message }}</p>
        <details v-if="saved.length">
          <summary>本机智能订阅（{{ saved.length }}）</summary>
          <button
            v-for="row in saved"
            :key="row.id"
            type="button"
            class="shortlink"
            @click="restore(row.search)"
          >
            {{ row.search.q }} {{ row.search.sourceId }} {{ row.search.audience }}
            {{ row.search.openOnly ? '· 未截止' : '' }}
          </button>
        </details>
      </form>
      <form v-else role="search" class="row" @submit.prevent="submit()">
        <v-text-field
          v-model="term"
          type="search"
          :label="mode === 'places' ? '校区、地点或别名' : '部门或服务关键词，如借阅、班车'"
          maxlength="80"
          hide-details
        />
        <v-btn type="submit" color="primary">查找</v-btn>
      </form>
      <div v-if="sourceError && (isSearch || mode === 'source')" role="status">
        暂用本机来源目录。<v-btn variant="text" @click="loadSources(true)">重试加载</v-btn>
      </div>
    </v-card>
    <p v-if="validation" role="alert" class="text-error">{{ validation }}</p>
    <p role="status">{{ pending ? '正在加载…' : '' }}</p>
    <div v-if="error" role="alert" class="mb-4">
      {{ error }} {{ stale ? '仍展示上次结果。' : ''
      }}<v-btn variant="text" @click="resource.retry">重试</v-btn>
    </div>
    <section v-if="result && isSearch" class="stack">
      <h2 class="text-title-large" role="status">
        “{{ result.search.q }}” · {{ result.items.length }} 条结果
      </h2>
      <p v-if="result.interpretation.length">检索理解：{{ result.interpretation.join(' · ') }}</p>
      <p v-if="result.truncated">已达到结果或候选上限，建议缩小范围。</p>
      <p v-if="!result.items.length">暂无匹配，请更换关键词或放宽条件。</p>
      <p v-else class="text-body-medium">
        分数仅用于本次排序。对象、地点和截止日请以官网原文为准。
      </p>
      <EvidenceCard v-for="hit in result.items" :key="hit.id" :hit="hit" ranked />
    </section>
    <template v-if="catalog">
      <p role="status" class="mb-3">
        {{ catalog.q || '全部' }} · {{ catalog.items.length }}
        {{ catalog.kind === 'places' ? '个地点' : '个服务来源' }}
      </p>
      <p v-if="!catalog.items.length">暂无匹配，试试其他名称或别名。</p>
      <section v-else-if="catalog.kind === 'places'">
        <p>校区关系示意，不用于导航。近期通知提及的地点不一定是举办地。</p>
        <div class="layout my-3">
          <div class="map" role="group" aria-label="地点示意图">
            <button
              v-for="(item, i) in catalog.items"
              :key="item.name"
              type="button"
              :aria-label="item.name"
              :title="item.name"
              :aria-pressed="selected === i"
              :style="{ left: item.x + '%', top: item.y + '%' }"
              @click="selected = i"
            >
              {{ i + 1 }}
            </button>
          </div>
          <div class="legend">
            <button
              v-for="(item, i) in catalog.items"
              :key="item.name"
              type="button"
              :aria-pressed="selected === i"
              @click="selected = i"
            >
              {{ i + 1 }} · {{ item.name }}（{{ item.notices.length }}）
            </button>
          </div>
        </div>
        <div v-if="place" class="stack">
          <h2 class="text-title-large" role="status">{{ place.campus }} · {{ place.name }}</h2>
          <p v-if="place.aliases.length">别名：{{ place.aliases.join('、') }}</p>
          <v-checkbox v-model="onlyLectures" label="仅看讲座（按标题或分类筛选）" hide-details />
          <p v-if="!mentions.length">该地点暂无符合条件的近期通知。</p>
          <EvidenceCard v-for="hit in mentions" :key="hit.id" :hit="hit" />
        </div>
      </section>
      <div v-else class="services">
        <v-card v-for="service in catalog.items" :key="service.sourceId" class="pa-4">
          <p class="text-body-small">{{ service.group }}</p>
          <h2 class="text-title-medium">{{ service.name }}</h2>
          <p class="my-2">{{ service.keywords.join(' · ') }}</p>
          <div class="d-flex flex-wrap ga-2 align-center">
            <v-btn variant="tonal" @click="navigate('source', service.sourceId)">来源详情</v-btn>
            <v-btn variant="text" @click="navigate('feeds', service.sourceId)">订阅</v-btn>
            <a
              v-if="service.originUrl"
              :href="service.originUrl"
              class="text-primary-darken-1"
              target="_blank"
              rel="noopener noreferrer"
              >官网</a
            >
          </div>
          <details v-if="service.notices.length">
            <summary>近期通知（{{ service.notices.length }}）</summary>
            <EvidenceCard v-for="hit in service.notices" :key="hit.id" :hit="hit" class="mb-2" />
          </details>
          <p v-else class="mt-2">暂无近期通知。</p>
        </v-card>
      </div>
    </template>
    <v-card v-if="detail" class="pa-4">
      <h2 class="text-title-large">{{ detail.name }}</h2>
      <p class="my-2">{{ detail.group }} · 统计于 {{ detail.generatedAt }}</p>
      <p>最近抓取：{{ detail.available ? detail.status : '暂无调度记录' }}</p>
      <p v-if="detail.alerts.length && detail.available">告警：{{ detail.alerts.join('、') }}</p>
      <dl class="fields">
        <div v-for="(value, key) in detail.metrics" :key="key">
          <dt class="text-body-medium">{{ key }}</dt>
          <dd class="text-title-medium">{{ value ?? '暂无数据' }}</dd>
        </div>
      </dl>
    </v-card>
  </v-container>
</template>
<style scoped>
.discover {
  max-width: 1120px;
  overflow-wrap: anywhere;
}
.row,
.layout {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 12px;
}
.row > :first-child {
  flex: 1 1 190px;
  min-width: 0;
}
.fields,
.services,
.stack,
.legend {
  display: grid;
  gap: 16px;
  grid-template-columns: minmax(0, 1fr);
}
.fields {
  margin-block: 16px;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 220px), 1fr));
}
.fields > * {
  min-width: 0;
}
.services {
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 390px), 1fr));
  align-items: start;
}
summary,
.shortlink {
  cursor: pointer;
  padding: 12px 4px;
}
.shortlink {
  display: block;
  text-align: start;
  color: rgb(var(--v-theme-primary-darken-1));
}
.map {
  flex: 1.2 1 340px;
  margin: 22px;
  position: relative;
  min-height: 335px;
  background: radial-gradient(circle, rgba(var(--v-theme-primary), 0.3) 1px, transparent 1.5px) 0
    0/18px 18px;
}
.legend {
  flex: 1 1 310px;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 143px), 1fr));
  gap: 6px;
}
.map button,
.legend button {
  border-radius: 12px;
  min-height: 44px;
  background: rgb(var(--v-theme-surface));
  color: rgb(var(--v-theme-on-surface));
}
.map button {
  position: absolute;
  transform: translate(-50%, -50%);
  width: 44px;
  border-radius: 50%;
  border: 2px solid rgb(var(--v-theme-primary));
}
.legend button {
  text-align: left;
  padding: 6px;
  font-size: 0.875rem;
}
button[aria-pressed='true'] {
  background: rgb(var(--v-theme-primary));
  color: rgb(var(--v-theme-on-primary));
}
button:focus-visible,
summary:focus-visible {
  outline: 3px solid rgb(var(--v-theme-secondary));
  outline-offset: 2px;
}
</style>
