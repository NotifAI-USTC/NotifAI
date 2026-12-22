<script setup lang="ts">
import { computed, onMounted, onScopeDispose, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import AgendaEditor from '../components/AgendaEditor.vue'
import AgendaChanges from '../components/AgendaChanges.vue'
import { verificationLabels } from '../components/detailSchedule'
import AppBanner from '../components/AppBanner.vue'
import { useAgenda } from '../composables/useAgenda'
import { useAgendaBrief } from '../composables/useAgendaBrief'
import { useSnackbar } from '../composables/useSnackbar'
import {
  activeDates,
  dateSummary,
  lateReminder,
  exportTasks,
  localMinute,
  matchesView,
  reminderTime,
  taskTypes,
  taskViews,
  type AgendaTask,
  type TaskView,
} from '../utils/agenda'
import { deadlineText } from '../utils/deadlines'
import { formatLocalTimestamp } from '../utils/date'

const agenda = useAgenda()
const route = useRoute()
const snackbar = useSnackbar()
const {
  loading,
  error,
  more,
  today,
  refresh,
  due,
  changed,
  materialChecks,
  news,
  upcoming,
  updates,
  pendingChecks,
} = useAgendaBrief()
const editor = ref<InstanceType<typeof AgendaEditor>>()
const later = ref(false)
const deferred = computed(() => changed.value.filter((task) => task.reviewLater))
const inbox = computed(() =>
  later.value ? deferred.value : changed.value.filter((task) => !task.reviewLater),
)
watch(deferred, (tasks) => {
  if (!tasks.length) later.value = false
})
function review(task: AgendaTask, patch: Partial<AgendaTask>) {
  if (!agenda.update(task, patch)) return
  snackbar.showSuccess(patch.reviewLater ? '已移至稍后核对，提醒时间不变' : '已更新本机待办')
}
const view = ref<TaskView>('全部待办')
const important = ref(false)
const filtersOpen = ref(false)
const guidanceOpen = ref(false)
const source = ref<string | null>(null)
const type = ref<AgendaTask['type'] | null>(null)
const now = ref(localMinute(new Date()))
const visibleCount = ref(40)
const sources = computed(() => [...new Set(agenda.snapshot.tasks.map((task) => task.source))])
const hasFilters = computed(() => important.value || source.value !== null || type.value !== null)
const filtered = computed(() =>
  agenda.snapshot.tasks.filter(
    (task) =>
      (!important.value || task.important) &&
      (!source.value || task.source === source.value) &&
      (!type.value || task.type === type.value),
  ),
)
const views = computed(() =>
  taskViews.map((name) => ({
    name,
    count: filtered.value.filter((task) => matchesView(task, name, now.value)).length,
  })),
)
const visible = computed(() => {
  const items = filtered.value.filter((task) => matchesView(task, view.value, now.value))
  if (view.value === '已完成')
    return items.sort((a, b) => b.completedAt!.localeCompare(a.completedAt!))
  function sortDate(task: AgendaTask) {
    if (task.cancelled) return '9999'
    const point = activeDates(task)[0]
    return task.snoozedUntil > now.value
      ? task.snoozedUntil
      : task.personalDate ||
          (point ? `${point.date}T${point.time || '24:00'}` : task.remindAt || '9999')
  }
  return items.sort(
    (a, b) =>
      Number(b.important) - Number(a.important) ||
      sortDate(a).localeCompare(sortDate(b)) ||
      b.updatedAt.localeCompare(a.updatedAt),
  )
})
const summary = computed(() => [
  {
    title: '已关注 · 今日新增',
    icon: '$rss',
    items: news.value.map((n) => ({ id: n.id, key: n.id, title: n.title })),
  },
  {
    title: '截止 · 今天和明天',
    icon: '$calendarClock',
    items: upcoming.value.map((n) => ({
      id: n.id,
      key: n.key,
      title: `${deadlineText(n.point)} · ${n.title}`,
    })),
  },
  {
    title: '通知更新与待确认变更',
    icon: '$bellRingOutline',
    items: updates.value.map((n) => ({ ...n, key: n.id })),
  },
])
function clearFilters() {
  source.value = null
  type.value = null
  important.value = false
}
function resetFilters() {
  view.value = '全部待办'
  clearFilters()
}
watch(
  () => agenda.scope,
  () => {
    later.value = false
    resetFilters()
  },
)
watch([view, source, type, important], () => {
  visibleCount.value = 40
})
watch(sources, (values) => {
  if (source.value && !values.includes(source.value)) source.value = null
})
function afterSave(task: AgendaTask) {
  if (!visible.value.some((item) => item.id === task.id)) {
    resetFilters()
    if (task.hidden) view.value = '已隐藏'
    else if (task.completedAt) view.value = '已完成'
  }
}
function reminderLabel(task: AgendaTask) {
  const time = reminderTime(task)
  const label =
    task.snoozedUntil > now.value
      ? '稍后处理至'
      : time <= now.value
        ? task.notifiedAt === time
          ? '已在页内提醒'
          : '提醒已到期'
        : task.remindAt
          ? '自定义提醒'
          : '自动提醒'
  return `${label} ${time.replace('T', ' ')}`
}
function snooze(task: AgendaTask) {
  const later = task.snoozedUntil > now.value ? '' : localMinute(new Date(Date.now() + 3600000))
  if (agenda.update(task, { snoozedUntil: later }))
    snackbar.showSuccess(later ? '已推迟提醒一小时，截止日期不变' : '已取消稍后处理')
}
function exportVisible() {
  const message = exportTasks(visible.value)
  snackbar.showInfo(message)
}
function tick() {
  now.value = localMinute(new Date())
}
let timer: number | undefined
watch(
  [() => route.query.task, () => agenda.ready, editor],
  ([id, ready, form]) => {
    if (!ready || !form || typeof id !== 'string') return
    const task = agenda.snapshot.tasks.find((item) => item.id === id)
    if (!task) {
      snackbar.showWarning('当前身份在本设备上没有此待办。')
      return
    }
    resetFilters()
    afterSave(task)
    form.edit(task)
  },
  { flush: 'post' },
)
onMounted(() => {
  timer = window.setInterval(tick, 15000)
  window.addEventListener('focus', tick)
})
onScopeDispose(() => {
  window.clearInterval(timer)
  window.removeEventListener('focus', tick)
})
</script>

<template>
  <div class="agenda">
    <header class="agenda-header">
      <h1 class="agenda-title">我的校园事务</h1>
      <v-btn
        color="primary"
        variant="flat"
        class="new-task"
        min-height="44"
        prepend-icon="$plus"
        :disabled="!agenda.ready"
        @click="editor?.edit()"
        >新建事项</v-btn
      >
    </header>
    <div class="agenda-body">
      <AppBanner v-if="agenda.error" type="error" role="alert">
        {{ agenda.error }} <v-btn variant="text" @click="agenda.reload">重试</v-btn>
      </AppBanner>
      <AppBanner v-if="!agenda.scope" type="warning" role="status"
        >账号状态尚未确认，暂不能读取或保存本机事项。</AppBanner
      >
      <template v-else>
        <section v-if="changed.length" class="changes" aria-labelledby="changes-title">
          <h2 id="changes-title" class="section-title">
            <v-icon icon="$clockAlertOutline" size="22" aria-hidden="true" />
            待核对的变更 · {{ changed.length }} 项
          </h2>
          <div
            v-if="deferred.length"
            class="d-flex flex-wrap ga-2 mt-2"
            role="group"
            aria-label="变更收件箱"
          >
            <v-btn
              variant="tonal"
              :aria-pressed="!later"
              :color="!later ? 'primary' : undefined"
              @click="later = false"
              >待核对 {{ changed.length - deferred.length }}</v-btn
            >
            <v-btn
              variant="tonal"
              :aria-pressed="later"
              :color="later ? 'primary' : undefined"
              @click="later = true"
              >稍后核对 {{ deferred.length }}</v-btn
            >
          </div>
          <p v-if="!inbox.length" class="py-3" role="status">
            变更已移到「稍后核对」，不影响待办提醒。
          </p>
          <div v-for="task in inbox" :key="task.id" class="change">
            <div>
              <h3 class="task-title">
                {{ task.title }}
              </h3>
              <p class="task-source">
                {{ task.source }}<template v-if="task.version"> · 版本 {{ task.version }}</template>
              </p>
              <AgendaChanges
                :task="task"
                :disabled="!agenda.ready"
                @change="review(task, $event)"
              />
              <div class="d-flex flex-wrap ga-2 mt-2">
                <v-btn
                  :disabled="!agenda.ready"
                  variant="text"
                  color="primary"
                  :aria-label="`重新安排：${task.title}`"
                  prepend-icon="$calendarClock"
                  @click="editor?.edit(task)"
                  >重新安排</v-btn
                >
                <v-btn
                  v-if="task.noticeId"
                  variant="text"
                  :to="{
                    name: 'Detail',
                    params: { id: task.noticeId },
                    query: { session: task.sessionId, action: task.actionId },
                  }"
                  >核对通知详情</v-btn
                >
                <v-btn
                  :disabled="!agenda.ready"
                  variant="text"
                  @click="review(task, { reviewLater: !task.reviewLater })"
                  >{{ task.reviewLater ? '移回待核对' : '稍后核对' }}</v-btn
                >
              </div>
            </div>
          </div>
        </section>

        <section class="brief" aria-label="每日简报">
          <header class="brief-heading">
            <div>
              <h2 class="section-title">每日简报</h2>
              <time :datetime="today">{{ today }}</time>
            </div>
            <v-spacer />
            <v-btn
              variant="text"
              color="primary"
              prepend-icon="$refresh"
              :aria-busy="loading"
              :disabled="loading || !agenda.ready"
              @click="refresh"
            >
              {{ loading ? '检查中' : error ? '重试' : more ? '继续检查' : '刷新' }}
            </v-btn>
          </header>
          <AppBanner v-if="error" class="ma-3" type="warning" role="status"
            >{{ error }}。暂用已有内容。</AppBanner
          >
          <div :aria-busy="loading">
            <v-expansion-panels v-for="group in summary" :key="group.title" flat>
              <v-expansion-panel>
                <v-expansion-panel-title class="brief-row">
                  <v-icon :icon="group.icon" color="primary" size="20" aria-hidden="true" />
                  <span>{{ group.title }}</span>
                  <strong class="brief-count">{{ group.items.length }}</strong>
                </v-expansion-panel-title>
                <v-expansion-panel-text>
                  <p v-if="!group.items.length" class="text-body-small text-on-surface-variant">
                    {{ loading ? '正在检查…' : '已加载内容中暂无记录' }}
                  </p>
                  <v-list-item
                    v-for="item in group.items"
                    :key="item.key"
                    class="px-1 py-2 text-body-medium"
                    :to="{ name: 'Detail', params: { id: item.id } }"
                    append-icon="$chevronRight"
                  >
                    {{ item.title }}
                  </v-list-item>
                </v-expansion-panel-text>
              </v-expansion-panel>
            </v-expansion-panels>
          </div>
          <v-expansion-panels v-if="due.length" flat>
            <v-expansion-panel>
              <v-expansion-panel-title class="brief-row">
                <v-icon icon="$clockAlertOutline" color="warning" size="20" aria-hidden="true" />
                <span>本机待办 · 今明两天安排及已逾期</span>
                <strong class="brief-count text-warning">{{ due.length }}</strong>
              </v-expansion-panel-title>
              <v-expansion-panel-text>
                <v-list-item
                  v-for="item in due"
                  :key="item.key"
                  tag="button"
                  type="button"
                  class="w-100 px-1 py-2 text-start"
                  append-icon="$pencil"
                  :disabled="!agenda.ready"
                  :inert="!agenda.ready"
                  @click="editor?.edit(item.task)"
                >
                  <span class="d-block text-body-medium">{{ item.task.title }}</span>
                  <span class="text-body-small text-on-surface-variant">
                    {{ dateSummary([item.point]) }}
                  </span>
                </v-list-item>
              </v-expansion-panel-text>
            </v-expansion-panel>
          </v-expansion-panels>
          <p class="brief-note">只汇总了已加载的内容。{{ more ? '还有历史变更未检查。' : '' }}</p>
        </section>

        <section class="tasks" aria-label="个人待办">
          <div class="task-search">
            <header class="task-tools">
              <h2 class="section-title">个人待办</h2>
              <v-spacer />
              <v-btn
                :variant="filtersOpen || hasFilters ? 'tonal' : 'text'"
                :color="hasFilters ? 'primary-darken-1' : undefined"
                prepend-icon="$filterVariant"
                :aria-expanded="filtersOpen"
                aria-controls="task-filters"
                @click="filtersOpen = !filtersOpen"
                >{{ filtersOpen ? '收起筛选' : '筛选' }}</v-btn
              >
              <v-btn
                variant="text"
                aria-label="导出所选范围 ICS"
                aria-describedby="task-export-note"
                title="导出所选范围 ICS"
                class="task-export"
                :disabled="!visible.length"
                @click="exportVisible"
              >
                <v-icon icon="$fileDownload" size="20" aria-hidden="true" />
                <span class="export-label ms-2">导出所选范围 ICS</span>
              </v-btn>
            </header>
            <div role="search" aria-label="筛选个人待办">
              <v-slide-group
                :model-value="view"
                class="task-views"
                role="group"
                aria-label="时间和状态"
                show-arrows
              >
                <v-slide-group-item v-for="option in views" :key="option.name" :value="option.name">
                  <v-btn
                    :aria-pressed="view === option.name"
                    variant="text"
                    :color="view === option.name ? 'primary-darken-1' : 'on-surface-variant'"
                    rounded="0"
                    class="px-2"
                    @click="view = option.name"
                  >
                    {{ option.name }}
                    <span class="view-count ms-1">{{ option.count }}</span>
                  </v-btn>
                </v-slide-group-item>
              </v-slide-group>
              <v-expand-transition>
                <div
                  v-show="filtersOpen"
                  id="task-filters"
                  class="flex-wrap align-center ga-2 pa-3"
                >
                  <v-select
                    v-model="source"
                    class="task-filter"
                    clearable
                    label="来源"
                    :items="sources"
                    variant="outlined"
                    density="comfortable"
                    hide-details
                  />
                  <v-select
                    v-model="type"
                    class="task-filter"
                    clearable
                    label="类型"
                    :items="taskTypes"
                    variant="outlined"
                    density="comfortable"
                    hide-details
                  />
                  <v-btn
                    :aria-pressed="important"
                    :prepend-icon="important ? '$star' : '$starOutline'"
                    :variant="important ? 'tonal' : 'text'"
                    :color="important ? 'primary-darken-1' : undefined"
                    @click="important = !important"
                    >只看重要</v-btn
                  >
                  <v-btn v-if="hasFilters" variant="text" @click="clearFilters">清除筛选</v-btn>
                </div>
              </v-expand-transition>
            </div>
            <div class="task-status">
              <span role="status">
                {{ view }} · {{ visible.length }} 项
                <template v-if="visible.length && view !== '已完成' && !important">
                  · 重要优先
                </template>
                <template v-if="!filtersOpen && hasFilters">
                  · {{ [source, type, important && '只看重要'].filter(Boolean).join(' · ') }}
                </template>
              </span>
              <v-spacer />
              <v-btn
                variant="text"
                prepend-icon="$bellRingOutline"
                :aria-expanded="guidanceOpen"
                aria-controls="agenda-guidance"
                @click="guidanceOpen = !guidanceOpen"
                >本机提醒与订阅</v-btn
              >
            </div>
            <v-expand-transition>
              <div v-show="guidanceOpen" id="agenda-guidance">
                <p>事项只存在本设备，网页打开时才检查提醒。</p>
                <p id="task-export-note">导出为一次性日历文件，不会自动更新。</p>
                <v-btn to="/user/feeds" variant="text" prepend-icon="$rss">查看日历订阅</v-btn>
              </div>
            </v-expand-transition>
          </div>
          <div v-if="!visible.length" class="empty-tasks">
            <v-icon color="primary" size="40" aria-hidden="true">$calendarCheck</v-icon>
            <p class="my-3">
              {{
                agenda.snapshot.tasks.length
                  ? '当前条件下没有事项'
                  : '可新建个人事项，或在通知详情中加入待办。'
              }}
            </p>
            <v-btn
              v-if="agenda.snapshot.tasks.length && (view !== '全部待办' || hasFilters)"
              variant="tonal"
              @click="resetFilters"
              >查看全部待办</v-btn
            >
          </div>
          <article
            v-for="task in visible.slice(0, visibleCount)"
            :key="task.id"
            :aria-label="task.title"
            class="task"
            :class="{ important: task.important && !task.completedAt }"
          >
            <header class="d-flex align-start ga-1">
              <div class="task-heading">
                <p class="task-source">
                  <strong v-if="matchesView(task, '逾期', now)" class="text-error">逾期</strong>
                  <strong v-if="task.important" class="text-primary">重要</strong>
                  <strong v-if="task.cancelled" class="text-warning">
                    {{ task.changeReason }} · 已停止提醒
                  </strong>
                  <strong v-else-if="task.proposed" class="text-warning">{{
                    task.keptDates ? '已保留原安排 · 下列为新安排' : '安排有变'
                  }}</strong>
                  <strong v-if="task.materialProposal" class="text-warning">材料有变</strong>
                  <span>{{ task.source }} · {{ task.type }}</span>
                  <span v-if="task.completedAt">
                    已完成于 {{ formatLocalTimestamp(task.completedAt) }}
                  </span>
                </p>
                <h3 class="task-title">{{ task.title }}</h3>
              </div>
              <v-btn
                :icon="task.important ? '$star' : '$starOutline'"
                variant="text"
                :aria-label="`重要事项：${task.title}`"
                :aria-pressed="task.important"
                :title="task.important ? '取消重要' : '标为重要'"
                :color="task.important ? 'primary' : 'on-surface-variant'"
                :disabled="!agenda.ready"
                @click="agenda.update(task, { important: !task.important })"
              />
              <v-btn
                variant="text"
                icon="$pencil"
                title="编辑事项"
                :aria-label="`编辑：${task.title}`"
                :disabled="!agenda.ready"
                @click="editor?.edit(task)"
              />
            </header>
            <p v-if="task.location" class="mt-2 text-body-medium">
              <v-icon icon="$pinOutline" size="18" aria-hidden="true" />
              {{ task.location }}
            </p>
            <div
              v-for="(point, index) in task.proposed ?? task.deadlines"
              :key="point.occurrenceId ?? index"
              class="task-point mt-2 text-body-medium"
            >
              <strong>{{ dateSummary([point]) }}</strong>
              <span v-if="!point.time"> · 具体时刻未注明</span>
              <span v-if="point.capacityLimited"> · 额满即止</span>
              <p v-if="!task.cancelled" class="task-source">
                {{ verificationLabels[point.verification ?? 'legacy'] }}
                <template v-if="!activeDates(task).includes(point)"> · 不自动提醒</template>
              </p>
              <details v-if="point.evidence || point.reason">
                <summary>查看原文依据</summary>
                <p>{{ point.evidence }}</p>
                <p>{{ point.reason }}</p>
              </details>
            </div>
            <div class="task-details">
              <span v-if="task.personalConfirm">已个人确认（仅本机）</span>
              <span v-if="task.personalDate" class="personal-date">
                <v-icon icon="$calendarToday" size="18" aria-hidden="true" />
                个人截止 <time :datetime="task.personalDate">{{ task.personalDate }}</time>
              </span>
              <span v-if="!task.completedAt && !task.hidden && reminderTime(task)">
                <v-icon icon="$bellRingOutline" size="18" aria-hidden="true" />
                {{ reminderLabel(task) }}（本地时间）
              </span>
            </div>
            <AppBanner v-if="lateReminder(task)" class="mt-2" type="warning" role="status">
              自定义时间不早于{{
                task.actionKind === 'event' ? '开场' : '截止'
              }}时间，请编辑提醒。已保留原值。
            </AppBanner>
            <AppBanner
              v-if="
                task.noticeId &&
                (task.actionId ? agenda.pendingActions : pendingChecks).has(task.noticeId)
              "
              class="mt-2"
              type="warning"
              role="status"
            >
              未能确认最新日期。{{ task.actionId ? '相关提醒暂停，请刷新重试。' : '' }}
            </AppBanner>
            <AppBanner v-if="materialChecks.has(task.id)" class="mt-2" type="info">
              通知已更新，暂未取得新版材料清单。请打开原通知核对，已有清单未改动。
            </AppBanner>
            <p v-if="task.notes" class="notes mt-2 text-body-medium">{{ task.notes }}</p>
            <v-expansion-panels v-if="task.materials.length" flat class="mt-2">
              <v-expansion-panel>
                <v-expansion-panel-title class="px-1 ga-2">
                  <v-icon icon="$attachment" size="20" aria-hidden="true" />
                  材料清单
                  <strong class="text-primary">
                    {{ task.materials.filter((m) => m.checked).length }}/{{ task.materials.length }}
                  </strong>
                </v-expansion-panel-title>
                <v-expansion-panel-text>
                  <v-checkbox
                    v-for="(material, index) in task.materials"
                    :key="index"
                    :model-value="material.checked"
                    :label="material.text"
                    hide-details
                    color="primary"
                    density="comfortable"
                    :disabled="!agenda.ready"
                    @update:model-value="
                      agenda.update(task, {
                        materials: task.materials.map((m, i) =>
                          index === i ? { ...m, checked: !!$event } : m,
                        ),
                      })
                    "
                  />
                </v-expansion-panel-text>
              </v-expansion-panel>
            </v-expansion-panels>
            <footer class="task-actions">
              <v-btn
                v-if="task.noticeId"
                class="px-2"
                :to="{
                  name: 'Detail',
                  params: { id: task.noticeId },
                  query: { session: task.sessionId, action: task.actionId },
                }"
                variant="text"
                prepend-icon="$fileDocumentOutline"
                >原通知</v-btn
              >
              <v-btn
                v-if="task.originUrl"
                :href="task.originUrl"
                target="_blank"
                rel="noopener noreferrer"
                variant="text"
                class="px-2"
                >查看原文</v-btn
              >
              <v-spacer />
              <v-btn
                v-if="task.hidden"
                variant="tonal"
                :disabled="!agenda.ready"
                @click="agenda.update(task, { hidden: false })"
                >取消隐藏</v-btn
              >
              <template v-else>
                <v-btn
                  v-if="
                    !task.completedAt &&
                    !task.cancelled &&
                    (!task.actionId || activeDates(task).length)
                  "
                  variant="text"
                  prepend-icon="$clockOutline"
                  :disabled="!agenda.ready"
                  @click="snooze(task)"
                  >{{ task.snoozedUntil > now ? '取消稍后' : '稍后 1 小时' }}</v-btn
                >
                <v-btn
                  color="primary-darken-1"
                  variant="tonal"
                  :prepend-icon="task.completedAt ? '$refresh' : '$check'"
                  :disabled="!agenda.ready"
                  @click="
                    agenda.update(task, {
                      completedAt: task.completedAt ? null : new Date().toISOString(),
                    })
                  "
                  >{{ task.completedAt ? '恢复待办' : '完成归档' }}</v-btn
                >
              </template>
            </footer>
          </article>
          <v-btn
            v-if="visible.length > visibleCount"
            block
            variant="tonal"
            @click="visibleCount += 40"
            >显示更多</v-btn
          >
        </section>
      </template>
    </div>
    <AgendaEditor ref="editor" @saved="afterSave" />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .agenda {
    max-width: var(--page-width);
    padding: clamp(18px, 3vw, 32px) var(--page-gutter) 32px;
    margin-inline: auto;
    overflow-wrap: anywhere;
    font-variant-numeric: tabular-nums;
    --task-pad: clamp(12px, 1.8vw, 24px);
  }
  .agenda-header,
  .brief-heading,
  .task-tools,
  .task-status,
  .task-details,
  .task-source,
  .task-actions,
  #task-filters {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  .agenda-header {
    justify-content: space-between;
    margin-block-end: 20px;
  }
  .agenda-title {
    font-size: var(--page-heading);
    font-weight: 700;
    line-height: 1.35;
  }
  .agenda-body {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    gap: 16px;
    align-items: start;
  }
  .agenda-body > * {
    grid-column: 1 / -1;
    min-width: 0;
  }
  .brief,
  .tasks,
  .changes {
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
    background: rgb(var(--v-theme-surface));
    overflow: hidden;
  }
  .section-title {
    font-size: 1.1875rem;
    font-weight: 650;
    line-height: 1.4;
  }
  .changes {
    padding: 16px var(--task-pad) 0;
    border-inline-start: 4px solid rgb(var(--v-theme-warning));
  }
  .changes .section-title {
    color: rgb(var(--v-theme-warning));
  }
  .change {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
    padding-block: 14px;
    line-height: 1.65;
    font-size: 0.9375rem;
  }
  .change > div {
    flex: 1 1 32rem;
    min-width: 0;
  }
  .change + .change,
  .task,
  .brief :deep(.v-expansion-panel-title),
  .brief-note {
    border-block-start: var(--panel-line);
  }
  .brief-note,
  .brief-heading time,
  .task-status,
  .task-source {
    color: var(--muted-ink);
    font-size: 0.8125rem;
    line-height: 1.6;
  }
  .brief-heading {
    padding: 16px var(--task-pad);
  }
  .brief-heading time {
    display: block;
    margin-block-start: 4px;
  }
  .brief .brief-row {
    gap: 10px;
    padding: 12px var(--task-pad);
    min-height: 54px;
    line-height: 1.5;
    font-size: 0.9375rem;
  }
  .brief-count {
    margin-inline-start: auto;
    flex-shrink: 0;
    font-size: 1.125rem;
    font-weight: 650;
  }
  .brief :deep(.v-expansion-panel-title__icon) {
    margin-inline-start: 0;
  }
  .brief-note {
    padding: 12px var(--task-pad);
    background: rgba(var(--v-theme-on-surface), 0.025);
  }
  .agenda-body :deep(.v-btn--icon) {
    min-width: 44px;
    min-height: 44px;
  }
  .agenda-body :deep(.v-btn:not(.v-btn--icon)) {
    max-width: 100%;
    min-width: 0;
    min-height: 44px;
    height: auto;
    white-space: normal;
    padding-block: 0.5rem;
  }
  .agenda-body :deep(.v-btn__content) {
    white-space: inherit;
    min-width: 0;
  }
  .agenda-body :is(button, a, input, summary) {
    scroll-margin-block: 96px;
  }
  .task-search,
  .task {
    container-type: inline-size;
  }
  .task-tools {
    padding: 12px var(--task-pad) 4px;
  }
  .task-views {
    padding-inline: 8px;
    border-block-end: var(--panel-line);
  }
  .task-views :deep(.v-slide-group__content) {
    gap: 4px;
    justify-content: space-between;
  }
  .task-views :deep(.v-btn__content) {
    white-space: nowrap;
  }
  .task-views :deep([aria-pressed='true']) {
    box-shadow: inset 0 -3px rgb(var(--v-theme-primary));
    font-weight: 700;
  }
  .view-count {
    font-size: 0.8125rem;
  }
  #task-filters {
    padding: 16px var(--task-pad);
    border-block-end: var(--panel-line);
  }
  .task-filter {
    flex: 1 1 11rem;
    min-width: 0;
  }
  .task-status,
  #agenda-guidance {
    padding-inline: var(--task-pad);
    background: rgba(var(--v-theme-on-surface), 0.025);
  }
  .task-status {
    padding-block: 4px;
    gap: 0 8px;
  }
  #agenda-guidance {
    font-size: 0.875rem;
    line-height: 1.65;
    padding-block-end: 12px;
  }
  .empty-tasks {
    padding: 48px var(--task-pad);
    text-align: center;
    color: var(--muted-ink);
    line-height: 1.6;
  }
  .task {
    padding: 20px var(--task-pad) 14px;
  }
  .task.important {
    box-shadow: inset 4px 0 rgb(var(--v-theme-primary));
  }
  .task-heading {
    min-width: 0;
    flex: 1;
  }
  .task-source {
    gap: 4px 12px;
    margin-block-end: 4px;
  }
  .task-title {
    font-size: 1.125rem;
    line-height: 1.55;
    font-weight: 650;
  }
  .task-details {
    gap: 8px 18px;
    font-size: 0.875rem;
    line-height: 1.65;
    color: var(--muted-ink);
  }
  .task-details:not(:empty) {
    margin-block-start: 12px;
  }
  .personal-date {
    color: rgb(var(--v-theme-primary-darken-1));
    font-weight: 600;
  }
  .task-point {
    padding-inline-start: 12px;
    border-inline-start: 2px solid rgba(var(--v-theme-on-surface), 0.2);
    line-height: 1.65;
  }
  summary {
    cursor: pointer;
    padding-block: 10px;
    min-height: 44px;
    color: rgb(var(--v-theme-primary-darken-1));
  }
  .notes {
    white-space: pre-wrap;
    line-height: 1.65;
  }
  .task-actions {
    justify-content: end;
    gap: 4px;
    margin-block-start: 12px;
  }
  @media (min-width: 960px) {
    .agenda-body {
      grid-template-columns: minmax(0, 1fr) minmax(20rem, 30%);
      grid-auto-flow: dense;
      gap: 20px;
    }
    .brief {
      position: sticky;
      top: 84px;
      grid-column: 2;
    }
    .tasks {
      grid-column: 1;
    }
  }
  @media (max-width: 600px) {
    .agenda-header {
      margin-block-end: 16px;
    }
    .agenda-title {
      font-size: 1.375rem;
    }
    .new-task {
      font-size: 0.875rem;
      padding-inline: 12px;
    }
    .brief-heading {
      padding-block: 8px;
    }
    .brief-heading time {
      margin-block-start: 0;
    }
    .brief .brief-row {
      min-height: 46px;
      padding-block: 8px;
      font-size: 0.875rem;
    }
    .task-title {
      font-size: 1.0625rem;
    }
  }
  @container (max-width: 32rem) {
    .export-label {
      display: none;
    }
    .task-search .task-export {
      min-width: 44px;
      padding-inline: 12px;
    }
    .task-tools,
    .task-status {
      gap: 4px;
    }
    .task-actions :deep(.v-btn),
    .task-tools :deep(.v-btn),
    .task-status :deep(.v-btn) {
      padding-inline: 8px;
    }
  }
}
</style>
