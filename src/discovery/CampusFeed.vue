<script setup lang="ts">
import {
  computed,
  defineAsyncComponent,
  nextTick,
  onBeforeUnmount,
  onMounted,
  ref,
  shallowRef,
  watch,
} from 'vue'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { beijingMinute } from '../schedule/api'
import { features } from '../schedule/features'
import AppBanner from '../components/AppBanner.vue'
import { EvidenceCard } from './EvidenceCard'
import FeedCard from './FeedCard.vue'
import FeedFilters from './FeedFilters.vue'
import RuleControls from './RuleControls.vue'
import {
  activityCategories,
  feedModes,
  hitKey,
  keys,
  labels,
  limit,
  noticeCategories,
  type FeedHit,
  type FeedMode,
  type Filters,
} from './campus'
import { describe } from './rules'
import { groups, useCampusFeed } from './useCampusFeed'

const FeedPreview = defineAsyncComponent(() => import('./FeedPreview.vue'))
const props = defineProps<{ owner: string | null; sources: { id: string; name: string }[] }>()
const emit = defineEmits<{ stream: [mode: FeedMode] }>()
const root = ref<HTMLElement | null>(null)
const { searches, removeSearch, error: preferenceError } = useCampusPreferences()
const {
  q,
  draft,
  mode,
  columns,
  expanded,
  validation,
  result,
  last,
  current,
  scope,
  pending,
  error,
  retry,
  fallback,
  fallbackPending,
  fallbackError,
  fresh,
  submit,
  amend,
  changeMatching,
  paginate,
  keywordFallback,
} = useCampusFeed(root, props.owner)
watch(mode, (value) => emit('stream', value), { immediate: true })
defineExpose({ fresh })
const now = ref(beijingMinute())
let clock: number
function tick() {
  now.value = beijingMinute()
  clock = window.setTimeout(tick, 60_000 - (Date.now() % 60_000))
}
onMounted(tick)
onBeforeUnmount(() => window.clearTimeout(clock))
const activities = { mode: 'activities', title: '活动', options: activityCategories } as const
const notices = { mode: 'notices', title: '通知', options: noticeCategories } as const
const categories = computed(() =>
  [activities, notices].filter((item) => mode.value === 'all' || item.mode === mode.value),
)
const examples = [
  '周五下午三点后，东区的 AI 讲座',
  '本科生还可以申请的奖学金',
  '去年大研结题是什么时候',
]
const unit = computed(() => (mode.value === 'activities' ? '场' : '条'))
const sourceName = computed(
  () => props.sources.find((item) => item.id === result.value?.filters.sourceId)?.name,
)
const applied = computed(() => describe(result.value?.filters ?? {}, sourceName.value))
const scopeLabel = computed(() => {
  if (result.value?.filters.followed) return '仅看关注来源'
  if (result.value?.filters.starred) return '仅看星标来源'
  return '全校公开信息'
})
const hasConditions = computed(
  () =>
    q.value ||
    result.value?.submitted.q ||
    validation.value ||
    applied.value.length ||
    keys.some((key) => draft.value[key]),
)
const showAllConditions = ref(false)
const visibleConditions = computed(() =>
  showAllConditions.value || applied.value.length <= 4 ? applied.value : applied.value.slice(0, 4),
)
const preview = shallowRef<FeedHit>()
const showing = ref(false)
let anchor: HTMLElement | undefined
function openPreview(hit: FeedHit, trigger: HTMLElement) {
  anchor = trigger
  preview.value = hit
  showing.value = true
}
function closePreview() {
  preview.value = undefined
  anchor?.focus({ preventScroll: true })
}
function toggle(name: string) {
  if (expanded.delete(name)) return
  if (name === 'filters') expanded.delete('saved')
  if (name === 'saved') expanded.delete('filters')
  expanded.add(name)
}

function search() {
  submit()
  if (!validation.value && expanded.delete('filters')) pageFocus = 'items'
}

function sections(rows: FeedHit[], group: string) {
  if (group !== 'items' || mode.value !== 'all' || applied.value.length || rows.length <= 3) {
    return [{ category: '', rows }]
  }
  const buckets = new Map<string, FeedHit[]>()
  for (const hit of rows) {
    const list = buckets.get(hit.category)
    if (!list) buckets.set(hit.category, [hit])
    else if (!hit.category || list.length < 3) list.push(hit)
  }
  return Array.from(buckets, ([category, rows]) => ({ category, rows }))
}
const results = computed(() => {
  const data = result.value
  if (!data) return []
  return groups
    .map((group) => ({
      ...group,
      total: data[group.count],
      start: data.submitted[group.offset] ?? 0,
      sections: sections(data[group.key], group.key),
    }))
    .filter((group) => group.key === 'items' || group.total || group.start)
})
// Full-width notices break a row; offer only densities that can change this grid.
const maxColumns = computed(() => {
  let max = 0
  for (const { sections } of results.value) {
    for (const { category, rows } of sections) {
      if (category && expanded.has('collapse:' + category)) continue
      let run = 0
      for (const hit of rows) {
        run = hit.kind === 'activity' ? run + 1 : 0
        if (run === 4) return 4
        max = Math.max(max, run)
      }
    }
  }
  return max
})
const selectedColumns = computed(() => Math.min(columns.value, maxColumns.value || 1))
const suggestions = computed(() => {
  const choices = new Map<string, Filters>()
  const data = result.value
  if (!data || data.total) return choices
  const restrictions = data.suggestions.length
    ? data.suggestions
    : applied.value.map((item) => item.key)
  for (const key of restrictions) {
    if (key === 'after' || key === 'before') choices.set('查看整天', { after: '', before: '' })
    else if (key === 'date' || key === 'from' || key === 'to')
      choices.set('查看其他日期', { date: '', from: '', to: '' })
    else choices.set(`不限${labels[key]}`, { [key]: '' })
  }
  return choices
})
let pageFocus = ''
function page(group: (typeof groups)[number], direction: number) {
  pageFocus = group.key
  paginate(group.offset, direction)
}
watch(error, (message) => {
  if (message) pageFocus = ''
})
watch(result, async () => {
  showAllConditions.value = false
  if (!pageFocus) return
  await nextTick()
  const heading = document.getElementById(`feed-${pageFocus}`)
  heading?.focus()
  pageFocus = ''
})
</script>

<template>
  <div ref="root" class="campus-feed">
    <v-card class="search-panel" border variant="flat" rounded="lg">
      <form role="search" aria-label="活动与通知" autocomplete="off" @submit.prevent="search">
        <div class="bar">
          <v-text-field
            v-model="q"
            label="搜活动和通知"
            type="search"
            name="q"
            maxlength="160"
            placeholder="例如：周五东区的讲座"
            prepend-inner-icon="$magnify"
            variant="outlined"
            density="comfortable"
            hide-details
          />
          <v-btn
            type="submit"
            color="primary-darken-1"
            variant="flat"
            min-height="48"
            :loading="pending"
            >搜索</v-btn
          >
        </div>
        <div class="categories my-1">
          <div
            v-for="row in categories"
            :key="row.mode"
            class="category-row"
            role="group"
            :aria-label="row.title + '分类'"
          >
            <strong v-if="mode === 'all'" class="text-label-large text-on-surface-variant">{{
              row.title
            }}</strong>
            <v-btn
              v-for="name in row.options"
              :key="name"
              :aria-pressed="result?.filters.category === name"
              :variant="result?.filters.category === name ? 'tonal' : 'text'"
              :color="result?.filters.category === name ? 'primary-darken-1' : 'on-surface'"
              class="px-1"
              min-width="44"
              type="button"
              @click="submit({ category: result?.filters.category === name ? '' : name }, row.mode)"
              >{{ name }}</v-btn
            >
          </div>
        </div>
        <v-divider />
        <div class="row tools pt-1">
          <v-btn
            type="button"
            :variant="expanded.has('filters') ? 'tonal' : 'text'"
            prepend-icon="$filterVariant"
            :aria-expanded="expanded.has('filters')"
            @click="toggle('filters')"
            >更多筛选</v-btn
          >
          <template v-if="mode !== 'activities'">
            <v-btn
              v-for="stage in ['申请中', '公示']"
              :key="stage"
              :variant="result?.filters.stage === stage ? 'tonal' : 'text'"
              :color="result?.filters.stage === stage ? 'primary-darken-1' : 'on-surface'"
              :aria-pressed="result?.filters.stage === stage"
              type="button"
              @click="submit({ stage: result?.filters.stage === stage ? '' : stage }, 'notices')"
              >{{ stage }}</v-btn
            >
          </template>
          <v-btn
            v-if="searches.length"
            type="button"
            :variant="expanded.has('saved') ? 'tonal' : 'text'"
            :aria-expanded="expanded.has('saved')"
            @click="toggle('saved')"
            >已保存（{{ searches.length }}）</v-btn
          >
          <v-btn v-if="hasConditions" type="button" variant="text" @click="fresh(mode)"
            >清空条件</v-btn
          >
          <v-menu v-else-if="features.search" location="bottom" :offset="4">
            <template #activator="{ props: activator }">
              <v-btn v-bind="activator" type="button" variant="text" append-icon="$dropdown"
                >搜索示例</v-btn
              >
            </template>
            <v-list aria-label="搜索示例" rounded="lg">
              <v-list-item
                v-for="example in examples"
                :key="example"
                @click="fresh('search', example)"
                >{{ example }}</v-list-item
              >
            </v-list>
          </v-menu>
          <v-menu location="bottom end" :offset="4">
            <template #activator="{ props: activator }">
              <v-btn
                v-bind="activator"
                type="button"
                variant="text"
                class="ms-auto"
                color="on-surface-variant"
                append-icon="$dropdown"
              >
                {{ scopeLabel }}
                <span v-if="scope.blocked.length"> · {{ scope.blocked.length }} 个屏蔽词</span>
              </v-btn>
            </template>
            <v-list aria-label="信息范围与排序" rounded="lg">
              <v-list-item>
                {{
                  mode === 'activities'
                    ? '按开场时间'
                    : mode === 'notices'
                      ? '关注来源优先，再按发布日'
                      : '活动按开场，通知按发布日'
                }}
                · 北京时间
              </v-list-item>
              <v-list-item
                to="/user/subscription"
                prepend-icon="$bellRingOutline"
                append-icon="$chevronRight"
                >订阅与屏蔽</v-list-item
              >
            </v-list>
          </v-menu>
        </div>
        <fieldset v-if="expanded.has('filters')" :disabled="pending" class="border-0">
          <legend class="sr-only">编辑查询条件</legend>
          <FeedFilters v-model="draft" :mode="mode" :sources="sources" />
        </fieldset>
      </form>
      <div v-if="expanded.has('saved') && searches.length" class="py-2">
        <p class="text-body-small text-on-surface-variant">打开时重新检索，不会后台推送。</p>
        <div v-for="rule in searches" :key="rule.id" class="row">
          <RouterLink
            :to="{ path: '/discover', query: { rule: rule.id } }"
            class="saved-search text-on-surface"
            >{{ rule.label }}</RouterLink
          >
          <v-btn
            variant="text"
            :aria-label="`移除保存的搜索：${rule.label}`"
            @click="removeSearch(rule.id)"
            >移除</v-btn
          >
        </div>
      </div>
    </v-card>
    <p v-if="!features.search" class="mt-2">语句解析已暂停，可按关键词和分类查询。</p>
    <AppBanner v-if="validation || preferenceError" type="error" role="alert" class="my-3">{{
      validation || preferenceError
    }}</AppBanner>
    <v-progress-linear v-if="pending" indeterminate aria-label="正在检索" class="mt-2" />
    <AppBanner v-if="error" type="error" role="alert" class="my-3">
      {{ error }} {{ result ? '下方保留上次结果。' : '' }}
      <v-btn variant="text" @click="retry">重试</v-btn>
      <v-btn
        v-if="last?.q || last?.filters.keyword"
        variant="text"
        :loading="fallbackPending"
        @click="keywordFallback"
        >改用知识检索</v-btn
      >
      <p>知识检索保留关键词、指定来源和对象，暂不应用活动、未读与个人范围等其他条件。</p>
    </AppBanner>
    <p v-if="fallbackError" role="alert">{{ fallbackError }}</p>
    <section v-if="fallback">
      <h2 class="text-title-large">知识检索：{{ fallback.search.q }}</h2>
      <p v-if="!fallback.items.length">暂无关键词匹配。</p>
      <EvidenceCard v-for="item in fallback.items" :key="item.id" :hit="item" class="my-2" />
    </section>
    <template v-if="result">
      <header class="row result-tools mt-2">
        <h2 id="feed-items" tabindex="-1" aria-live="polite" aria-atomic="true">
          <span v-if="result.submitted.q" class="d-block text-body-medium text-on-surface-variant"
            >“{{ result.submitted.q }}” · {{ feedModes[mode] }}</span
          >
          <span>符合条件 {{ result.total }} {{ unit }}</span
          ><span v-if="result.pendingTotal" class="text-body-medium text-on-surface-variant"
            >，另有 {{ result.pendingTotal }} {{ unit }}待核对</span
          >
        </h2>
        <RuleControls
          :result="result"
          :owner="owner"
          :blocked="scope.blocked"
          :source-name="sourceName"
        >
          <v-btn-group
            v-if="mode !== 'notices' && maxColumns >= 3"
            class="columns"
            :class="{ four: maxColumns === 4 }"
            variant="text"
            border
            divided
            rounded="lg"
            role="group"
            aria-label="活动卡片每行最多显示"
          >
            <v-btn
              v-for="count in maxColumns === 4 ? [2, 3, 4] : [2, 3]"
              :key="count"
              class="px-2"
              min-width="48"
              :variant="selectedColumns === count ? 'tonal' : 'text'"
              :aria-pressed="selectedColumns === count"
              @click="columns = count"
              >{{ count }} 列</v-btn
            >
          </v-btn-group>
        </RuleControls>
      </header>
      <p v-if="result.truncated" class="text-body-small mt-2">
        只统计已检索的候选，缩小范围可查看更多。
      </p>
      <p v-if="result.literal && !result.submitted.literal">未能解析这句话，已按原句检索。</p>
      <div class="row conditions" role="group" aria-label="本次检索条件">
        <v-btn
          v-for="item in visibleConditions"
          :key="item.key"
          variant="tonal"
          append-icon="$close"
          :aria-label="`移除${item.label}`"
          @click="amend({ [item.key]: '' })"
          >{{ item.label }}</v-btn
        >
        <v-btn
          v-if="applied.length > 4"
          variant="text"
          :aria-expanded="showAllConditions"
          @click="showAllConditions = !showAllConditions"
          >{{ showAllConditions ? '收起条件' : `另 ${applied.length - 4} 项` }}</v-btn
        >
        <v-btn
          v-if="
            features.search &&
            (result.submitted.q || result.filters.keyword) &&
            (!result.literal || result.submitted.literal)
          "
          variant="text"
          :aria-pressed="result.literal"
          @click="changeMatching(!result.literal, false)"
          >{{ result.literal ? '解析条件' : '按原句检索' }}</v-btn
        >
        <v-btn
          v-if="!result.literal && result.filters.keyword"
          variant="text"
          :aria-pressed="result.submitted.exact"
          @click="changeMatching(false, !result.submitted.exact)"
          >{{ result.submitted.exact ? '包含同义词' : '只看原词' }}</v-btn
        >
        <v-btn
          v-if="result.filters.year && result.filters.year !== now.slice(0, 4)"
          variant="text"
          @click="amend({ year: now.slice(0, 4) })"
          >对照今年</v-btn
        >
      </div>
      <section
        v-for="group in results"
        :key="group.key"
        class="mt-2"
        :aria-labelledby="`feed-${group.key}`"
      >
        <h2 v-if="group.key !== 'items'" :id="`feed-${group.key}`" class="mb-2" tabindex="-1">
          {{ group.title }} · {{ group.total }} {{ unit }}
        </h2>
        <v-card
          v-if="group.key === 'items' && !group.total"
          class="pa-4"
          variant="flat"
          border
          rounded="lg"
        >
          <p>
            暂未找到完全符合条件的结果。{{
              suggestions.size ? '可逐项放宽条件后再查：' : '请更换关键词或稍后再试。'
            }}
          </p>
          <div class="row">
            <v-btn
              v-for="[name, filters] in suggestions"
              :key="name"
              color="primary-darken-1"
              variant="text"
              @click="amend(filters)"
              >{{ name }}</v-btn
            >
          </div>
        </v-card>
        <div v-for="bucket in group.sections" :key="bucket.category" class="mb-3">
          <div v-if="bucket.category" class="row">
            <v-btn
              variant="text"
              :aria-expanded="!expanded.has('collapse:' + bucket.category)"
              @click="toggle('collapse:' + bucket.category)"
              >{{ bucket.category }} ·
              {{ expanded.has('collapse:' + bucket.category) ? '展开' : '收起' }}</v-btn
            >
            <v-btn
              variant="text"
              color="primary-darken-1"
              :aria-label="`查看全部${bucket.category}`"
              @click="
                amend(
                  { category: bucket.category },
                  activityCategories.includes(bucket.category) ? 'activities' : 'notices',
                )
              "
              >查看全部</v-btn
            >
          </div>
          <div
            v-if="!expanded.has('collapse:' + bucket.category)"
            class="grid"
            :style="{ '--columns': selectedColumns }"
          >
            <FeedCard
              v-for="hit in bucket.rows"
              :key="hitKey(hit)"
              :hit="hit"
              :now="now"
              :class="{ wide: hit.kind === 'notice' }"
              @preview="openPreview"
            />
          </div>
        </div>
        <div v-if="group.start || group.total > limit" class="row justify-center">
          <v-btn variant="text" :disabled="pending || !group.start" @click="page(group, -1)"
            >上一页</v-btn
          >
          <span>第 {{ group.start / limit + 1 }} 页</span>
          <v-btn
            variant="text"
            :disabled="pending || group.start + limit >= group.total"
            @click="page(group, 1)"
            >下一页</v-btn
          >
        </div>
      </section>
      <v-btn
        v-if="current"
        variant="text"
        prepend-icon="$refresh"
        :disabled="pending"
        @click="retry"
        >刷新结果</v-btn
      >
    </template>
    <v-dialog
      v-model="showing"
      class="justify-end"
      max-width="680"
      aria-labelledby="preview-title"
      scrollable
      @after-leave="closePreview"
    >
      <v-card v-if="preview" class="preview-card" rounded="lg">
        <v-card-title id="preview-title" class="text-wrap text-title-medium py-4">{{
          preview.title
        }}</v-card-title>
        <v-divider />
        <FeedPreview :hit="preview" />
        <v-divider />
        <v-card-actions class="flex-wrap">
          <v-btn
            v-if="preview.originUrl"
            :href="preview.originUrl"
            target="_blank"
            rel="noopener noreferrer"
            >原文</v-btn
          >
          <v-btn :to="`/detail/${preview.id}`">完整详情</v-btn>
          <v-btn @click="showing = false">关闭</v-btn>
        </v-card-actions>
      </v-card>
    </v-dialog>
  </div>
</template>

<style scoped>
.campus-feed {
  container: feed / inline-size;
}
.campus-feed :deep(.v-btn:not(.v-btn--icon)),
.preview-card :deep(.v-btn:not(.v-btn--icon)) {
  min-height: 44px;
  max-width: 100%;
  height: auto;
}
.campus-feed :deep(.v-btn__content),
.preview-card :deep(.v-btn__content) {
  white-space: normal;
  overflow-wrap: anywhere;
}
.preview-card {
  overflow-wrap: anywhere;
}
.search-panel {
  padding: 16px 12px 6px;
}
.bar,
.row,
.categories,
.category-row {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px 8px;
}
.bar > :first-child {
  flex: 1 1 9rem;
  min-width: 0;
}
.category-row {
  flex: 1 1 24rem;
  gap: 0;
}
.category-row .v-btn {
  flex: 1 0 auto;
  max-width: 6rem;
}
.category-row strong {
  margin-inline-end: 4px;
}
@container feed (max-width: 24rem) {
  .category-row {
    display: grid;
    grid-template-columns: repeat(6, minmax(0, 1fr));
  }
  .category-row strong {
    grid-column: 1 / -1;
    margin-block-start: 6px;
  }
  .category-row .v-btn {
    width: 100%;
    max-width: none;
  }
}
@container feed (max-width: 18rem) {
  .category-row {
    grid-template-columns: repeat(3, minmax(0, 1fr));
  }
}
.tools .v-btn,
.conditions .v-btn {
  padding-inline: 10px;
}
.saved-search {
  display: flex;
  align-items: center;
  min-height: 44px;
  flex: 1 1 12rem;
  min-width: 0;
}
.result-tools h2 {
  margin-inline-end: auto;
}
.columns {
  display: none;
  height: auto;
}
@container feed (min-width: calc(45rem + 24px)) {
  .columns:not(.four) {
    display: inline-flex;
  }
}
@container feed (min-width: calc(60rem + 36px)) {
  .columns.four {
    display: inline-flex;
  }
}
fieldset {
  min-inline-size: 0;
}
.grid {
  display: grid;
  gap: 12px;
  grid-template-columns: repeat(
    auto-fit,
    minmax(min(100%, max(15rem, (100% + 12px) / var(--columns) - 12px)), 1fr)
  );
}
.wide {
  grid-column: 1 / -1;
}
h2 {
  scroll-margin-block: 6rem;
  font-size: 1.125rem;
  line-height: 1.5;
}
</style>
