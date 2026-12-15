<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import { useSnackbar } from '../composables/useSnackbar'
import type { NoticeItem } from '../types/notice'
import { newTask } from '../utils/agenda'
import AgendaEditor from './AgendaEditor.vue'

const props = defineProps<{ notice: NoticeItem; iconOnly?: boolean }>()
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
function toggleDone() {
  const item = task.value
  if (!item) return
  const completedAt = item.completedAt ? null : new Date().toISOString()
  if (!agenda.update(item, { completedAt })) snackbar.showError(agenda.error)
}
function addOrEdit() {
  if (!agenda.ready) return
  if (task.value) editor.value?.edit(task.value)
  else if (agenda.save({ ...newTask(props.notice), manualOnly: true, deadlines: [] }, agenda.scope))
    snackbar.showSuccess('已加入本机待办，可继续编辑提醒和材料')
  else snackbar.showError(agenda.error)
}
</script>

<template>
  <template v-if="iconOnly">
    <v-btn
      v-if="!task && agenda.ready"
      icon="$bellPlusOutline"
      variant="text"
      size="44"
      aria-label="手动加入待办"
      title="手动加入待办（不带日期）"
      @click="addOrEdit"
    />
    <v-menu v-else>
      <template #activator="{ props: activator }">
        <v-btn
          v-bind="activator"
          :icon="task ? '$calendarCheck' : '$bellPlusOutline'"
          size="44"
          variant="text"
          :color="task ? 'primary' : 'default'"
          :aria-label="task ? '管理待办' : '手动加入待办'"
          :title="task ? '管理待办' : '手动加入待办'"
        />
      </template>
      <v-list v-if="task && agenda.ready">
        <v-list-item title="编辑个人事项" @click="addOrEdit" />
        <v-list-item :title="task.completedAt ? '恢复待办' : '标记完成'" @click="toggleDone" />
        <v-list-item title="校园事务" to="/agenda" />
      </v-list>
      <v-card v-else class="pa-3" max-width="280" role="status">
        {{ agenda.error || '账号状态未确认，暂不能保存本机事项' }}
        <v-btn v-if="agenda.error" variant="text" @click="agenda.reload">重试</v-btn>
      </v-card>
    </v-menu>
  </template>
  <div v-else class="d-flex align-center flex-wrap ga-2">
    <v-btn
      color="primary"
      variant="tonal"
      :prepend-icon="task ? '$pencil' : '$plus'"
      :disabled="!agenda.ready"
      @click="addOrEdit"
    >
      {{ task ? '编辑个人事项' : '手动加入待办（不带日期）' }}
    </v-btn>
    <v-btn v-if="task" variant="text" :disabled="!agenda.ready" @click="toggleDone">
      {{ task.completedAt ? '恢复待办' : '标记完成' }}
    </v-btn>
    <v-btn v-if="task" variant="text" to="/agenda">校园事务</v-btn>
    <span v-if="agenda.error" role="alert"
      >{{ agenda.error }}<v-btn variant="text" @click="agenda.reload">重试</v-btn></span
    >
    <span v-else-if="!agenda.ready" role="status">账号状态未确认，暂不能保存本机事项</span>
  </div>
  <AgendaEditor ref="editor" />
</template>
