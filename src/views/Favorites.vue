<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, shallowRef, useId, watch } from 'vue'
import { useRouter } from 'vue-router'
import { useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import NoticeCard from '../components/NoticeCard.vue'
import FolderDialog from '../components/FolderDialog.vue'
import SkeletonLoader from '../components/SkeletonLoader.vue'
import AppBanner from '../components/AppBanner.vue'
import { useWindowSize } from '../composables/useWindowSize'
import { loadBatchNotices } from '../composables/useBatchNoticeLoader'
import { FAVORITE_PAGE_SIZE as PAGE_SIZE, useFavoritePack } from '../composables/useFavoritePack'
import { NOTE_LIMIT, useFavoriteWorkspace } from '../composables/useFavoriteWorkspace'
import { useFavoriteSearch } from '../composables/useFavoriteSearch'
import { comparePublishDate } from '../utils/date'
import { buildMonthIcs } from '../utils/ics'
import { downloadFile, favoritesMarkdown, noticeEvents } from '../utils/noticeExport'

const router = useRouter()
const store = useUserSettingsStore()
const { isMobile } = useWindowSize()
const { scope, archived, rank, notes, error, archive, setNote, reorder } = useFavoriteWorkspace()
const selectedFolder = ref<string | null>(null)
const showArchived = ref(false)
const page = ref(1)
const panelId = useId()
const folderTabs = computed(() => [
  { id: null as string | null, name: '全部' },
  ...store.folders.map(({ id, name }) => ({ id, name })),
])
const folderName = computed(
  () => folderTabs.value.find((tab) => tab.id === selectedFolder.value)?.name ?? '全部',
)
const folderNote = computed(() => `folder:${selectedFolder.value ?? ''}`)

function navigateTabs(event: KeyboardEvent, index: number) {
  const last = folderTabs.value.length - 1
  const next = {
    Home: 0,
    End: last,
    ArrowLeft: index ? index - 1 : last,
    ArrowRight: index === last ? 0 : index + 1,
  }
  if (!Object.hasOwn(next, event.key)) return
  event.preventDefault()
  const target = next[event.key as keyof typeof next]
  selectedFolder.value = folderTabs.value[target]!.id
  const tab = event.currentTarget as HTMLElement
  tab.parentElement?.querySelectorAll<HTMLElement>('[role="tab"]')[target]?.focus()
}

// Select IDs before paging so older favorites remain reachable. Manual order is
// local, below cloud pins. Unranked cards retain the original page date sort.
const pinned = computed(() => new Map(store.pinnedIds.map((id, i) => [id, i + 1])))
function priority(a: string, b: string) {
  return (
    (pinned.value.get(b) ?? 0) - (pinned.value.get(a) ?? 0) ||
    (rank.value.get(a) ?? rank.value.size) - (rank.value.get(b) ?? rank.value.size)
  )
}
const folderIds = computed(() => {
  const ids = store.starredIds.filter((id) => {
    if (archived.value.has(id) !== showArchived.value) return false
    if (!selectedFolder.value) return true
    const folder = Object.hasOwn(store.starredFolderMap, id)
      ? store.starredFolderMap[id]
      : 'default'
    return folder === selectedFolder.value
  })
  ids.reverse()
  if (pinned.value.size || rank.value.size) ids.sort(priority)
  return ids
})
const {
  active,
  keyword,
  mode,
  matches,
  scanning,
  scanned,
  stale,
  index,
  scan,
  start,
  cancel,
  reset,
} = useFavoriteSearch(folderIds, notes)
const count = computed(() => (active.value ? matches.value.length : folderIds.value.length))
const pageCount = computed(() => Math.ceil(count.value / PAGE_SIZE))
const pageIds = computed((old?: string[]) => {
  const offset = (page.value - 1) * PAGE_SIZE
  const ids = active.value
    ? matches.value.slice(offset, offset + PAGE_SIZE).map((item) => item.id)
    : folderIds.value.slice(offset, offset + PAGE_SIZE)
  return old && ids.length === old.length && ids.every((id, i) => old[i] === id) ? old : ids
})
const loaded = shallowRef<NoticeItem[]>([])
const notices = computed(() =>
  active.value
    ? pageIds.value.map((id) => index.get(id)!)
    : [...loaded.value].sort(
        (a, b) =>
          priority(a.id, b.id) ||
          comparePublishDate(a.publishDate, b.publishDate, 'desc') ||
          a.id.localeCompare(b.id),
      ),
)
const loading = ref(false)
const loadError = ref('')
const unavailable = computed(() => {
  const known = new Set(notices.value.map((item) => item.id))
  return pageIds.value.filter((id) => !known.has(id))
})
let controller: AbortController | null = null

async function loadFavorites() {
  controller?.abort()
  const ids = pageIds.value
  const requested = new Set(ids)
  loaded.value = loaded.value.filter((card) => requested.has(card.id))
  loadError.value = ''
  loading.value = !active.value && !!ids.length
  if (!loading.value) return
  const ctrl = new AbortController()
  controller = ctrl
  try {
    const result = await loadBatchNotices(ids, { signal: ctrl.signal, light: true })
    if (ctrl.signal.aborted) return
    const merged = new Map(loaded.value.map((card) => [card.id, card]))
    for (const card of result.items) {
      if (requested.has(card.id)) merged.set(card.id, card)
    }
    loaded.value = [...merged.values()]
    const warnings = []
    if (result.omittedCount) warnings.push(`有 ${result.omittedCount} 条收藏未加载`)
    if (result.staleFallbackCount)
      warnings.push(`有 ${result.staleFallbackCount} 条收藏使用缓存数据`)
    if (result.failedCount) warnings.push(`有 ${result.failedCount} 条收藏加载失败`)
    loadError.value = warnings.join('；') || (merged.size ? '' : '收藏加载失败')
  } catch {
    if (!ctrl.signal.aborted) loadError.value = '收藏加载失败，请检查网络后重试。'
  } finally {
    if (controller === ctrl) {
      controller = null
      loading.value = false
    }
  }
}

const {
  states,
  cachedCount,
  missing,
  busy,
  status,
  run,
  stop,
  cancel: cancelPack,
} = useFavoritePack(pageIds, notices)
const organizing = ref(false)
const selected = ref<string[]>([])
const targets = computed(() => (selected.value.length ? selected.value : pageIds.value))
const folderDialog = ref<'manage' | 'move' | null>(null)
const confirmClear = ref(false)
const noteKey = ref('')
const draft = ref('')
const message = ref('')
const dragging = ref('')

function clearPack() {
  confirmClear.value = false
  void run(targets.value, true)
}

function editNote(key: string) {
  noteKey.value = key
  draft.value = notes.value[key] ?? ''
}
function saveNote() {
  if (noteKey.value && setNote(noteKey.value, draft.value)) noteKey.value = ''
}
function moveSelected(folderId: string) {
  if (!store.folders.some((folder) => folder.id === folderId)) return
  let moved = 0
  for (const id of selected.value) {
    // moveToFolder also stars absent IDs; never resurrect a concurrent unstar.
    if (!store.isStarred(id)) continue
    store.moveToFolder(id, folderId)
    if (store.starredFolderMap[id] === folderId) moved++
  }
  message.value = `已移动 ${moved} / ${selected.value.length} 条收藏`
  selected.value = []
}
function archiveSelected() {
  if (archive(selected.value, !showArchived.value)) {
    message.value = `已${showArchived.value ? '恢复' : '归档'} ${selected.value.length} 条收藏`
    selected.value = []
  }
}

function adjustOrder(id: string, to: number) {
  if (active.value || !id || pinned.value.has(id) || busy.value) return
  const order = notices.value.map((notice) => notice.id)
  const from = order.indexOf(id)
  if (from < 0 || to < 0 || to >= order.length || from === to || pinned.value.has(order[to]!))
    return
  order.splice(from, 1)
  order.splice(to, 0, id)
  const displayed = new Set(order)
  let i = 0
  const ids = [...store.starredIds]
    .reverse()
    .sort(priority)
    .map((item) => (displayed.has(item) ? order[i++]! : item))
  if (reorder(ids)) message.value = `已移到本页第 ${to + 1} 位`
}

function exportFolder(kind: 'ics' | 'md') {
  const cards = matches.value
  try {
    if (kind === 'md') {
      const text = favoritesMarkdown(folderName.value, cards)
      downloadFile(
        'notifai-favorites.md',
        new Blob([text], { type: 'text/markdown;charset=utf-8' }),
      )
      message.value = `已请求导出 ${cards.length} 条收藏`
    } else {
      let skipped = 0
      const events = cards.flatMap((card) => {
        const entries = noticeEvents(card)
        if (!entries.length) skipped++
        return entries
      })
      if (!events.length) {
        message.value = '暂无有效日期，未生成日历。'
        return
      }
      downloadFile(
        'notifai-favorites.ics',
        new Blob([buildMonthIcs(events)], { type: 'text/calendar;charset=utf-8' }),
      )
      message.value = `已请求导出 ${events.length} 项日历，跳过 ${skipped} 条无日期通知`
    }
  } catch {
    message.value = '导出失败，请检查浏览器下载权限。'
  }
}

function goToDetail(id: string) {
  void router.push({ name: 'Detail', params: { id } })
}
function retryOnline() {
  if (loadError.value && !loading.value) void loadFavorites()
}
watch(
  scope,
  () => {
    selectedFolder.value = null
    showArchived.value = false
    organizing.value = false
    selected.value = []
    noteKey.value = draft.value = keyword.value = message.value = ''
    folderDialog.value = null
    confirmClear.value = false
    cancelPack()
    reset()
  },
  { flush: 'sync' },
)
watch(folderTabs, (tabs) => {
  if (!tabs.some((tab) => tab.id === selectedFolder.value)) selectedFolder.value = null
})
watch([selectedFolder, showArchived], () => {
  message.value = keyword.value = ''
  page.value = 1
  reset()
})
watch(mode, () => {
  page.value = 1
})
watch(pageCount, (pages) => {
  page.value = Math.min(page.value, Math.max(1, pages))
})
watch(
  [() => [...pageIds.value].sort().join(','), active, scope],
  () => {
    selected.value = []
    confirmClear.value = false
    if (folderDialog.value === 'move') folderDialog.value = null
    void loadFavorites()
  },
  { immediate: true },
)
watch(organizing, () => {
  selected.value = []
})
watch(noteKey, (key) => {
  if (!key) draft.value = ''
})
onMounted(() => window.addEventListener('online', retryOnline))
onBeforeUnmount(() => {
  window.removeEventListener('online', retryOnline)
  controller?.abort()
})
</script>

<template>
  <div class="favorites-page">
    <h1 class="sr-only">我的收藏</h1>
    <v-app-bar color="surface" elevation="1">
      <v-app-bar-title>我的收藏</v-app-bar-title>
      <v-btn variant="text" aria-haspopup="dialog" @click="folderDialog = 'manage'"
        >管理收藏夹</v-btn
      >
    </v-app-bar>
    <v-container fluid class="pa-0">
      <div
        v-if="store.starredIds.length"
        class="actions px-4 pt-3"
        role="tablist"
        aria-label="按收藏夹筛选"
      >
        <v-chip
          v-for="(tab, i) in folderTabs"
          :key="tab.id ?? 'all'"
          role="tab"
          variant="tonal"
          :aria-controls="panelId"
          :aria-selected="selectedFolder === tab.id"
          :tabindex="selectedFolder === tab.id ? 0 : -1"
          :color="selectedFolder === tab.id ? 'primary' : 'default'"
          @keydown="navigateTabs($event, i)"
          @click="selectedFolder = tab.id"
          >{{ tab.name }}</v-chip
        >
      </div>
      <div :id="panelId" role="tabpanel" :aria-label="folderName">
        <section v-if="store.starredIds.length" class="px-4 pt-3" aria-label="收藏工作区">
          <form class="actions" role="search" @submit.prevent="!busy && start('search')">
            <v-text-field
              v-model="keyword"
              label="收藏夹内搜索"
              placeholder="标题、来源、摘要、事项、标签或备注"
              class="query"
              density="compact"
              variant="outlined"
              hide-details
              maxlength="100"
            />
            <v-btn
              type="submit"
              color="primary"
              variant="tonal"
              :disabled="!folderIds.length || busy"
              >搜索</v-btn
            >
            <v-btn
              variant="text"
              :aria-pressed="showArchived"
              :disabled="busy"
              @click="showArchived = !showArchived"
            >
              {{ showArchived ? '返回未归档' : '已归档' }}
            </v-btn>
          </form>
          <div class="actions mt-2">
            <v-btn variant="text" :disabled="busy || !folderIds.length" @click="start('due')"
              >未来 7 天截止</v-btn
            >
            <v-btn variant="text" :disabled="busy || !folderIds.length" @click="start('export')"
              >导出收藏夹</v-btn
            >
            <v-btn variant="text" @click="editNote(folderNote)">收藏夹备注</v-btn>
            <v-btn
              variant="tonal"
              :aria-pressed="organizing"
              :disabled="busy"
              @click="organizing = !organizing"
            >
              {{ organizing ? '完成整理' : '批量整理与离线' }}
            </v-btn>
          </div>
          <p v-if="notes[folderNote]" class="note mt-2">{{ notes[folderNote] }}</p>
          <div v-if="active" class="actions mt-2">
            <span role="status"
              >{{
                mode === 'due' ? '未来 7 天截止' : mode === 'export' ? '导出预览' : '搜索结果'
              }}：{{ count }} 条 · 已检索 {{ scanned }}/{{ folderIds.length }}
              <span v-if="stale"> · 缓存 {{ stale }} 条</span>
              <span v-if="scanned > index.size">
                · {{ scanned - index.size }} 条未加载，可能已失效或网络不可用</span
              >
            </span>
            <v-btn v-if="scanning" variant="text" @click="cancel">停止检索</v-btn>
            <v-btn v-else-if="scanned < folderIds.length" variant="text" @click="scan"
              >继续检索</v-btn
            >
            <v-btn variant="text" @click="reset">退出预览</v-btn>
            <template v-if="mode === 'export'">
              <span class="text-body-small"
                >仅导出已加载通知，不含私密备注。日历优先使用截止日，无截止日时使用发布日期。</span
              >
              <v-btn
                v-for="kind in ['ics', 'md'] as const"
                :key="kind"
                variant="tonal"
                color="primary"
                :disabled="scanning || !count || scanned < folderIds.length"
                @click="exportFolder(kind)"
              >
                {{ kind === 'ics' ? '导出 ICS' : '导出 Markdown' }}
              </v-btn>
            </template>
          </div>
          <div v-if="organizing" class="organizer mt-3 pa-3">
            <p class="text-body-small">
              归档、排序和备注只保存在本机。置顶优先，可拖动或用按钮调整本页顺序。
            </p>
            <div class="actions my-2">
              <v-btn
                variant="text"
                :disabled="!pageIds.length || busy || scanning"
                @click="selected = selected.length === pageIds.length ? [] : [...pageIds]"
              >
                {{
                  selected.length && selected.length === pageIds.length ? '取消全选' : '全选本页'
                }}（{{ selected.length }}）
              </v-btn>
              <v-btn
                variant="tonal"
                :disabled="!selected.length || busy"
                @click="folderDialog = 'move'"
                >批量移动</v-btn
              >
              <v-btn
                variant="tonal"
                :disabled="!selected.length || busy"
                @click="archiveSelected"
                >{{ showArchived ? '恢复归档' : '批量归档' }}</v-btn
              >
            </div>
            <p class="text-body-small">
              本页已缓存正文 {{ cachedCount }}/{{ pageIds.length }}。每次最多保存
              {{ PAGE_SIZE }} 条，可翻页继续。不含远程图片和附件；浏览器空间不足时缓存可能失效。
            </p>
            <div class="actions mt-2">
              <v-btn v-if="busy" variant="tonal" @click="stop">停止操作</v-btn>
              <template v-else>
                <v-btn
                  variant="tonal"
                  color="primary"
                  :disabled="!targets.length || loading || scanning"
                  @click="run(targets)"
                  >保存{{
                    selected.length ? '所选' : pageCount > 1 || active ? '本页' : '收藏夹'
                  }}离线包</v-btn
                >
                <v-btn
                  variant="text"
                  color="error"
                  :disabled="!targets.length || loading || scanning"
                  @click="confirmClear = true"
                  >清理{{ selected.length ? '所选' : '本页' }}正文</v-btn
                >
              </template>
            </div>
          </div>
          <p role="status" class="mt-2 text-body-small">
            {{ showArchived ? '已归档' : '未归档' }} · {{ count }} 条 {{ message }} {{ status }}
          </p>
          <p v-if="busy" class="text-body-small">切换收藏夹会停止操作，已完成的更改会保留。</p>
          <p v-if="error || store.persistenceError" role="alert" class="text-error">
            {{ error || store.persistenceError }}
          </p>
        </section>
        <AppBanner
          v-if="loadError"
          type="warning"
          variant="tonal"
          density="compact"
          class="ma-3"
          role="status"
        >
          {{ loadError }}
          <template #append
            ><v-btn icon="$refresh" variant="text" aria-label="重试加载收藏" @click="loadFavorites"
          /></template>
        </AppBanner>
        <SkeletonLoader v-if="loading && !notices.length" type="card" />
        <div v-else-if="loading" role="status" class="text-center pt-3">正在更新收藏…</div>
        <div v-if="notices.length" class="pa-4">
          <v-row>
            <v-col
              v-for="(notice, i) in notices"
              :key="notice.id"
              cols="12"
              :sm="isMobile ? 12 : 6"
              :md="isMobile ? 12 : 4"
              :lg="isMobile ? 12 : 3"
              class="d-flex flex-column"
              @dragover.prevent
              @drop.prevent="adjustOrder(dragging, i)"
            >
              <NoticeCard
                :notice="notice"
                :is-read="store.isRead(notice.id)"
                @click="goToDetail"
                @read="store.markRead"
                @star="store.toggleStar"
              />
              <div class="actions mt-1 text-body-small">
                <span>{{ states.get(notice.id) ?? '检查缓存中' }}</span>
                <span v-if="missing.has(notice.id)" class="text-error">原通知可能已失效</span>
                <v-btn
                  variant="text"
                  :aria-label="`备注：${notice.title}`"
                  @click="editNote(`notice:${notice.id}`)"
                  >备注</v-btn
                >
                <template v-if="organizing">
                  <label class="select"
                    ><input
                      v-model="selected"
                      type="checkbox"
                      :value="notice.id"
                      :disabled="busy"
                      :aria-label="`选择：${notice.title}`"
                    />
                    选择</label
                  >
                  <template v-if="!active && !pinned.has(notice.id)">
                    <span
                      class="drag"
                      draggable="true"
                      @dragstart="dragging = notice.id"
                      @dragend="dragging = ''"
                      >拖动</span
                    >
                    <v-btn
                      variant="text"
                      :aria-label="`上移：${notice.title}`"
                      :disabled="busy || !i || pinned.has(notices[i - 1]!.id)"
                      @click="adjustOrder(notice.id, i - 1)"
                      >上移</v-btn
                    >
                    <v-btn
                      variant="text"
                      :aria-label="`下移：${notice.title}`"
                      :disabled="busy || i === notices.length - 1"
                      @click="adjustOrder(notice.id, i + 1)"
                      >下移</v-btn
                    >
                  </template>
                </template>
              </div>
              <p v-if="notes[`notice:${notice.id}`]" class="note">
                {{ notes[`notice:${notice.id}`] }}
              </p>
            </v-col>
          </v-row>
        </div>
        <div v-else-if="!store.starredIds.length" class="empty-state">
          <v-icon size="64" color="grey" class="mb-2">$starOutline</v-icon>
          <div class="text-title-large text-medium-emphasis">暂无收藏通知</div>
          <div class="text-body-small text-medium-emphasis mt-1">去首页点击星标收藏通知</div>
        </div>
        <div v-else-if="active" class="empty-state">
          {{ scanning ? '正在检索…' : '暂无匹配的通知' }}
        </div>
        <div v-else-if="!folderIds.length" class="empty-state">该收藏夹暂无通知</div>
        <div v-if="!loading && unavailable.length" class="pa-4">
          <p>以下通知可能已失效或网络不可用，请重试后再整理。</p>
          <div v-for="id in unavailable" :key="id" class="actions">
            <label class="select note"
              ><input
                v-if="organizing"
                v-model="selected"
                type="checkbox"
                :value="id"
                :disabled="busy"
              />
              {{ id }}</label
            >
            <v-btn variant="text" @click="goToDetail(id)">查看详情</v-btn>
            <v-btn variant="text" @click="store.toggleStar(id)">取消收藏</v-btn>
          </div>
        </div>
        <nav v-if="pageCount > 1" aria-label="收藏分页" class="actions justify-center pa-3">
          <v-btn variant="text" :disabled="page === 1 || busy" @click="page--">上一页</v-btn>
          <span aria-live="polite">第 {{ page }} / {{ pageCount }} 页</span>
          <v-btn variant="text" :disabled="page >= pageCount || busy" @click="page++">下一页</v-btn>
        </nav>
      </div>
    </v-container>
    <FolderDialog
      v-if="folderDialog"
      :mode="folderDialog"
      :count="selected.length"
      @select="moveSelected"
      @close="folderDialog = null"
    />
    <v-dialog v-if="confirmClear" v-model="confirmClear" aria-label="确认清理正文" max-width="400">
      <v-card title="确认清理正文">
        <v-card-text
          >清理这
          {{ targets.length }}
          条通知的本机详情缓存？收藏、卡片和备注将保留，离线时可能无法再阅读正文。</v-card-text
        >
        <v-card-actions>
          <v-btn @click="confirmClear = false">取消</v-btn>
          <v-btn color="error" @click="clearPack">确认清理</v-btn>
        </v-card-actions>
      </v-card>
    </v-dialog>
    <v-dialog
      v-if="noteKey"
      :model-value="true"
      aria-label="编辑本机备注"
      max-width="480"
      @update:model-value="noteKey = ''"
    >
      <v-card title="编辑本机备注">
        <v-card-text>
          <v-textarea
            v-model="draft"
            autofocus
            label="私密备注"
            :maxlength="NOTE_LIMIT"
            :counter="NOTE_LIMIT"
            hint="仅存本机，不会同步、分享或导出。清空后保存即可删除。"
            persistent-hint
          />
          <p v-if="error" role="alert" class="text-error">{{ error }}</p>
        </v-card-text>
        <v-card-actions>
          <v-btn @click="noteKey = ''">取消</v-btn>
          <v-btn color="primary" @click="saveNote">保存备注</v-btn>
        </v-card-actions>
      </v-card>
    </v-dialog>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .favorites-page {
    min-height: 100vh;
    background: rgb(var(--v-theme-background));
  }
  .actions {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .query {
    flex: 1 1 18rem;
    min-width: 0;
  }
  .actions > [role='tab'] {
    max-width: 100%;
    height: auto;
    min-height: 44px;
    white-space: normal;
    overflow-wrap: anywhere;
  }
  .actions > [role='tab']:focus-visible {
    outline: 2px solid currentColor;
    outline-offset: 2px;
  }
  .organizer {
    background: rgb(var(--v-theme-surface));
    border-radius: 12px;
  }
  .note {
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    font-size: 0.875rem;
  }
  .drag,
  .select {
    display: inline-flex;
    align-items: center;
    min-height: 44px;
    gap: 6px;
  }
  .drag {
    cursor: grab;
  }
  .select {
    cursor: pointer;
  }
  .select input {
    width: 18px;
    height: 18px;
    accent-color: rgb(var(--v-theme-primary));
  }
  .empty-state {
    display: flex;
    flex-direction: column;
    align-items: center;
    padding: 80px 24px;
    text-align: center;
  }
}
</style>
