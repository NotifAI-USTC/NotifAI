<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import { useSnackbar } from '../composables/useSnackbar'
import type { NoticeItem } from '../types/notice'
import { newTask } from '../utils/agenda'
import AgendaEditor from './AgendaEditor.vue'

const props = defineProps<{ notice: NoticeItem }>()
const agenda = useAgenda()
const snackbar = useSnackbar()
const editor = ref<InstanceType<typeof AgendaEditor>>()
const task = computed(() =>
  agenda.snapshot.tasks.find((item) => !item.actionId && item.noticeId === props.notice.id),
)
watch(
  () => props.notice.id,
  () => editor.value?.close(),
)
function addOrEdit() {
  if (!agenda.ready) return
  if (task.value) editor.value?.edit(task.value)
  else if (agenda.save({ ...newTask(props.notice), manualOnly: true, deadlines: [] }, agenda.scope))
    snackbar.showSuccess('已加入本机待办，可继续编辑提醒和材料')
}
</script>

<template>
  <div class="d-flex align-center flex-wrap ga-2">
    <v-btn
      color="primary"
      variant="tonal"
      :prepend-icon="task ? '$pencil' : '$plus'"
      :disabled="!agenda.ready"
      @click="addOrEdit"
    >
      {{ task ? '编辑个人事项' : '手动加入待办（不带日期）' }}
    </v-btn>
    <v-btn
      v-if="task"
      variant="text"
      :disabled="!agenda.ready"
      @click="
        agenda.update(task, { completedAt: task.completedAt ? null : new Date().toISOString() })
      "
    >
      {{ task.completedAt ? '恢复待办' : '标记完成' }}
    </v-btn>
    <v-btn v-if="task" variant="text" to="/agenda">校园事务</v-btn>
    <span v-if="agenda.error" role="alert"
      >{{ agenda.error }}<v-btn variant="text" @click="agenda.reload">重试</v-btn></span
    >
    <span v-else-if="!agenda.ready" role="status">账号状态未确认，暂不能保存本机事项</span>
    <AgendaEditor ref="editor" />
  </div>
</template>
