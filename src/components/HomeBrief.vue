<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import type { NoticeItem } from '../types/notice'
import { beijingDay, beijingMinute } from '../schedule/api'
import { activeDates, reminderTime, needsReview } from '../utils/agenda'
import { parseLocalDate, shiftLocalDays } from '../utils/date'

const props = defineProps<{
  day: string
  notices: NoticeItem[]
  loading: boolean
  error: string
  cached: boolean
}>()
const agenda = useAgenda()
const expanded = ref(false)
const selected = ref(props.day)
watch(
  () => props.day,
  (day) => {
    selected.value = day
  },
)
const labels = ['一', '二', '三', '四', '五', '六', '日']
const summary = computed(() => {
  let newCount = 0
  let updated = 0
  const day = props.day
  for (const n of props.notices) {
    if ((n.firstSeen ? beijingDay(new Date(n.firstSeen)) : n.publishDate) === day) newCount++
    else if (
      [n.contentUpdatedAt, n.metadataUpdatedAt, n.analysisUpdatedAt].some(
        (time) => time && beijingDay(new Date(time)) === day,
      )
    )
      updated++
  }
  return { newCount, updated }
})
const week = computed(() => {
  const weekday = (parseLocalDate(props.day)!.getDay() + 6) % 7
  const days = labels.map((label, i) => ({
    day: shiftLocalDays(props.day, i - weekday)!,
    label,
    items: new Map<string, { id: string; title: string; labels: string[] }>(),
  }))
  let changes = 0
  for (const task of agenda.snapshot.tasks) {
    if (task.hidden || task.completedAt) continue
    if (!task.reviewLater && needsReview(task)) changes++
    if (task.cancelled || task.proposed) continue
    function add(day: string, label: string) {
      const cell = days.find((d) => d.day === day)
      if (!cell) return
      let entry = cell.items.get(task.id)
      if (!entry) {
        entry = { id: task.id, title: task.title, labels: [] }
        cell.items.set(task.id, entry)
      }
      entry.labels.push(label)
    }
    for (const point of activeDates(task))
      add(point.date, `${point.label} ${point.time || ''}${point.before ? '前' : ''}`.trim())
    if (task.personalDate) add(task.personalDate, '个人截止')
    const reminder = reminderTime(task)
    if (reminder) {
      const instant = beijingMinute(new Date(reminder))
      add(instant.slice(0, 10), `提醒 ${instant.slice(11)}`)
    }
  }
  return { days, changes, today: days[weekday]! }
})
const current = computed(
  () => week.value.days.find((d) => d.day === selected.value) ?? week.value.today,
)
</script>
<template>
  <section class="brief" aria-label="每日简报">
    <header>
      <h2>每日简报</h2>
      <router-link to="/agenda">全部待办 <v-icon icon="$chevronRight" size="16" /></router-link>
    </header>
    <div class="figures">
      <span
        ><strong>{{ loading || (error && !notices.length) ? '—' : summary.newCount }}</strong
        >今日新增</span
      >
      <span
        ><strong>{{ loading || (error && !notices.length) ? '—' : summary.updated }}</strong
        >今日更新</span
      >
      <span
        ><strong>{{ agenda.ready ? week.today.items.size : '—' }}</strong
        >今日安排</span
      >
      <span
        ><strong :class="{ 'text-warning': week.changes }">{{
          agenda.ready ? week.changes : '—'
        }}</strong
        >待核对</span
      >
    </div>
    <p class="hint">
      {{ cached || error ? '通知数据可能未更新。' : '' }}仅统计已加载的关注通知和本机待办
    </p>
    <div class="brief-events" v-if="$slots.default"><slot /></div>
    <button
      type="button"
      class="week-toggle"
      :aria-expanded="expanded"
      @click="expanded = !expanded"
    >
      本周安排
      <span
        >{{ week.days[0]!.day.slice(5) }} 至 {{ week.days[6]!.day.slice(5) }}
        <v-icon :icon="expanded ? '$collapse' : '$expand'"
      /></span>
    </button>
    <div v-if="expanded" class="schedule">
      <div role="group" aria-label="按天查看本周安排" class="week-days">
        <button
          v-for="cell in week.days"
          :key="cell.day"
          type="button"
          :aria-label="`${cell.day}，${cell.items.size} 项`"
          :aria-pressed="selected === cell.day"
          :aria-current="day === cell.day ? 'date' : undefined"
          @click="selected = cell.day"
        >
          {{ cell.label }}<b>{{ Number(cell.day.slice(-2)) }}</b
          ><i :class="{ filled: cell.items.size }" />
        </button>
      </div>
      <p v-if="!agenda.ready" role="status">暂时无法读取本机安排，请在待办页核对。</p>
      <ul v-else-if="current.items.size">
        <li v-for="item in current.items.values()" :key="item.id">
          <router-link :to="{ path: '/agenda', query: { task: item.id } }"
            ><strong>{{ item.title }}</strong
            ><span>{{ item.labels.join(' · ') }}</span></router-link
          >
        </li>
      </ul>
      <p v-else>{{ current.day }} 暂无已确认的个人安排。</p>
      <router-link class="more" to="/calendar">查看校园日历 · 北京时间</router-link>
    </div>
  </section>
</template>
<style scoped>
@layer notifai-components {
  .brief {
    padding: 4px clamp(12px, 1.5vw, 20px);
    background: rgb(var(--v-theme-surface));
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
    overflow-wrap: anywhere;
    font-size: 0.875rem;
  }
  .brief a {
    color: rgb(var(--v-theme-primary));
    text-decoration: none;
    display: flex;
    align-items: center;
    min-height: 44px;
  }
  .brief a:hover {
    text-decoration: underline;
  }
  header,
  .week-toggle {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
    flex-wrap: wrap;
  }
  h2,
  .week-toggle {
    font-weight: 700;
    font-size: 1rem;
  }
  .figures,
  .week-days {
    display: grid;
    grid-auto-flow: column;
    grid-auto-columns: 1fr;
    text-align: center;
    align-items: center;
    color: var(--muted-ink);
    font-size: 0.8125rem;
  }
  .figures {
    background: var(--accent-wash);
    border-radius: 13px;
    padding: 12px 0;
    line-height: 1.5;
  }
  .figures strong {
    display: block;
    font-size: 1.35rem;
    line-height: 1.35;
    color: rgb(var(--v-theme-primary));
    font-variant-numeric: tabular-nums;
  }
  .hint,
  .schedule p {
    font-size: 0.78rem;
    line-height: 1.6;
    color: var(--muted-ink);
    margin-block: 10px;
  }
  .brief-events:not(:empty),
  .week-toggle {
    border-top: var(--panel-line);
  }
  .week-toggle {
    min-height: 48px;
    width: 100%;
  }
  .week-toggle span {
    font-size: 0.8125rem;
    font-weight: 500;
    color: var(--muted-ink);
  }
  .week-days button {
    display: grid;
    justify-items: center;
    gap: 3px;
    padding: 6px 0;
    border-radius: 10px;
    min-height: 56px;
  }
  .week-days button[aria-current] {
    outline: 1px solid rgb(var(--v-theme-primary));
    outline-offset: -2px;
  }
  .week-days button[aria-pressed='true'] {
    background: rgb(var(--v-theme-primary));
    color: rgb(var(--v-theme-on-primary));
  }
  .week-days button:focus-visible {
    outline-offset: 2px;
    outline: 2px solid rgb(var(--v-theme-secondary));
  }
  .week-days i {
    width: 5px;
    height: 5px;
    border-radius: 50%;
  }
  .week-days i.filled {
    background: currentColor;
  }
  ul {
    list-style: none;
    padding: 0;
    margin: 10px 0;
  }
  .brief li a {
    flex-direction: column;
    align-items: start;
    padding: 6px 0;
  }
  li strong {
    color: rgb(var(--v-theme-on-surface));
  }
  @media (max-width: 1079px) {
    .brief {
      display: grid;
      grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
      gap: 0 24px;
    }
    .brief header,
    .brief .figures,
    .brief .hint {
      grid-column: 1;
    }
    .brief-events {
      grid-column: 2;
      grid-row: 1/3;
      align-self: center;
    }
    .week-toggle {
      grid-row: 3;
      grid-column: 2;
    }
    .schedule {
      grid-column: 1/-1;
    }
  }
  @media (max-width: 719px) {
    .brief {
      display: block;
    }
    .figures {
      display: flex;
      flex-wrap: wrap;
      justify-content: space-around;
      padding: 5px 0;
      font-size: 0.76rem;
    }
    .figures strong {
      font-size: 1.05rem;
    }
    .hint {
      margin-block: 4px;
    }
    .week-toggle {
      font-size: 0.875rem;
      min-height: 44px;
    }
  }
}
</style>
