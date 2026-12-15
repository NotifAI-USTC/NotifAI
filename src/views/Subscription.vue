<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import { STAGE_THEMES, useUserSettingsStore } from '../stores/userSettings'
import { fetchCategories } from '../utils/request'
import { getNoticeCategoryName, NOTICE_CATEGORY_DEFINITIONS } from '../types/notice'
import type { NoticeCategoryItem, SourceItem } from '../types/notice'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { CAMPUS_ROLES } from '../stores/campusPreferences'
import { useAccountStore } from '../stores/account'
import { MAX_STORED_ITEMS } from '../stores/settingsPersistence'
import { getAtomFeedUrl } from '../utils/atomFeed'
import AppBanner from '../components/AppBanner.vue'

const store = useUserSettingsStore()
const router = useRouter()
const newKeyword = ref('')
const keywordError = ref('')
const keywordField = ref<{ focus(): void }>()
const account = useAccountStore()
const {
  role,
  setRole,
  searches,
  starredSources,
  toggleSource,
  syncEnabled,
  syncAvailable,
  syncing,
  syncError,
  conflict,
  refresh,
  setSyncEnabled,
  resolveConflict,
  error: preferenceError,
} = useCampusPreferences()
const confirmVersion = ref<'local' | 'remote' | null>(null)
watch([conflict, role, searches, starredSources], () => {
  confirmVersion.value = null
})
const keywordSection = ref<HTMLElement>()
const campusSection = ref<HTMLElement>()
const categorySection = ref<HTMLElement>()

function jumpTo(section: HTMLElement | undefined) {
  section?.focus({ preventScroll: true })
  section?.scrollIntoView({ block: 'start' })
}

const sourceQuery = ref('')
const onlyStarred = ref(false)
function clearDirectoryFilters() {
  sourceQuery.value = ''
  onlyStarred.value = false
}
const stars = computed(() => new Set(starredSources.value))

const sourceCatalog = useSourceCatalog()
const sources = sourceCatalog.sourceItems
const atomFeedUrl = getAtomFeedUrl()
const sourceNames = computed(() => new Map(sources.value.map((row) => [row.id, row.name])))
const missingStars = computed(() => starredSources.value.filter((id) => !sourceNames.value.has(id)))
const versions = computed(() =>
  conflict.value
    ? [
        {
          name: '本机',
          role: role.value,
          starredSources: starredSources.value,
          searches: searches.value,
        },
        { name: '云端', ...conflict.value },
      ]
    : [],
)
const subscriptionLocked = computed(
  () => !store.scopeReady || (account.user && !account.cloudReady) || account.transitioning,
)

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
  const query = sourceQuery.value?.trim().toLowerCase()
  for (const item of sources.value) {
    if (onlyStarred.value && (!item.id || !stars.value.has(item.id))) continue
    if (query && !item.name.toLowerCase().includes(query)) continue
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
    categoriesError.value = error instanceof Error ? error.message : '分类列表加载失败'
  } finally {
    if (categoryController === controller) {
      categoryController = null
      categoriesLoading.value = false
    }
  }
}

function onAddKeyword(): void {
  const keyword = newKeyword.value.trim()
  if (!keyword || keyword.length > 200) keywordError.value = '请输入 1 至 200 个字符。'
  else if (store.blacklistKeywords.includes(keyword))
    keywordError.value = '这个关键词已在屏蔽列表中。'
  else if (store.blacklistKeywords.length >= MAX_STORED_ITEMS)
    keywordError.value = '屏蔽词已达上限，请先移除部分关键词。'
  else {
    store.addKeyword(keyword)
    keywordError.value = newKeyword.value = ''
    return
  }
  keywordField.value?.focus()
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

    <v-container fluid max-width="1320" class="subscription-layout">
      <div class="source-directory">
        <nav class="section-links mb-3" aria-label="快速定位订阅设置">
          <v-btn variant="tonal" @click="jumpTo(keywordSection)">屏蔽词</v-btn>
          <v-btn variant="tonal" @click="jumpTo(campusSection)">身份与同步</v-btn>
          <v-btn variant="tonal" @click="jumpTo(categorySection)">分类与主题</v-btn>
        </nav>
        <v-card variant="flat" border rounded="lg" class="mb-4">
          <v-card-text>
            <div class="d-flex align-center flex-wrap ga-2 mb-3">
              <h2 class="section-title">关注来源</h2>
              <v-spacer />
              <span v-if="store.subscriptionMode === 'all'" class="text-on-surface-variant">
                当前关注全部来源
              </span>
              <template v-else>
                <span>当前关注 {{ store.subscribedDepts.length }} 个来源，至少保留一个。</span>
                <v-btn
                  variant="tonal"
                  :disabled="subscriptionLocked"
                  @click="store.subscribeAllSources"
                  >关注全部来源</v-btn
                >
              </template>
            </div>
            <div role="search" class="inline-form" aria-label="筛选来源">
              <v-text-field
                v-model="sourceQuery"
                prepend-inner-icon="$magnify"
                label="查找部门或学院"
                type="search"
                name="source"
                variant="outlined"
                hide-details
                density="comfortable"
              />
              <v-btn
                :prepend-icon="onlyStarred ? '$star' : '$starOutline'"
                :variant="onlyStarred ? 'flat' : 'tonal'"
                :aria-pressed="onlyStarred"
                :color="onlyStarred ? 'primary' : undefined"
                @click="onlyStarred = !onlyStarred"
                >只看星标</v-btn
              >
            </div>
            <p class="mt-3 text-on-surface-variant">
              开关决定关注范围；星标优先显示同一天的内容。取消星标不会取消关注。
            </p>
            <p v-if="preferenceError" class="mt-2 text-error" role="alert">{{ preferenceError }}</p>
            <p v-if="loading" role="status" class="mt-3">正在更新来源目录，可先使用本地列表。</p>
            <AppBanner v-else-if="loadError" type="warning" class="mt-3" role="status">
              {{ loadError }}。已保留关注与星标。
              <v-btn
                prepend-icon="$refresh"
                variant="text"
                aria-label="重试加载来源列表"
                @click="loadSources(true)"
                >重试</v-btn
              >
            </AppBanner>
            <p v-if="!groupedSources.length" class="mt-3" role="status">
              {{ onlyStarred || sourceQuery ? '当前条件下没有来源。' : '目录暂无来源。' }}
              <v-btn v-if="onlyStarred || sourceQuery" variant="text" @click="clearDirectoryFilters"
                >清除筛选</v-btn
              >
            </p>
            <details v-if="missingStars.length" class="mt-3">
              <summary class="py-3">当前目录未列出的星标（{{ missingStars.length }}）</summary>
              <div v-for="id in missingStars" :key="id" class="d-flex flex-wrap align-center ga-2">
                {{ id }}
                <v-btn variant="text" :aria-label="`取消星标${id}`" @click="toggleSource(id)"
                  >取消星标</v-btn
                >
              </div>
            </details>
          </v-card-text>
          <template v-if="atomFeedUrl">
            <v-divider />
            <div class="atom-row d-flex flex-wrap align-center ga-2 px-4 py-2">
              <p class="text-body-medium text-on-surface-variant">
                Atom 阅读器每次刷新获取最新通知，不受本页开关影响。
              </p>
              <v-btn
                :href="atomFeedUrl"
                target="_blank"
                rel="noopener noreferrer"
                variant="text"
                prepend-icon="$rss"
                >订阅全部通知</v-btn
              >
            </div>
          </template>
        </v-card>

        <!-- 已失效但保留的订阅 -->
        <v-card
          v-if="store.unavailableSubscriptions.length"
          variant="flat"
          border
          rounded="lg"
          class="mb-4"
        >
          <v-card-title tag="h2" class="text-title-medium">失效订阅</v-card-title>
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
                <v-btn
                  variant="text"
                  :aria-label="`移除失效订阅${source}`"
                  :disabled="subscriptionLocked"
                  @click="store.toggleDepartment(source)"
                >
                  移除
                </v-btn>
              </template>
            </v-list-item>
          </v-list>
        </v-card>

        <!-- 部门分组列表 -->
        <v-card
          v-for="group in groupedSources"
          :key="group.group"
          variant="flat"
          border
          rounded="lg"
          class="mb-4"
        >
          <div class="d-flex flex-wrap align-center justify-space-between pe-4">
            <v-card-title tag="h2" class="text-title-medium font-weight-bold">
              {{ group.group }}
            </v-card-title>
            <span class="text-body-medium text-on-surface-variant"
              >{{ group.items.length }} 个来源</span
            >
          </div>
          <v-divider />
          <v-list class="py-0">
            <v-list-item
              v-for="dept in group.items"
              :key="dept.id ?? dept.name"
              class="source-row"
              :title="dept.name"
              :subtitle="dept.noticeCount > 0 ? `共 ${dept.noticeCount} 条通知` : undefined"
            >
              <template #append>
                <v-btn
                  v-if="dept.id"
                  :icon="stars.has(dept.id) ? '$star' : '$starOutline'"
                  :aria-pressed="stars.has(dept.id)"
                  :aria-label="`星标${dept.name}`"
                  :title="stars.has(dept.id) ? '取消星标' : '添加星标'"
                  :color="stars.has(dept.id) ? 'primary' : undefined"
                  variant="text"
                  @click="toggleSource(dept.id)"
                />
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
                  :disabled="
                    subscriptionLocked ||
                    (store.subscriptionMode === 'custom' &&
                      store.subscribedDepts.length === 1 &&
                      store.isSubscribed(dept.name))
                  "
                  color="primary"
                  hide-details
                  :aria-label="`订阅${dept.name}通知`"
                  @update:model-value="store.toggleDepartment(dept.name)"
                />
              </template>
            </v-list-item>
          </v-list>
        </v-card>
      </div>

      <div>
        <v-card variant="flat" border rounded="lg" class="mb-4">
          <v-card-text>
            <h2 ref="keywordSection" tabindex="-1" class="section-title">屏蔽关键词</h2>
            <p class="mt-1 mb-3 text-on-surface-variant">
              屏蔽词会过滤通知，不会隐藏已添加的个人待办。
            </p>
            <p v-if="store.blacklistKeywords.length > 100" class="mb-3 text-warning" role="status">
              发现页最多支持 100 个屏蔽词。目前有
              {{ store.blacklistKeywords.length }} 个，请移除不再需要的词后再检索。
            </p>
            <form class="inline-form" aria-label="添加屏蔽词" @submit.prevent="onAddKeyword">
              <v-text-field
                ref="keywordField"
                v-model="newKeyword"
                label="屏蔽词"
                name="keyword"
                placeholder="例如：考研"
                autocomplete="off"
                variant="outlined"
                density="comfortable"
                hide-details="auto"
                :disabled="subscriptionLocked"
                :error-messages="keywordError"
                @update:model-value="keywordError = ''"
              />
              <v-btn type="submit" variant="flat" color="primary" :disabled="subscriptionLocked"
                >添加</v-btn
              >
            </form>
            <div v-if="store.blacklistKeywords.length" class="d-flex flex-wrap ga-2 mt-3">
              <v-chip
                v-for="kw in store.blacklistKeywords"
                :key="kw"
                closable
                :disabled="subscriptionLocked"
                :close-label="`移除屏蔽词${kw}`"
                @click:close="store.removeKeyword(kw)"
                >{{ kw }}</v-chip
              >
            </div>
            <p v-else class="mt-3 text-on-surface-variant">暂无屏蔽关键词</p>
          </v-card-text>
        </v-card>

        <v-card variant="flat" border rounded="lg" class="mb-4">
          <v-card-text>
            <h2 ref="campusSection" tabindex="-1" class="section-title">校园偏好</h2>
            <p class="mt-1 text-on-surface-variant">
              身份用于优先展示适合你的事项，不会更改已订阅的来源或分类。
            </p>
            <div class="d-flex flex-wrap ga-2 my-3" role="group" aria-label="我的身份">
              <v-btn
                v-for="item in CAMPUS_ROLES"
                :key="item"
                :variant="item === role ? 'flat' : 'tonal'"
                :color="item === role ? 'primary' : undefined"
                :aria-pressed="item === role"
                @click="setRole(item)"
                >{{ item }}</v-btn
              >
            </div>
            <p>已星标 {{ starredSources.length }} 个来源，已保存 {{ searches.length }} 个搜索。</p>
            <p v-if="!account.user" class="mt-1 text-on-surface-variant">
              访客的身份、星标和保存的搜索仅保存在本设备，登录后不会自动导入。
            </p>
            <template v-else>
              <v-switch
                label="在本设备同步校园偏好"
                color="primary"
                hide-details
                :model-value="syncEnabled"
                :disabled="!syncEnabled && !syncAvailable"
                @update:model-value="setSyncEnabled($event === true)"
              />
              <p class="text-on-surface-variant">
                开启后，身份、来源星标和主动保存的搜索条件会同步到本账号。不会同步浏览记录或私人待办。关闭后保留本机和云端各自的副本，不影响原有订阅同步。
              </p>
              <p v-if="!syncAvailable" role="status">账号暂不可用，校园偏好仅保存在本机。</p>
              <template v-else-if="syncEnabled">
                <p v-if="syncError" role="alert" class="mt-2 text-error">{{ syncError }}</p>
                <v-btn
                  variant="text"
                  prepend-icon="$refresh"
                  :loading="syncing"
                  @click="refresh()"
                  >{{ syncError ? '重试同步' : '检查其他设备的更新' }}</v-btn
                >
                <div v-if="conflict" class="mt-2">
                  <p role="status">其他设备的校园偏好不同，请核对后选择保留哪一版。</p>
                  <details v-for="version in versions" :key="version.name">
                    <summary class="py-3">
                      {{ version.name }}：{{ version.role || '未选身份' }}，{{
                        version.starredSources.length
                      }}
                      个星标，{{ version.searches.length }} 个搜索
                    </summary>
                    <p>
                      星标：{{
                        version.starredSources.map((id) => sourceNames.get(id) ?? id).join('、') ||
                        '无'
                      }}
                    </p>
                    <p v-for="rule in version.searches" :key="rule.id">
                      {{ rule.label }} · {{ Object.values(rule.query).join(' · ') }}
                    </p>
                  </details>
                  <div v-if="confirmVersion" class="d-flex flex-wrap ga-2 align-center">
                    <p>
                      将替换{{ confirmVersion === 'local' ? '云端' : '本机' }}的校园偏好，确定继续？
                    </p>
                    <v-btn
                      :disabled="syncing"
                      @click="confirmVersion && resolveConflict(confirmVersion)"
                      >确定替换</v-btn
                    >
                    <v-btn variant="text" @click="confirmVersion = null">取消</v-btn>
                  </div>
                  <div v-else class="d-flex flex-wrap ga-2">
                    <v-btn variant="tonal" @click="confirmVersion = 'remote'">采用云端版本</v-btn>
                    <v-btn variant="outlined" @click="confirmVersion = 'local'">采用本机版本</v-btn>
                  </div>
                </div>
              </template>
            </template>
          </v-card-text>
        </v-card>

        <v-card variant="flat" border rounded="lg" class="mb-4">
          <v-card-text>
            <h2 ref="categorySection" tabindex="-1" class="section-title">阶段主题</h2>
            <p class="mt-1 text-on-surface-variant">
              临时切换通知分类，来源和屏蔽词不变。恢复订阅或刷新页面即可退出，主题不会同步到其他设备。
            </p>
            <div class="d-flex flex-wrap ga-2 my-3" role="group" aria-label="阶段主题">
              <v-btn
                v-for="theme in STAGE_THEMES"
                :key="theme.id"
                :color="store.stageTheme?.id === theme.id ? 'primary' : undefined"
                :variant="store.stageTheme?.id === theme.id ? 'flat' : 'tonal'"
                :disabled="subscriptionLocked"
                :aria-pressed="store.stageTheme?.id === theme.id"
                @click="store.setStageTheme(theme.id)"
                >{{ theme.name }}</v-btn
              >
              <v-btn v-if="store.stageTheme" variant="text" @click="store.setStageTheme(null)"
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
          <v-divider />
          <div class="d-flex flex-wrap align-center ga-2 px-4 pt-4 pb-1">
            <h2 class="section-title">通知分类</h2>
            <v-spacer />
            <v-btn
              v-if="store.categoryMode === 'custom' && !store.stageTheme"
              variant="text"
              :disabled="subscriptionLocked"
              @click="store.subscribeAllCategories"
            >
              显示全部
            </v-btn>
          </div>
          <p class="px-4 pb-3 text-body-medium text-on-surface-variant">
            {{
              store.stageTheme
                ? '当前使用阶段主题。请在上方恢复先前订阅后再编辑分类。'
                : '多个分类之间为“或”；分类筛选会与来源订阅同时生效。'
            }}
          </p>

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
              {{ categoriesError }}，{{
                categories ? '已保留上次的分类列表' : '已展示内置分类列表'
              }}。
              <template #append>
                <v-btn
                  prepend-icon="$refresh"
                  variant="text"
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
                      subscriptionLocked ||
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
      </div>
    </v-container>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .subscription-layout {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 22rem), 1fr));
    column-gap: 16px;
    align-items: start;
  }

  .source-directory {
    container: directory / inline-size;
  }

  .section-links,
  .inline-form {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }

  .section-links .v-btn {
    flex: 1 1 auto;
    padding-inline: 8px;
  }

  .section-title {
    font-size: 1.25rem;
    line-height: 1.4;
    font-weight: 600;
    scroll-margin-block-start: calc(var(--v-layout-top, 64px) + 28px);
  }

  .inline-form .v-input,
  .atom-row p {
    flex: 1 1 12rem;
    min-inline-size: 0;
  }

  .subscription-layout .v-btn {
    min-inline-size: 44px;
    min-block-size: 44px;
    max-inline-size: 100%;
  }

  .inline-form .v-btn {
    min-block-size: 48px;
  }

  .subscription-layout .v-btn:not(.v-btn--icon) {
    block-size: auto;
    padding-block: 8px;
  }

  .subscription-layout :deep(.v-list-item-subtitle) {
    -webkit-line-clamp: unset;
  }

  .subscription-layout :deep(.v-list-item-subtitle),
  .subscription-layout :deep(.v-btn__content),
  .subscription-page :deep(.v-card-subtitle),
  .subscription-page :deep(.v-list-item-title),
  .subscription-page :deep(.v-chip__content),
  .subscription-page p,
  .subscription-page details {
    white-space: normal;
    overflow-wrap: anywhere;
  }

  .subscription-page :deep(.v-chip) {
    height: auto;
    min-height: 44px;
    max-inline-size: 100%;
  }

  .subscription-page summary {
    cursor: pointer;
  }

  @container directory (max-width: 23rem) {
    .source-row {
      display: flex;
      flex-wrap: wrap;
      justify-content: space-between;
      gap: 0.25rem;
      padding-block: 0.5rem;
    }

    .source-row :deep(.v-list-item__append) {
      margin-inline-start: auto;
    }
  }
}
</style>
