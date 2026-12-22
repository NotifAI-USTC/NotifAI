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
const titleField = ref<{ focus: () => void }>()
const reminderField = ref<{ focus: () => void }>()
const autoTime = computed(() => (draft.value ? automaticReminder(draft.value) : ''))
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

function handleMaterialEnter(event: KeyboardEvent) {
  if (event.isComposing) return
  event.preventDefault()
  addMaterial()
}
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
    titleField.value?.focus()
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
    reminderField.value?.focus()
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
    max-width="680"
    :aria-labelledby="dialogId"
    @after-leave="!open && close()"
  >
    <v-card
      v-if="draft"
      class="task-form"
      tag="form"
      :aria-labelledby="dialogId"
      autocomplete="off"
      @submit.prevent="save"
    >
      <v-card-title class="editor-header">
        <h2 :id="dialogId">{{ original ? '编辑事项' : '新建事项' }}</h2>
        <v-btn type="button" variant="text" icon="$close" aria-label="取消编辑" @click="close" />
      </v-card-title>
      <v-card-text class="editor-body">
        <AppBanner v-if="draft.cancelled" type="warning" role="status">
          <strong>{{ draft.changeReason }} · 提醒已停止</strong>
          <p>{{ draft.source }} · 原安排：{{ dateSummary(draft.deadlines) }}</p>
          <p v-if="draft.proposed?.length">最新依据：{{ draft.proposed[0].evidence }}</p>
          <p>个人设置、材料和备注仍保存在本机。</p>
        </AppBanner>
        <AppBanner v-else-if="draft.proposed" type="warning" role="status">
          <strong>{{ draft.source }} · 安排有变</strong>
          <p class="text-on-surface-variant">原安排：{{ dateSummary(draft.deadlines) }}</p>
          <p class="font-weight-bold">新日期：{{ dateSummary(draft.proposed) }}</p>
          <p v-for="point in draft.proposed" :key="point.occurrenceId ?? point.label">
            {{ point.evidence }} {{ point.reason }}
          </p>
          <p>旧日期不再提醒；自动提醒按新时间计算，自定义时间不变。</p>
          <v-btn
            v-if="!draft.actionId || draft.proposed.length"
            type="button"
            variant="flat"
            color="primary"
            class="mt-2"
            @click="acceptDates"
            >采用新日期</v-btn
          >
        </AppBanner>
        <AppBanner v-else-if="original?.proposed" type="info" role="status">
          已采用新日期，保存到本机后生效。
        </AppBanner>
        <div class="identity-fields">
          <v-text-field
            ref="titleField"
            v-model="draft.title"
            required
            label="事项名称"
            variant="outlined"
            maxlength="800"
            hide-details="auto"
          />
          <div class="task-options">
            <v-select
              v-model="draft.type"
              class="task-type"
              label="事项类型"
              :items="taskTypes"
              variant="outlined"
              density="comfortable"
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
        </div>
        <section v-if="draft.noticeId" class="notice-info" aria-label="通知信息">
          <h3>
            <v-icon icon="$fileDocumentOutline" size="20" aria-hidden="true" />
            {{ draft.source }} · 通知安排
          </h3>
          <p v-if="draft.location">{{ draft.location }}</p>
          <p class="field-note">
            <template v-if="draft.version">原文版本 {{ draft.version }} · </template
            >时间均为北京时间
          </p>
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
            <p v-if="!point.time">具体时刻未注明</p>
            <p v-if="point.capacityLimited">额满即止。</p>
            <p v-if="point.reason">{{ point.reason }}</p>
            <p v-if="!point.verification || point.verification === 'legacy'">旧版日期，待核对</p>
            <p v-else-if="point.verification === 'inferred'">日期来自推断，尚未核验。</p>
            <p v-else-if="point.verification === 'conflict' || point.verification === 'unknown'">
              时间待核对，相关提醒暂停。
            </p>
            <details v-if="point.evidence">
              <summary>查看原文依据</summary>
              {{ point.evidence }}
            </details>
          </div>
          <v-checkbox
            v-if="canConfirm"
            v-model="draft.personalConfirm"
            hide-details
            label="我已核对原文，确认以上日期（仅用于本机，不开启自动提醒）"
          />
        </section>
        <fieldset class="editor-group">
          <legend>
            <v-icon icon="$calendarToday" size="20" aria-hidden="true" />
            个人截止
          </legend>
          <p class="field-note" :id="`${dialogId}-date`">
            用于安排自己的完成日期，不会修改通知时间，也不会单独触发提醒。
          </p>
          <v-text-field
            v-model="draft.personalDate"
            type="date"
            label="个人截止（可选）"
            :aria-describedby="`${dialogId}-date`"
            variant="outlined"
            min="2000-01-01"
            max="2100-12-31"
            hide-details="auto"
          />
        </fieldset>
        <fieldset class="editor-group">
          <legend>
            <v-icon icon="$bellRingOutline" size="20" aria-hidden="true" />
            本机提醒
          </legend>
          <p class="field-note" :id="`${dialogId}-reminder`">
            提醒按本地时间设置，稍后处理优先于自定义提醒。
            <template v-if="draft.actionId && !draft.cancelled">
              填写自定义时间将替代自动提醒。
            </template>
          </p>
          <section v-if="draft.actionId && !draft.cancelled" aria-label="自动提醒">
            <template v-if="activeDates(draft).length && !draft.personalConfirm">
              <v-checkbox v-model="draft.autoRemind" label="跟随原文时间自动提醒" hide-details />
              <p v-if="autoTime" class="field-note">
                {{
                  draft.actionKind === 'event' && activeDates(draft)[0]?.time
                    ? '开场前 1 小时'
                    : '提前 1 天（无时刻时按前一天北京时间 09:00 提醒）'
                }}：<strong>{{ autoTime.replace('T', ' ') }}</strong
                >（本地时间）
              </p>
            </template>
            <p v-else-if="!activeDates(draft).length" class="text-warning">
              日期未核实，相关提醒已暂停。
            </p>
          </section>
          <div class="reminder-fields">
            <v-text-field
              ref="reminderField"
              v-model="draft.remindAt"
              type="datetime-local"
              label="自定义提醒（本地时间）"
              :aria-describedby="`${dialogId}-reminder`"
              variant="outlined"
              min="2000-01-01T00:00"
              max="2100-12-31T23:59"
              hide-details="auto"
              :disabled="draft.cancelled"
            />
            <v-text-field
              v-model="draft.snoozedUntil"
              type="datetime-local"
              label="稍后处理至（优先于提醒）"
              :aria-describedby="`${dialogId}-reminder`"
              variant="outlined"
              :disabled="draft.cancelled"
              min="2000-01-01T00:00"
              max="2100-12-31T23:59"
              hide-details="auto"
            />
          </div>
          <AppBanner v-if="lateReminder(draft)" type="warning" role="status">
            个人提醒不早于{{
              draft.actionKind === 'event' ? '开场' : '截止'
            }}时间，请调整。原值会保留。
          </AppBanner>
          <p class="field-note">
            只保存在本设备，网页打开时检查提醒，没有通知权限时仍有页内提示；完成或隐藏后暂停。
          </p>
        </fieldset>
        <section class="materials" aria-label="材料清单">
          <div class="d-flex align-center flex-wrap">
            <h3>
              <v-icon icon="$attachment" size="20" aria-hidden="true" />
              材料清单
              <span v-if="draft.materials.length" class="field-note">
                {{ draft.materials.filter((item) => item.checked).length }}/{{
                  draft.materials.length
                }}
              </span>
            </h3>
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
              variant="outlined"
              maxlength="2000"
              hide-details
              @keydown.enter="handleMaterialEnter"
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
          variant="outlined"
          rows="3"
          maxlength="10000"
          hide-details
        />
        <div class="task-options">
          <v-checkbox v-model="draft.hidden" label="隐藏此事项" hide-details />
          <template v-if="original">
            <v-btn
              type="button"
              variant="text"
              prepend-icon="$fileDownload"
              @click="feedback = exportTasks([draft])"
              >导出 ICS</v-btn
            >
            <v-btn
              type="button"
              variant="text"
              color="error"
              :aria-expanded="confirmDelete"
              @click="confirmDelete = !confirmDelete"
              >删除事项</v-btn
            >
          </template>
        </div>
        <AppBanner v-if="confirmDelete" type="warning" role="alert">
          删除后将无法恢复备注和材料进度。
          <v-btn type="button" color="error" variant="text" @click="remove">确认删除</v-btn>
        </AppBanner>
      </v-card-text>
      <p v-if="feedback" role="status" class="editor-feedback">{{ feedback }}</p>
      <v-card-actions class="editor-actions">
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
    --editor-pad: clamp(14px, 4vw, 26px);
    border-radius: var(--panel-radius);
    overflow-wrap: anywhere;
    font-variant-numeric: tabular-nums;
  }
  .task-form .editor-header,
  .task-form .editor-actions,
  .task-options {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
  }
  .task-form .editor-header,
  .task-form .editor-actions {
    padding: 12px var(--editor-pad);
  }
  .task-form .editor-header {
    justify-content: space-between;
    border-block-end: var(--panel-line);
    white-space: normal;
  }
  .editor-header h2 {
    font-size: 1.375rem;
    line-height: 1.4;
    font-weight: 700;
  }
  .task-form .editor-body {
    display: flex;
    flex-direction: column;
    gap: 20px;
    padding: 20px var(--editor-pad);
    line-height: 1.65;
    scroll-padding-block: 16px;
  }
  .editor-body > * {
    min-width: 0;
    flex-shrink: 0;
  }
  .identity-fields,
  .reminder-fields {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    gap: 16px;
  }
  .reminder-fields {
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 17rem), 1fr));
  }
  .notice-info {
    padding: 16px;
    background: var(--accent-wash);
    border-radius: 12px;
  }
  .editor-group {
    margin: 0;
    padding: 0;
    border: 0;
  }
  .editor-group > * + * {
    margin-block-start: 12px;
  }
  .editor-group legend + .field-note {
    margin-block-start: 4px;
  }
  .editor-body h3,
  .editor-group legend {
    font-size: 1rem;
    line-height: 1.5;
    font-weight: 650;
    color: rgb(var(--v-theme-primary-darken-1));
  }
  .field-note {
    color: var(--muted-ink);
    font-size: 0.875rem;
    line-height: 1.65;
    font-weight: 400;
  }
  .materials {
    padding-block-start: 16px;
    border-block-start: var(--panel-line);
  }
  .editor-feedback {
    background: var(--accent-wash);
    padding: 8px var(--editor-pad);
    font-size: 0.875rem;
    flex-shrink: 0;
  }
  .task-form .editor-actions {
    border-block-start: var(--panel-line);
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
  .task-form :deep(input),
  .task-form :deep(textarea) {
    min-width: 0;
    font-size: 1rem;
  }
  .task-form :deep(.v-input) {
    min-width: 0;
    flex-shrink: 0;
  }
  .task-form :deep(.v-checkbox) {
    flex-shrink: 1;
  }
  .task-options .task-type {
    flex: 1 1 min(12rem, 100%);
    max-width: 100%;
  }
  @media (max-width: 560px) {
    .task-options .task-type {
      flex-basis: 100%;
    }
    .task-form .editor-header,
    .task-form .editor-actions {
      padding-block: 8px;
    }
    .task-form .editor-actions {
      column-gap: 4px;
    }
  }
  summary {
    cursor: pointer;
    padding-block: 0.5rem;
    min-height: 44px;
    color: rgb(var(--v-theme-primary-darken-1));
  }
}
</style>
