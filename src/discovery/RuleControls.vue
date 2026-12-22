<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { copyText } from '../utils/share'
import { feedModes, type FeedResult } from './campus'
import { describe, makeRule, publicSearch, weekday, weekdays } from './rules'

const props = defineProps<{
  result: FeedResult
  blocked: string[]
  owner: string | null
  sourceName?: string
}>()
const { searches, saveSearch, syncEnabled, error } = useCampusPreferences()
const panel = ref<'save' | 'share' | ''>('')
const message = ref('')
const day = computed(() => props.result.filters.date)
const preview = computed(() => {
  const { mode, filters, submitted, literal } = props.result
  return publicSearch(mode, filters, submitted.exact, props.blocked, literal)
})
watch(
  () => props.result,
  () => {
    panel.value = ''
    message.value = ''
  },
)
function open(key: 'save' | 'share') {
  panel.value = panel.value === key ? '' : key
  message.value = ''
}
function save(weekly: boolean) {
  const { mode, filters, submitted, literal } = props.result
  const rule = makeRule(mode, filters, submitted.exact, weekly, literal)
  const repeated = searches.value.find(
    (item) =>
      item.weekday === rule.weekday &&
      Object.keys(item.query).length === Object.keys(rule.query).length &&
      Object.entries(rule.query).every(([key, value]) => item.query[key] === value),
  )
  if (repeated) {
    message.value = '已保存相同搜索。'
    return
  }
  saveSearch(rule)
  message.value = error.value ? '' : `已保存：${rule.label}`
}
async function copy() {
  const href = preview.value.href
  const success = await copyText(href)
  if (panel.value === 'share' && preview.value.href === href) {
    message.value = success ? '已复制公开搜索链接。' : '无法访问剪贴板，请手动复制上方链接。'
  }
}
</script>

<template>
  <div class="rule-tools" role="group" aria-label="搜索结果工具">
    <v-btn
      class="px-2"
      :variant="panel === 'save' ? 'tonal' : 'text'"
      prepend-icon="$contentSaveOutline"
      :disabled="!owner"
      :aria-expanded="panel === 'save'"
      :aria-controls="panel === 'save' ? 'rule-panel' : undefined"
      @click="open('save')"
      >保存搜索</v-btn
    >
    <v-btn
      class="px-2"
      :variant="panel === 'share' ? 'tonal' : 'text'"
      prepend-icon="$shareVariant"
      :aria-expanded="panel === 'share'"
      :aria-controls="panel === 'share' ? 'rule-panel' : undefined"
      @click="open('share')"
      >分享搜索</v-btn
    >
    <slot />
  </div>
  <section v-if="panel" id="rule-panel" class="rule-panel" aria-labelledby="rule-title">
    <h3 id="rule-title">
      {{ panel === 'save' ? '保存当前条件' : '预览公开范围' }} · {{ feedModes[result.mode] }}
    </h3>
    <p>
      {{
        describe(panel === 'save' ? result.filters : preview.query, sourceName)
          .map((item) => item.label)
          .join(' · ') || '全校公开信息'
      }}{{ result.literal ? ' · 整句匹配' : result.submitted.exact ? ' · 只看原词' : '' }}
    </p>
    <template v-if="panel === 'save'">
      <p class="note">
        {{ syncEnabled ? '已开启账号偏好同步' : '保存在本设备' }}。打开时按最新关注、星标和屏蔽设置查询。
      </p>
      <p v-if="day" class="mt-2">
        只查这一天，还是每次打开都查最近的周{{ weekdays[weekday(day)] }}？
      </p>
      <div class="d-flex flex-wrap ga-2 mt-2">
        <v-btn color="primary-darken-1" variant="flat" @click="save(false)">{{
          day ? '仅这一天' : '确认保存'
        }}</v-btn>
        <v-btn v-if="day" variant="outlined" @click="save(true)"
          >每周{{ weekdays[weekday(day)] }}</v-btn
        >
        <v-btn to="/user/feeds" variant="text">查看订阅方式</v-btn>
      </div>
    </template>
    <template v-else>
      <p class="note">
        链接不含身份、关注、星标、已读和屏蔽词；复制前请核对关键词。
      </p>
      <v-textarea
        :model-value="preview.href"
        label="公开搜索链接"
        rows="2"
        auto-grow
        max-rows="5"
        variant="outlined"
        readonly
        class="mt-2"
        hide-details
      />
      <v-btn variant="tonal" color="primary-darken-1" class="mt-2" @click="copy"
        >复制公开链接</v-btn
      >
    </template>
    <p role="status" class="text-primary-darken-1">{{ message }}</p>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .rule-tools {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 4px;
    color: var(--muted-ink);
  }
  .rule-tools [aria-expanded='true'] {
    color: rgb(var(--v-theme-primary-darken-1));
    font-weight: 600;
  }
  .rule-panel {
    flex: 1 1 100%;
    min-width: 0;
    margin-block: 6px;
    padding: clamp(14px, 2vw, 22px);
    background: rgb(var(--v-theme-surface));
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    line-height: 1.65;
    font-size: 0.9375rem;
  }
  .rule-panel h3 {
    font-size: 1rem;
    margin-block-end: 4px;
  }
  .rule-panel .note {
    color: var(--muted-ink);
    font-size: 0.875rem;
    margin-block: 8px;
  }
  .rule-panel [role='status']:not(:empty) {
    margin-block-start: 10px;
  }
}
</style>
