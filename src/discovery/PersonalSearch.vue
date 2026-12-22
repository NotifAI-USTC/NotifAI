<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { mdiBookmarkOutline } from '@mdi/js'
import { useUserSettingsStore } from '../stores/userSettings'
import { useLocalFavoriteCards } from '../composables/useFavoriteSearch'
import { useAgenda } from '../composables/useAgenda'
import { activeDates, type AgendaTask } from '../utils/agenda'
import { filterText } from './boundary'
import { personalEntries, personalIntent, personalMatches } from './personal'
import MatchText from './MatchText.vue'
import { useSearchShortcut } from './useSearchShortcut'

const props = defineProps<{
  notes: Record<string, string>
  archived: Set<string>
  workspaceError: string
}>()
const route = useRoute()
const router = useRouter()
const store = useUserSettingsStore()
const agenda = useAgenda()
const root = ref<HTMLElement | null>(null)
const focus = useSearchShortcut(root)
const draft = ref('')
const submitted = ref('')
const validation = ref('')
const limit = ref(30)
const examples = ['我收藏过但还没有办理的通知', '已收藏 未添加待办', '本周截止的待办']
const ids = computed(() => (agenda.ready ? [...store.starredIds] : []))
const { cards, loading, retry } = useLocalFavoriteCards(ids)
const entries = computed(() =>
  personalEntries(ids.value, cards.value, props.notes, store.customTags, agenda.snapshot.tasks),
)
const plan = computed(() => personalIntent(submitted.value))
const chips = computed(() => [...plan.value.conditions, ...plan.value.terms])
const keyword = computed(() => plan.value.terms.join(' '))
const matches = computed(() =>
  agenda.ready && !validation.value ? personalMatches(entries.value, plan.value) : [],
)
const untracked = computed(() => {
  if (plan.value.status !== 'open' || !plan.value.favorite) return 0
  let count = 0
  for (const entry of entries.value.values()) if (entry.favorite && !entry.tasks.length) count++
  return count
})

function taskTitle(task: AgendaTask) {
  const dates = activeDates(task)
  const range = plan.value.dates
  const point = range ? dates.find(({ date }) => date >= range[0] && date <= range[1]) : dates[0]
  return [task.title, point?.label || task.deadlines[0]?.label, point?.date]
    .filter(Boolean)
    .join(' · ')
}

function search(value: unknown, navigate = true) {
  try {
    const q = filterText(value, 160)
    validation.value = ''
    draft.value = submitted.value = q
    limit.value = 30
    if (navigate)
      void router.replace({ path: '/favorites', query: { scope: 'personal', q: q || undefined } })
  } catch {
    if (!navigate) draft.value = submitted.value = ''
    validation.value = '请使用不超过 160 字的单条搜索语句，移除控制字符和私密链接。'
  }
}
function remove(index?: number) {
  search(index === undefined ? '' : chips.value.filter((_, i) => i !== index).join(' '))
  void nextTick(focus)
}
watch(
  () => route.fullPath,
  () => {
    if (route.path === '/favorites')
      search(
        route.query.scope === 'personal'
          ? route.query.q === undefined
            ? ''
            : route.query.q
          : null,
        false,
      )
  },
  { immediate: true },
)
</script>

<template>
  <div ref="root" class="personal">
    <header class="row">
      <h1>个人搜索</h1>
      <v-btn to="/favorites" variant="text" :prepend-icon="mdiBookmarkOutline">我的收藏</v-btn>
      <v-btn to="/agenda" variant="text" prepend-icon="$calendarClock">我的待办</v-btn>
    </header>
    <section class="panel" aria-label="本机检索条件">
      <form role="search" aria-label="个人搜索" autocomplete="off" @submit.prevent="search(draft)">
        <v-text-field
          v-model="draft"
          label="搜索收藏与待办"
          type="search"
          maxlength="160"
          enterkeyhint="search"
          aria-keyshortcuts="Control+K Meta+K"
          variant="outlined"
          prepend-inner-icon="$magnify"
          spellcheck="false"
          hide-details
        />
        <v-btn type="submit" variant="flat" color="primary">搜索</v-btn>
      </form>
      <p>
        仅在本机查找收藏（含归档）、标签、备注和可见待办。搜索词会保留在当前网址中，请勿分享私密内容。
      </p>
      <div class="row" role="group" aria-label="个人搜索示例">
        <v-btn
          v-for="example in examples"
          :key="example"
          variant="text"
          color="primary-darken-1"
          @click="search(example)"
          >{{ example }}</v-btn
        >
      </div>
      <div
        v-if="chips.length || validation"
        class="row filters"
        role="group"
        aria-label="个人搜索条件"
      >
        <v-btn
          v-for="(chip, index) in chips"
          :key="index"
          :aria-label="`移除${chip}`"
          variant="tonal"
          append-icon="$close"
          @click="remove(index)"
          >{{ chip }}</v-btn
        >
        <v-btn variant="text" @click="remove()">重置</v-btn>
      </div>
      <p v-if="validation" role="alert" class="text-error">{{ validation }}</p>
      <p v-else-if="draft.trim() !== submitted" role="status">条件已修改，点击搜索更新结果。</p>
      <p v-if="plan.status === 'open'">
        “未办理”指本机仍有未完成、未取消且未隐藏的待办。实际办理情况请向发布单位确认。
      </p>
      <p v-if="plan.dates">
        按北京时间查找 {{ plan.dates[0] }} 至 {{ plan.dates[1] }} 的有效截止记录，不含活动开场。
      </p>
    </section>
    <p v-if="workspaceError" role="alert" class="text-error">{{ workspaceError }}</p>
    <p v-if="!agenda.ready" role="status">
      {{ agenda.error || '当前账号的本机待办尚不可用。'
      }}<v-btn v-if="agenda.error" variant="text" @click="agenda.reload">重试读取待办</v-btn>
    </p>
    <template v-else-if="!validation">
      <div class="row summary">
        <h2 aria-live="polite">
          {{ loading ? '正在读取本机收藏…' : `找到 ${matches.length} 条记录` }}
        </h2>
        <span>同一通知的待办合并显示</span>
        <v-btn
          v-if="untracked"
          variant="text"
          color="primary-darken-1"
          @click="search('已收藏 未添加待办')"
          >另看全部未添加待办的收藏（{{ untracked }}）</v-btn
        >
      </div>
      <p v-if="!loading && ids.length > cards.size" role="status">
        {{
          ids.length - cards.size
        }}
        条收藏缺少本机卡片，无法按通知标题或摘要查找。可打开“我的收藏”联网更新。
        <v-btn variant="text" @click="retry">重新读取缓存</v-btn>
      </p>
      <p v-if="!loading && !matches.length" class="panel">
        没有符合条件的本机记录，可移除条件或换一个关键词。
      </p>
      <div class="results">
        <article
          v-for="{ entry, tasks, evidence } in matches.slice(0, limit)"
          :key="entry.id"
          class="panel"
        >
          <p v-if="entry.favorite">
            已收藏{{ archived.has(entry.noticeId!) ? ' · 已归档' : '' }} ·
            {{
              !entry.tasks.length
                ? '未添加待办'
                : !tasks.length
                  ? '暂无可见待办'
                  : `${tasks.length} 项关联待办`
            }}
          </p>
          <h3 v-if="entry.noticeId">
            <RouterLink :to="{ name: 'Detail', params: { id: entry.noticeId } }">
              <MatchText
                :text="entry.card?.title || tasks[0]?.title || `收藏通知 ${entry.noticeId}`"
                :query="keyword"
              />
            </RouterLink>
          </h3>
          <p v-if="entry.card">
            <MatchText :text="entry.card.source" :query="keyword" /> · 发布于
            {{ entry.card.publishDate || '未知' }}
          </p>
          <p v-if="evidence.length">匹配依据 · {{ evidence.join('、') }}</p>
          <p v-if="entry.tags.length">
            <MatchText :text="entry.tags.join(' · ')" :query="keyword" />
          </p>
          <p v-if="entry.note" class="note"><MatchText :text="entry.note" :query="keyword" /></p>
          <RouterLink
            v-for="task in tasks"
            :key="task.id"
            class="task"
            :to="{ path: '/agenda', query: { task: task.id } }"
          >
            <strong>{{
              task.cancelled ? '已取消' : task.completedAt ? '已完成' : '未完成'
            }}</strong>
            <span><MatchText :text="taskTitle(task)" :query="keyword" /></span>
            <v-icon icon="$chevronRight" size="18" />
          </RouterLink>
        </article>
      </div>
      <v-btn v-if="limit < matches.length" variant="tonal" @click="limit += 30">显示更多</v-btn>
    </template>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .personal {
    overflow-wrap: anywhere;
  }
  .row {
    display: flex;
    gap: 4px 8px;
    flex-wrap: wrap;
    align-items: center;
  }
  h1 {
    margin-inline-end: auto;
    font-size: var(--page-heading);
  }
  h2,
  h3 {
    font-size: 1.125rem;
    line-height: 1.5;
  }
  .panel {
    padding: clamp(12px, 2cqi, 22px);
    margin-block: 12px;
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
    background: rgb(var(--v-theme-surface));
  }
  form {
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto;
    gap: 8px;
  }
  .v-input {
    min-inline-size: 0;
  }
  .personal .v-btn {
    height: auto;
    min-height: 44px;
    max-inline-size: 100%;
    padding: 8px 10px;
  }
  .personal :deep(.v-btn__content) {
    white-space: normal;
    overflow-wrap: anywhere;
  }
  p,
  .summary span {
    font-size: 0.875rem;
    line-height: 1.65;
    color: var(--muted-ink);
  }
  p {
    margin-block: 6px;
  }
  form + p {
    margin-top: 12px;
  }
  .filters {
    border-block-start: var(--panel-line);
    padding-block-start: 10px;
  }
  .results {
    display: grid;
    gap: 12px;
    grid-template-columns: repeat(auto-fill, minmax(min(100%, 22rem), 1fr));
    margin-block: 12px;
  }
  article.panel {
    margin: 0;
  }
  article p:first-child {
    margin-top: 0;
  }
  .note {
    padding: 6px 10px;
    background: var(--accent-wash);
    color: rgb(var(--v-theme-on-surface));
  }
  a {
    display: flex;
    align-items: center;
    min-height: 44px;
    color: rgb(var(--v-theme-primary-darken-1));
    text-underline-offset: 3px;
  }
  h3 a {
    display: block;
    padding-block: 8px;
  }
  .task {
    border-block-start: var(--panel-line);
    gap: 8px;
    padding-block: 8px;
    font-size: 0.9375rem;
  }
  .task strong {
    flex: none;
    font-size: 0.875rem;
  }
  .task span {
    flex: 1;
  }
}
</style>
