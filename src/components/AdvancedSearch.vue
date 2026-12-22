<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { NOTICE_CATEGORY_DEFINITIONS, NOTICE_CONTENT_TYPE_DEFINITIONS } from '../types/notice'
import { fetchCategories } from '../utils/request'
import type { NoticeCategoryItem, NoticeCategoryKey, NoticeContentType } from '../types/notice'
import {
  clearSearchHistory,
  loadSearchHistory,
  recordSearchHistory,
  deleteSearch,
} from '../utils/searchHistory'
import { isPersonalQuery } from '../discovery/intent'
import { useSourceCatalog } from '../composables/useSourceCatalog'

const emit = defineEmits<{
  search: [filters: SearchFilters]
  close: []
}>()

const props = defineProps<{
  initialFilters?: SearchFilters
  initialKeyword?: string
}>()

export type TriStateFilter = 'any' | 'yes' | 'no'

export interface SearchFilters {
  keyword: string
  source: string
  contentType: NoticeContentType | null
  categories: NoticeCategoryKey[]
  dateFrom: string
  dateTo: string
  hasDeadline: TriStateFilter
  isRead: TriStateFilter
  isStarred: TriStateFilter
  tags: string[]
  sort?: 'latest' | 'relevance' | 'deadline'
  allSources?: boolean
  synonyms?: boolean
}

function emptyFilters(): SearchFilters {
  return {
    keyword: '',
    source: '',
    contentType: null,
    categories: [],
    dateFrom: '',
    dateTo: '',
    hasDeadline: 'any',
    isRead: 'any',
    isStarred: 'any',
    tags: [],
  }
}

const filters = ref<SearchFilters>(
  props.initialFilters
    ? {
        ...props.initialFilters,
        categories: [...props.initialFilters.categories],
        tags: [...props.initialFilters.tags],
      }
    : { ...emptyFilters(), keyword: props.initialKeyword ?? '' },
)

const newTag = ref('')

const categoryItems = ref<NoticeCategoryItem[] | null>(null)
let metadataController: AbortController | null = null
const sourceCatalog = useSourceCatalog()
const sourceItems = sourceCatalog.sourceItems

/** 来源下拉项：使用共享的 API/IndexedDB/内置快照目录。 */
const sources = computed(() => {
  return sourceItems.value.map((item) => ({
    title: item.name,
    value: item.name,
    group: item.group || '其他',
  }))
})

const contentTypes = NOTICE_CONTENT_TYPE_DEFINITIONS.map(({ key, name }) => ({
  title: name,
  value: key,
}))

const sourceModel = computed({
  get: () => filters.value.source || null,
  set: (value: string | null) => {
    filters.value.source = value ?? ''
  },
})

async function loadSources(signal: AbortSignal): Promise<void> {
  // 共享来源目录的取消和回退逻辑；组件自己的 signal 只用于生命周期守卫。
  if (signal.aborted) return
  await sourceCatalog.loadSources()
}

const categories = computed(() => {
  if (categoryItems.value) {
    return categoryItems.value.map((item) => ({
      title: `${item.name}（${item.noticeCount}）`,
      value: item.key,
      subtitle: item.description,
    }))
  }
  return NOTICE_CATEGORY_DEFINITIONS.map((item) => ({
    title: item.name,
    value: item.key,
    subtitle: item.description,
  }))
})

async function loadCategories(signal: AbortSignal): Promise<void> {
  try {
    const loadedCategories = await fetchCategories(signal)
    if (signal.aborted) return
    categoryItems.value = loadedCategories
  } catch {
    // 分类接口失败时保留完整的内置分类表，筛选功能仍可使用。
    categoryItems.value = null
  }
}

onMounted(() => {
  const controller = new AbortController()
  metadataController = controller
  void loadSources(controller.signal)
  void loadCategories(controller.signal)
})

onBeforeUnmount(() => {
  metadataController?.abort()
  metadataController = null
})

// 搜索历史（带校验的 LocalStorage 存储）
const searchHistory = ref<string[]>(loadSearchHistory())

function saveSearchHistory(keyword: string) {
  if (!isPersonalQuery(keyword)) searchHistory.value = recordSearchHistory(keyword)
}

function applyHistory(keyword: string) {
  filters.value.keyword = keyword
}

function clearHistory() {
  clearSearchHistory()
  searchHistory.value = []
}

function addTag() {
  const tag = newTag.value.trim().slice(0, 50)
  if (tag && filters.value.tags.length < 50 && !filters.value.tags.includes(tag)) {
    filters.value.tags.push(tag)
    newTag.value = ''
  }
}

function removeTag(tag: string) {
  filters.value.tags = filters.value.tags.filter((t) => t !== tag)
}

const invalidRange = computed(() =>
  Boolean(
    filters.value.dateFrom && filters.value.dateTo && filters.value.dateFrom > filters.value.dateTo,
  ),
)

function handleSearch() {
  if (invalidRange.value) return
  filters.value.keyword = filters.value.keyword?.trim() ?? ''
  saveSearchHistory(filters.value.keyword)
  emit('search', {
    ...filters.value,
    categories: [...filters.value.categories],
    tags: [...filters.value.tags],
  })
}

function resetFilters() {
  filters.value = emptyFilters()
}
</script>

<template>
  <v-dialog
    :model-value="true"
    @update:model-value="emit('close')"
    aria-label="高级搜索"
    max-width="720"
    scrollable
  >
    <v-card rounded="xl">
      <v-card-title class="d-flex align-center justify-space-between">
        <span><v-icon icon="$filterVariant" color="primary" class="me-2" />高级搜索</span>
        <v-btn icon variant="text" size="small" aria-label="关闭高级搜索" @click="emit('close')">
          <v-icon>$close</v-icon>
        </v-btn>
      </v-card-title>
      <v-divider />

      <v-card-text class="search-form px-4 px-sm-6">
        <h3 class="text-title-small mb-3">检索范围</h3>
        <v-text-field
          v-model="filters.keyword"
          label="关键词"
          variant="outlined"
          density="comfortable"
          prepend-inner-icon="$magnify"
          clearable
          maxlength="200"
          @keyup.enter="handleSearch"
        />

        <!-- 来源 -->
        <div class="search-fields">
          <v-autocomplete
            v-model="sourceModel"
            :items="sources"
            label="来源"
            clearable
            variant="outlined"
            density="comfortable"
            placeholder="输入部门名称"
            no-data-text="没有匹配的来源"
          />

          <v-select
            v-model="filters.contentType"
            variant="outlined"
            density="comfortable"
            :items="contentTypes"
            label="内容类型"
            placeholder="全部类型"
            persistent-hint
            clearable
          />
        </div>
        <!-- AI 分类（多选为 OR 语义） -->
        <v-autocomplete
          v-model="filters.categories"
          :items="categories"
          label="通知分类"
          variant="outlined"
          density="comfortable"
          hint="匹配任意一个所选分类"
          persistent-hint
          multiple
          chips
          closable-chips
          clearable
          class="mb-4"
        />

        <v-select
          v-model="filters.sort"
          variant="outlined"
          density="comfortable"
          label="排序"
          placeholder="最新发布"
          :items="[
            { title: '最新发布', value: 'latest' },
            { title: '相关度优先', value: 'relevance' },
            { title: '即将截止', value: 'deadline' },
          ]"
        />
        <v-checkbox v-model="filters.synonyms" label="同时搜索校园常用同义词" hide-details />
        <v-checkbox
          v-model="filters.allSources"
          label="搜索全部来源，不限当前订阅"
          hide-details
          class="mb-3"
        />

        <!-- 日期范围 -->
        <h3 class="text-title-small mb-3">发布日期</h3>
        <div class="search-fields">
          <v-text-field
            v-model="filters.dateFrom"
            variant="outlined"
            density="comfortable"
            label="开始日期"
            type="date"
            clearable
          />
          <v-text-field
            v-model="filters.dateTo"
            variant="outlined"
            density="comfortable"
            label="结束日期"
            type="date"
            clearable
            :error-messages="invalidRange ? '结束日期不能早于开始日期' : []"
          />
        </div>

        <h3 class="text-title-small mb-3">通知状态</h3>
        <div class="tri-state-filters mb-4">
          <div class="tri-state-filter">
            <span class="text-body-small text-medium-emphasis">截止日期</span>
            <v-btn-toggle
              v-model="filters.hasDeadline"
              mandatory
              divided
              density="compact"
              variant="outlined"
              aria-label="截止日期筛选"
            >
              <v-btn value="any">不限</v-btn>
              <v-btn value="yes">有</v-btn>
              <v-btn value="no">无</v-btn>
            </v-btn-toggle>
          </div>
          <div class="tri-state-filter">
            <span class="text-body-small text-medium-emphasis">阅读状态</span>
            <v-btn-toggle
              v-model="filters.isRead"
              mandatory
              divided
              density="compact"
              variant="outlined"
              aria-label="阅读状态筛选"
            >
              <v-btn value="any">不限</v-btn>
              <v-btn value="yes">已读</v-btn>
              <v-btn value="no">未读</v-btn>
            </v-btn-toggle>
          </div>
          <div class="tri-state-filter">
            <span class="text-body-small text-medium-emphasis">收藏状态</span>
            <v-btn-toggle
              v-model="filters.isStarred"
              mandatory
              divided
              density="compact"
              variant="outlined"
              aria-label="收藏状态筛选"
            >
              <v-btn value="any">不限</v-btn>
              <v-btn value="yes">已收藏</v-btn>
              <v-btn value="no">未收藏</v-btn>
            </v-btn-toggle>
          </div>
        </div>

        <!-- 标签筛选 -->
        <div class="mb-4">
          <div class="text-body-small text-medium-emphasis mb-2">标签筛选</div>
          <div class="d-flex ga-2">
            <v-text-field
              v-model="newTag"
              label="添加标签"
              density="compact"
              hide-details
              maxlength="50"
              @keyup.enter="addTag"
            />
            <v-btn @click="addTag">添加</v-btn>
          </div>
          <div v-if="filters.tags.length > 0" class="d-flex flex-wrap ga-2 mt-2">
            <v-chip v-for="tag in filters.tags" :key="tag" closable @click:close="removeTag(tag)">
              {{ tag }}
            </v-chip>
          </div>
        </div>

        <!-- 搜索历史 -->
        <div v-if="searchHistory.length > 0 && !filters.keyword">
          <div class="d-flex align-center justify-space-between mb-2">
            <span class="text-body-small text-medium-emphasis">搜索历史</span>
            <v-btn variant="text" size="x-small" @click="clearHistory">清空</v-btn>
          </div>
          <div class="d-flex flex-wrap ga-2">
            <v-chip
              v-for="item in searchHistory"
              :key="item"
              size="small"
              variant="outlined"
              closable
              :close-label="`删除搜索记录：${item}`"
              @click:close.stop="searchHistory = deleteSearch(item)"
              @click="applyHistory(item)"
            >
              {{ item }}
            </v-chip>
          </div>
        </div>
      </v-card-text>

      <v-divider />
      <v-card-actions>
        <v-btn variant="text" @click="resetFilters">重置</v-btn>
        <v-spacer />
        <v-btn variant="text" @click="emit('close')">取消</v-btn>
        <v-btn color="primary" variant="flat" :disabled="invalidRange" @click="handleSearch">
          <v-icon start>$magnify</v-icon>
          搜索
        </v-btn>
      </v-card-actions>
    </v-card>
  </v-dialog>
</template>

<style scoped>
@layer notifai-components {
  .search-form h3 {
    color: rgb(var(--v-theme-primary));
    font-weight: 700;
  }
  .tri-state-filter {
    display: grid;
    gap: 6px;
    padding: 10px;
    border-radius: 12px;
    background: rgb(var(--v-theme-background));
  }
  .search-fields {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 215px), 1fr));
    column-gap: 16px;
  }

  .tri-state-filters {
    display: grid;
    gap: 12px;
    grid-template-columns: repeat(3, minmax(0, 1fr));
  }

  .tri-state-filter :deep(.v-btn-toggle) {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    width: 100%;
  }

  .tri-state-filter :deep(.v-btn) {
    min-width: 0;
    padding-inline: 8px;
  }

  @media (max-width: 720px) {
    .tri-state-filters {
      grid-template-columns: 1fr;
    }
  }
}
</style>
