<script setup lang="ts">
import { computed } from 'vue'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { dates, labels, type FeedMode, type Filters } from './campus'

const props = defineProps<{ mode: FeedMode; sources: { id: string; name: string }[] }>()
const filters = defineModel<Filters>({ required: true })
const { role } = useCampusPreferences()
const campuses = ['东校区', '西校区', '中校区', '南校区', '北校区', '高新校区']
const eventFields = {
  campus: campuses,
  preferCampus: campuses,
  format: ['线上', '线下', '混合'],
  registration: [
    '尚未开放',
    '报名期内',
    '尚未到截止日',
    '报名已截止',
    '无需报名',
    '长期有效',
    '待核对',
  ],
}
const noticeFields = { channel: ['官网', '公众号', '主办方供稿'], stage: ['申请中', '公示'] }
const toggles = ['followed', 'starred', 'unread'] as const
const clocks = ['after', 'before'] as const
const dateFields = computed(() => (props.mode === 'activities' ? dates.slice(0, 3) : dates))
</script>

<template>
  <h2 class="text-title-small mt-2">来源与对象</h2>
  <div class="fields">
    <v-autocomplete
      label="来源"
      :model-value="filters.sourceId"
      :items="sources"
      item-value="id"
      item-title="name"
      no-data-text="暂无匹配来源"
      clearable
      hide-details
      @update:model-value="filters.sourceId = $event || ''"
    />
    <v-text-field v-model="filters.audience" maxlength="160" label="适用对象" hide-details />
    <v-text-field
      v-if="filters.keyword !== undefined"
      v-model="filters.keyword"
      maxlength="160"
      label="解析后的关键词"
      hide-details
    />
  </div>
  <div class="d-flex flex-wrap align-center ga-2">
    <v-btn
      v-if="role && role !== '暂不设置'"
      type="button"
      variant="tonal"
      @click="filters.audience = role"
      >使用身份：{{ role }}</v-btn
    >
    <v-checkbox
      v-for="key in toggles"
      :key="key"
      v-model="filters[key]"
      true-value="1"
      false-value=""
      :label="labels[key]"
      hide-details
    />
  </div>
  <template v-if="mode !== 'notices'">
    <h2 class="text-title-small mt-2">活动条件</h2>
    <div class="fields">
      <v-select
        v-for="(options, key) in eventFields"
        :key="key"
        :label="labels[key]"
        :model-value="filters[key]"
        :items="options"
        clearable
        hide-details
        @update:model-value="filters[key] = $event || ''"
      />
      <v-text-field v-model="filters.subject" label="学科" maxlength="160" hide-details />
      <v-text-field
        v-for="key in clocks"
        :key="key"
        v-model="filters[key]"
        :label="`开场${labels[key]}`"
        placeholder="HH:mm"
        maxlength="5"
        hide-details
      />
    </div>
  </template>
  <template v-if="mode !== 'activities'">
    <h2 class="text-title-small mt-4">通知条件</h2>
    <div class="fields">
      <v-select
        v-for="(options, key) in noticeFields"
        :key="key"
        :label="labels[key]"
        :model-value="filters[key]"
        :items="options"
        clearable
        hide-details
        @update:model-value="filters[key] = $event || ''"
      />
    </div>
  </template>
  <h2 class="text-title-small mt-4">日期范围</h2>
  <div class="fields">
    <v-text-field
      v-for="key in dateFields"
      :key="key"
      v-model="filters[key]"
      :label="labels[key]"
      type="date"
      hide-details
    />
    <v-text-field
      v-model="filters.year"
      label="历史年份"
      placeholder="YYYY"
      inputmode="numeric"
      maxlength="4"
      hide-details
    />
  </div>
  <div class="d-flex flex-wrap align-center justify-space-between ga-2 my-3">
    <p class="text-body-small text-on-surface-variant">
      日期按北京时间计算，活动看开场、通知看发布。范围含首尾两天。<span v-if="mode !== 'notices'"
        >优先校区不排除其他校区。</span
      >
    </p>
    <v-btn type="submit" color="primary-darken-1" variant="flat">应用筛选</v-btn>
  </div>
</template>

<style scoped>
.fields {
  display: grid;
  margin-block: 12px;
  gap: 12px;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 13rem), 1fr));
}
.fields > * {
  min-width: 0;
}
</style>
