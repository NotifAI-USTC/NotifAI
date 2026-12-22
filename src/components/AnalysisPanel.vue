<script setup lang="ts">
import { computed } from 'vue'
import type { NoticeItem } from '../types/notice'
import type { Session } from '../schedule/api'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { verificationLabels } from './detailSchedule'
import NoticeMaterials from './NoticeMaterials.vue'
import { deadlinePoints, deadlineText, isDeadlineTime } from '../utils/deadlines'
import { parseLocalDate } from '../utils/date'

const props = defineProps<{
  notice: NoticeItem
  hasSchedule?: boolean
  sessions: Session[]
  selectedAction: string
  articleText: string
  fresh: boolean
}>()
const { role } = useCampusPreferences()
const identity = computed(() => (role.value && role.value !== '暂不设置' ? role.value : ''))
const eligibility = computed(() => {
  const requirements = strings(details.value?.requirements)
  const conditions = [props.notice.targetAudience, ...requirements]
  for (const session of props.sessions) {
    if (session.status !== 'active') continue
    conditions.push(session.audience)
    for (const action of session.actions)
      if (action.status === 'active') conditions.push(action.audience)
  }
  if (
    !requirements.length &&
    !conditions.some((item) => /本科生|研究生|新生|博士生|硕士生/.test(item))
  )
    return ''
  if (!identity.value) return '未设置身份偏好，请按通知所列条件自行核对。'
  const result = conditions.some((value) => value.includes(identity.value))
    ? '对象或条件中提到了这一称呼'
    : '对象和条件中未直接提到这一称呼'
  return `身份偏好为${identity.value}。${result}，不能据此判断资格。年级、专业等条件请自行核对。`
})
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
const evidence = computed(() => {
  const quotes = strings(details.value?.evidence)
  if (!quotes.length) return []
  const body = props.articleText.replace(/\s/g, '')
  return quotes.filter((text) => {
    const quote = text.replace(/\[([^\]]+)\]\([^)]+\)/g, '$1').replace(/[\s*_`#|]/g, '')
    return !!quote && body.includes(quote)
  })
})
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
              notice.deadlineOccurrences?.length ? '截止' : verificationLabels.legacy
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

    <p v-if="eligibility" class="summary-status">{{ eligibility }}</p>
    <p v-if="notice.analysisStatus === 'needs_review'" class="summary-status">
      AI 提取结果待核对，请以原文为准。
    </p>
    <details
      v-for="group in fields"
      :key="group.key"
      :open="!hasSchedule && group.key === 'actions'"
    >
      <summary>{{ group.label }}（{{ group.items.length }}）</summary>
      <ul class="points">
        <li v-for="item in group.items" :key="item">
          {{ item }}
          <template v-if="group.key === 'requirements'">
            <v-btn
              v-if="articleText.includes(item)"
              variant="text"
              color="primary"
              min-height="44"
              :aria-label="`核对资格原句：${item}`"
              @click="emit('locate', item)"
              >核对资格原句</v-btn
            >
            <span v-else class="summary-status"> · 未匹配到原句，请自行核对</span>
          </template>
        </li>
      </ul>
    </details>
    <NoticeMaterials
      :notice="notice"
      :article-text="articleText"
      :sessions="sessions"
      :selected-action="selectedAction"
      :fresh="fresh"
      @locate="emit('locate', $event)"
    />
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
