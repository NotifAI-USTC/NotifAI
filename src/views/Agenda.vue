<script setup lang="ts">
import { computed, onMounted, onScopeDispose, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import AgendaEditor from '../components/AgendaEditor.vue'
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
  news,
  upcoming,
  updates,
  pendingChecks,
} = useAgendaBrief()
const editor = ref<InstanceType<typeof AgendaEditor>>()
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
watch(() => agenda.scope, resetFilters)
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
    <v-app-bar color="surface" elevation="0" border="b">
      <v-app-bar-title><h1 class="agenda-title">我的校园事务</h1></v-app-bar-title>
      <v-btn
        color="primary"
        variant="flat"
        class="new-task me-3"
        min-height="44"
        prepend-icon="$plus"
        :disabled="!agenda.ready"
        @click="editor?.edit()"
        >新建事项</v-btn
      >
    </v-app-bar>
    <v-container class="agenda-body d-flex flex-column ga-4">
      <AppBanner v-if="agenda.error" type="error" role="alert">
        {{ agenda.error }} <v-btn variant="text" @click="agenda.reload">重试</v-btn>
      </AppBanner>
      <AppBanner v-if="!agenda.scope" type="warning" role="status"
        >账号状态尚未确认，暂不能读取或保存本机事项。</AppBanner
      >
      <template v-else>
        <v-card
          tag="section"
          variant="flat"
          border
          rounded="lg"
          class="brief"
          aria-label="每日简报"
        >
          <header class="d-flex align-center flex-wrap ga-2 px-3 px-sm-4 pt-2">
            <div class="d-flex flex-wrap align-center ga-2">
              <h2 class="section-title">每日简报</h2>
              <time class="text-body-small text-on-surface-variant" :datetime="today">{{
                today
              }}</time>
            </div>
            <v-spacer />
            <v-btn
              variant="text"
              prepend-icon="$refresh"
              :loading="loading"
              :disabled="!agenda.ready"
              @click="refresh"
            >
              {{ error ? '重试' : more ? '继续检查' : '刷新' }}
            </v-btn>
          </header>
          <AppBanner v-if="error" class="ma-3" type="warning" role="status"
            >{{ error }}。暂用已有内容。</AppBanner
          >
          <div class="brief-grid" :aria-busy="loading">
            <v-expansion-panels v-for="group in summary" :key="group.title" flat>
              <v-expansion-panel bg-color="background">
                <v-expansion-panel-title class="px-3 ga-2">
                  <v-icon
                    :icon="group.icon"
                    color="on-surface-variant"
                    size="20"
                    aria-hidden="true"
                  />
                  <span class="text-body-medium">{{ group.title }}</span>
                  <v-chip size="small" color="on-surface-variant">{{ group.items.length }}</v-chip>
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
          <v-expansion-panels v-if="due.length" flat class="px-3 px-sm-4 pb-2">
            <v-expansion-panel bg-color="background">
              <v-expansion-panel-title class="px-3 ga-2">
                <v-icon
                  icon="$clockAlertOutline"
                  color="on-surface-variant"
                  size="20"
                  aria-hidden="true"
                />
                <span class="text-body-medium">本机待办 · 今明两天安排及已逾期</span>
                <v-chip size="small" color="primary-darken-1">{{ due.length }}</v-chip>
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
          <p class="px-3 px-sm-4 pb-3 text-body-small text-on-surface-variant">
            仅汇总已加载的订阅、收藏和本机事项，数据不完整。{{ more ? '还有历史变更未检查。' : '' }}
          </p>
        </v-card>

        <AppBanner v-for="task in changed" :key="task.id" type="warning" role="status">
          <div class="text-on-surface">
            <strong
              >{{ task.title }} · {{ task.cancelled ? task.changeReason : '安排有变' }}</strong
            >
            <p>
              {{ task.source }}<template v-if="task.version"> · 版本 {{ task.version }}</template>
            </p>
            <p class="mt-2">原日期：{{ dateSummary(task.deadlines) }}</p>
            <p v-if="!task.cancelled">新日期：{{ dateSummary(task.proposed ?? []) }}</p>
            <p v-if="task.proposed?.[0]?.evidence">最新依据：{{ task.proposed[0].evidence }}</p>
            <p class="text-body-small mb-2">
              {{
                task.cancelled ? '该事项已停止提醒。' : '旧时间不再触发自动提醒。'
              }}个人设置、材料和备注已保留。
            </p>
          </div>
          <v-btn
            :disabled="!agenda.ready"
            variant="tonal"
            color="primary-darken-1"
            :aria-label="`重新安排：${task.title}`"
            prepend-icon="$calendarClock"
            @click="editor?.edit(task)"
            >重新安排</v-btn
          >
        </AppBanner>

        <section aria-label="个人待办">
          <v-card variant="flat" border rounded="lg" class="task-search mb-3">
            <header class="d-flex flex-wrap align-center ga-2 px-3 px-sm-4 pt-2">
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
                    :variant="view === option.name ? 'tonal' : 'text'"
                    :color="view === option.name ? 'primary-darken-1' : 'on-surface-variant'"
                    rounded="lg"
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
            <v-divider />
            <div class="d-flex align-center flex-wrap ga-2 px-3 px-sm-4">
              <span class="text-body-medium" role="status">
                {{ view }} · {{ visible.length }} 项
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
              <div v-show="guidanceOpen" id="agenda-guidance" class="px-4 pb-3 text-body-medium">
                <p>
                  事项仅保存在本设备，不跨设备同步。网页打开时检查提醒，没有通知权限时仍可使用页内提醒。
                </p>
                <p id="task-export-note">一次性下载的日历文件不会自动更新。</p>
                <v-btn to="/user/feeds" variant="text" prepend-icon="$rss">查看日历订阅</v-btn>
              </div>
            </v-expand-transition>
          </v-card>
          <v-card
            v-if="!visible.length"
            variant="flat"
            border
            rounded="lg"
            class="text-center pa-6"
          >
            <v-icon color="on-surface-variant" size="40" aria-hidden="true">$calendarCheck</v-icon>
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
          </v-card>
          <v-card
            v-for="task in visible.slice(0, visibleCount)"
            :key="task.id"
            tag="article"
            variant="flat"
            border
            rounded="lg"
            :aria-label="task.title"
            class="task mb-3 pa-3 pa-sm-4"
          >
            <header class="d-flex align-start ga-1">
              <div class="task-heading">
                <h3 class="task-title">{{ task.title }}</h3>
                <p class="text-on-surface-variant text-body-small mt-1">
                  {{ task.source }} · {{ task.type
                  }}<template v-if="task.completedAt">
                    · 已完成于 {{ formatLocalTimestamp(task.completedAt) }}</template
                  >
                </p>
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
            <div class="task-details">
              <strong v-if="task.cancelled" class="text-warning"
                >{{ task.changeReason }} · 已停止提醒</strong
              >
              <strong v-else-if="task.proposed" class="text-warning">安排有变</strong>
              <span v-if="task.personalConfirm">已个人确认（仅本机）</span>
              <v-chip v-if="matchesView(task, '逾期', now)" color="error" label>逾期</v-chip>
              <span v-if="task.personalDate" class="font-weight-medium text-on-surface">
                <v-icon icon="$calendarToday" size="18" aria-hidden="true" />
                个人截止 {{ task.personalDate }}
              </span>
              <span v-if="reminderTime(task) && !task.completedAt && !task.hidden">
                <v-icon icon="$clockOutline" size="18" aria-hidden="true" />
                {{
                  task.snoozedUntil > now
                    ? '稍后处理至'
                    : reminderTime(task) <= now
                      ? task.notifiedAt === reminderTime(task)
                        ? '已在页内提醒'
                        : '提醒已到期'
                      : task.remindAt
                        ? '自定义提醒'
                        : '自动提醒'
                }}
                {{ reminderTime(task).replace('T', ' ') }}（本地时间）
              </span>
            </div>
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
              <span v-if="!point.time"> · 具体时刻请核对</span>
              <span v-if="point.capacityLimited"> · 额满即止</span>
              <p
                v-if="
                  !task.personalConfirm && !task.cancelled && !activeDates(task).includes(point)
                "
              >
                {{
                  point.verification && point.verification !== 'legacy'
                    ? '时间待核对'
                    : '旧版日期，待核对'
                }}
                · 不自动提醒
              </p>
              <details v-if="point.evidence || point.reason">
                <summary>查看原文依据</summary>
                <p>{{ point.evidence }}</p>
                <p>{{ point.reason }}</p>
              </details>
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
              未能确认最新日期，请核对原通知。{{
                task.actionId ? '相关提醒暂停，请刷新重试。' : ''
              }}
            </AppBanner>
            <p v-if="task.notes" class="notes mt-2 text-body-medium">{{ task.notes }}</p>
            <v-expansion-panels v-if="task.materials.length" flat class="mt-3">
              <v-expansion-panel bg-color="background">
                <v-expansion-panel-title class="px-3 ga-2">
                  <v-icon icon="$attachment" size="20" aria-hidden="true" />
                  材料清单
                  <v-chip size="small" color="primary-darken-1">
                    {{ task.materials.filter((m) => m.checked).length }}/{{ task.materials.length }}
                  </v-chip>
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
            <v-divider class="mt-3" />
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
          </v-card>
          <v-btn
            v-if="visible.length > visibleCount"
            block
            variant="tonal"
            @click="visibleCount += 40"
            >显示更多</v-btn
          >
        </section>
      </template>
    </v-container>
    <AgendaEditor ref="editor" @saved="afterSave" />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .agenda-body {
    max-width: 68rem;
    overflow-wrap: anywhere;
  }
  .brief-grid {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 17rem), 1fr));
    padding: 8px 16px;
    gap: 8px;
    align-items: start;
  }
  .brief-grid > * {
    min-width: 0;
  }
  .brief :deep(.v-expansion-panel-title) {
    min-height: 48px;
    line-height: 1.5;
    padding-block: 8px;
  }
  .brief :deep(.v-expansion-panel-title .v-chip) {
    flex-shrink: 0;
    font-variant-numeric: tabular-nums;
  }
  .section-title {
    font-size: 1.25rem;
    font-weight: 600;
    line-height: 1.35;
  }
  .agenda-title {
    font-size: clamp(1.125rem, 4vw, 1.375rem);
    line-height: 1.2;
    font-weight: 500;
    white-space: normal;
  }
  @media (max-width: 600px) {
    .agenda-title {
      font-size: min(1.375rem, 6vw);
    }
    .new-task {
      font-size: min(0.875rem, 4.5vw);
      padding-inline: 12px;
    }
    .brief-grid {
      padding-inline: 12px;
      gap: 4px;
    }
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
  .task-views {
    padding: 4px 8px 8px;
  }
  .task-views :deep(.v-slide-group__content) {
    gap: 4px;
    justify-content: space-between;
    padding: 4px;
  }
  .task-views :deep(.v-btn__content) {
    white-space: nowrap;
  }
  .view-count {
    font-size: 0.8125rem;
    font-variant-numeric: tabular-nums;
  }
  #task-filters {
    display: flex;
  }
  .task-filter {
    flex: 1 1 11rem;
    min-width: 0;
  }
  .task-heading {
    min-width: 0;
    flex: 1;
  }
  .task-title {
    font-size: 1.0625rem;
    line-height: 1.5;
    font-weight: 600;
  }
  .task-details {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 16px;
    font-size: 0.875rem;
    color: rgb(var(--v-theme-on-surface-variant));
    font-variant-numeric: tabular-nums;
  }
  .task-details:not(:empty) {
    margin-top: 12px;
  }
  .task-point {
    padding-inline-start: 12px;
    border-inline-start: 3px solid rgba(var(--v-theme-on-surface), 0.2);
  }
  summary {
    cursor: pointer;
    padding-block: 10px;
    min-height: 44px;
    color: rgb(var(--v-theme-on-surface-variant));
  }
  .notes {
    white-space: pre-wrap;
  }
  .task-actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: end;
    gap: 4px;
    margin-top: 8px;
  }
  @container (max-width: 32rem) {
    .export-label {
      display: none;
    }
    .task-search .task-export {
      min-width: 44px;
      padding-inline: 12px;
    }
    .task-actions :deep(.v-btn) {
      padding-inline: 8px;
    }
  }
}
</style>
