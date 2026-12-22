<script setup lang="ts">
import { computed, ref, nextTick, onDeactivated, toRefs } from 'vue'
import { useRouter } from 'vue-router'
import { mdiChevronDown, mdiChevronUp } from '@mdi/js'
import type { SearchFilters } from './AdvancedSearch.vue'
import { getNoticeCategoryName, getNoticeContentTypeName } from '../types/notice'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { useWindowSize } from '../composables/useWindowSize'
import { useHomeOption } from '../composables/useHomeOption'
import { features } from '../schedule/features'
import { isIntentQuery, isPersonalQuery } from '../discovery/intent'
import { loadSearchHistory, deleteSearch } from '../utils/searchHistory'
import { parseLocalDate } from '../utils/date'
const props = defineProps<{
  day: string
  draft: string
  lastFilters: SearchFilters | null
  searching: boolean
}>()
const emit = defineEmits<{
  input: [value: string]
  submit: [value: string, exact?: boolean]
  advanced: [value: SearchFilters]
  private: [term: string]
}>()
const { day, draft, lastFilters } = toRefs(props)
const { searches } = useCampusPreferences()
const { width, isMobile } = useWindowSize()
const router = useRouter()
const searchForm = ref<HTMLFormElement>()
const folded = useHomeOption('folded')
const personal = computed(() => isPersonalQuery(draft.value))
const collapsed = computed(() => folded.value || props.searching)
const showSuggestions = ref(false)
const recentSearches = ref<string[]>([])
const dateLabel = computed(() =>
  parseLocalDate(day.value)?.toLocaleDateString('zh-CN', {
    month: 'long',
    day: 'numeric',
    weekday: 'long',
  }),
)
const lastFilterLabel = computed(() => {
  const filters = lastFilters.value
  if (!filters) return ''
  return [
    filters.keyword,
    filters.source,
    ...filters.categories.map(getNoticeCategoryName),
    filters.contentType && getNoticeContentTypeName(filters.contentType),
    filters.hasDeadline !== 'any' && (filters.hasDeadline === 'yes' ? '有截止日期' : '无截止日期'),
    filters.isRead !== 'any' && (filters.isRead === 'yes' ? '已读' : '未读'),
    filters.isStarred !== 'any' && (filters.isStarred === 'yes' ? '已收藏' : '未收藏'),
    filters.dateFrom,
    filters.dateTo,
    ...filters.tags,
    filters.allSources && '全部来源',
  ]
    .filter(Boolean)
    .join(' · ')
})
const examples = ['周五东区的讲座', '还可以申请的奖学金', '去年大研结题']
const searchIntent = computed(
  () => features.search && draft.value.trim().length <= 160 && isIntentQuery(draft.value),
)
function showRecent() {
  recentSearches.value = loadSearchHistory().slice(0, 3)
  showSuggestions.value = true
}

function leaveSearch(event: FocusEvent) {
  if (!(event.currentTarget as HTMLElement).contains(event.relatedTarget as Node | null)) {
    showSuggestions.value = false
  }
}

function focus() {
  searchForm.value?.querySelector('input')?.focus({ preventScroll: true })
}
defineExpose({ focus })
onDeactivated(() => (showSuggestions.value = false))
function onSearch(value: string | null) {
  const term = value ?? ''
  showSuggestions.value =
    !!term.trim() && (isPersonalQuery(term) || (features.search && isIntentQuery(term)))
  emit('input', term)
}
function submitSearch(term = draft.value, exact = false) {
  showSuggestions.value = false
  emit('submit', term, exact)
}
function repeatFilter(filters: SearchFilters) {
  showSuggestions.value = false
  emit('advanced', filters)
}
function privateSearch() {
  showSuggestions.value = false
  emit('private', draft.value)
}
async function forget(term: string) {
  recentSearches.value = deleteSearch(term).slice(0, 3)
  await nextTick()
  focus()
}
async function move(event: KeyboardEvent) {
  if (event.isComposing || !searchForm.value) return
  if (event.key === 'Enter' && event.target instanceof HTMLInputElement) {
    event.preventDefault()
    submitSearch()
    return
  }
  if (event.key === 'Escape') {
    event.preventDefault()
    focus()
    showSuggestions.value = false
    return
  }
  if (!['ArrowUp', 'ArrowDown'].includes(event.key)) return
  event.preventDefault()
  if (!showSuggestions.value) {
    showRecent()
    await nextTick()
  }
  const options = Array.from(
    searchForm.value.querySelectorAll<HTMLElement>(
      '.search-suggestions :is(button:not(:disabled),a[href])',
    ),
  )
  const current = options.indexOf(event.target as HTMLElement)
  const next =
    current === -1
      ? event.key === 'ArrowUp'
        ? options.length - 1
        : 0
      : current + (event.key === 'ArrowUp' ? -1 : 1)
  if (!options[next]) focus()
  else options[next].focus()
}
</script>
<template>
  <header class="feed-header" :class="{ folded: collapsed }">
    <div class="hero-heading">
      <h1><span>科大</span>通知看板</h1>
      <time :datetime="day">{{ dateLabel }}</time>
      <v-btn
        v-if="isMobile"
        variant="text"
        color="primary"
        min-height="44"
        prepend-icon="$compass"
        @click="router.push('/discover')"
        >发现</v-btn
      >
    </div>
    <v-btn
      v-if="!searching"
      class="fold-button"
      size="44"
      variant="text"
      :icon="folded ? mdiChevronDown : mdiChevronUp"
      :aria-label="folded ? '展开首页横幅' : '收起首页横幅'"
      :aria-expanded="!folded"
      @click="folded = !folded"
    />
    <form
      ref="searchForm"
      class="feed-search"
      role="search"
      @submit.prevent="submitSearch()"
      @focusout="leaveSearch"
      @keydown="move"
    >
      <v-text-field
        :model-value="draft"
        :placeholder="width < 480 ? '搜索通知或活动' : '搜索通知、部门，或用一句话找活动'"
        aria-label="搜索通知或活动"
        :aria-controls="showSuggestions ? 'home-suggestions' : undefined"
        aria-haspopup="dialog"
        autocomplete="off"
        aria-keyshortcuts="Control+K Meta+K"
        prepend-inner-icon="$magnify"
        maxlength="200"
        enterkeyhint="search"
        hide-details
        density="comfortable"
        rounded="15px"
        variant="solo"
        bg-color="surface"
        flat
        clearable
        @focus="showRecent"
        @click="showRecent"
        @update:model-value="onSearch"
      >
        <template #append-inner>
          <kbd v-if="!isMobile && !draft" aria-hidden="true">Ctrl K</kbd>
          <v-btn
            type="button"
            @click.stop="submitSearch()"
            color="primary"
            variant="flat"
            aria-label="提交搜索"
            min-height="44"
          >
            {{ personal ? '本机' : searchIntent ? '发现' : '搜索' }}
          </v-btn>
        </template>
      </v-text-field>
      <v-card
        v-if="showSuggestions"
        class="search-suggestions"
        id="home-suggestions"
        role="dialog"
        aria-label="搜索建议"
        border
        rounded="lg"
        elevation="3"
      >
        <v-btn v-if="personal" type="button" variant="tonal" @click="privateSearch"
          >只在本机收藏与待办中查找</v-btn
        >
        <div v-else-if="draft.trim()" class="d-flex flex-wrap ga-1">
          <v-btn v-if="searchIntent" type="submit" variant="tonal" color="primary"
            >解析时间和条件</v-btn
          >
          <v-btn type="button" variant="text" @click="submitSearch(draft, true)"
            >按原词搜通知</v-btn
          >
        </div>
        <template v-else>
          <v-btn
            v-if="lastFilters && lastFilterLabel"
            type="button"
            variant="text"
            @click="repeatFilter(lastFilters)"
          >
            最近筛选：{{ lastFilterLabel }}
          </v-btn>
          <p v-if="features.search && searches.length" class="suggestion-label">已保存的筛选</p>
          <v-btn
            v-for="rule in features.search ? searches.slice(0, 3) : []"
            :key="rule.id"
            type="button"
            variant="text"
            :to="{ path: '/discover', query: { rule: rule.id } }"
            >{{ rule.label }}</v-btn
          >
          <p v-if="features.search" class="suggestion-label">按条件找</p>
          <v-btn
            v-for="term in features.search ? examples : []"
            :key="`example:${term}`"
            type="button"
            variant="text"
            @click="submitSearch(term)"
          >
            {{ term }}
          </v-btn>
          <p v-if="recentSearches.length" class="suggestion-label">最近搜索</p>
          <div v-for="term in recentSearches" :key="term" class="recent-query">
            <v-btn variant="text" type="button" @click="submitSearch(term)">{{ term }}</v-btn
            ><v-btn
              icon="$close"
              size="44"
              variant="text"
              type="button"
              :aria-label="'删除搜索记录：' + term"
              @mousedown.prevent
              @click="forget(term)"
            />
          </div>
        </template>
        <v-divider class="my-1" />
        <div class="d-flex flex-wrap align-center">
          <v-btn
            v-if="features.search && !personal && draft.trim().length <= 160"
            variant="text"
            prepend-icon="$filterVariant"
            :to="{
              path: '/discover',
              query: { mode: 'notices', q: draft.trim() || undefined },
            }"
            @click="showSuggestions = false"
            >按渠道与对象查找</v-btn
          >
          <v-btn v-if="!personal" type="button" variant="text" @click="privateSearch"
            >查本机收藏与待办</v-btn
          >
          <v-spacer />
          <v-btn
            type="button"
            variant="text"
            color="on-surface-variant"
            @click="showSuggestions = false"
            >收起建议</v-btn
          >
        </div>
      </v-card>
    </form>
    <div v-if="features.search && !collapsed" class="quick-queries" :inert="showSuggestions">
      <span>试试</span>
      <button v-for="term in examples" :key="term" type="button" @click="submitSearch(term)">
        {{ term }}
      </button>
    </div>
  </header>
</template>
<style scoped>
@layer notifai-components {
  .feed-header {
    position: relative;
    z-index: 2;
    isolation: isolate;
    padding: 26px clamp(18px, 3vw, 38px) 16px;
    border-radius: 22px;
    background:
      linear-gradient(105deg, rgb(var(--v-theme-surface)), var(--accent-wash)),
      linear-gradient(
        120deg,
        rgba(var(--v-theme-primary), 0.08),
        rgba(var(--v-theme-secondary), 0.07)
      );
    border: var(--panel-line);
    margin-bottom: 18px;
  }
  .feed-header::before {
    content: '';
    position: absolute;
    inset: 0;
    z-index: -1;
    pointer-events: none;
    background: url('../assets/campus.svg') no-repeat right bottom / auto 100%;
    opacity: var(--campus-art-opacity, 1);
    border-radius: inherit;
    mask-image: linear-gradient(to left, black 0 28%, transparent 44%);
  }
  .hero-heading {
    display: flex;
    align-items: center;
    gap: 18px;
    margin-bottom: 16px;
  }
  .hero-heading h1 {
    font-size: clamp(1.5rem, 3vw, 2.125rem);
    line-height: 1.25;
    letter-spacing: -0.025em;
    font-weight: 780;
  }
  .hero-heading h1 span {
    color: rgb(var(--v-theme-primary));
  }
  .hero-heading time {
    color: var(--muted-ink);
    font-size: 0.875rem;
    font-weight: 550;
  }
  .hero-heading .v-btn {
    margin-inline-start: auto;
  }
  .feed-search {
    width: 60%;
    min-width: 0;
    position: relative;
  }
  .feed-search :deep(.v-field) {
    padding: 5px 6px 5px 16px;
    border: 1px solid rgba(var(--v-theme-primary), 0.24);
    box-shadow: 0 5px 20px rgba(var(--v-theme-primary), 0.08);
  }
  .feed-search:focus-within :deep(.v-field) {
    border-color: rgb(var(--v-theme-primary));
  }
  .feed-search kbd {
    font-size: 0.75rem;
    font-weight: 500;
    margin-inline-end: 16px;
    border: var(--panel-line);
    border-radius: 5px;
    padding: 2px 6px;
    color: var(--muted-ink);
    white-space: nowrap;
  }
  .quick-queries {
    display: flex;
    gap: 0 18px;
    align-items: center;
    font-size: 0.85rem;
    padding-top: 4px;
    flex-wrap: wrap;
    color: var(--muted-ink);
  }
  .quick-queries button {
    color: rgb(var(--v-theme-primary-darken-1));
    min-height: 44px;
    font-weight: 550;
  }
  .quick-queries button:is(:hover, :focus-visible) {
    text-decoration: underline;
    text-underline-offset: 4px;
  }
  .search-suggestions {
    position: absolute;
    inset-inline: 0;
    inset-block-start: calc(100% + 6px);
    max-block-size: 55dvh;
    padding: 0.75rem;
    overflow-y: auto;
    overscroll-behavior: contain;
    overflow-wrap: anywhere;
  }
  .suggestion-label {
    color: rgb(var(--v-theme-on-surface-variant));
    font-size: 0.8125rem;
    padding: 0.25rem 0.75rem;
  }
  .search-suggestions :deep(.v-btn) {
    min-height: 44px;
    white-space: normal;
    text-align: start;
    max-width: 100%;
    height: auto;
  }
  .search-suggestions :deep(.v-btn__content) {
    white-space: normal;
    min-width: 0;
  }
  @media (max-width: 959px) {
    .feed-search {
      width: 74%;
    }
    .feed-header::before {
      background-size: 40% auto;
    }
    .hero-heading .v-btn {
      background: rgb(var(--v-theme-surface));
    }
  }
  @media (max-width: 44rem) {
    .feed-header {
      padding: 10px 14px 4px;
      border-radius: var(--panel-radius);
      margin-bottom: 14px;
    }
    .feed-header::before {
      background-position: right 60px top;
      background-size: 146px auto;
      mask-image: linear-gradient(to left, black, transparent 50%);
    }
    .hero-heading {
      margin-bottom: 10px;
      gap: 8px;
    }
    .hero-heading .v-btn {
      padding-inline: 9px;
    }
    .hero-heading time {
      display: none;
    }
    .feed-search {
      width: 100%;
    }
    .feed-search :deep(.v-field) {
      padding: 3px 4px 3px 10px;
    }
    .quick-queries {
      gap: 0 10px;
      font-size: 0.79rem;
      padding-top: 0;
    }
    .quick-queries button:last-child {
      display: none;
    }
    .search-suggestions {
      inset-inline: -10px;
    }
  }
  @container (max-width: 20rem) {
    .hero-heading h1 {
      font-size: 1.25rem;
    }
    .feed-header::before {
      background-position: right 50px top;
      mask-image: linear-gradient(to left, black, transparent 46%);
    }
    .feed-search :deep(.v-field__prepend-inner) {
      display: none;
    }
    .quick-queries > span {
      display: none;
    }
  }

  .recent-query {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 44px;
    align-items: center;
  }
  .recent-query .v-btn:first-child {
    justify-content: start;
    overflow-wrap: anywhere;
  }
  .feed-header .fold-button {
    position: absolute;
    inset-block-start: 12px;
    inset-inline-end: 16px;
    background: rgb(var(--v-theme-surface));
    color: var(--muted-ink);
  }
  .feed-header.folded {
    display: flex;
    align-items: center;
    gap: 16px;
    padding: 8px 14px 8px 18px;
    background: rgb(var(--v-theme-surface));
    margin-bottom: 10px;
  }
  .folded::before,
  .folded time {
    display: none;
  }
  .folded .hero-heading {
    margin: 0;
  }
  .folded h1 {
    font-size: 1.12rem;
  }
  .folded .feed-search {
    flex: 1;
  }
  .folded .fold-button {
    position: static;
    order: 1;
  }
  @media (max-width: 959px) {
    .hero-heading {
      padding-right: 50px;
    }
    .folded .hero-heading {
      padding: 0;
      order: 2;
    }
    .folded .hero-heading h1 {
      position: absolute;
      clip-path: inset(50%);
      width: 1px;
      height: 1px;
      overflow: hidden;
    }
    .folded .hero-heading .v-btn {
      font-size: 0.85rem;
      min-width: 44px;
      padding: 0 6px;
    }
    .feed-header.folded {
      padding: 6px;
      gap: 3px;
      flex-wrap: wrap;
    }
    .feed-header .fold-button {
      inset-block-start: 10px;
      inset-inline-end: 10px;
    }
    .folded .feed-search :deep(.v-field__prepend-inner),
    .folded .hero-heading :deep(.v-btn__prepend) {
      display: none;
    }
    .folded .feed-search :deep(.v-field__append-inner .v-btn) {
      padding-inline: 6px;
      min-width: 44px;
    }
    .folded .search-suggestions {
      inset-inline: 0 auto;
      width: calc(100cqi - 16px);
    }
  }
  @media (max-width: 420px) {
    .hero-heading .v-btn {
      min-width: 44px;
      padding-inline: 4px;
    }
    .hero-heading :deep(.v-btn__prepend) {
      display: none;
    }
  }
}
</style>
