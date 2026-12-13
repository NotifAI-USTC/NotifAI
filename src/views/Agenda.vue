<script setup lang="ts">
import { computed, onMounted, onScopeDispose, ref, watch } from 'vue'
import AgendaEditor from '../components/AgendaEditor.vue'
import AppBanner from '../components/AppBanner.vue'
import { useAgenda } from '../composables/useAgenda'
import { useAgendaBrief } from '../composables/useAgendaBrief'
import { useSnackbar } from '../composables/useSnackbar'
import {
  dateSummary,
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
    return task.snoozedUntil > now.value
      ? task.snoozedUntil
      : task.personalDate ||
          (task.deadlines[0]
            ? `${task.deadlines[0].date}T${task.deadlines[0].time || '24:00'}`
            : task.remindAt || '9999')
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
  if (message) snackbar.showWarning(message)
}
function tick() {
  now.value = localMinute(new Date())
}
let timer: number | undefined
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
    <v-app-bar color="surface" elevation="1">
      <v-app-bar-title><h1 class="text-title-large">我的校园事务</h1></v-app-bar-title>
      <v-btn
        color="primary"
        variant="flat"
        class="me-4"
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
        <v-card tag="section" variant="flat" class="pa-4" aria-label="每日简报">
          <header class="d-flex align-center flex-wrap ga-2">
            <div class="d-flex flex-column flex-sm-row align-sm-center ga-sm-3">
              <h2 class="text-title-large">每日简报</h2>
              <time class="text-body-small text-on-surface-variant" :datetime="today">{{
                today
              }}</time>
            </div>
            <v-spacer />
            <v-btn
              variant="text"
              color="primary"
              prepend-icon="$refresh"
              :loading="loading"
              :disabled="!agenda.ready"
              @click="refresh"
            >
              {{ error ? '重试' : more ? '继续检查' : '刷新' }}
            </v-btn>
          </header>
          <p class="mt-2 text-body-small text-on-surface-variant">
            仅汇总已加载的订阅、收藏和本机事项，数据不完整。{{ more ? '还有历史变更未检查。' : '' }}
          </p>
          <AppBanner v-if="error" class="mt-2" type="warning" role="status"
            >{{ error }}。暂用已有内容。</AppBanner
          >
          <div class="brief-grid mt-3" :aria-busy="loading">
            <v-expansion-panels v-for="group in summary" :key="group.title" flat>
              <v-expansion-panel bg-color="background">
                <v-expansion-panel-title class="px-3 ga-2">
                  <v-icon :icon="group.icon" color="on-surface-variant" size="20" aria-hidden="true" />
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
                    class="px-1 py-2 text-body-medium text-primary-darken-1"
                    :to="{ name: 'Detail', params: { id: item.id } }"
                    append-icon="$chevronRight"
                  >
                    {{ item.title }}
                  </v-list-item>
                </v-expansion-panel-text>
              </v-expansion-panel>
            </v-expansion-panels>
          </div>
          <v-expansion-panels v-if="due.length" flat class="mt-3">
            <v-expansion-panel bg-color="background">
              <v-expansion-panel-title class="px-3 ga-2">
                <v-icon icon="$clockAlertOutline" color="primary" size="20" aria-hidden="true" />
                <span class="text-body-medium">本机待办 · 今明两天截止及已逾期</span>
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
        </v-card>

        <AppBanner v-for="task in changed" :key="task.id" type="warning" role="status">
          <div class="text-on-surface">
            <strong>{{ task.title }} · 截止时间有变</strong>
            <p class="mt-2">原日期：{{ dateSummary(task.deadlines) }}</p>
            <p>新日期：{{ dateSummary(task.proposed ?? []) }}</p>
            <p class="text-body-small mb-2">确认并保存前，仍按原日期安排。</p>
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
          <v-card variant="flat" class="pa-3 pa-sm-4 mb-3">
            <header class="d-flex flex-wrap align-center ga-2 mb-2">
              <h2 class="text-title-large">个人待办</h2>
              <v-spacer />
              <v-btn
                variant="text"
                color="primary-darken-1"
                prepend-icon="$fileDownload"
                :disabled="!visible.length"
                @click="exportVisible"
                >导出所选范围 ICS</v-btn
              >
            </header>
            <div role="search" aria-label="筛选个人待办" class="task-search">
              <div role="group" aria-label="时间和状态" class="task-views ga-1">
                <v-btn
                  v-for="option in views"
                  :key="option.name"
                  :aria-pressed="view === option.name"
                  :variant="view === option.name ? 'tonal' : 'text'"
                  :color="view === option.name ? 'primary-darken-1' : undefined"
                  class="px-1"
                  height="48"
                  @click="view = option.name"
                >
                  <span class="d-flex flex-column align-center">
                    {{ option.name }}
                    <span class="text-label-small">{{ option.count }}</span>
                  </span>
                </v-btn>
              </div>
              <v-divider class="my-3" />
              <div class="d-flex flex-wrap align-center ga-2">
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
                  color="primary-darken-1"
                  @click="important = !important"
                  >只看重要</v-btn
                >
                <v-btn v-if="hasFilters" variant="text" @click="clearFilters">清除筛选</v-btn>
              </div>
            </div>
            <p class="text-body-small text-on-surface-variant mt-3">
              <strong role="status">{{ view }} · {{ visible.length }} 项。</strong>
              仅保存在本机当前身份下，不跨设备同步。网页打开时才会检查提醒。
            </p>
          </v-card>
          <v-card v-if="!visible.length" variant="flat" class="text-center pa-6">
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
          </v-card>
          <v-card
            v-for="task in visible.slice(0, visibleCount)"
            :key="task.id"
            tag="article"
            variant="flat"
            :aria-label="task.title"
            class="mb-3 pa-3 pa-sm-4"
          >
            <header class="d-flex align-center ga-2">
              <v-btn
                :icon="task.important ? '$star' : '$starOutline'"
                variant="text"
                :aria-label="`重要事项：${task.title}`"
                :aria-pressed="task.important"
                :color="task.important ? 'primary' : undefined"
                :disabled="!agenda.ready"
                @click="agenda.update(task, { important: !task.important })"
              />
              <div class="task-heading">
                <h3 class="text-title-medium">{{ task.title }}</h3>
                <p class="text-on-surface-variant text-body-small">
                  {{ task.source }} · {{ task.type
                  }}<template v-if="task.completedAt">
                    · 已完成于 {{ formatLocalTimestamp(task.completedAt) }}</template
                  >
                </p>
              </div>
              <v-spacer />
              <v-btn
                variant="text"
                icon="$pencil"
                :aria-label="`编辑：${task.title}`"
                :disabled="!agenda.ready"
                @click="editor?.edit(task)"
              />
            </header>
            <div class="d-flex flex-wrap ga-2 align-center mt-2">
              <v-chip v-if="matchesView(task, '逾期', now)" color="error">逾期</v-chip>
              <v-chip v-if="task.personalDate" color="primary"
                >个人截止 {{ task.personalDate }}</v-chip
              >
              <span v-if="reminderTime(task) && !task.completedAt && !task.hidden">
                {{
                  task.snoozedUntil > now
                    ? '稍后处理至'
                    : reminderTime(task) <= now
                      ? '提醒已到期'
                      : '提醒'
                }}
                {{ reminderTime(task).replace('T', ' ') }}
              </span>
            </div>
            <p
              v-for="(point, index) in task.deadlines"
              :key="point.occurrenceId ?? index"
              class="mt-1"
            >
              <strong>{{ point.date }} {{ point.time }}</strong> · {{ point.label }}
              {{ point.audience }}
            </p>
            <AppBanner
              v-if="task.noticeId && pendingChecks.has(task.noticeId)"
              class="mt-2"
              type="warning"
              role="status"
            >
              未能确认最新日期，请核对原通知。
            </AppBanner>
            <p v-if="task.notes" class="notes mt-2">{{ task.notes }}</p>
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
            <footer class="d-flex justify-end align-center flex-wrap ga-1 mt-2">
              <v-btn
                v-if="task.noticeId"
                class="me-auto"
                :to="{ name: 'Detail', params: { id: task.noticeId } }"
                variant="text"
                prepend-icon="$fileDocumentOutline"
                >原通知</v-btn
              >
              <v-btn
                v-if="task.hidden"
                variant="tonal"
                :disabled="!agenda.ready"
                @click="agenda.update(task, { hidden: false })"
                >取消隐藏</v-btn
              >
              <template v-else>
                <v-btn
                  v-if="!task.completedAt"
                  variant="text"
                  prepend-icon="$clockOutline"
                  :disabled="!agenda.ready"
                  @click="snooze(task)"
                  >{{ task.snoozedUntil > now ? '取消稍后' : '稍后 1 小时' }}</v-btn
                >
                <v-btn
                  color="primary"
                  variant="tonal"
                  prepend-icon="$check"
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
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 16rem), 1fr));
    gap: 0.75rem;
  }
  .brief-grid > * {
    min-width: 0;
    align-self: start;
  }
  .task-search {
    container-type: inline-size;
  }
  .task-views {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
  }
  @container (min-width: 45rem) {
    .task-views {
      grid-template-columns: repeat(9, minmax(0, 1fr));
    }
  }
  .task-filter {
    flex: 1 1 8rem;
    min-width: 0;
  }
  .task-heading {
    min-width: 0;
  }
  .notes {
    white-space: pre-wrap;
  }
}
</style>
