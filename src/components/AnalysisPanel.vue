<script setup lang="ts">
import { computed } from 'vue'
import type { NoticeItem } from '../types/notice'
import { deadlinePoints, deadlineText, isDeadlineTime } from '../utils/deadlines'
import { parseLocalDate } from '../utils/date'

const props = defineProps<{ notice: NoticeItem; hasSchedule?: boolean }>()
const emit = defineEmits<{ locate: [text: string] }>()
const emptySummary = computed(() => {
  switch (props.notice.analysisStatus) {
    case 'pending':
      return '等待分析'
    case 'failed':
      return '分析暂时失败'
    case 'unavailable':
      return '暂时无法分析'
    default:
      return '暂无 AI 分析结果'
  }
})
const details = computed(() => props.notice.analysisDetails)
const fields = computed(() =>
  [
    ['需要做什么', 'actions'],
    ['申请资格', 'requirements'],
    ['材料清单', 'materials'],
    ['可获支持', 'benefits'],
  ]
    .map(([label, key]) => ({ label, key, items: strings(details.value?.[key!]) }))
    .filter((group) => group.items.length),
)
function strings(value: unknown) {
  return Array.isArray(value)
    ? value
        .filter((s): s is string => typeof s === 'string' && s.length > 0 && s.length <= 320)
        .slice(0, 20)
    : []
}
function events(value: unknown) {
  if (!Array.isArray(value)) return []
  return value.slice(0, 20).flatMap((row) => {
    if (
      !row ||
      typeof row !== 'object' ||
      typeof row.label !== 'string' ||
      typeof row.date !== 'string' ||
      !parseLocalDate(row.date)
    )
      return []
    const time = isDeadlineTime(row.time) ? row.time : ''
    const audience = typeof row.audience === 'string' ? row.audience : ''
    return [
      [row.label, row.date, time && time + '（北京时间）', audience].filter(Boolean).join(' · '),
    ]
  })
}
const deadlines = computed(() =>
  props.notice.deadlineOccurrences?.length
    ? deadlinePoints(props.notice).map((point) => ({
        key: point.occurrenceId ?? point.date,
        text: deadlineText(point),
      }))
    : events(props.notice.deadlineOccurrences ? undefined : details.value?.deadlines).map(
        (text) => ({ key: text, text }),
      ),
)
const schedule = computed(() => events(details.value?.eventTimes))
const evidence = computed(() =>
  strings(details.value?.evidence).filter((text) => props.notice.cleanContent.includes(text)),
)
</script>

<template>
  <section class="ai-card">
    <header class="summary-heading">
      <v-icon icon="$robot" size="22" />
      <h2>AI 摘要</h2>
    </header>
    <p v-if="notice.aiSummary" class="summary-text">{{ notice.aiSummary }}</p>
    <p v-else class="summary-status" role="status">{{ emptySummary }}</p>

    <template v-if="!hasSchedule">
      <ul v-if="deadlines.length || notice.deadline" class="deadlines" aria-label="截止事项">
        <li v-for="line in deadlines" :key="line.key">
          <v-icon icon="$calendarClock" size="18" />
          <span>
            <strong :class="{ 'text-warning': !notice.deadlineOccurrences?.length }">{{
              notice.deadlineOccurrences?.length ? '截止' : '旧版日期，待核对'
            }}</strong>
            · {{ line.text }}
          </span>
        </li>
        <li v-if="notice.deadline && !deadlines.length">
          <v-icon icon="$clockAlertOutline" size="18" />
          <span
            ><strong class="text-warning">旧版日期，待核对：</strong
            >{{ notice.deadline }}。未启用自动提醒。</span
          >
        </li>
      </ul>
      <p v-else-if="notice.analysisStatus === 'completed'" class="summary-status">
        暂无已确认的截止日期。
      </p>
      <p v-for="line in schedule" :key="line" class="mt-2">活动（旧版日期，待核对） · {{ line }}</p>
    </template>

    <dl v-if="notice.targetAudience || (notice.coreAction && notice.coreAction !== '无')">
      <div v-if="notice.targetAudience">
        <dt>面向对象</dt>
        <dd>{{ notice.targetAudience }}</dd>
      </div>
      <div v-if="notice.coreAction && notice.coreAction !== '无'">
        <dt>核心行动/地点</dt>
        <dd>{{ notice.coreAction }}</dd>
      </div>
    </dl>

    <details
      v-for="group in fields"
      :key="group.key"
      :open="!hasSchedule && group.key === 'actions'"
    >
      <summary>{{ group.label }}（{{ group.items.length }}）</summary>
      <ul class="points">
        <li v-for="item in group.items" :key="item">{{ item }}</li>
      </ul>
    </details>
    <details v-if="evidence.length">
      <summary>原文依据（{{ evidence.length }}）</summary>
      <div v-for="text in evidence" :key="text" class="quotation">
        <blockquote :cite="notice.originUrl || undefined">{{ text }}</blockquote>
        <v-btn
          color="primary"
          prepend-icon="$magnify"
          variant="text"
          min-height="44"
          @click="emit('locate', text)"
          >定位原文</v-btn
        >
      </div>
    </details>
    <details v-if="notice.attachmentAnalysis?.length">
      <summary>附件日期线索（需核对）</summary>
      <ul class="points">
        <li v-for="line in notice.attachmentAnalysis" :key="line">{{ line }}</li>
      </ul>
    </details>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .ai-card {
    padding: var(--reader-gap);
    border-radius: inherit;
    background: linear-gradient(var(--accent-wash), transparent 12rem);
    font-size: 0.9375rem;
    line-height: 1.7;
    overflow-wrap: anywhere;
    font-variant-numeric: tabular-nums;
  }
  .summary-heading {
    display: flex;
    align-items: center;
    gap: 8px;
    color: rgb(var(--v-theme-primary));
  }
  .summary-heading h2 {
    font-size: 1.125rem;
    line-height: 1.4;
  }
  .summary-text {
    margin-block-start: 10px;
    font-size: 1rem;
    font-weight: 500;
    line-height: 1.8;
  }
  .summary-status {
    margin-block-start: 8px;
    color: var(--muted-ink);
  }
  .deadlines,
  dl {
    display: grid;
    margin-block-start: 14px;
    gap: 8px;
  }
  .deadlines li {
    display: flex;
    align-items: baseline;
    gap: 8px;
  }
  .deadlines .v-icon {
    color: rgb(var(--v-theme-primary));
    align-self: start;
    margin-block-start: 4px;
  }
  dl > div {
    display: grid;
    grid-template-columns: 6.25em minmax(0, 1fr);
    gap: 8px;
  }
  dt {
    color: var(--muted-ink);
  }
  details {
    border-block-start: var(--panel-line);
  }
  details:first-of-type {
    margin-block-start: 16px;
  }
  details:last-child {
    margin-block-end: -8px;
  }
  summary {
    cursor: pointer;
    min-block-size: 44px;
    padding-block: 10px;
    font-weight: 650;
  }
  summary::marker,
  summary:hover,
  summary:focus-visible {
    color: rgb(var(--v-theme-primary));
  }
  .points {
    padding-inline-start: 1.25em;
    padding-block-end: 12px;
  }
  .points li + li {
    margin-block-start: 6px;
  }
  .quotation {
    display: grid;
    justify-items: end;
    margin-block: 4px 8px;
  }
  blockquote {
    inline-size: 100%;
    padding-inline-start: 12px;
    border-inline-start: 3px solid rgb(var(--v-theme-primary));
  }
}
</style>
