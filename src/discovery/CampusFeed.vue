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
import { mdiFormatListBulleted, mdiLayersSearchOutline, mdiTextSearch } from '@mdi/js'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { beijingMinute } from '../schedule/api'
import { features } from '../schedule/features'
import AppBanner from '../components/AppBanner.vue'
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
  '本周末下午三点到五点的讲座',
  '下周截止的奖学金',
  '我收藏过但还没有办理的通知',
]
const unit = computed(() => (mode.value === 'activities' ? '场' : '条'))
const sourceName = computed(
  () => props.sources.find((item) => item.id === result.value?.filters.sourceId)?.name,
)
const words = computed(() => {
  const data = result.value
  if (!data?.filters.keyword || data.literal) return []
  return [...new Set(data.filters.keyword.split(/\s+/u))]
})
const highlights = computed(() => {
  const filters = result.value?.filters
  return [filters?.keyword, filters?.subject, filters?.category, filters?.audience]
    .filter(Boolean)
    .join(' ')
})
const applied = computed(() =>
  describe(result.value?.filters ?? {}, sourceName.value).flatMap((item) => {
    if (item.key !== 'keyword' || words.value.length < 2) return [{ ...item, word: '' }]
    return words.value.map((word) => ({ key: item.key, word, label: `${labels.keyword}：${word}` }))
  }),
)
const explanation = computed(() => {
  const data = result.value
  if (!data) return ''
  const filters = data.filters
  const parts: string[] = []
  if (data.literal && data.submitted.literal) parts.push('整句作为关键词，不拆分条件')
  else if (!data.literal && filters.keyword)
    parts.push(data.submitted.exact ? '只匹配原词' : '原词和等义词可直接命中，相关词和分类另列')
  const hasDay = filters.date || filters.from || filters.to || filters.year
  const hasDeadline = filters.deadlineFrom || filters.deadlineTo
  if (hasDay) {
    parts.push(
      data.mode === 'activities'
        ? '按开场日'
        : data.mode === 'notices'
          ? '按发布日'
          : '活动按开场日，通知按发布日',
    )
  }
  if (filters.after || filters.before) parts.push('开场时段含起点、不含终点')
  if (hasDeadline) parts.push('按报名、提交或办理窗口的截止日')
  if (hasDay || hasDeadline) parts.push('日期含首尾，均按北京时间')
  else if (filters.after || filters.before) parts.push('北京时间')
  if (filters.preferCampus) parts.push('优先校区只影响排序')
  if (filters.audience) parts.push('对象仅供筛选，资格以原文为准')
  return parts.join(' · ')
})
function removeCondition(key: keyof Filters, word: string) {
  const value = word ? words.value.filter((term) => term !== word).join(' ') : ''
  pageFocus = 'items'
  amend({ [key]: value })
}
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
const editing = computed(() => {
  const data = result.value
  if (!data || pending.value || error.value) return false
  const original = data.submitted.q || data.submitted.filters.keyword || ''
  return (
    q.value.trim() !== original ||
    keys.some((key) => (draft.value[key] || '') !== (data.filters[key] || ''))
  )
})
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
  if (!name.startsWith('collapse:')) {
    expanded.delete('filters')
    expanded.delete('saved')
    expanded.delete('categories')
  }
  expanded.add(name)
}

function search() {
  submit()
  if (validation.value) return
  if (expanded.delete('filters')) pageFocus = 'items'
  expanded.delete('categories')
}

function sections(rows: FeedHit[], group: string) {
  if (
    group !== 'items' ||
    mode.value !== 'all' ||
    result.value?.submitted.q ||
    applied.value.length ||
    rows.length <= 3
  ) {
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
const destinations = computed(() =>
  results.value.flatMap((group) => {
    if (group.key !== 'items') return [{ id: group.key, title: group.title }]
    return group.sections.flatMap(({ category }, index) =>
      category ? [{ id: `category-${index}`, title: category }] : [],
    )
  }),
)
function focusGroup(id: string) {
  const heading = document.getElementById(`feed-${id}`)
  heading?.focus()
  heading?.scrollIntoView?.({ block: 'start' })
}
const maxColumns = computed(() => {
  let max = 0
  for (const { sections } of results.value) {
    for (const { category, rows } of sections) {
      if (category && expanded.has('collapse:' + category)) continue
      if (rows.length >= 4) return 4
      max = Math.max(max, rows.length)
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
  focusGroup(pageFocus)
  pageFocus = ''
})
</script>

<template>
  <div ref="root" class="campus-feed">
    <div class="search-panel">
      <form role="search" aria-label="活动与通知" autocomplete="off" @submit.prevent="search">
        <div class="search-head">
          <div class="search-line">
            <v-text-field
              v-model="q"
              label="搜活动和通知"
              type="search"
              name="q"
              aria-keyshortcuts="Control+K Meta+K"
              maxlength="160"
              enterkeyhint="search"
              autocorrect="off"
              autocapitalize="none"
              spellcheck="false"
              :placeholder="features.search ? '例如：周五东区的讲座' : '输入关键词'"
              persistent-placeholder
              prepend-inner-icon="$magnify"
              variant="outlined"
              hide-details
            />
            <v-btn type="submit" color="primary" variant="flat" :loading="pending">搜索</v-btn>
          </div>
          <div class="row tools">
            <v-btn
              type="button"
              :variant="expanded.has('filters') ? 'tonal' : 'text'"
              prepend-icon="$filterVariant"
              :aria-expanded="expanded.has('filters')"
              :aria-controls="expanded.has('filters') ? 'feed-filters' : undefined"
              @click="toggle('filters')"
              >更多筛选</v-btn
            >
            <v-btn
              type="button"
              class="category-toggle"
              :variant="expanded.has('categories') ? 'tonal' : 'text'"
              :aria-expanded="expanded.has('categories')"
              aria-controls="feed-categories"
              :append-icon="expanded.has('categories') ? '$collapse' : '$expand'"
              @click="toggle('categories')"
              >分类</v-btn
            >
            <v-btn
              v-if="searches.length"
              type="button"
              :variant="expanded.has('saved') ? 'tonal' : 'text'"
              :aria-expanded="expanded.has('saved')"
              :aria-controls="expanded.has('saved') ? 'feed-saved' : undefined"
              @click="toggle('saved')"
              >已保存（{{ searches.length }}）</v-btn
            >
            <v-btn v-if="hasConditions" type="button" variant="text" @click="fresh(mode)"
              >清空条件</v-btn
            >
            <v-menu v-else-if="features.search" location="bottom end" :offset="6">
              <template #activator="{ props: activator }">
                <v-btn v-bind="activator" type="button" variant="text" append-icon="$dropdown"
                  >搜索示例</v-btn
                >
              </template>
              <v-list aria-label="搜索示例" rounded="lg">
                <v-list-item
                  v-for="example in examples"
                  :key="example"
                  :prepend-icon="mdiTextSearch"
                  @click="fresh('search', example)"
                  >{{ example }}</v-list-item
                >
              </v-list>
            </v-menu>
          </div>
        </div>
        <p v-if="editing" role="status" class="draft-note">
          条件已修改，点击搜索更新结果。保存和分享仍使用上次查询的条件。
        </p>
        <div
          id="feed-categories"
          class="categories"
          :class="{ 'categories--open': expanded.has('categories') }"
        >
          <div
            v-for="row in categories"
            :key="row.mode"
            class="category-row"
            role="group"
            :aria-label="row.title + '分类'"
          >
            <strong>
              <v-icon
                :icon="row.mode === 'activities' ? '$calendar' : '$bullhornOutline'"
                size="18"
              />
              {{ row.title }}
            </strong>
            <v-btn
              v-for="name in row.options"
              :key="name"
              :aria-pressed="result?.filters.category === name"
              :variant="result?.filters.category === name ? 'tonal' : 'text'"
              :color="result?.filters.category === name ? 'primary-darken-1' : 'on-surface'"
              type="button"
              @click="submit({ category: result?.filters.category === name ? '' : name }, row.mode)"
              >{{ name }}</v-btn
            >
          </div>
          <div v-if="mode !== 'activities'" class="stages" role="group" aria-label="通知阶段">
            <v-btn
              v-for="stage in ['申请中', '公示']"
              :key="stage"
              :variant="result?.filters.stage === stage ? 'tonal' : 'text'"
              :aria-pressed="result?.filters.stage === stage"
              type="button"
              @click="submit({ stage: result?.filters.stage === stage ? '' : stage }, 'notices')"
              >{{ stage }}</v-btn
            >
          </div>
        </div>
        <fieldset
          v-if="expanded.has('filters')"
          id="feed-filters"
          :disabled="pending"
          class="border-0"
        >
          <legend class="sr-only">编辑查询条件</legend>
          <FeedFilters v-model="draft" :mode="mode" :sources="sources" />
        </fieldset>
      </form>
      <div v-if="expanded.has('saved') && searches.length" id="feed-saved" class="saved-list">
        <p>已保存的搜索会在打开时重新检索。</p>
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
    </div>
    <p v-if="!features.search" class="mt-2">语句解析已暂停，可按关键词和分类查询。</p>
    <AppBanner v-if="validation || preferenceError" type="error" role="alert" class="my-3">{{
      validation || preferenceError
    }}</AppBanner>
    <p role="status" class="sr-only">{{ pending ? '正在检索…' : '' }}</p>
    <v-progress-linear
      v-if="pending"
      indeterminate
      color="primary"
      aria-label="正在检索"
      class="mt-2"
    />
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
      <p v-if="last?.q || last?.filters.keyword">知识检索只保留关键词、来源和对象。</p>
    </AppBanner>
    <p v-if="fallbackError" role="alert">{{ fallbackError }}</p>
    <section v-if="fallback">
      <h2 class="text-title-large">知识检索：{{ fallback.search.q }}</h2>
      <p v-if="!fallback.items.length">暂无关键词匹配。</p>
      <div class="grid my-2">
        <FeedCard
          v-for="item in fallback.items"
          :key="item.id"
          :hit="item"
          :query="fallback.search.q"
          :now="now"
        />
      </div>
    </section>
    <template v-if="result">
      <header class="row result-tools">
        <div class="row result-summary">
          <h2 id="feed-items" tabindex="-1" aria-live="polite" aria-atomic="true">
            <span v-if="result.submitted.q" class="submitted-query"
              >“{{ result.submitted.q }}” · {{ feedModes[mode] }}</span
            >
            <span
              >符合条件 <strong>{{ result.total }}</strong> {{ unit }}</span
            ><span v-if="result.pendingTotal" class="secondary-count"
              >，另有 {{ result.pendingTotal }} {{ unit }}待核对</span
            >
          </h2>
          <v-menu location="bottom start" :offset="6">
            <template #activator="{ props: activator }">
              <v-btn v-bind="activator" variant="text" append-icon="$dropdown">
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
          <v-menu v-if="destinations.length" location="bottom start" :offset="6">
            <template #activator="{ props: activator }">
              <v-btn v-bind="activator" variant="text" :prepend-icon="mdiFormatListBulleted"
                >跳到分组</v-btn
              >
            </template>
            <v-list rounded="lg" aria-label="本页结果分组">
              <v-list-item
                v-for="item in destinations"
                :key="item.id"
                :title="item.title"
                @click="focusGroup(item.id)"
              />
            </v-list>
          </v-menu>
        </div>
        <RuleControls
          :result="result"
          :owner="owner"
          :blocked="scope.blocked"
          :source-name="sourceName"
        >
          <v-btn-group
            v-if="maxColumns >= 3"
            class="columns"
            :class="{ four: maxColumns === 4 }"
            variant="text"
            border
            divided
            rounded="lg"
            role="group"
            aria-label="卡片每行最多显示"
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
        仅统计已检索的候选，缩小范围可看到更多。
      </p>
      <p v-if="result.literal && !result.submitted.literal">未能解析这句话，已按原句检索。</p>
      <div
        v-if="applied.length || (features.search && result.submitted.q)"
        class="row conditions"
        role="group"
        aria-label="本次检索条件"
      >
        <strong v-if="applied.length">已应用</strong>
        <v-btn
          v-for="item in visibleConditions"
          :key="item.label"
          variant="tonal"
          append-icon="$close"
          :aria-label="`移除${item.label}`"
          :disabled="pending"
          @click="removeCondition(item.key, item.word)"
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
      <p v-if="explanation" class="explanation">{{ explanation }}</p>
      <section
        v-for="group in results"
        :key="group.key"
        class="result-group"
        :aria-labelledby="`feed-${group.key}`"
      >
        <header v-if="group.key !== 'items'" class="row secondary-heading">
          <h2 :id="`feed-${group.key}`" tabindex="-1">
            {{ group.title }} · {{ group.total }} {{ unit }}
          </h2>
          <span>{{
            group.key === 'pending'
              ? '有信息待核实，未计入符合条件的结果。'
              : '按相关词匹配，未计入符合条件的结果。'
          }}</span>
          <v-btn variant="text" @click="focusGroup('items')">回到主要结果</v-btn>
        </header>
        <div v-if="group.key === 'items' && !group.total" class="empty-result">
          <v-icon :icon="mdiLayersSearchOutline" color="primary" size="28" />
          <p>
            暂未找到完全符合条件的结果。{{
              suggestions.size ? '可逐项放宽条件后再查：' : '请更换关键词或稍后再试。'
            }}
          </p>
          <div class="row">
            <v-btn
              v-if="hasConditions"
              color="primary-darken-1"
              variant="tonal"
              @click="fresh(mode)"
              >清空条件并重查</v-btn
            >
            <v-btn
              v-else
              variant="tonal"
              color="primary-darken-1"
              prepend-icon="$domain"
              :to="{ path: '/discover', query: { mode: 'services' } }"
              >去服务目录找来源</v-btn
            >
            <v-btn
              v-for="[name, filters] in suggestions"
              :key="name"
              color="primary-darken-1"
              variant="text"
              @click="amend(filters)"
              >{{ name }}</v-btn
            >
          </div>
        </div>
        <div v-for="(bucket, index) in group.sections" :key="bucket.category" class="bucket">
          <div v-if="bucket.category" class="row bucket-heading">
            <h3 :id="`feed-category-${index}`" tabindex="-1">{{ bucket.category }}</h3>
            <v-btn
              variant="text"
              size="small"
              :aria-expanded="!expanded.has('collapse:' + bucket.category)"
              @click="toggle('collapse:' + bucket.category)"
              >{{ expanded.has('collapse:' + bucket.category) ? '展开' : '收起' }}</v-btn
            >
            <v-spacer />
            <v-btn
              variant="text"
              color="primary-darken-1"
              :aria-label="`查看全部${bucket.category}`"
              append-icon="$chevronRight"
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
              :query="highlights"
              @preview="openPreview"
            />
          </div>
        </div>
        <div v-if="group.start || group.total > limit" class="row pagination">
          <v-btn variant="text" :disabled="pending || !group.start" @click="page(group, -1)"
            >上一页</v-btn
          >
          <span
            >第 {{ group.start / limit + 1 }} 页 · 共 {{ Math.ceil(group.total / limit) }} 页</span
          >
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
        class="refresh"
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
      <v-card v-if="preview" class="preview-card">
        <v-card-title id="preview-title" tag="h2" class="preview-title">{{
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
          <v-spacer />
          <v-btn variant="tonal" color="primary-darken-1" :to="`/detail/${preview.id}`"
            >完整详情</v-btn
          >
          <v-btn @click="showing = false">关闭</v-btn>
        </v-card-actions>
      </v-card>
    </v-dialog>
  </div>
</template>

<style scoped>
@layer notifai-components {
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
  .search-head {
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto;
    align-items: center;
    gap: 12px;
  }
  .row,
  .categories,
  .category-row,
  .category-row strong,
  .stages {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 4px 8px;
  }
  .row .v-btn {
    padding-inline: 10px;
  }
  .tools,
  .categories,
  .saved-list,
  .result-summary,
  .secondary-heading,
  .bucket-heading,
  .pagination,
  .refresh {
    color: var(--muted-ink);
  }
  .tools {
    gap: 4px;
  }
  .tools .category-toggle {
    display: none;
  }
  .categories {
    margin-block-start: 12px;
    padding-block-start: 8px;
    margin-block-end: -8px;
    border-block-start: var(--panel-line);
    gap: 4px 16px;
    font-size: 0.875rem;
  }
  .category-row {
    flex: 1 1 auto;
    gap: 0;
  }
  .category-row strong {
    color: rgb(var(--v-theme-primary-darken-1));
    gap: 6px;
    margin-inline-end: 8px;
  }
  .category-row .v-btn,
  .stages .v-btn {
    min-width: 44px;
    max-width: 5rem;
    flex: 1 0 auto;
    padding-inline: 8px;
  }
  .stages {
    gap: 0;
  }
  .stages .v-btn {
    color: rgb(var(--v-theme-primary-darken-1));
  }
  .categories [aria-pressed='true'],
  .tools [aria-expanded='true'] {
    font-weight: 700;
    color: rgb(var(--v-theme-primary-darken-1));
  }
  fieldset {
    min-inline-size: 0;
  }
  .saved-list {
    margin-block-start: 16px;
    padding-block-start: 12px;
    border-block-start: var(--panel-line);
    font-size: 0.875rem;
  }
  .saved-search {
    display: flex;
    align-items: center;
    min-height: 44px;
    flex: 1 1 12rem;
    min-width: 0;
    text-underline-offset: 4px;
  }
  .result-tools {
    margin-block: 20px 10px;
    justify-content: space-between;
  }
  .result-summary {
    gap: 0 4px;
  }
  h2,
  h3 {
    scroll-margin-block: 6rem;
    color: rgb(var(--v-theme-on-surface));
    line-height: 1.5;
  }
  h2 {
    font-size: 1.25rem;
    font-variant-numeric: tabular-nums;
  }
  h2 strong {
    color: rgb(var(--v-theme-primary-darken-1));
  }
  .submitted-query,
  .secondary-count,
  .secondary-heading span {
    color: var(--muted-ink);
    font-size: 0.875rem;
    font-weight: 400;
  }
  .submitted-query {
    display: block;
    margin-block-end: 4px;
  }
  .columns {
    display: none;
    height: auto;
  }
  .conditions {
    font-size: 0.875rem;
    margin-block: 8px 16px;
  }
  .conditions strong,
  .explanation {
    color: var(--muted-ink);
  }
  .explanation {
    font-size: 0.875rem;
    line-height: 1.65;
    margin-block: -4px 14px;
  }
  .conditions .v-btn {
    border-radius: 10px;
    color: rgb(var(--v-theme-primary-darken-1));
  }
  .result-group {
    margin-block-start: 12px;
  }
  .secondary-heading {
    margin-block: 24px 12px;
    padding-block-start: 16px;
    border-block-start: var(--panel-line);
  }
  .secondary-heading .v-btn {
    margin-inline-start: auto;
  }
  .empty-result {
    display: flex;
    flex-direction: column;
    align-items: center;
    text-align: center;
    gap: 8px;
    padding: clamp(20px, 3vw, 36px) 16px;
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    background: rgb(var(--v-theme-surface));
  }
  .empty-result .row,
  .pagination {
    justify-content: center;
  }
  .bucket + .bucket {
    margin-block-start: 18px;
  }
  .bucket-heading {
    margin-block-end: 6px;
  }
  .bucket-heading h3 {
    font-size: 1.125rem;
    border-inline-start: 3px solid rgb(var(--v-theme-primary));
    padding-inline-start: 10px;
  }
  .pagination {
    margin-block-start: 16px;
    font-size: 0.875rem;
    font-variant-numeric: tabular-nums;
  }
  .refresh {
    display: flex;
    margin: 16px auto 0;
  }
  .preview-card {
    overflow-wrap: anywhere;
    border-radius: var(--panel-radius);
  }
  .preview-title {
    white-space: normal;
    overflow-y: auto;
    max-height: 25vh;
    padding: 20px 24px;
    font-size: 1.125rem;
    font-weight: 700;
  }
  @container feed (min-width: calc(48rem + 32px)) {
    .columns:not(.four) {
      display: inline-flex;
    }
  }
  @container feed (min-width: calc(64rem + 48px)) {
    .columns.four {
      display: inline-flex;
    }
  }
  @container feed (max-width: 60rem) {
    .search-head {
      grid-template-columns: minmax(0, 1fr);
      gap: 6px;
    }
    .tools .category-toggle {
      display: inline-grid;
    }
    .categories:not(.categories--open) {
      display: none;
    }
    .category-row {
      flex-basis: 100%;
    }
    .tools {
      margin-block-end: -6px;
    }
    .result-tools {
      margin-block: 12px 4px;
      gap: 0 8px;
    }
  }
  @container feed (max-width: 28rem) {
    .tools .v-btn,
    .result-summary .v-btn {
      padding-inline: 6px;
    }
    .category-row {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(44px, 1fr));
    }
    .category-row strong {
      grid-column: 1 / -1;
      margin-block-start: 6px;
    }
    .category-row .v-btn {
      padding-inline: 4px;
    }
    h2 {
      font-size: 1.125rem;
    }
    .pagination {
      gap: 4px;
    }
  }
}
</style>
