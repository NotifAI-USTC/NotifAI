<script setup lang="ts">
import { computed, onBeforeUnmount, ref } from 'vue'
import { useRouter } from 'vue-router'
import { STAGE_THEMES, useUserSettingsStore } from '../stores/userSettings'
import { fetchCategories } from '../utils/request'
import { getNoticeCategoryName, NOTICE_CATEGORY_DEFINITIONS } from '../types/notice'
import type { NoticeCategoryItem, SourceItem } from '../types/notice'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { getAtomFeedUrl } from '../utils/atomFeed'
import AppBanner from '../components/AppBanner.vue'

const store = useUserSettingsStore()
const router = useRouter()
const newKeyword = ref('')

const sourceCatalog = useSourceCatalog()
const sources = sourceCatalog.sourceItems
const atomFeedUrl = getAtomFeedUrl()

function sourceAtomFeedUrl(source: SourceItem): string | null {
  return source.id ? getAtomFeedUrl(source.id) : null
}
const loading = sourceCatalog.loading
const loadError = sourceCatalog.error
const categories = ref<NoticeCategoryItem[] | null>(null)
const categoriesLoading = ref(true)
const categoriesError = ref('')
let categoryController: AbortController | null = null
const sourceGroupOrder = ['校级部门', '二级学院', '其他'] as const

/** 分组来源：使用共享的 API/IndexedDB/内置快照目录。 */
const groupedSources = computed(() => {
  const groups = new Map<string, SourceItem[]>()
  for (const item of sources.value) {
    const group = item.group === '校级部门' || item.group === '二级学院' ? item.group : '其他'
    const arr = groups.get(group) ?? []
    arr.push(item)
    groups.set(group, arr)
  }
  return sourceGroupOrder.flatMap((group) => {
    const items = groups.get(group)
    return items ? [{ group, items }] : []
  })
})

async function loadSources(force = false): Promise<void> {
  await sourceCatalog.loadSources(force)
}

const categoryOptions = computed<NoticeCategoryItem[]>(() => {
  if (categories.value) return categories.value
  return NOTICE_CATEGORY_DEFINITIONS.map((category) => ({ ...category, noticeCount: 0 }))
})

async function loadCategories(): Promise<void> {
  categoryController?.abort()
  const controller = new AbortController()
  categoryController = controller
  categoriesLoading.value = true
  categoriesError.value = ''
  try {
    const loadedCategories = await fetchCategories(controller.signal)
    if (controller.signal.aborted) return
    categories.value = loadedCategories
  } catch (error) {
    if (controller.signal.aborted || (error instanceof Error && error.name === 'AbortError')) return
    categories.value = null
    categoriesError.value =
      error instanceof Error ? error.message : '分类列表加载失败，已展示内置分类'
  } finally {
    if (categoryController === controller) {
      categoryController = null
      categoriesLoading.value = false
    }
  }
}

function onAddKeyword(): void {
  if (newKeyword.value.trim()) {
    store.addKeyword(newKeyword.value.trim())
    newKeyword.value = ''
  }
}

void loadSources()
void loadCategories()

onBeforeUnmount(() => {
  categoryController?.abort()
})
</script>

<template>
  <div class="subscription-page">
    <h1 class="sr-only">订阅与屏蔽</h1>
    <v-app-bar color="surface" elevation="1">
      <v-btn
        icon="$arrowLeft"
        variant="text"
        aria-label="返回个人中心"
        title="返回个人中心"
        @click="router.push({ name: 'User' })"
      />
      <v-app-bar-title>订阅与屏蔽</v-app-bar-title>
    </v-app-bar>

    <v-container>
      <v-card class="mb-4">
        <v-card-title class="text-body-large font-weight-bold">阶段主题</v-card-title>
        <v-card-text>
          <p>
            临时切换通知分类，来源和屏蔽词不变。恢复订阅或刷新页面即可退出，主题不会同步到其他设备。
          </p>
          <div class="d-flex flex-wrap ga-2 my-3" role="group" aria-label="阶段主题">
            <v-btn
              v-for="theme in STAGE_THEMES"
              :key="theme.id"
              color="primary"
              min-height="44"
              :variant="store.stageTheme?.id === theme.id ? 'flat' : 'tonal'"
              :aria-pressed="store.stageTheme?.id === theme.id"
              @click="store.setStageTheme(theme.id)"
              >{{ theme.name }}</v-btn
            >
            <v-btn
              v-if="store.stageTheme"
              variant="text"
              min-height="44"
              @click="store.setStageTheme(null)"
              >恢复先前订阅</v-btn
            >
          </div>
          <p role="status">
            {{
              store.stageTheme
                ? `${store.stageTheme.name}：${store.subscribedCategories.map(getNoticeCategoryName).join('、')}`
                : '正在使用原订阅'
            }}
          </p>
        </v-card-text>
      </v-card>

      <!-- 来源加载提示 -->
      <v-progress-circular
        v-if="loading"
        indeterminate
        color="primary"
        class="d-block mx-auto my-8"
        aria-label="正在加载来源列表"
      />

      <AppBanner
        v-else-if="loadError"
        type="warning"
        variant="tonal"
        density="compact"
        class="mb-4"
        role="status"
      >
        {{ loadError }}
        <template #append>
          <v-btn
            prepend-icon="$refresh"
            variant="text"
            size="small"
            aria-label="重试加载来源列表"
            @click="loadSources(true)"
          >
            重试
          </v-btn>
        </template>
      </AppBanner>

      <!-- Atom 阅读器订阅 -->
      <v-card v-if="atomFeedUrl" class="mb-4">
        <v-card-title class="d-flex align-center text-body-large font-weight-bold">
          <v-icon icon="$rss" class="mr-2" aria-hidden="true" />
          Atom 订阅
        </v-card-title>
        <v-card-subtitle class="pb-3">
          在 Atom 阅读器中添加订阅地址；它不受本页开关影响，每次刷新都会获取当前通知。
        </v-card-subtitle>
        <v-divider />
        <v-card-text>
          <v-btn
            :href="atomFeedUrl"
            target="_blank"
            rel="noopener noreferrer"
            color="primary"
            variant="tonal"
            prepend-icon="$rss"
          >
            订阅全部通知
          </v-btn>
        </v-card-text>
      </v-card>

      <!-- 已失效但保留的订阅 -->
      <v-card v-if="store.unavailableSubscriptions.length > 0" class="mb-4">
        <v-card-title class="text-body-large font-weight-bold">失效订阅</v-card-title>
        <v-card-subtitle class="pb-3">
          以下来源已不在服务端目录中，暂不参与通知筛选；可移除或等待来源恢复。
        </v-card-subtitle>
        <v-divider />
        <v-list>
          <v-list-item
            v-for="source in store.unavailableSubscriptions"
            :key="source"
            :title="source"
            subtitle="来源当前不可用"
          >
            <template #append>
              <v-chip class="mr-2" size="small" color="warning" variant="tonal">不可用</v-chip>
              <v-btn
                variant="text"
                size="small"
                :aria-label="`移除失效订阅${source}`"
                @click="store.toggleDepartment(source)"
              >
                移除
              </v-btn>
            </template>
          </v-list-item>
        </v-list>
      </v-card>

      <!-- 部门分组列表 -->
      <v-card v-for="group in groupedSources" :key="group.group" class="mb-4">
        <v-card-title tag="h2" class="text-body-large font-weight-bold">
          {{ group.group }}
        </v-card-title>
        <v-divider />
        <v-list>
          <v-list-item
            v-for="dept in group.items"
            :key="dept.id ?? dept.name"
            :title="dept.name"
            :subtitle="dept.noticeCount > 0 ? `共 ${dept.noticeCount} 条通知` : undefined"
          >
            <template #append>
              <v-btn
                v-if="sourceAtomFeedUrl(dept)"
                :href="sourceAtomFeedUrl(dept) ?? undefined"
                target="_blank"
                rel="noopener noreferrer"
                icon="$rss"
                variant="text"
                :aria-label="`在 Atom 阅读器中订阅${dept.name}`"
                :title="`Atom 订阅：${dept.name}`"
              />
              <v-switch
                :model-value="store.isSubscribed(dept.name)"
                color="primary"
                hide-details
                :aria-label="`订阅${dept.name}通知`"
                @update:model-value="store.toggleDepartment(dept.name)"
              />
            </template>
          </v-list-item>
        </v-list>
      </v-card>

      <!-- AI 通知分类 -->
      <v-card class="mb-4">
        <v-card-title class="d-flex align-center text-body-large font-weight-bold">
          通知分类
          <v-spacer />
          <v-btn
            v-if="store.categoryMode === 'custom' && !store.stageTheme"
            variant="text"
            size="small"
            @click="store.subscribeAllCategories"
          >
            显示全部
          </v-btn>
        </v-card-title>
        <v-card-subtitle class="pb-3">
          {{
            store.stageTheme
              ? '当前使用阶段主题。请在页面顶部恢复先前订阅后再编辑分类。'
              : '多个分类之间为“或”；分类筛选会与来源订阅同时生效。'
          }}
        </v-card-subtitle>
        <v-divider />

        <v-progress-circular
          v-if="categoriesLoading"
          indeterminate
          color="primary"
          class="d-block mx-auto my-8"
          aria-label="正在加载通知分类"
        />

        <template v-else>
          <AppBanner
            v-if="categoriesError"
            type="warning"
            variant="tonal"
            density="compact"
            class="ma-4 mb-0"
            role="status"
          >
            {{ categoriesError }}，已展示内置分类列表。
            <template #append>
              <v-btn
                prepend-icon="$refresh"
                variant="text"
                size="small"
                aria-label="重试加载分类列表"
                @click="loadCategories"
              >
                重试
              </v-btn>
            </template>
          </AppBanner>

          <v-list>
            <v-list-item
              v-for="category in categoryOptions"
              :key="category.key"
              :title="category.name"
              :subtitle="
                categories
                  ? `${category.description} · ${category.noticeCount} 条通知`
                  : category.description
              "
            >
              <template #append>
                <v-switch
                  :model-value="store.isCategorySubscribed(category.key)"
                  :disabled="
                    !!store.stageTheme ||
                    (store.categoryMode === 'custom' &&
                      store.subscribedCategories.length === 1 &&
                      store.isCategorySubscribed(category.key))
                  "
                  color="primary"
                  hide-details
                  :aria-label="`关注${category.name}`"
                  @update:model-value="store.toggleCategory(category.key)"
                />
              </template>
            </v-list-item>
          </v-list>
        </template>
      </v-card>

      <!-- 黑名单关键词 -->
      <v-card>
        <v-card-title class="text-body-large font-weight-bold"> AI 黑名单关键词 </v-card-title>
        <v-divider />
        <v-card-text>
          <v-row density="compact" class="mb-4">
            <v-col>
              <v-text-field
                v-model="newKeyword"
                placeholder="输入不关心的关键词，如'考研'"
                variant="outlined"
                density="compact"
                hide-details
                @keyup.enter="onAddKeyword"
              />
            </v-col>
            <v-col cols="auto">
              <v-btn color="primary" @click="onAddKeyword">添加</v-btn>
            </v-col>
          </v-row>

          <v-chip-group v-if="store.blacklistKeywords.length > 0" column>
            <v-chip
              v-for="kw in store.blacklistKeywords"
              :key="kw"
              closable
              color="warning"
              @click:close="store.removeKeyword(kw)"
            >
              {{ kw }}
            </v-chip>
          </v-chip-group>
          <v-card v-else flat class="text-center pa-4 bg-transparent">
            <v-icon size="32" color="grey" class="mb-2">$tagOffOutline</v-icon>
            <v-card-subtitle>暂无屏蔽关键词</v-card-subtitle>
          </v-card>
        </v-card-text>
      </v-card>
    </v-container>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .subscription-page {
    min-height: 100vh;
    background: rgb(var(--v-theme-background));
  }
}
</style>
