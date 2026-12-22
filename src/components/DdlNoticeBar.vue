<script setup lang="ts">
import { computed, ref } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { features } from '../schedule/features'
import { beijingMinute } from '../schedule/api'
import type { DeadlineItem } from '../types/notice'
import { activeDates, dateSummary, needsReview, reminderTime } from '../utils/agenda'
import { shiftLocalDays } from '../utils/date'
import { compareDeadlineItems, deadlineItemKey } from '../utils/deadlines'
import HomeTaskButton from './HomeTaskButton.vue'

const props = defineProps<{
  notices: DeadlineItem[]
  now: string
  loading: boolean
  partial: boolean
  error: string
}>()
const emit = defineEmits<{ retry: []; more: [] }>()
const agenda = useAgenda()
const { starredSources } = useCampusPreferences()
const showTasks = ref(false)
const showDeadlines = ref(false)
const day = computed(() => props.now.slice(0, 10))
const tomorrow = computed(() => shiftLocalDays(day.value, 1))
const weekEnd = computed(() => shiftLocalDays(day.value, 6)!)

// Personal tasks do not inherit the feed's source/category/keyword restrictions.
const today = computed(() => {
  return agenda.snapshot.tasks
    .flatMap((task) => {
      if (task.completedAt || task.hidden) return []
      const points = activeDates(task)
      const due = points.filter((point) => point.date === day.value)
      const reminder = reminderTime(task)
      const localReminder = reminder && new Date(reminder)
      const reminderToday = localReminder && beijingMinute(localReminder).startsWith(day.value)
      const personal = !task.cancelled && task.personalDate === day.value
      const changed = !task.reviewLater && needsReview(task)
      if (!changed && !due.length && !personal && !reminderToday) return []
      const labels = due.map((point) => {
        const when = task.actionKind === 'event' ? '开场' : '截止'
        const past = point.time && point.time <= props.now.slice(11)
        return [
          point.label,
          point.before ? `今天${point.time}前` : point.time,
          point.before ? '' : past ? `已${when}` : `今天${when}`,
          !point.time && '具体时刻未注明',
        ]
          .filter(Boolean)
          .join(' ')
      })
      if (personal) labels.push('个人截止：今天')
      if (reminderToday) labels.push(`提醒 ${reminder.slice(11)}（本地时间）`)
      return [{ task, points, labels, changed }]
    })
    .sort(
      (a, b) =>
        Number(b.changed) - Number(a.changed) ||
        Number(b.task.important) - Number(a.task.important) ||
        (a.points[0]?.time || '24:00').localeCompare(b.points[0]?.time || '24:00'),
    )
})

const upcoming = computed(() => {
  const seen = new Set<string>()
  for (const { task, points } of today.value) {
    if (task.actionId) seen.add(task.actionId)
    for (const point of points) if (point.occurrenceId) seen.add(point.occurrenceId)
  }
  const stars = new Set(starredSources.value)
  return props.notices
    .filter((item) => {
      // The deadline endpoint only projects confirmed, active actions. Legacy rows without
      // a stable action ID cannot be matched to evidence and must not trigger a countdown.
      const id = item.occurrenceId
      if (!id || seen.has(id) || item.deadline < day.value || item.deadline > weekEnd.value)
        return false
      if (
        item.deadline === day.value &&
        (item.deadlineTime ? item.deadlineTime <= props.now.slice(11) : item.before)
      )
        return false
      seen.add(id)
      return true
    })
    .sort(
      (a, b) =>
        a.deadline.localeCompare(b.deadline) ||
        Number(stars.has(b.sourceId ?? '')) - Number(stars.has(a.sourceId ?? '')) ||
        compareDeadlineItems(a, b),
    )
})

function dueLabel(item: DeadlineItem) {
  const date =
    item.deadline === day.value ? '今天' : item.deadline === tomorrow.value ? '明天' : item.deadline
  return `${date}${item.deadlineTime ? ` ${item.deadlineTime}` : ''}${item.before ? '前' : '截止'}${item.deadlineTime ? '' : '，具体时刻未注明'}`
}
</script>

<template>
  <div class="daily-preview">
    <v-card
      tag="section"
      v-if="today.length || agenda.error || agenda.pendingActions.size"
      class="daily-block"
      flat
    >
      <header>
        <h2 class="text-title-medium font-weight-bold">
          <v-icon icon="$calendarCheck" size="20" class="me-2" />今天要办
        </h2>
        <v-btn
          v-if="today.length > 2"
          variant="text"
          :aria-expanded="showTasks"
          @click="showTasks = !showTasks"
        >
          {{ showTasks ? '收起待办' : `全部 ${today.length} 项` }}
        </v-btn>
        <v-btn v-else to="/agenda" variant="text">我的待办</v-btn>
      </header>
      <p v-if="agenda.error" role="alert">
        {{ agenda.error }} <v-btn variant="text" @click="agenda.reload">重试</v-btn>
      </p>
      <p v-if="agenda.pendingActions.size" role="status">
        部分个人事项未能核对，以下为本机安排。
        <v-btn variant="text" @click="agenda.refreshActions()">重新核对</v-btn>
      </p>
      <ul role="list">
        <li
          v-for="{ task, labels, changed } in showTasks ? today : today.slice(0, 2)"
          :key="task.id"
        >
          <div class="daily-copy">
            <template v-if="changed && !task.keptDates && (task.proposed || task.cancelled)">
              <strong class="text-primary">{{
                task.cancelled ? task.changeReason || '已取消' : '时间有变'
              }}</strong>
              <p>原安排：{{ dateSummary(task.deadlines) }}</p>
              <p v-if="task.proposed && !task.cancelled">
                新安排：{{ dateSummary(task.proposed) }}
              </p>
            </template>
            <strong v-if="changed && task.materialProposal" class="text-primary">材料有变</strong>
            <strong>{{ task.title }}</strong>
            <p v-for="(label, index) in labels" :key="index" class="text-body-small">{{ label }}</p>
          </div>
          <v-btn
            variant="tonal"
            color="primary"
            :to="{ path: '/agenda', query: { task: task.id } }"
          >
            {{
              task.cancelled || (changed && task.materialProposal)
                ? '查看变更'
                : changed
                  ? '核对改期'
                  : task.materials.length
                    ? '查看材料'
                    : '查看待办'
            }}
          </v-btn>
        </li>
      </ul>
    </v-card>
    <v-card
      tag="section"
      v-if="features.dates && (upcoming.length || partial || error)"
      class="daily-block ddl-notice-bar"
      flat
    >
      <header>
        <h2 class="text-title-medium font-weight-bold">
          <v-icon icon="$clockAlertOutline" class="me-2" size="20" />近期截止
          <span class="text-body-small text-on-surface-variant ms-1">未来 7 天 · 北京时间</span>
        </h2>
        <v-btn
          v-if="upcoming.length > 2"
          variant="text"
          size="small"
          class="px-2"
          :append-icon="showDeadlines ? '$collapse' : '$expand'"
          :aria-expanded="showDeadlines"
          @click="showDeadlines = !showDeadlines"
        >
          {{ showDeadlines ? '收起截止项' : `全部 ${upcoming.length} 项` }}
        </v-btn>
      </header>
      <p v-if="error" role="status">
        {{ error }}
        <v-btn variant="text" :loading="loading" @click="emit('retry')">刷新截止项</v-btn>
      </p>
      <p v-if="partial" role="status">
        {{
          upcoming.some((item) => item.deadline === day)
            ? '仅显示已加载的截止项'
            : '已加载的事项中没有今日截止'
        }}
        <v-btn variant="text" :loading="loading" @click="emit('more')">继续加载</v-btn>
        <v-btn variant="text" :disabled="loading" @click="emit('retry')">刷新截止项</v-btn>
      </p>
      <ul role="list">
        <li
          v-for="item in showDeadlines ? upcoming : upcoming.slice(0, 2)"
          :key="deadlineItemKey(item)"
        >
          <router-link
            class="daily-copy"
            :to="{
              name: 'Detail',
              params: { id: item.id },
              query: { action: item.occurrenceId, session: item.sessionId ?? undefined },
            }"
          >
            <strong
              class="daily-time text-body-medium font-weight-bold"
              :class="item.deadline === day ? 'text-error' : 'text-warning'"
              >{{ dueLabel(item) }}</strong
            >
            <p class="daily-title font-weight-medium" :title="item.title">{{ item.title }}</p>
            <p class="text-body-small text-on-surface-variant">
              {{
                [item.source, item.targetAudience, item.deadlineLabel].filter(Boolean).join(' · ')
              }}
            </p>
          </router-link>
          <HomeTaskButton
            :notice="item"
            :action-id="item.occurrenceId"
            :date="item.deadline"
            :time="item.deadlineTime"
          />
        </li>
      </ul>
    </v-card>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .daily-preview {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 28rem), 1fr));
    gap: 16px;
  }
  .daily-preview:has(.daily-block) {
    margin-block-end: 12px;
  }
  .daily-block {
    container: preview / inline-size;
    padding: 5px clamp(14px, 1.8vw, 22px) 6px;
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
    overflow-wrap: anywhere;
  }
  .daily-block h2 .v-icon {
    color: rgb(var(--v-theme-primary));
  }
  .ddl-notice-bar h2 .v-icon {
    color: rgb(var(--v-theme-warning));
  }
  .daily-time {
    display: inline-block;
    font-variant-numeric: tabular-nums;
    background: rgba(var(--v-theme-warning), 0.08);
    border-radius: 6px;
    padding: 1px 7px;
  }
  .daily-time.text-error {
    background: rgba(var(--v-theme-error), 0.08);
  }
  .daily-title {
    font-size: 1rem;
    display: -webkit-box;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 2;
    line-clamp: 2;
    overflow: hidden;
    line-height: 1.45;
    margin-block: 5px 3px;
  }
  .daily-block header,
  .daily-block li {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 0.5rem;
    min-block-size: 44px;
  }
  .daily-block ul {
    list-style: none;
    display: grid;
    column-gap: 32px;
  }
  @container preview (min-width: 42rem) {
    .daily-block ul:has(li + li) {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
    .daily-block li:nth-child(even) {
      position: relative;
    }
    .daily-block li:nth-child(even)::before {
      content: '';
      position: absolute;
      inset-block: 12px;
      inset-inline-start: -16px;
      border-inline-start: thin solid rgba(var(--v-border-color), var(--v-border-opacity));
    }
  }
  .daily-block li {
    padding-block: 0.5rem;
    border-block-start: thin solid rgba(var(--v-theme-on-surface), 0.14);
  }
  .daily-copy {
    flex: 1 1 min(10rem, 100%);
    min-inline-size: 0;
    color: inherit;
    text-decoration: none;
  }
  a.daily-copy:is(:hover, :focus-visible) {
    text-decoration: underline;
  }
  .daily-block :deep(.v-btn) {
    min-height: 44px;
  }
}
</style>
