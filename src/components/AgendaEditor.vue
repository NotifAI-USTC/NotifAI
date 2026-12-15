<script setup lang="ts">
import { computed, ref, shallowRef, toRaw, useId, watch } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import { useSnackbar } from '../composables/useSnackbar'
import {
  activeDates,
  automaticReminder,
  dateSummary,
  lateReminder,
  exportTasks,
  localMinute,
  newTask,
  taskTypes,
  type AgendaTask,
} from '../utils/agenda'
import { copyText } from '../utils/share'
import AppBanner from './AppBanner.vue'

const emit = defineEmits<{ saved: [task: AgendaTask] }>()
const agenda = useAgenda()
const snackbar = useSnackbar()
const dialogId = useId()
const open = ref(false)
const original = shallowRef<AgendaTask>()
const draft = ref<AgendaTask>()
const material = ref('')
const feedback = ref('')
const confirmDelete = ref(false)
const canConfirm = computed(() => {
  const task = draft.value
  if (!task || task.cancelled || task.proposed || !task.deadlines.length) return false
  return (
    task.deadlines.some(
      (p) => !p.verification || p.verification === 'legacy' || p.verification === 'inferred',
    ) && task.deadlines.every((p) => p.verification !== 'conflict' && p.verification !== 'unknown')
  )
})
let owner: string | null

function edit(task?: AgendaTask) {
  if (!agenda.ready) return
  owner = agenda.scope
  original.value = task
  draft.value = task ? structuredClone(toRaw(task)) : newTask()
  material.value = ''
  feedback.value = ''
  confirmDelete.value = false
  open.value = true
}
function close() {
  open.value = false
  draft.value = undefined
  original.value = undefined
}
watch(() => agenda.scope, close, { flush: 'sync' })
// A foreground check may finish while the dialog is open. Bring only server-owned fields
// into the draft. A concurrent personal edit in another tab is still rejected on save.
watch(
  () => agenda.snapshot.tasks,
  (tasks) => {
    const saved = original.value
    const form = draft.value
    if (!saved || !form) return
    const current = tasks.find((task) => task.id === saved.id)
    if (!current || current === saved) return
    const personal = (task: AgendaTask) =>
      JSON.stringify([
        task.title,
        task.type,
        task.important,
        task.hidden,
        task.completedAt,
        task.notes,
        task.materials,
        task.personalDate,
        task.snoozedUntil,
        task.remindAt,
        task.autoRemind,
      ])
    if (personal(current) !== personal(saved)) return
    if (current.notifiedAt !== saved.notifiedAt) form.notifiedAt = current.notifiedAt
    if (
      current.version !== saved.version ||
      current.cancelled !== saved.cancelled ||
      JSON.stringify(current.proposed) !== JSON.stringify(saved.proposed)
    ) {
      Object.assign(form, {
        proposed: current.proposed,
        deadlines: current.deadlines,
        version: current.version,
        cancelled: current.cancelled,
        changeReason: current.changeReason,
        location: current.location,
        originUrl: current.originUrl,
        personalConfirm: current.personalConfirm,
      })
    } else if (
      current.personalConfirm !== saved.personalConfirm ||
      JSON.stringify(current.deadlines) !== JSON.stringify(saved.deadlines)
    )
      return
    original.value = current
  },
)
defineExpose({ edit, close })

function addMaterial() {
  if (!draft.value || !material.value.trim() || draft.value.materials.length >= 100) return
  draft.value.materials.push({ text: material.value.trim(), checked: false })
  material.value = ''
}
async function copyMaterials() {
  if (!draft.value) return
  const content = draft.value.materials
    .map((item) => `${item.checked ? '[x]' : '[ ]'} ${item.text}`)
    .join('\n')
  feedback.value = (await copyText(content)) ? '材料清单已复制' : '复制失败，请手动选择材料文字'
}
function acceptDates() {
  if (!draft.value?.proposed) return
  draft.value.deadlines = draft.value.proposed
  draft.value.proposed = null
  draft.value.personalConfirm = false
}
function save() {
  const task = draft.value
  if (!task || !agenda.ready || owner !== agenda.scope) return
  if (!task.title.trim()) {
    feedback.value = '请填写事项名称'
    return
  }
  if (material.value.trim()) {
    addMaterial()
    if (material.value.trim()) {
      feedback.value = '每个事项最多保存 100 份材料'
      return
    }
  }
  if (
    task.remindAt &&
    task.remindAt !== original.value?.remindAt &&
    task.remindAt < localMinute(new Date())
  ) {
    feedback.value = '请选择当前或未来的提醒时间'
    return
  }
  if (agenda.save(task, owner, original.value)) {
    emit('saved', task)
    close()
    snackbar.showSuccess('已保存在本机')
  } else feedback.value = agenda.error
}
function remove() {
  if (!original.value || !agenda.ready || owner !== agenda.scope) return
  if (agenda.remove(original.value)) {
    close()
    snackbar.showSuccess('已删除本机事项')
  } else feedback.value = agenda.error || '事项已变更，请重新打开后删除'
}
</script>

<template>
  <v-dialog
    v-model="open"
    scrollable
    max-width="640"
    :aria-labelledby="dialogId"
    @after-leave="!open && close()"
  >
    <v-card v-if="draft" class="task-form" tag="form" autocomplete="off" @submit.prevent="save">
      <v-card-title class="d-flex align-center">
        <h2 :id="dialogId" class="text-title-large">{{ original ? '编辑事项' : '新建事项' }}</h2>
        <v-spacer />
        <v-btn type="button" variant="text" icon="$close" aria-label="取消编辑" @click="close" />
      </v-card-title>
      <v-card-text class="d-flex flex-column ga-4">
        <AppBanner v-if="draft.cancelled" type="warning" role="status">
          <strong>{{ draft.changeReason }} · 提醒已停止</strong>
          <p>{{ draft.source }} · 原安排：{{ dateSummary(draft.deadlines) }}</p>
          <p v-if="draft.proposed?.length">最新依据：{{ draft.proposed[0].evidence }}</p>
          <p>个人设置、材料和备注仍保存在本机。</p>
        </AppBanner>
        <AppBanner v-else-if="draft.proposed" type="warning" role="status">
          <strong>{{ draft.source }} · 安排有变</strong>
          <p>原安排：{{ dateSummary(draft.deadlines) }}</p>
          <p>新日期：{{ dateSummary(draft.proposed) }}</p>
          <p v-for="point in draft.proposed" :key="point.occurrenceId ?? point.label">
            {{ point.evidence }} {{ point.reason }}
          </p>
          <p>旧日期不再提醒。仅按已核实的新时间计算自动提醒，自定义时间不会改动。</p>
          <v-btn
            v-if="!draft.actionId || draft.proposed.length"
            type="button"
            variant="tonal"
            @click="acceptDates"
            >采用新日期</v-btn
          >
        </AppBanner>
        <v-text-field
          v-model="draft.title"
          required
          label="事项名称"
          maxlength="800"
          hide-details="auto"
        />
        <div class="d-flex flex-wrap align-center ga-3">
          <v-select
            v-model="draft.type"
            class="task-type"
            label="事项类型"
            :items="taskTypes"
            hide-details
          />
          <v-checkbox v-model="draft.important" label="重要" hide-details />
          <v-checkbox
            :model-value="!!draft.completedAt"
            label="已完成"
            hide-details
            @update:model-value="draft.completedAt = $event ? new Date().toISOString() : null"
          />
        </div>
        <section v-if="draft.noticeId" aria-label="通知信息">
          <h3 class="text-title-medium">{{ draft.source }} · 通知安排</h3>
          <p v-if="draft.location">{{ draft.location }}</p>
          <p v-if="draft.version">原文版本 {{ draft.version }} · 时间均为北京时间</p>
          <v-btn
            v-if="draft.originUrl"
            :href="draft.originUrl"
            variant="text"
            target="_blank"
            rel="noopener noreferrer"
            >查看原文</v-btn
          >
          <v-btn
            :to="{
              name: 'Detail',
              params: { id: draft.noticeId },
              query: { session: draft.sessionId, action: draft.actionId },
            }"
            variant="text"
            >通知详情与附件</v-btn
          >
          <p v-for="action in draft.actions" :key="action">{{ action }}</p>
          <p v-if="!draft.deadlines.length">暂无明确截止日期，可手动设置个人截止。</p>
          <div
            v-for="(point, index) in draft.deadlines"
            :key="point.occurrenceId ?? index"
            class="mt-2"
          >
            <strong>{{ dateSummary([point]) }}</strong>
            <p v-if="!point.time">具体时刻请核对原文</p>
            <p v-if="point.capacityLimited">额满即止，余量请查主办方。</p>
            <p v-if="point.reason">{{ point.reason }}</p>
            <p v-if="!point.verification || point.verification === 'legacy'">旧版日期，待核对</p>
            <p v-else-if="point.verification === 'inferred'">日期来自推断，非公开核验结果。</p>
            <p v-else-if="point.verification === 'conflict' || point.verification === 'unknown'">
              时间待核对，相关提醒暂停。
            </p>
            <details v-if="point.evidence">
              <summary>查看原文依据</summary>
              {{ point.evidence }}
            </details>
          </div>
          <p class="text-body-small mt-2">日期和材料可能来自自动分析，请以通知原文为准。</p>
          <v-checkbox
            v-if="canConfirm"
            v-model="draft.personalConfirm"
            hide-details
            label="我已核对原文，确认以上日期（仅用于本机，不开启自动提醒）"
          />
        </section>
        <v-text-field
          v-model="draft.personalDate"
          type="date"
          label="个人截止（可选）"
          min="2000-01-01"
          max="2100-12-31"
          hide-details="auto"
        />
        <section v-if="draft.actionId && !draft.cancelled" aria-label="自动提醒">
          <template v-if="activeDates(draft).length && !draft.personalConfirm">
            <v-checkbox v-model="draft.autoRemind" label="跟随原文时间自动提醒" hide-details />
            <p v-if="automaticReminder(draft)" class="text-body-small">
              {{
                draft.actionKind === 'event' && activeDates(draft)[0]?.time
                  ? '开场前 1 小时'
                  : '提前 1 天（无时刻时按前一天北京时间 09:00 提醒）'
              }}：
              {{
                automaticReminder(draft).replace('T', ' ')
              }}（本地时间）。填写自定义时间将替代自动提醒。
            </p>
          </template>
          <p v-else-if="!activeDates(draft).length">日期未核实，相关提醒已暂停。</p>
        </section>
        <v-text-field
          v-model="draft.remindAt"
          type="datetime-local"
          label="自定义提醒（本地时间）"
          min="2000-01-01T00:00"
          max="2100-12-31T23:59"
          hide-details="auto"
          :disabled="draft.cancelled"
        />
        <v-text-field
          v-model="draft.snoozedUntil"
          type="datetime-local"
          label="稍后处理至（优先于提醒）"
          :disabled="draft.cancelled"
          min="2000-01-01T00:00"
          max="2100-12-31T23:59"
          hide-details="auto"
        />
        <AppBanner v-if="lateReminder(draft)" type="warning" role="status">
          个人提醒不早于{{
            draft.actionKind === 'event' ? '开场' : '截止'
          }}时间，请调整。原值会保留。
        </AppBanner>
        <p class="text-body-small">
          保存在本设备，网页打开时检查提醒。没有通知权限时仍有页内提示。完成或隐藏后暂停提醒。
          导出的是一次性日历文件，文件不会自动更新。
        </p>
        <section aria-label="材料清单">
          <div class="d-flex align-center flex-wrap">
            <h3 class="text-title-medium">材料清单</h3>
            <v-spacer />
            <v-btn
              v-if="draft.materials.length"
              type="button"
              variant="text"
              prepend-icon="$contentCopy"
              @click="copyMaterials"
              >复制清单</v-btn
            >
          </div>
          <div v-for="(item, index) in draft.materials" :key="index" class="d-flex align-center">
            <v-checkbox v-model="item.checked" :label="item.text" hide-details />
            <v-btn
              type="button"
              icon="$close"
              variant="text"
              :aria-label="`移除材料：${item.text}`"
              @click="draft.materials.splice(index, 1)"
            />
          </div>
          <div class="d-flex align-center ga-2 mt-2">
            <v-text-field
              v-model="material"
              label="添加材料"
              maxlength="2000"
              hide-details
              @keydown.enter.prevent="addMaterial"
            />
            <v-btn
              type="button"
              icon="$plus"
              variant="tonal"
              aria-label="加入材料清单"
              :disabled="!material.trim() || draft.materials.length >= 100"
              @click="addMaterial"
            />
          </div>
        </section>
        <v-textarea
          v-model="draft.notes"
          label="个人备注"
          rows="3"
          maxlength="10000"
          hide-details
        />
        <v-checkbox v-model="draft.hidden" label="隐藏此事项" hide-details />
        <div v-if="original" class="d-flex ga-2 flex-wrap">
          <v-btn
            type="button"
            variant="text"
            prepend-icon="$fileDownload"
            @click="feedback = exportTasks([draft])"
            >导出 ICS</v-btn
          >
          <v-btn type="button" variant="text" color="error" @click="confirmDelete = !confirmDelete"
            >删除事项</v-btn
          >
        </div>
        <AppBanner v-if="confirmDelete" type="warning">
          删除后将无法恢复备注和材料进度。
          <v-btn type="button" color="error" variant="text" @click="remove">确认删除</v-btn>
        </AppBanner>
      </v-card-text>
      <p v-if="feedback" role="status" class="px-5">{{ feedback }}</p>
      <v-card-actions class="flex-wrap">
        <v-spacer />
        <v-btn type="button" @click="close">取消</v-btn>
        <v-btn type="submit" variant="flat" color="primary" :disabled="!agenda.ready"
          >保存到本机</v-btn
        >
      </v-card-actions>
    </v-card>
  </v-dialog>
</template>

<style scoped>
@layer notifai-components {
  .task-form {
    overflow-wrap: anywhere;
  }
  .task-form :deep(.v-btn:not(.v-btn--icon)) {
    max-width: 100%;
    min-height: 44px;
    height: auto;
    white-space: normal;
    padding-block: 0.5rem;
  }
  .task-form :deep(.v-btn__content) {
    white-space: inherit;
  }
  .task-form :deep(input) {
    min-width: 0;
  }
  .task-form :deep(.v-input) {
    min-width: 0;
    flex-shrink: 0;
  }
  .task-form :deep(.v-checkbox) {
    flex-shrink: 1;
  }
  .task-type {
    flex-basis: min(10rem, 100%);
    max-width: 100%;
  }
  summary {
    cursor: pointer;
    padding-block: 0.5rem;
    color: rgb(var(--v-theme-primary-darken-1));
  }
}
</style>
