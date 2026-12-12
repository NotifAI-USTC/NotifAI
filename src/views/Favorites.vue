<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, shallowRef, watch } from 'vue'
import { useRouter } from 'vue-router'
import { useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import NoticeCard from '../components/NoticeCard.vue'
import SkeletonLoader from '../components/SkeletonLoader.vue'
import { useWindowSize } from '../composables/useWindowSize'
import { loadBatchNotices } from '../composables/useBatchNoticeLoader'
import { comparePublishDate } from '../utils/date'
import AppBanner from '../components/AppBanner.vue'

const PAGE_SIZE = 50

const router = useRouter()
const store = useUserSettingsStore()
const { isMobile } = useWindowSize()

const notices = shallowRef<NoticeItem[]>([])
const page = ref(1)
const loading = ref(true)
const loadError = ref('')
const selectedFolder = ref<string | null>(null)
let requestId = 0
let controller: AbortController | null = null

/** 收藏夹筛选：全部 + 各收藏夹（含默认收藏夹） */
const folderTabs = computed(() => [
  { id: null as string | null, name: '全部' },
  ...store.folders.map((folder) => ({ id: folder.id, name: folder.name })),
])

// 先按收藏夹和置顶顺序选 ID，再取一页。较早的收藏不会因为未加载而无法筛选。
const pinnedOrder = computed(() => new Map(store.pinnedIds.map((id, i) => [id, i + 1])))
const folderIds = computed(() => {
  const ids = selectedFolder.value
    ? store.starredIds.filter((id) => (store.starredFolderMap[id] ?? 'default') === selectedFolder.value)
    : [...store.starredIds]
  ids.reverse()
  const order = pinnedOrder.value
  if (order.size) ids.sort((a, b) => (order.get(b) ?? 0) - (order.get(a) ?? 0))
  return ids
})
const pageCount = computed(() => Math.ceil(folderIds.value.length / PAGE_SIZE))
const pageIds = computed(() => folderIds.value.slice((page.value - 1) * PAGE_SIZE, page.value * PAGE_SIZE))

async function loadFavorites(): Promise<void> {
  const rid = ++requestId
  controller?.abort()
  const ids = pageIds.value
  const requested = new Set(ids)
  notices.value = notices.value.filter((notice) => requested.has(notice.id))
  loadError.value = ''
  loading.value = ids.length > 0
  if (!ids.length) return

  const ctrl = new AbortController()
  controller = ctrl
  try {
    const result = await loadBatchNotices(ids, { signal: ctrl.signal, light: true })
    if (ctrl.signal.aborted || rid !== requestId) return

    // 网络重试不清空当前页；部分失败也保留上次成功展示的卡片。
    const merged = new Map(notices.value.map((notice) => [notice.id, notice]))
    for (const notice of result.items) {
      if (requested.has(notice.id)) merged.set(notice.id, notice)
    }
    const order = pinnedOrder.value
    notices.value = Array.from(merged.values()).sort(
      (a, b) =>
        (order.get(b.id) ?? 0) - (order.get(a.id) ?? 0) ||
        comparePublishDate(a.publishDate, b.publishDate, 'desc') || a.id.localeCompare(b.id),
    )
    const warnings: string[] = []
    if (result.omittedCount > 0) warnings.push(`仅展示最近 ${REQUEST_LIMIT} 条收藏`)
    if (result.staleFallbackCount > 0) {
      warnings.push(`有 ${result.staleFallbackCount} 条收藏使用缓存数据`)
    }
    if (result.failedCount > 0) warnings.push(`有 ${result.failedCount} 条收藏加载失败`)
    loadError.value = warnings.join('；') || (notices.value.length ? '' : '收藏加载失败')
  } catch (error) {
    if (ctrl.signal.aborted || rid !== requestId) return
    loadError.value = error instanceof Error ? error.message : '收藏加载失败'
  } finally {
    if (controller === ctrl) controller = null
    if (rid === requestId) loading.value = false
  }
}

function goToDetail(id: string): void {
  void router.push({ name: 'Detail', params: { id } })
}

function handleRead(id: string): void {
  store.markRead(id)
}

function handleStar(id: string): void {
  store.toggleStar(id)
  // 取消收藏后立即从当前列表移除
  notices.value = notices.value.filter((notice) => notice.id !== id)
}

watch(selectedFolder, () => {
  page.value = 1
})
watch(pageCount, (count) => {
  page.value = Math.min(page.value, Math.max(1, count))
})
watch(pageIds, () => void loadFavorites(), { immediate: true })

function retryOnline(): void {
  if (loadError.value && !loading.value) void loadFavorites()
}

onMounted(() => window.addEventListener('online', retryOnline))
onBeforeUnmount(() => {
  window.removeEventListener('online', retryOnline)
  requestId += 1
  controller?.abort()
  controller = null
})
</script>

<template>
  <div class="favorites-page">
    <h1 class="sr-only">我的收藏</h1>
    <v-app-bar color="surface" elevation="1">
      <v-app-bar-title>我的收藏</v-app-bar-title>
    </v-app-bar>

    <v-container fluid class="pa-0">
      <!-- 收藏夹筛选 -->
      <div
        v-if="store.starredIds.length"
        class="d-flex flex-wrap align-center ga-2 px-4 pt-3"
        role="tablist"
        aria-label="按收藏夹筛选"
      >
        <v-chip
          v-for="tab in folderTabs"
          :key="tab.id ?? 'all'"
          size="small"
          :color="selectedFolder === tab.id ? 'primary' : 'default'"
          variant="tonal"
          role="tab"
          :aria-selected="selectedFolder === tab.id"
          @click="selectedFolder = tab.id"
        >
          {{ tab.name }}
        </v-chip>
      </div>

      <!-- 加载提示 -->
      <AppBanner
        v-if="loadError"
        type="warning"
        variant="tonal"
        density="compact"
        class="ma-3"
        role="status"
      >
        {{ loadError }}
        <template #append>
          <v-btn
            icon="$refresh"
            variant="text"
            size="small"
            aria-label="重试加载收藏"
            @click="loadFavorites"
          />
        </template>
      </AppBanner>

      <!-- 骨架屏 -->
      <SkeletonLoader v-if="loading && !notices.length" type="card" />
      <div v-else-if="loading" role="status" class="text-center pt-3">正在更新收藏…</div>

      <!-- 卡片网格（与首页一致） -->
      <div v-if="notices.length > 0" class="pa-4">
        <v-row>
          <v-col
            v-for="notice in notices"
            :key="notice.id"
            cols="12"
            :sm="isMobile ? 12 : 6"
            :md="isMobile ? 12 : 4"
            :lg="isMobile ? 12 : 3"
            class="d-flex"
          >
            <NoticeCard
              :notice="notice"
              :is-read="store.isRead(notice.id)"
              @click="goToDetail"
              @read="handleRead"
              @star="handleStar"
            />
          </v-col>
        </v-row>

      </div>
      <div v-else-if="!store.starredIds.length" class="empty-state">
        <v-icon size="64" color="grey" class="mb-2">$starOutline</v-icon>
        <div class="text-title-large text-medium-emphasis">暂无收藏通知</div>
        <div class="text-body-small text-medium-emphasis mt-1">去首页点击星标收藏通知</div>
      </div>
      <div v-else-if="!folderIds.length" class="empty-state">该收藏夹暂无通知</div>
      <div v-else-if="!loading" class="empty-state">暂时无法显示本页收藏，请检查网络后重试。</div>

      <nav v-if="pageCount > 1" aria-label="收藏分页" class="d-flex justify-center align-center ga-3 pa-3">
        <v-btn variant="text" :disabled="page === 1" @click="page--">上一页</v-btn>
        <span aria-live="polite">第 {{ page }} / {{ pageCount }} 页</span>
        <v-btn variant="text" :disabled="page >= pageCount" @click="page++">下一页</v-btn>
      </nav>
    </v-container>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .favorites-page {
    min-height: 100vh;
    background: rgb(var(--v-theme-background));
  }

  .empty-state {
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    padding: 80px 24px;
    text-align: center;
  }
}
</style>
