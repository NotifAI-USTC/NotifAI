<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue'
import {
  NOTICE_CATEGORY_DEFINITIONS,
  getNoticeCategoryName,
  getNoticeContentTypeName,
} from '../types/notice'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { useSaved } from '../discovery/saved'
import { usePrivateCalendar } from '../discovery/usePrivateCalendar'
import {
  kinds,
  scopes,
  publicLinks,
  publicPreview,
  type FeedOptions,
  type Scope,
} from '../discovery/feeds'
import { useCampusPreferences, type SavedRule } from '../composables/useCampusPreferences'
import { useUserSettingsStore } from '../stores/userSettings'
import { describe as describeRule, publicSearch } from '../discovery/rules'
import { features } from '../schedule/features'
import EventSubscriptions from './EventSubscriptions.vue'
import { displayTime } from '../discovery/sources'
import type { Search } from '../discovery/api'

const props = defineProps<{ sourceId?: string; session?: unknown }>()
const showEvents = features.calendar && features.events
const { searches, removeSearch, error: searchError, syncEnabled } = useCampusPreferences()
const settings = useUserSettingsStore()
const { sourceItems } = useSourceCatalog()
const { owner, saved, update, message: localMessage, refresh } = useSaved()
const { feeds, error, pending, message, issued, manual, copy, forget, run, reload } =
  usePrivateCalendar(owner)
const options = reactive<FeedOptions>({
  source: '',
  category: '',
  keyword: '',
  kind: 'all',
  days: 30,
})
const scope = ref<Scope>('starred')
const confirmId = ref('')
function refreshList() {
  confirmId.value = ''
  void reload()
}
function revoke(id: string) {
  confirmId.value = ''
  void run({ type: 'revoke', id })
}
const note = ref('')
const copied = ref('')
const sourceOptions = computed(() => [{ id: '', name: '全部来源' }, ...sourceItems.value])
const categories = [{ key: '', name: '全部分类' }, ...NOTICE_CATEGORY_DEFINITIONS]
const links = computed(() => {
  try {
    return { urls: publicLinks(options), preview: publicPreview(options) }
  } catch {
    return null
  }
})
watch(
  [owner, () => props.sourceId, () => props.session],
  () => {
    Object.assign(options, {
      source: props.sourceId ?? '',
      category: '',
      keyword: '',
      kind: 'all',
      days: 30,
    })
    scope.value = 'starred'
    forget()
    note.value = confirmId.value = copied.value = ''
  },
  { immediate: true, flush: 'sync' },
)
watch(
  options,
  () => {
    copied.value = ''
  },
  { flush: 'sync' },
)

function sourceName(id: string) {
  return sourceItems.value.find((row) => row.id === id)?.name ?? id
}
function describe(search: Search) {
  return [
    sourceName(search.sourceId),
    search.category && getNoticeCategoryName(search.category),
    search.contentType && getNoticeContentTypeName(search.contentType),
    search.audience,
    search.openOnly && '未截止',
    (search.dateFrom || search.dateTo) &&
      '发布 ' + (search.dateFrom || '不限') + ' 至 ' + (search.dateTo || '不限'),
    (search.deadlineFrom || search.deadlineTo) &&
      '截止 ' + (search.deadlineFrom || '不限') + ' 至 ' + (search.deadlineTo || '不限'),
    '最多 ' + search.limit + ' 条',
  ]
    .filter(Boolean)
    .join(' · ')
}
function apply(search: Search) {
  const { query } = publicSearch(
    'notices',
    { keyword: search.q, audience: search.audience },
    false,
    settings.blacklistKeywords,
  )
  Object.assign(options, {
    keyword: query.keyword ?? '',
    source: search.sourceId,
    category: search.category,
  })
  note.value = '仅带入来源、分类和字面关键词，不含智能检索、对象、文体及日期条件。'
}
function applyRule(rule: SavedRule) {
  const { query } = publicSearch('notices', rule.query, false, settings.blacklistKeywords)
  Object.assign(options, {
    keyword: query.keyword ?? '',
    source: query.sourceId ?? '',
    category: '',
  })
  note.value =
    '仅带入可公开的字面关键词和来源。对象、屏蔽词、活动分类及时间条件不会同步，请核对下方公开范围。'
}
async function copyPublic(url: string) {
  const current = links.value
  try {
    await navigator.clipboard.writeText(url)
    if (current === links.value) copied.value = '已复制公开链接。'
  } catch {
    if (current === links.value) copied.value = '复制失败，请长按或右键复制对应链接。'
  }
}
</script>
<template>
  <EventSubscriptions v-if="showEvents && session !== undefined" :session="session" />
  <p v-else-if="session !== undefined" role="alert" class="mb-3">
    活动日程订阅暂不可用，以下通知订阅不包含开场时间。
  </p>
  <v-card class="mb-4 feeds">
    <v-card-title tag="h2">已保存的搜索</v-card-title>
    <v-divider />
    <v-card-text>
      <p>
        {{ owner === 'guest' ? '访客' : '当前账号' }}的搜索在打开时重新检索，不在后台推送。{{
          syncEnabled ? '已启用发现偏好同步，旧版搜索仍仅保存在本机。' : '搜索条件仅保存在本机。'
        }}
      </p>
      <v-btn class="my-2" variant="tonal" color="primary" to="/discover">前往校园发现</v-btn>
      <p v-if="!owner">账号状态未确认，暂不显示本机订阅。</p>
      <p v-else-if="!saved.length && !searches.length && !localMessage">暂无保存的搜索。</p>
      <p v-if="searchError" role="alert">{{ searchError }}</p>
      <div v-for="rule in searches" :key="rule.id" class="py-2">
        <RouterLink
          :to="{ path: '/discover', query: { rule: rule.id } }"
          class="text-title-medium text-primary-darken-1"
          >{{ rule.label }}</RouterLink
        >
        <p v-if="rule.weekday">每周{{ '一二三四五六日'[rule.weekday - 1] }} · 打开时更新</p>
        <p>
          {{
            describeRule(rule.query)
              .map((row) => row.label)
              .join(' · ')
          }}
        </p>
        <v-btn
          v-if="rule.query.keyword || rule.query.sourceId"
          variant="text"
          @click="applyRule(rule)"
          >带入订阅链接</v-btn
        >
        <v-btn variant="text" :aria-label="'移除订阅 ' + rule.label" @click="removeSearch(rule.id)"
          >移除</v-btn
        >
      </div>
      <div v-for="item in saved" :key="item.id" class="py-2">
        <RouterLink
          :to="{ path: '/discover', query: { saved: item.id } }"
          class="text-title-medium text-primary-darken-1"
          >{{ item.search.q }}</RouterLink
        >
        <p>{{ describe(item.search) }}</p>
        <v-btn variant="text" @click="apply(item.search)">带入订阅链接</v-btn>
        <v-btn variant="text" :aria-label="'移除订阅 ' + item.search.q" @click="update(item.id)"
          >移除</v-btn
        >
      </div>
      <div v-if="localMessage" role="status">
        {{ localMessage }} <v-btn variant="text" @click="refresh">重新读取</v-btn>
      </div>

      <v-divider class="my-4" />
      <h3 class="text-title-medium mb-2">公开订阅链接</h3>
      <p>
        任何人可读取链接里的筛选词，请勿填写个人信息。Atom 提供最新通知，ICS
        提供发布或截止日期，不代表实际开场。订阅刷新频率由客户端决定；直接下载的文件不会自动更新。
      </p>
      <p v-if="note" class="mt-2" role="status">{{ note }}</p>
      <div class="fields my-4">
        <v-select
          v-model="options.source"
          :items="sourceOptions"
          item-title="name"
          item-value="id"
          label="来源"
          hide-details
        />
        <v-select
          v-model="options.category"
          :items="categories"
          item-title="name"
          item-value="key"
          label="分类"
          hide-details
        />
        <v-text-field
          v-model="options.keyword"
          label="关键词（最多 128 字）"
          maxlength="128"
          hide-details
        />
        <v-select
          v-model="options.kind"
          :items="Object.entries(kinds).map(([value, title]) => ({ value, title }))"
          label="日历内容"
          hide-details
        />
        <v-text-field
          v-model.number="options.days"
          type="number"
          min="1"
          max="90"
          label="日历前后各几天（1–90）"
          hide-details
        />
      </div>
      <p v-if="!links" role="alert">请检查服务地址、来源、关键词长度和日历天数。</p>
      <div v-else class="d-flex flex-wrap align-center ga-3">
        <div class="rounded-lg border pa-3 w-100">
          <strong>公开范围预览</strong>
          <p>
            {{ links.preview.source ? sourceName(links.preview.source) : '全部来源' }} ·
            {{
              links.preview.category ? getNoticeCategoryName(links.preview.category) : '全部分类'
            }}
            · {{ links.preview.keyword ? `关键词「${links.preview.keyword}」` : '不限关键词' }}
          </p>
          <p>仅 ICS：{{ links.preview.calendar }}</p>
          <p>不附带账号身份、屏蔽词、个人安排或备注。</p>
        </div>
        <template v-for="(url, format) in links.urls" :key="format">
          <a :href="url" target="_blank" rel="noopener noreferrer" class="text-primary-darken-1">{{
            format === 'atom' ? 'Atom 订阅' : 'ICS 日历'
          }}</a>
          <v-btn variant="tonal" prepend-icon="$contentCopy" @click="copyPublic(url)"
            >复制 {{ format === 'atom' ? 'Atom' : 'ICS' }}</v-btn
          >
        </template>
      </div>
      <p role="status">{{ copied }}</p>

      <v-divider class="my-4" />
      <h3 class="text-title-medium">私有日历</h3>
      <p v-if="!owner || owner === 'guest'">登录后可创建或撤销私有日历。</p>
      <template v-else>
        <p class="my-2">
          叠加上方日历筛选，只读取已同步的数据。持有链接的人在到期或撤销前都能读取，请勿公开分享。
        </p>
        <v-select
          v-model="scope"
          label="私有范围"
          :items="Object.entries(scopes).map(([value, title]) => ({ value, title }))"
          hide-details
        />
        <div class="d-flex ga-2 flex-wrap my-3">
          <v-btn
            color="primary"
            :disabled="pending || !links || !!issued || !feeds || !!error"
            @click="run({ type: 'create', scope, options })"
            >创建私有日历</v-btn
          >
          <v-btn variant="text" :disabled="pending" @click="refreshList">刷新列表</v-btn>
        </div>
        <p v-if="error" role="alert" class="text-error">{{ error }}</p>
        <p role="status">{{ pending ? '正在处理…' : message }}</p>
        <div v-if="issued" class="border rounded-lg pa-3 mb-3">
          <p role="status">创建成功。链接仅本次可复制，离开或关闭后无法找回。</p>
          <label v-if="manual"
            >无法自动复制，请手动复制后关闭
            <textarea
              readonly
              autocomplete="off"
              spellcheck="false"
              :value="manual"
              aria-label="私密日历链接"
            />
          </label>
          <v-btn variant="tonal" :disabled="pending" @click="copy">复制私密链接</v-btn>
          <v-btn variant="text" @click="forget">关闭并清除</v-btn>
        </div>
        <p v-if="feeds && !feeds.length && !error">暂无有效私有日历。</p>
        <article v-for="feed in feeds" :key="feed.id" class="mb-3">
          <strong
            >{{ scopes[feed.scope] }} · {{ kinds[feed.kind] }} · 前后各 {{ feed.days }} 天</strong
          >
          <p>
            {{
              [
                sourceName(feed.source),
                feed.category && getNoticeCategoryName(feed.category),
                feed.keyword,
              ]
                .filter(Boolean)
                .join(' · ')
            }}
          </p>
          <p>创建于 {{ displayTime(feed.createdAt) }} · 到期 {{ displayTime(feed.expiresAt) }}</p>
          <template v-if="confirmId === feed.id">
            <p>撤销会使此链接永久失效，无法删除已下载的内容。请另行移除客户端中的旧副本。</p>
            <v-btn color="error" :disabled="pending" @click="revoke(feed.id)">确认撤销</v-btn>
            <v-btn variant="text" @click="confirmId = ''">取消</v-btn>
          </template>
          <v-btn
            v-else
            variant="text"
            color="error"
            :disabled="pending"
            @click="confirmId = feed.id"
            >撤销</v-btn
          >
        </article>
      </template>
    </v-card-text>
  </v-card>
  <EventSubscriptions v-if="showEvents && session === undefined" />
</template>
<style scoped>
.feeds {
  overflow-wrap: anywhere;
}
.fields {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 210px), 1fr));
  gap: 16px;
}
.fields :deep(.v-field-label) {
  color: rgb(var(--v-theme-on-surface));
  opacity: 0.8;
}
.fields > * {
  min-width: 0;
}
textarea {
  display: block;
  width: 100%;
  padding: 8px;
  border: 1px solid currentColor;
  min-height: 6rem;
}
</style>
