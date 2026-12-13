<script setup lang="ts">
import { computed, onMounted } from 'vue'
import AppBanner from '../components/AppBanner.vue'
import FeedSubscriptions from '../components/FeedSubscriptions.vue'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { emptySearch, type Search } from '../discovery/api'
import { EvidenceCard } from '../discovery/EvidenceCard'
import { pages, useDiscovery } from '../discovery/useDiscovery'
import {
  getNoticeCategoryName,
  getNoticeContentTypeName,
  NOTICE_CATEGORY_DEFINITIONS,
  NOTICE_CONTENT_TYPE_DEFINITIONS,
} from '../types/notice'

const {
  mode,
  form,
  term,
  source,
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
const defaultLimit = emptySearch().limit
function filters(search: Search) {
  return [
    search.sourceId &&
      (sourceItems.value.find((item) => item.id === search.sourceId)?.name ?? search.sourceId),
    search.category && getNoticeCategoryName(search.category),
    search.contentType && getNoticeContentTypeName(search.contentType),
    search.audience && `对象：${search.audience}`,
    (search.dateFrom || search.dateTo) &&
      `发布：${search.dateFrom || '不限'} 至 ${search.dateTo || '不限'}`,
    (search.deadlineFrom || search.deadlineTo) &&
      `截止：${search.deadlineFrom || '不限'} 至 ${search.deadlineTo || '不限'}`,
    search.limit !== defaultLimit && `最多 ${search.limit} 条`,
    search.openOnly && '仅看未截止',
  ]
    .filter(Boolean)
    .join(' · ')
}
const draftFilters = computed(() => filters(form.value))
const resultFilters = computed(() => result.value && filters(result.value.search))

</script>

<template>
  <v-container class="discover py-5">
    <h1 class="text-headline-medium mb-3">校园发现</h1>
    <nav aria-label="校园发现" class="modes mb-4">
      <v-btn
        v-for="(name, key) in pages"
        :key="key"
        :variant="mode === key ? 'flat' : 'text'"
        :color="mode === key ? 'primary-darken-1' : 'on-surface-variant'"
        :aria-current="mode === key ? 'page' : undefined"
        min-height="44"
        class="px-2"
        @click="navigate(key)"
        >{{ name }}</v-btn
      >
    </nav>

    <FeedSubscriptions v-if="mode === 'feeds'" :source-id="source" />
    <v-card v-else class="mb-4" variant="flat" border>
      <v-card-text>
        <div v-if="mode === 'source'" class="controls">
          <v-autocomplete
            :model-value="source || null"
            label="选择通知来源"
            :items="sourceItems"
            item-title="name"
            item-value="id"
            no-data-text="暂无匹配来源"
            prepend-inner-icon="$domain"
            hide-details
            @update:model-value="navigate('source', $event ?? '')"
          />
          <v-btn
            v-if="source"
            variant="tonal"
            color="primary-darken-1"
            prepend-icon="$rss"
            @click="navigate('feeds', source)"
            >订阅此来源</v-btn
          >
          <v-btn
            v-if="source"
            variant="text"
            prepend-icon="$refresh"
            :disabled="pending"
            @click="resource.retry"
            >刷新</v-btn
          >
        </div>
        <form
          v-else-if="isSearch"
          :key="mode"
          role="search"
          :aria-label="pages[mode]"
          autocomplete="off"
          novalidate
          @submit.prevent="submit()"
        >
          <p v-if="mode === 'opportunities'" class="mb-3 text-on-surface-variant">
            默认筛选截止日为今天或以后的机会。索引可能不完整，报名资格和时间以原文为准。
          </p>
          <div class="controls">
            <v-text-field
              v-model="form.q"
              type="search"
              label="检索校园通知"
              placeholder="例如：下周截止的奖学金"
              maxlength="160"
              prepend-inner-icon="$magnify"
              hide-details
            />
            <v-btn type="submit" variant="flat" color="primary-darken-1" height="48">搜索</v-btn>
          </div>
          <div class="d-flex flex-wrap align-center ga-2 my-3" role="group" aria-label="示例搜索">
            <span class="text-on-surface-variant">试试</span>
            <v-chip
              v-for="example in examples"
              :key="example"
              tag="button"
              type="button"
              variant="outlined"
              @click="preset(example)"
              >{{ example }}</v-chip
            >
          </div>
          <v-divider />
          <v-expansion-panels flat multiple variant="accordion" static>
            <v-expansion-panel value="filters">
              <v-expansion-panel-title class="px-2">
                <v-icon icon="$filterVariant" start />
                <span class="text-title-small flex-shrink-0">更多筛选</span>
                <span class="ms-3 text-body-small text-on-surface-variant flex-1-1-0 text-break">
                  {{ draftFilters || '来源、分类、文体、对象与日期' }}
                </span>
              </v-expansion-panel-title>
              <v-expansion-panel-text>
                <div class="fields py-2">
                  <v-autocomplete
                    :model-value="form.sourceId"
                    label="来源"
                    :items="sources"
                    item-title="name"
                    item-value="id"
                    no-data-text="暂无匹配来源"
                    hide-details
                    @update:model-value="form.sourceId = $event ?? ''"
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
                  <v-text-field
                    v-model="form.audience"
                    maxlength="48"
                    label="适用对象"
                    hide-details
                  />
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
                <p class="text-body-small text-on-surface-variant">
                  日期范围含首尾两日，按北京时间计算。
                </p>
              </v-expansion-panel-text>
            </v-expansion-panel>
            <v-expansion-panel v-if="saved.length" value="saved">
              <v-expansion-panel-title class="px-2 text-title-small">
                <v-icon icon="$bellRingOutline" start />本机智能订阅（{{ saved.length }}）
              </v-expansion-panel-title>
              <v-expansion-panel-text>
                <v-list-item
                  v-for="row in saved"
                  :key="row.id"
                  tag="button"
                  type="button"
                  class="w-100 text-start"
                  append-icon="$chevronRight"
                  @click="restore(row.search)"
                >
                  <span class="d-block text-title-medium">{{ row.search.q }}</span>
                  <span class="text-body-small text-on-surface-variant">{{ filters(row.search) }}</span>
                </v-list-item>
              </v-expansion-panel-text>
            </v-expansion-panel>
          </v-expansion-panels>
          <v-divider />
          <div class="d-flex flex-wrap align-center ga-2 mt-2">
            <v-checkbox v-model="form.openOnly" label="仅看未截止" hide-details />
            <v-btn type="button" variant="text" @click="resetForm">重置</v-btn>
            <v-btn
              type="button"
              color="primary-darken-1"
              variant="tonal"
              prepend-icon="$bellPlusOutline"
              :disabled="!owner"
              @click="submit(true)"
              >保存为智能订阅</v-btn
            >
          </div>
          <p class="text-body-small text-on-surface-variant mt-2">
            订阅仅保存在本机，打开时重新检索，不会后台推送。
          </p>
          <p role="status">{{ message }}</p>
        </form>
        <form
          v-else
          role="search"
          :aria-label="pages[mode]"
          class="controls"
          @submit.prevent="submit()"
        >
          <v-text-field
            v-model="term"
            type="search"
            label="部门或服务关键词"
            placeholder="例如：借阅、班车"
            prepend-inner-icon="$domain"
            maxlength="80"
            hide-details
          />
          <v-btn type="submit" variant="flat" color="primary-darken-1" height="48">查找</v-btn>
        </form>
        <AppBanner
          v-if="sourceError && (isSearch || mode === 'source')"
          type="warning"
          role="status"
          class="mt-3"
        >
          暂用本机来源目录。<v-btn variant="text" @click="loadSources(true)">重试加载</v-btn>
        </AppBanner>
      </v-card-text>
    </v-card>

    <AppBanner v-if="validation" type="error" role="alert" class="mb-3">{{ validation }}</AppBanner>
    <p role="status" class="sr-only">{{ pending ? '正在加载…' : '' }}</p>
    <v-progress-linear
      v-if="pending"
      indeterminate
      color="primary"
      aria-label="正在加载"
      class="mb-3"
    />
    <AppBanner v-if="error" type="error" role="alert" class="mb-4">
      {{ error }} {{ stale ? '仍展示上次结果。' : '' }}
      <v-btn variant="text" prepend-icon="$refresh" @click="resource.retry">重试</v-btn>
    </AppBanner>
    <section v-if="result && isSearch" class="stack">
      <header>
        <h2 class="text-title-large" aria-live="polite">
          “{{ result.search.q }}” · {{ result.items.length }} 条结果
        </h2>
        <p v-if="resultFilters" class="text-body-medium mt-1">本次筛选：{{ resultFilters }}</p>
        <p v-if="result.interpretation.length" class="text-body-medium mt-1">
          检索理解：{{ result.interpretation.join(' · ') }}
        </p>
        <p v-if="result.truncated" class="mt-2">已达到结果或候选上限，建议缩小范围。</p>
        <p v-if="!result.items.length" class="mt-2">暂无匹配，请更换关键词或放宽条件。</p>
        <p v-else class="text-body-small text-on-surface-variant mt-2">
          分数仅用于本次排序。对象、地点和截止日请以官网原文为准。
        </p>
      </header>
      <EvidenceCard v-for="hit in result.items" :key="hit.id" :hit="hit" ranked />
    </section>

    <template v-if="catalog">
      <h2 class="text-title-large mb-2" aria-live="polite">
        {{ catalog.q || '全部' }} · {{ catalog.items.length }} 个服务来源
      </h2>
      <p v-if="!catalog.items.length">暂无匹配，试试其他名称或别名。</p>
      <v-row v-else>
        <v-col v-for="service in catalog.items" :key="service.sourceId" cols="12" md="6">
          <v-card tag="article" variant="flat" border>
            <v-card-text>
              <p class="text-body-small text-on-surface-variant mb-1">{{ service.group }}</p>
              <h3 class="text-title-large">{{ service.name }}</h3>
              <p v-if="service.keywords.length" class="mt-2">{{ service.keywords.join(' · ') }}</p>
              <div class="d-flex flex-wrap ga-2 align-center mt-3">
                <v-btn
                  variant="tonal"
                  color="primary-darken-1"
                  :aria-label="'来源详情：' + service.name"
                  @click="navigate('source', service.sourceId)"
                  >来源详情</v-btn
                >
                <v-btn
                  variant="text"
                  prepend-icon="$rss"
                  :aria-label="'订阅：' + service.name"
                  @click="navigate('feeds', service.sourceId)"
                  >订阅</v-btn
                >
                <v-btn
                  v-if="service.originUrl"
                  :href="service.originUrl"
                  :aria-label="'官网：' + service.name + '（新窗口）'"
                  variant="text"
                  prepend-icon="$link"
                  target="_blank"
                  rel="noopener noreferrer"
                  >官网</v-btn
                >
              </div>
            </v-card-text>
            <v-divider />
            <v-expansion-panels v-if="service.notices.length" flat static>
              <v-expansion-panel>
                <v-expansion-panel-title class="px-4">
                  近期通知（{{ service.notices.length }}）
                  <span class="sr-only">：{{ service.name }}</span>
                </v-expansion-panel-title>
                <v-expansion-panel-text>
                  <EvidenceCard
                    v-for="hit in service.notices"
                    :key="hit.id"
                    :hit="hit"
                    class="mb-2"
                  />
                </v-expansion-panel-text>
              </v-expansion-panel>
            </v-expansion-panels>
            <p v-else class="pa-4 text-body-medium text-on-surface-variant">暂无近期通知。</p>
          </v-card>
        </v-col>
      </v-row>
    </template>

    <v-card v-if="detail" class="pa-4" variant="flat" border>
      <h2 class="text-title-large">{{ detail.name }}</h2>
      <p class="my-2 text-body-medium text-on-surface-variant">
        {{ detail.group }} · 统计于 {{ detail.generatedAt }}
      </p>
      <p>最近抓取：{{ detail.available ? detail.status : '暂无调度记录' }}</p>
      <AppBanner
        v-if="detail.alerts.length && detail.available"
        type="warning"
        role="status"
        class="mt-2"
      >
        告警：{{ detail.alerts.join('、') }}
      </AppBanner>
      <v-divider class="my-4" />
      <dl class="fields">
        <div v-for="(value, key) in detail.metrics" :key="key">
          <dt class="text-body-medium text-on-surface-variant">{{ key }}</dt>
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
.modes {
  display: grid;
  gap: 4px;
  grid-template-columns: repeat(5, minmax(0, 1fr));
}
@media (max-width: 720px) {
  .modes {
    display: flex;
    flex-wrap: wrap;
  }
  .modes .v-btn {
    flex: 1 0 30%;
  }
}
.controls {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 12px;
}
.controls > :first-child {
  flex: 1 1 180px;
  min-width: 0;
}
.fields,
.stack {
  display: grid;
  gap: 16px;
  grid-template-columns: minmax(0, 1fr);
}
.fields {
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 200px), 1fr));
}
.fields > * {
  min-width: 0;
}
</style>
