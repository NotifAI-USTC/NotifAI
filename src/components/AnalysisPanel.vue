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
  <v-card class="mb-4 ai-card" flat border rounded="lg">
    <v-card-title class="d-flex align-center ga-3 text-wrap text-title-medium py-4">
      <v-avatar icon="$robot" size="36" color="primary" variant="tonal" />
      <span>{{ status }}</span>
    </v-card-title>
    <v-card-text>
      <p v-if="notice.aiSummary" class="summary-text text-body-large mb-3">
        {{ notice.aiSummary }}
      </p>
      <v-list
        v-if="deadlines.length || notice.deadline"
        density="compact"
        rounded="lg"
        class="mb-3"
        bg-color="background"
        aria-label="截止事项"
      >
        <v-list-item
          v-for="line in deadlines"
          :key="line.key"
          prepend-icon="$calendarClock"
          class="text-error"
        >
          <v-list-item-title class="text-wrap text-body-medium font-weight-bold"
            >截止 · {{ line.text }}</v-list-item-title
          >
        </v-list-item>
        <v-list-item
          v-if="!deadlines.length"
          prepend-icon="$calendarClock"
          class="text-error font-weight-bold"
          >截止日期：{{ notice.deadline }}</v-list-item
        >
      </v-list>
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
      <v-expansion-panels
        v-if="evidence.length || notice.attachmentAnalysis?.length"
        class="mt-4"
        variant="accordion"
        flat
        multiple
      >
        <v-expansion-panel v-if="evidence.length" bg-color="background">
          <v-expansion-panel-title>原文依据（{{ evidence.length }}）</v-expansion-panel-title>
          <v-expansion-panel-text>
            <div v-for="text in evidence" :key="text" class="mt-2">
              <blockquote>{{ text }}</blockquote>
              <v-btn
                color="primary"
                prepend-icon="$magnify"
                variant="text"
                @click="emit('locate', text)"
                >定位原文</v-btn
              >
            </div>
          </v-expansion-panel-text>
        </v-expansion-panel>
        <v-expansion-panel v-if="notice.attachmentAnalysis?.length" bg-color="background">
          <v-expansion-panel-title>附件日期线索（需核对）</v-expansion-panel-title>
          <v-expansion-panel-text>
            <p v-for="line in notice.attachmentAnalysis" :key="line">{{ line }}</p>
          </v-expansion-panel-text>
        </v-expansion-panel>
      </v-expansion-panels>
    </v-card-text>
  </v-card>
</template>
