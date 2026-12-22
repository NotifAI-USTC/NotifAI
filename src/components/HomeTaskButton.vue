<script setup lang="ts">
import { computed, onBeforeUnmount, onDeactivated, ref, watch } from 'vue'
import { useRouter } from 'vue-router'
import { useAgenda } from '../composables/useAgenda'
import { useSnackbar } from '../composables/useSnackbar'
import { actionable, fetchSchedule } from '../schedule/api'
import { features } from '../schedule/features'
import type { DeadlineItem, NoticeItem } from '../types/notice'
import { newTask } from '../utils/agenda'

const props = defineProps<{
  notice: NoticeItem | DeadlineItem
  actionId?: string | null
  date?: string
  time?: string | null
}>()
const agenda = useAgenda()
const router = useRouter()
const snackbar = useSnackbar()
const busy = ref(false)
const existing = computed(() =>
  agenda.snapshot.tasks.find((item) =>
    props.actionId
      ? item.actionId === props.actionId
      : !item.actionId && item.noticeId === props.notice.id,
  ),
)
const label = computed(() =>
  existing.value ? '查看待办' : props.actionId ? '加入待办' : '手动加入待办',
)
let controller: AbortController | undefined
function cancel() {
  controller?.abort()
  busy.value = false
}
watch([() => agenda.scope, () => props.notice, () => props.actionId], cancel)
onBeforeUnmount(cancel)
onDeactivated(cancel)

async function add() {
  if (busy.value) return
  if (!agenda.ready) {
    snackbar.showError(agenda.error || '账号状态未确认，暂不能保存本机事项。')
    return
  }
  let id = existing.value?.id
  const { notice, actionId } = props
  if (!id && actionId && features.dates) {
    busy.value = true
    const request = new AbortController()
    controller = request
    try {
      const sessions = await fetchSchedule(notice.id, request.signal)
      if (request.signal.aborted) return
      const session = sessions.find(
        (entry) =>
          entry.noticeId === notice.id &&
          entry.status === 'active' &&
          entry.actions.some((point) => point.id === actionId),
      )
      const action = session?.actions.find((entry) => entry.id === actionId)
      if (
        !session ||
        !action ||
        !actionable(action) ||
        action.date !== props.date ||
        action.time !== (props.time ?? '')
      ) {
        snackbar.showWarning('安排已变更或待核对，请查看通知原文后再加入。')
        return
      }
      id =
        agenda.addAction(session, action, false, 'categories' in notice ? notice : undefined) ??
        undefined
    } catch {
      if (!request.signal.aborted) snackbar.showError('无法核对最新安排，请检查网络后重试。')
      return
    } finally {
      if (controller === request) busy.value = false
    }
  } else if (!id && 'categories' in notice) {
    const task = { ...newTask(notice), manualOnly: true, deadlines: [] }
    if (agenda.save(task, agenda.scope)) id = task.id
  }
  if (id) void router.push({ path: '/agenda', query: { task: id } })
  else snackbar.showError(agenda.error || '无法保存待办，请重试。')
}
</script>

<template>
  <v-btn
    :variant="actionId ? 'tonal' : 'text'"
    :color="existing || actionId ? 'primary' : 'on-surface-variant'"
    :icon="!actionId"
    :size="actionId ? 'default' : 'small'"
    :rounded="actionId ? 'lg' : 'circle'"
    :class="{ 'task-button px-2': actionId }"
    min-height="44"
    :loading="busy"
    :aria-label="`${label}：${notice.title}`"
    @click="add"
  >
    <v-icon
      size="18"
      :icon="existing ? '$calendarCheck' : actionId ? '$plus' : '$bellPlusOutline'"
    />
    <span v-if="actionId" class="ms-1">{{ label }}</span>
    <v-tooltip v-if="!actionId" activator="parent" location="top">{{ label }}</v-tooltip>
  </v-btn>
</template>

<style scoped>
@layer notifai-components {
  .task-button {
    max-inline-size: 100%;
    height: auto;
    white-space: normal;
  }
  .task-button :deep(.v-btn__content) {
    min-inline-size: 0;
    white-space: normal;
  }
}
</style>
