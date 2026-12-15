<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { mdiApps } from '@mdi/js'
import { useRoute } from 'vue-router'
import SourceHealth from '../components/SourceHealth.vue'
import CampusFeed from '../discovery/CampusFeed.vue'
import { feedModes, type FeedMode } from '../discovery/campus'
import { features } from '../schedule/features'
import AppBanner from '../components/AppBanner.vue'
import FeedSubscriptions from '../components/FeedSubscriptions.vue'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { emptySearch, type Search } from '../discovery/api'
import FeedCard from '../discovery/FeedCard.vue'
import { pages, useDiscovery } from '../discovery/useDiscovery'
import {
  getNoticeCategoryName,
  getNoticeContentTypeName,
  NOTICE_CATEGORY_DEFINITIONS,
  NOTICE_CONTENT_TYPE_DEFINITIONS,
} from '../types/notice'

const root = ref<HTMLElement | null>(null)
const route = useRoute()
const stream = ref<FeedMode>('all')
const feed = ref<InstanceType<typeof CampusFeed>>()
const serviceIcons = {
  opportunities: '$school',
  search: '$magnifyScan',
  services: '$domain',
  source: '$database',
  feeds: '$rss',
} as const
const {
  mode,
  isFeed,
  panels,
  services,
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
} = useDiscovery(root)
const { sourceItems, loadSources, error: sourceError } = useSourceCatalog()
onMounted(() => void loadSources())
const feedSources = computed(() =>
  sourceItems.value.flatMap(({ id, name }) => (id ? [{ id, name }] : [])),
)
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
  <v-container class="discover py-4">
    <div ref="root">
      <header class="page-heading mb-3">
        <h1>校园发现</h1>
        <nav aria-label="校园发现" class="modes">
          <v-btn-group variant="text" divided border rounded="lg" class="streams bg-surface">
            <template v-for="(name, key) in feedModes" :key="key">
              <v-btn
                v-if="features.events || key === 'notices'"
                :variant="isFeed && stream === key ? 'flat' : 'text'"
                :color="isFeed && stream === key ? 'primary-darken-1' : 'on-surface'"
                :aria-current="isFeed && stream === key ? 'page' : undefined"
                @click="mode === key && stream !== key ? feed?.fresh(key) : navigate(key)"
                >{{ name }}</v-btn
              >
            </template>
          </v-btn-group>
          <v-menu location="bottom end" :offset="6">
            <template #activator="{ props }">
              <v-btn
                v-bind="props"
                :variant="isFeed ? 'text' : 'tonal'"
                :color="isFeed ? 'on-surface' : 'primary-darken-1'"
                :aria-current="isFeed ? undefined : 'page'"
                :prepend-icon="mdiApps"
                append-icon="$dropdown"
                class="px-2"
                >{{ isFeed ? '更多服务' : pages[mode] }}</v-btn
              >
            </template>
            <v-list aria-label="更多服务" min-width="180" rounded="lg">
              <v-list-item
                v-for="(icon, key) in serviceIcons"
                :key="key"
                :active="!isFeed && mode === key"
                :prepend-icon="icon"
                :title="pages[key]"
                color="primary-darken-1"
                @click="navigate(key)"
              />
            </v-list>
          </v-menu>
        </nav>
      </header>
      <AppBanner
        v-if="sourceError && (isFeed || isSearch || mode === 'source')"
        type="warning"
        role="status"
        class="mb-3"
      >
        暂用本机来源目录。<v-btn variant="text" @click="loadSources(true)">重试加载</v-btn>
      </AppBanner>

      <CampusFeed
        v-if="isFeed"
        ref="feed"
        :key="JSON.stringify([owner, route.fullPath])"
        :owner="owner"
        :sources="feedSources"
        @stream="stream = $event"
      />
      <FeedSubscriptions v-else-if="mode === 'feeds'" :source-id="source" />
      <v-card v-else class="mb-4" variant="flat" border rounded="lg">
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
              :to="{ path: '/discover', query: { mode: 'notices', sourceId: source } }"
              >浏览通知</v-btn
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
              默认显示今天及以后截止的机会。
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
              <v-btn type="submit" variant="flat" color="primary-darken-1" min-height="48"
                >搜索</v-btn
              >
            </div>
            <div class="d-flex flex-wrap align-center ga-2 my-2" role="group" aria-label="示例搜索">
              <span class="text-on-surface-variant">试试</span>
              <v-chip
                v-for="example in examples"
                :key="example"
                tag="button"
                type="button"
                variant="tonal"
                class="example"
                @click="preset(example)"
                >{{ example }}</v-chip
              >
            </div>
            <v-divider />
            <v-expansion-panels v-model="panels" flat multiple variant="accordion" static>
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
                    <span class="text-body-small text-on-surface-variant">{{
                      filters(row.search)
                    }}</span>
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
              订阅仅保存在本机，打开时重新检索。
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
            <v-btn type="submit" variant="flat" color="primary-darken-1" min-height="48"
              >查找</v-btn
            >
          </form>
        </v-card-text>
      </v-card>

      <AppBanner v-if="validation" type="error" role="alert" class="mb-3">{{
        validation
      }}</AppBanner>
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
        </header>
        <div class="grid">
          <FeedCard v-for="hit in result.items" :key="hit.id" :hit="hit" />
        </div>
      </section>

      <template v-if="catalog">
        <h2 class="text-title-large mb-2" aria-live="polite">
          {{ catalog.q || '全部' }} · {{ catalog.items.length }} 个服务来源
        </h2>
        <p v-if="!catalog.items.length">暂无匹配，试试其他名称或别名。</p>
        <v-row v-else>
          <v-col v-for="service in catalog.items" :key="service.sourceId" cols="12" md="6">
            <v-card tag="article" variant="flat" border rounded="lg" class="h-100">
              <v-card-text>
                <p class="text-body-small text-on-surface-variant mb-1">{{ service.group }}</p>
                <h3 class="text-title-large">{{ service.name }}</h3>
                <p v-if="service.keywords.length" class="mt-2">
                  {{ service.keywords.join(' · ') }}
                </p>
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
              <v-expansion-panels
                v-if="service.notices.length"
                v-model="services[service.sourceId]"
                flat
                static
              >
                <v-expansion-panel>
                  <v-expansion-panel-title class="px-4">
                    近期通知（{{ service.notices.length }}）
                    <span class="sr-only">：{{ service.name }}</span>
                  </v-expansion-panel-title>
                  <v-expansion-panel-text>
                    <FeedCard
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

      <SourceHealth v-if="mode === 'source' && !validation" :source-id="source || undefined" />
    </div>
  </v-container>
</template>

<style scoped>
.discover :deep(.grid) {
  display: grid;
  gap: 12px;
  grid-template-columns: repeat(
    auto-fit,
    minmax(min(100%, max(15rem, (100% + 12px) / var(--columns, 3) - 12px)), 1fr)
  );
}
.discover {
  max-width: 1120px;
  overflow-wrap: anywhere;
}
.page-heading,
.modes {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8px 20px;
}
h1 {
  font-size: 1.375rem;
  line-height: 1.4;
}
.modes {
  flex: 1 1 22rem;
  justify-content: space-between;
  gap: 8px;
}
.streams {
  height: auto;
  max-width: 100%;
}
.streams .v-btn {
  min-width: clamp(56px, 10vw, 6rem);
  padding-inline: 8px;
}
.discover .v-btn,
.example {
  min-height: 44px;
  max-width: 100%;
  height: auto;
}
.discover .v-btn :deep(.v-btn__content) {
  white-space: normal;
  overflow-wrap: anywhere;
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
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 13rem), 1fr));
}
.fields > * {
  min-width: 0;
}
</style>
