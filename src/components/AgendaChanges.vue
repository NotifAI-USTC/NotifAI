<script setup lang="ts">
import { computed } from 'vue'
import {
  adoptDates,
  appendMaterials,
  canAdoptDates,
  dateSummary,
  hasDateChange,
  missingMaterials,
  sameDates,
  type AgendaTask,
  type Milestone,
} from '../utils/agenda'
import { verificationLabels } from './detailSchedule'

const props = defineProps<{ task: AgendaTask; editing?: boolean; disabled?: boolean }>()
const emit = defineEmits<{ change: [patch: Partial<AgendaTask>] }>()
const rows = computed(() => {
  const task = props.task
  const next = task.cancelled ? [] : (task.proposed ?? [])
  const rows: { before?: Milestone; after?: Milestone }[] = []
  // An insertion or reorder must not make two unrelated phases look like a reschedule.
  const remaining = new Set(next)
  for (const before of task.deadlines) {
    const after = next.find(
      (item) =>
        remaining.has(item) &&
        (before.occurrenceId
          ? item.occurrenceId === before.occurrenceId
          : !item.occurrenceId && item.label === before.label && item.audience === before.audience),
    )
    if (after) remaining.delete(after)
    if (!after || !sameDates([before], [after])) rows.push({ before, after })
  }
  for (const after of remaining) rows.push({ after })
  return rows
})
const materialChange = computed(() => {
  const task = props.task
  if (!task.materialProposal) return null
  const base = task.materialBase ?? []
  const added = missingMaterials(task.materialProposal, base)
  return {
    added,
    removed: missingMaterials(base, task.materialProposal),
    merged: appendMaterials(task, added),
  }
})
function resolveMaterials(append: boolean) {
  const change = materialChange.value
  if (!change || (append && (!change.merged || props.task.cancelled))) return
  emit('change', {
    ...(append && change.merged ? { materials: change.merged } : {}),
    materialBase: props.task.materialProposal,
    materialProposal: undefined,
    reviewLater: undefined,
  })
}
</script>

<template>
  <div class="review">
    <template v-if="hasDateChange(task) && (editing || !task.keptDates)">
      <p v-if="task.cancelled">
        <strong>{{ task.changeReason }} · 提醒已停止</strong>
      </p>
      <p v-else-if="task.keptDates">已保留原安排供参考。可重新核对并采用新日期。</p>
      <p v-else><strong>安排有变 · 北京时间</strong></p>
      <div v-for="({ before, after }, index) in rows" :key="index" class="comparison">
        <div v-if="before">
          <p>原日期：{{ dateSummary([before]) }}</p>
          <p class="meta">
            {{ verificationLabels[before.verification ?? 'legacy']
            }}{{ before.capacityLimited ? ' · 额满即止' : '' }}
          </p>
          <details v-if="before.evidence || before.reason">
            <summary>原安排依据</summary>
            <p>{{ before.evidence }} {{ before.reason }}</p>
          </details>
        </div>
        <div v-if="after">
          <strong>新日期：{{ dateSummary([after]) }}</strong>
          <p class="meta">
            {{ verificationLabels[after.verification ?? 'legacy']
            }}{{ after.time ? '' : ' · 具体时刻未注明'
            }}{{ after.capacityLimited ? ' · 额满即止' : '' }}
          </p>
          <p v-if="after.evidence">最新依据：{{ after.evidence }}</p>
          <p v-if="after.reason">{{ after.reason }}</p>
        </div>
        <p v-else-if="!task.cancelled">新安排未列出此阶段。</p>
      </div>
      <p v-if="task.cancelled && task.proposed?.[0]?.evidence">
        最新依据：{{ task.proposed[0].evidence }}
      </p>
      <p v-else-if="!task.cancelled" class="meta">
        保留原安排仅供参考，旧时间不会触发自动提醒。自动提醒仅跟随核实后的新时间。
      </p>
      <div class="d-flex flex-wrap ga-2">
        <v-btn
          v-if="canAdoptDates(task)"
          type="button"
          color="primary"
          variant="flat"
          :disabled="disabled"
          @click="emit('change', adoptDates(task))"
          >{{ editing ? '采用新日期' : '采用新安排' }}</v-btn
        >
        <v-btn
          v-if="!task.keptDates"
          type="button"
          color="primary"
          variant="tonal"
          :disabled="disabled"
          @click="emit('change', { keptDates: true, reviewLater: undefined })"
          >{{ task.cancelled ? '已知晓，保留记录' : '保留原安排' }}</v-btn
        >
      </div>
    </template>
    <div v-if="materialChange" class="materials">
      <strong>材料有变</strong>
      <p v-if="materialChange.added.length">新版新增 · {{ materialChange.added.join('、') }}</p>
      <p v-if="materialChange.removed.length">
        新版未列出 · {{ materialChange.removed.join('、') }}
      </p>
      <p class="meta">请在通知详情中逐项核对原文。已有材料和勾选进度都会保留。</p>
      <p v-if="!materialChange.merged">清单将超过 100 份，请在通知详情中选择部分材料。</p>
      <div class="d-flex flex-wrap ga-2">
        <v-btn
          v-if="
            !task.cancelled &&
            materialChange.merged &&
            materialChange.merged.length > task.materials.length
          "
          type="button"
          color="primary"
          variant="flat"
          :disabled="disabled"
          @click="resolveMaterials(true)"
          >补充新增材料</v-btn
        >
        <v-btn
          type="button"
          color="primary"
          variant="tonal"
          :disabled="disabled"
          @click="resolveMaterials(false)"
          >保留当前清单</v-btn
        >
      </div>
    </div>
    <p class="meta">
      个人截止、自定提醒和备注已保留。{{ editing ? '修改在保存到本机后生效。' : '' }}
    </p>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .review,
  .materials {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    gap: 8px;
    line-height: 1.65;
    overflow-wrap: anywhere;
  }
  .comparison {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 15rem), 1fr));
    gap: 8px 16px;
    border-inline-start: 3px solid rgb(var(--v-theme-warning));
    padding-inline-start: 12px;
  }
  .meta {
    color: var(--muted-ink);
    font-size: 0.875rem;
  }
  summary {
    cursor: pointer;
    min-height: 44px;
    padding-block: 10px;
    color: rgb(var(--v-theme-primary-darken-1));
  }
}
</style>
