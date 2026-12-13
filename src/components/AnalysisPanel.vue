<script setup lang="ts">
import { computed } from 'vue'
import type { NoticeItem } from '../types/notice'
import { deadlinePoints, deadlineText } from '../utils/deadlines'
import { parseLocalDate } from '../utils/date'

const props = defineProps<{ notice: NoticeItem }>()
const emit = defineEmits<{ locate: [text: string] }>()
const statusLabels = {
  pending: '等待分析，请先查看原文',
  failed: '分析暂时失败，请以原文为准',
  unavailable: '暂时无法分析，请核对原文和附件',
  needs_review: '部分提取结果需要核对',
  completed: 'AI 秘书已为您提炼干货',
}
const status = computed(() =>
  props.notice.analysisStatus
    ? statusLabels[props.notice.analysisStatus]
    : props.notice.aiSummary
      ? statusLabels.completed
      : '暂无 AI 分析结果',
)
const details = computed(() => props.notice.analysisDetails)
const fields = computed(() =>
  [
    ['需要做什么', 'actions'],
    ['申请资格', 'requirements'],
    ['材料清单', 'materials'],
    ['可获支持', 'benefits'],
  ]
    .map(([label, key]) => ({ label, items: strings(details.value?.[key!]) }))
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
    const time =
      typeof row.time === 'string' && /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(row.time) ? row.time : ''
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
  <v-card class="mb-4 ai-card" variant="outlined">
    <v-card-title class="d-flex align-center ga-2 text-wrap"
      ><v-icon>$robot</v-icon><span>{{ status }}</span></v-card-title
    >
    <v-card-text>
      <p v-if="notice.aiSummary" class="summary-text text-body-large mb-3">
        {{ notice.aiSummary }}
      </p>
      <template v-if="deadlines.length">
        <p v-for="line in deadlines" :key="line.key" class="text-error font-weight-bold">
          截止 · {{ line.text }}
        </p>
      </template>
      <p v-else-if="notice.deadline" class="text-error font-weight-bold">
        截止日期：{{ notice.deadline }}
      </p>
      <p v-else-if="notice.analysisStatus === 'completed'">
        未在正文中发现明确截止日期，请核对附件。
      </p>
      <p v-for="line in schedule" :key="line">活动 · {{ line }}</p>
      <p v-if="notice.targetAudience">面向对象：{{ notice.targetAudience }}</p>
      <p v-if="notice.coreAction">核心行动/地点：{{ notice.coreAction }}</p>
      <section v-for="group in fields" :key="group.label" class="mt-3">
        <strong>{{ group.label }}</strong>
        <ul class="pl-5">
          <li v-for="item in group.items" :key="item">{{ item }}</li>
        </ul>
      </section>
      <details v-if="evidence.length" class="mt-3">
        <summary>原文依据</summary>
        <div v-for="text in evidence" :key="text" class="mt-2">
          <blockquote>{{ text }}</blockquote>
          <v-btn size="small" variant="text" @click="emit('locate', text)">定位原文</v-btn>
        </div>
      </details>
      <details v-if="notice.attachmentAnalysis?.length" class="mt-3">
        <summary>附件日期线索（需核对）</summary>
        <p v-for="line in notice.attachmentAnalysis" :key="line">{{ line }}</p>
      </details>
    </v-card-text>
  </v-card>
</template>
