<script setup lang="ts">
import { ref, shallowRef, toRaw, useId, watch } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import { useSnackbar } from '../composables/useSnackbar'
import {
  dateSummary,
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
        <AppBanner v-if="draft.proposed" type="warning">
          <strong>通知截止时间有变</strong>
          <p>原安排：{{ dateSummary(draft.deadlines) }}</p>
          <p>新日期：{{ dateSummary(draft.proposed) }}</p>
          <p>采用后请核对个人截止和提醒，保存后生效。</p>
          <v-btn type="button" variant="tonal" @click="acceptDates">采用新日期</v-btn>
        </AppBanner>
        <v-text-field
          v-model="draft.title"
          required
          label="事项名称"
          maxlength="500"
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
          <p v-for="action in draft.actions" :key="action">{{ action }}</p>
          <p v-if="!draft.deadlines.length">暂无明确截止日期，可手动设置个人截止。</p>
          <div
            v-for="(point, index) in draft.deadlines"
            :key="point.occurrenceId ?? index"
            class="mt-2"
          >
            <strong>{{ point.date }} {{ point.time }} · {{ point.label }}</strong>
            <p v-if="point.audience">适用：{{ point.audience }}</p>
            <details v-if="point.evidence">
              <summary>查看原文依据</summary>
              {{ point.evidence }}
            </details>
          </div>
          <p class="text-body-small mt-2">日期和材料可能来自自动分析，请以通知原文为准。</p>
        </section>
        <v-text-field
          v-model="draft.personalDate"
          type="date"
          label="个人截止（可选）"
          min="2000-01-01"
          max="2100-12-31"
          hide-details="auto"
        />
        <v-text-field
          v-model="draft.remindAt"
          type="datetime-local"
          label="自定义提醒（本地时间）"
          min="2000-01-01T00:00"
          max="2100-12-31T23:59"
          hide-details="auto"
          @update:model-value="draft.snoozedUntil = ''"
        />
        <v-text-field
          v-model="draft.snoozedUntil"
          type="datetime-local"
          label="稍后处理至（优先于提醒）"
          min="2000-01-01T00:00"
          max="2100-12-31T23:59"
          hide-details="auto"
        />
        <p class="text-body-small">
          仅在网页打开期间检查提醒，关闭后不会推送。清空时间可取消提醒；完成或隐藏后暂停提醒。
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
      <v-card-actions>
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
  .task-form :deep(.v-input) {
    min-width: 0;
    flex-shrink: 0;
  }
  .task-form :deep(.v-checkbox) {
    flex-shrink: 1;
  }
  .task-type {
    flex-basis: 10rem;
  }
  summary {
    cursor: pointer;
    padding-block: 0.5rem;
    color: rgb(var(--v-theme-primary-darken-1));
  }
}
</style>
