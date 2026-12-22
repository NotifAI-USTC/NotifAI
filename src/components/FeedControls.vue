<script setup lang="ts">
import { mdiViewGridOutline, mdiViewListOutline } from '@mdi/js'
import type { SearchFilters } from './AdvancedSearch.vue'
import { features } from '../schedule/features'
const quickFilterItems = [
  { key: 'starredOnly', label: '星标来源' },
  { key: 'updatedOnly', label: '已更新' },
  { key: 'upcomingOnly', label: '7 天内截止' },
] as const

type FilterKey = (typeof quickFilterItems)[number]['key']
const compact = defineModel<boolean>('compact', { required: true })
defineProps<{
  all: boolean
  filters: SearchFilters | null
  unread: boolean
  active: Record<FilterKey, boolean>
  canClear: boolean
  dialogOpen: boolean
  initial: boolean
  busy: boolean
}>()
const emit = defineEmits<{
  source: [all: boolean]
  unread: []
  filter: [key: FilterKey]
  advanced: []
  clear: []
  refresh: []
}>()
</script>
<template>
  <nav aria-label="信息流范围" class="feed-controls mb-3">
    <v-btn-toggle
      :model-value="all ? 'all' : 'following'"
      variant="flat"
      color="primary"
      rounded="lg"
      border
      divided
      mandatory
      density="comfortable"
      aria-label="来源范围"
      @update:model-value="emit('source', $event === 'all')"
    >
      <v-btn value="following" :aria-pressed="!all">关注</v-btn>
      <v-btn value="all" :aria-pressed="all">全部</v-btn>
    </v-btn-toggle>
    <div class="feed-filters d-flex align-center flex-wrap ga-1" role="group" aria-label="快速筛选">
      <v-btn
        :variant="unread ? 'tonal' : 'text'"
        :prepend-icon="unread ? '$check' : undefined"
        :color="unread ? 'primary' : 'on-surface-variant'"
        :aria-pressed="unread"
        @click="emit('unread')"
        >未读</v-btn
      >
      <template v-for="{ key, label } in quickFilterItems" :key="key">
        <v-btn
          v-if="features.dates || key !== 'upcomingOnly'"
          :variant="active[key] ? 'tonal' : 'text'"
          :prepend-icon="active[key] ? '$check' : undefined"
          :color="active[key] ? 'primary' : 'on-surface-variant'"
          :aria-pressed="active[key]"
          :disabled="key === 'upcomingOnly' && filters?.hasDeadline === 'no'"
          @click="emit('filter', key)"
          >{{ label }}</v-btn
        >
      </template>
      <v-btn
        v-if="canClear"
        prepend-icon="$close"
        variant="text"
        color="primary"
        @click="emit('clear')"
        >清除筛选</v-btn
      >
    </div>
    <div class="feed-tools d-flex align-center flex-wrap">
      <v-btn
        :color="filters || dialogOpen ? 'primary' : 'on-surface'"
        :variant="filters ? 'tonal' : 'text'"
        prepend-icon="$filterVariant"
        aria-haspopup="dialog"
        :aria-expanded="dialogOpen"
        aria-label="打开高级搜索"
        title="高级搜索"
        @click="emit('advanced')"
        >筛选</v-btn
      >
      <v-btn
        variant="text"
        size="44"
        icon
        :aria-label="compact ? '摘要卡片' : '紧凑列表'"
        @click="compact = !compact"
      >
        <v-icon :icon="compact ? mdiViewGridOutline : mdiViewListOutline" size="22" />
        <v-tooltip activator="parent" location="top">{{
          compact ? '摘要卡片' : '紧凑列表'
        }}</v-tooltip>
      </v-btn>
      <v-btn
        icon="$refresh"
        size="44"
        variant="text"
        color="on-surface-variant"
        aria-label="刷新通知"
        title="刷新通知"
        :loading="busy"
        :disabled="initial"
        @click="emit('refresh')"
      />
    </div>
  </nav>
</template>
<style scoped>
@layer notifai-components {
  .feed-controls {
    padding: 7px 10px;
    background: rgb(var(--v-theme-surface));
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    display: grid;
    grid-template-columns: auto minmax(0, 1fr) auto;
    gap: 4px 16px;
    align-items: center;
  }
  .feed-controls :deep(.v-btn:not(.v-btn--icon)) {
    min-width: 44px;
    min-height: 44px;
    height: auto;
    padding-inline: 0.65rem;
    white-space: normal;
  }
  .feed-controls :deep(.v-btn-toggle) {
    height: auto;
    min-height: 46px;
  }
  .feed-controls :deep(.v-btn-toggle .v-btn--active) {
    font-weight: 700;
  }
  @container (max-width: 46rem) {
    .feed-controls {
      grid-template-columns: minmax(0, 1fr) auto;
      column-gap: 0;
      padding: 6px;
    }
    .feed-controls :deep(.v-btn-toggle) {
      justify-self: start;
    }
    .feed-filters {
      grid-column: 1 / -1;
      grid-row: 2;
    }
    .feed-controls :deep(.v-btn:not(.v-btn--icon)) {
      padding-inline: 8px;
    }
  }
  @container (max-width: 20rem) {
    .feed-controls :deep(.v-btn:not(.v-btn--icon)) {
      padding-inline: 4px;
    }
    .feed-controls :deep(.feed-tools .v-btn__prepend) {
      display: none;
    }
    .feed-filters :deep(.v-btn) {
      font-size: 0.8rem;
    }
  }
}
</style>
