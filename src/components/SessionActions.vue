<script setup lang="ts">
import { computed } from 'vue'
import { useRouter } from 'vue-router'
import { useAgenda } from '../composables/useAgenda'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { useSnackbar } from '../composables/useSnackbar'
import { DiscoveryError } from '../discovery/boundary'
import { actionable, sessionFeedUrl, type Action, type Session } from '../schedule/api'
import { features } from '../schedule/features'
import type { NoticeItem } from '../types/notice'
import { buildNoticeUrl } from '../utils/appUrl'
import { buildMonthIcs, downloadIcs } from '../utils/ics'
import { copyText } from '../utils/share'
import {
  UNKNOWN_AUDIENCE,
  actionTime,
  deadlineState,
  groupActions,
  statusLabels,
  verificationLabels,
} from './detailSchedule'

const props = defineProps<{
  session: Session
  notice: NoticeItem
  selected: string
  now: string
  ordinal: number
}>()
const emit = defineEmits<{ locate: [text: string] }>()
const router = useRouter()
const agenda = useAgenda()
const snackbar = useSnackbar()
const { role } = useCampusPreferences()
const groups = computed(() => groupActions(props.session, role.value, props.selected))
// A single unnamed group needs no heading: its one audience is the placeholder.
const bare = computed(() => groups.value.length === 1 && groups.value[0]!.unknown)
// One action is its own summary; the lead line would repeat it.
const single = computed(() => groups.value.length === 1 && groups.value[0]!.actions.length === 1)
const active = computed(() => props.session.status === 'active')
const event = computed(() => props.session.actions.find((a) => a.kind === 'event' && actionable(a)))
const lead = computed(() => {
  const group = groups.value.find((g) => !g.other || g.priority === 0)
  if (!group) return undefined
  const action =
    group.actions.find((a) => a.id === props.selected) ||
    group.actions.find(
      (a) => actionable(a) && a.kind !== 'publication' && deadlineState(a, props.now) !== '已截止',
    ) ||
    group.actions[0]
  return action && { action, audience: group.audience }
})
const attendance = computed(() => {
  if (!props.session.category || props.ordinal) return ''
  return props.notice.cleanContent.match(/[^。！？\n]{0,80}旁听[^。！？\n]{0,120}/)?.[0] || ''
})
const irreversible = computed(() => {
  if (!props.session.actions.some((action) => action.kind === 'window')) return ''
  return (
    props.notice.cleanContent
      .match(
        /[^。！？\n]{0,50}(?:确认|提交|选定|选择)[^。！？\n]{0,18}(?:不能|无法|不可|不得|不再)[^。！？\n]{0,15}(?:变更|修改|更改|撤回|撤销)[^。！？\n]{0,40}/,
      )?.[0]
      .replace(/\*+/g, '') || ''
  )
})
const origin = computed(
  () =>
    props.session.originUrl ||
    (props.session.noticeId === props.notice.id ? props.notice.originUrl : ''),
)
const sources = computed(() =>
  props.session.sources.length ? props.session.sources : [props.session],
)
const official = computed(() => sources.value[0]?.originUrl || origin.value)
const registration = computed(() => {
  const entries = props.session.actions.filter(
    (a) => a.kind === 'registration' && a.status === 'active',
  )
  const status = props.session.registration
  if (status === '无需报名' || status === '长期有效') return status
  if (!entries.length) return props.session.category ? status : ''
  const states: string[] = entries.map((a) => {
    if (!actionable(a)) return '待核对'
    const state = deadlineState(a, props.now)
    if (state) return state
    return a.startDate || a.evidence.includes('即日起') ? '报名期内' : '尚未到截止日'
  })
  return (
    ['报名期内', '尚未到截止日', '今日截止', '尚未开放', '今日截止，具体时刻未注明', '待核对'].find(
      (s) => states.includes(s),
    ) || '报名已截止'
  )
})
const tasks = computed(() => {
  const ids = new Map<string, string>()
  for (const task of agenda.snapshot.tasks) {
    if (task.actionId) ids.set(task.actionId, task.id)
  }
  return ids
})

function add(action: Action, personalConfirm = false) {
  const id = agenda.addAction(props.session, action, personalConfirm, props.notice)
  if (id) void router.push({ path: '/agenda', query: { task: id } })
  else snackbar.showError(agenda.error || '未能保存事项，请检查本机存储或刷新通知后再试。')
}

function shareUrl() {
  return `${buildNoticeUrl(props.session.noticeId)}?session=${encodeURIComponent(props.session.id)}`
}
async function copyLink(subscription = false) {
  try {
    const url = subscription ? sessionFeedUrl(props.session.id) : shareUrl()
    if (url && (await copyText(url))) {
      snackbar.showSuccess(
        subscription ? '已复制本场订阅地址，请粘贴到日历的订阅功能中。' : '已复制本场链接',
      )
      return
    }
  } catch (error) {
    if (!(error instanceof DiscoveryError)) throw error
    snackbar.showError('无法生成订阅地址，请检查服务配置。')
    return
  }
  snackbar.showError('复制失败，请检查浏览器剪贴板权限。')
}
function download() {
  const a = event.value
  if (!a) return
  const session = props.session
  try {
    const content = buildMonthIcs([
      {
        uid: `session-${session.id}`,
        title: session.title,
        start: a.date,
        beijingTime: a.time || null,
        endDate: a.endDate || undefined,
        endTime: a.endTime || undefined,
        location: [session.campus, session.location].filter(Boolean).join(' '),
        description: [session.source, origin.value, shareUrl()].filter(Boolean).join('\n'),
        revision: a.version,
        updatedAt: session.updatedAt,
      },
    ])
    downloadIcs(`notifai-${session.id}.ics`, content)
  } catch (error) {
    if (!(error instanceof RangeError || error instanceof DOMException)) throw error
    snackbar.showError('未能导出本场日程，请核对原文时间或检查浏览器下载权限。')
  }
}
</script>

<template>
  <section class="session">
    <h2>
      <v-icon icon="$calendarClock" color="primary" size="22" class="me-1" />
      <span v-if="!active" class="text-error">【{{ statusLabels[session.status] }}】</span>
      <span v-if="ordinal">场次 {{ ordinal }} · </span
      >{{
        ordinal || session.category
          ? session.title
          : session.actions.some((a) => a.kind === 'event')
            ? '活动时间'
            : '办理时间'
      }}
    </h2>
    <p v-if="!active" class="text-error">此场次已失效，已停止提醒。</p>
    <p v-else-if="lead && !single" class="lead">
      <template v-if="lead.audience !== UNKNOWN_AUDIENCE">{{ lead.audience }} · </template>
      {{ lead.action.label }}
      <strong>{{ actionTime(lead.action) }}</strong>
      <span v-if="lead.action.status !== 'active'" class="text-error">{{
        statusLabels[lead.action.status]
      }}</span>
      <span v-else-if="!actionable(lead.action)" class="text-warning">{{
        verificationLabels[lead.action.verification]
      }}</span>
    </p>
    <p v-if="session.category" class="location">
      {{
        [
          session.category,
          session.mode,
          session.mode !== '线上' &&
            (!session.campus || !session.location.includes(session.campus)) &&
            (session.campus || '校区未注明'),
          session.location || (session.mode === '线上' ? '平台待核对' : '地点待核对'),
        ]
          .filter(Boolean)
          .join(' · ')
      }}
    </p>
    <dl class="session-facts">
      <div v-if="session.organizer">
        <dt>主办方</dt>
        <dd>{{ session.organizer }}</dd>
      </div>
      <div v-if="session.speaker">
        <dt>报告人</dt>
        <dd>{{ session.speaker }}</dd>
      </div>
      <div v-if="session.category">
        <dt>资格范围</dt>
        <dd>{{ session.audience || '未注明' }}</dd>
      </div>
      <div v-if="active && (registration || session.category)">
        <dt>报名</dt>
        <dd>
          {{ registration || '待核对' }}
          <span v-if="session.actions.some((a) => a.capacityLimited)"> · 名额有限</span>
        </dd>
      </div>
      <div v-if="active && session.category && !event">
        <dt>开场时间</dt>
        <dd>待核对</dd>
      </div>
      <div v-else-if="event && event.id !== lead?.action.id">
        <dt>开场</dt>
        <dd>{{ actionTime(event) }}</dd>
      </div>
    </dl>
    <p v-if="attendance">旁听规则（原文）：{{ attendance }}</p>
    <div class="source-links">
      <v-btn
        v-if="active && registration && registration !== '无需报名' && official"
        :href="official"
        target="_blank"
        rel="noopener noreferrer"
        color="primary"
        variant="flat"
        >{{ registration === '报名已截止' ? '查看主办方说明' : '查看报名方式' }}</v-btn
      >
      <a
        v-if="official && ['线上', '混合'].includes(session.mode)"
        :href="official"
        target="_blank"
        rel="noopener noreferrer"
        >查看入会方式</a
      >
      <template v-for="source in sources" :key="source.noticeId">
        <RouterLink v-if="source.noticeId !== notice.id" :to="'/detail/' + source.noticeId"
          >{{ source.source }}通知</RouterLink
        >
      </template>
    </div>
    <component
      :is="bare ? 'div' : 'details'"
      v-for="group in groups"
      :key="group.audience"
      :open="bare ? undefined : !group.other || group.priority === 0"
      class="role-group"
    >
      <summary v-if="!bare">
        <span>{{ group.other ? '其他角色 · ' : '' }}{{ group.audience }}</span>
        <span class="role-count">{{ group.actions.length }} 项</span>
        <v-icon icon="$chevronRight" size="20" />
      </summary>
      <article
        v-for="a in group.actions"
        :key="a.id"
        class="action"
        :aria-current="a.id === selected ? 'true' : undefined"
      >
        <h3>
          <span v-if="a.status !== 'active'" class="text-error"
            >【{{ statusLabels[a.status] }}】</span
          >
          {{ a.label }}
          <span class="action-date">{{ actionTime(a) }}</span>
        </h3>
        <p class="verification" :class="{ 'text-warning': !active || !actionable(a) }">
          <v-icon
            :icon="active && actionable(a) ? '$checkCircleOutline' : '$alertCircleOutline'"
            size="16"
          />
          {{ verificationLabels[a.verification] }}
          <span v-if="active && deadlineState(a, now)"> · {{ deadlineState(a, now) }}</span>
          <span v-else-if="a.date && !a.time"> · 具体时刻未注明</span>
          <span v-if="a.capacityLimited"> · 名额有限</span>
        </p>
        <p v-if="a.reason" class="verification">{{ a.reason }}</p>
        <div v-if="a.previousDate" class="action-change">
          <strong>时间有变 · {{ session.source }} · 北京时间</strong>
          <p>原 {{ a.previousDate }} {{ a.previousTime || '具体时刻未注明' }}</p>
          <p>
            现
            {{
              active && a.status === 'active'
                ? actionTime(a)
                : statusLabels[active ? a.status : session.status]
            }}
          </p>
          <p v-if="active && a.status === 'active'">请核对自定提醒。</p>
        </div>
        <p v-if="a.kind === 'window' && irreversible" class="action-change">
          原文提醒：{{ irreversible }}
        </p>
        <p v-if="!actionable(a) || !active" class="verification">不用于自动提醒。</p>
        <div v-if="a.kind !== 'publication'" class="action-buttons">
          <v-btn
            v-if="tasks.has(a.id)"
            :to="{ path: '/agenda', query: { task: tasks.get(a.id) } }"
            @click="agenda.addAction(session, a, false, notice)"
            variant="tonal"
            color="primary"
            >查看已有待办</v-btn
          >
          <v-btn
            v-else-if="active && actionable(a)"
            color="primary"
            :variant="a.id === selected ? 'flat' : 'tonal'"
            prepend-icon="$plus"
            :disabled="!agenda.ready"
            @click="add(a)"
          >
            {{
              a.kind === 'event'
                ? '加入活动日历'
                : a.kind === 'registration'
                  ? '加入报名待办'
                  : a.kind === 'window'
                    ? '加入办理时段'
                    : '加入待办'
            }}
          </v-btn>
          <details
            v-else-if="active && a.status === 'active' && a.verification === 'inferred' && a.date"
            class="confirmation"
          >
            <summary>个人确认日期</summary>
            <p>确认后仅用于个人待办。</p>
            <v-btn color="primary" variant="tonal" :disabled="!agenda.ready" @click="add(a, true)"
              >已核对，加入个人待办</v-btn
            >
          </details>
          <v-btn
            v-if="a.noticeId === notice.id && notice.cleanContent && a.evidence"
            color="primary"
            variant="text"
            @click="emit('locate', a.evidence)"
            >核对原句</v-btn
          >
        </div>
      </article>
    </component>
    <div v-if="(ordinal || session.category) && features.events" class="session-export">
      <v-btn variant="text" prepend-icon="$link" @click="copyLink()">复制单场链接</v-btn>
      <details v-if="active && event && session.category && features.calendar">
        <summary>订阅本场活动</summary>
        <p>
          公开日程：{{ session.title }} · {{ actionTime(event) }} ·
          {{ session.location || '地点待核对' }}。含来源，不含个人标记或备注。
        </p>
        <p>订阅由日历客户端定期刷新。</p>
        <div class="d-flex flex-wrap ga-2 mt-2">
          <v-btn variant="tonal" color="primary" @click="copyLink(true)">复制订阅地址</v-btn>
          <v-btn variant="text" @click="download">一次性下载 ICS</v-btn>
        </div>
      </details>
    </div>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .session {
    border-block-start: var(--panel-line);
    padding: var(--reader-gap);
    overflow-wrap: anywhere;
    font-size: 0.9375rem;
    line-height: 1.65;
    font-variant-numeric: tabular-nums;
  }
  h2 {
    font-size: 1.125rem;
    line-height: 1.45;
    margin-block-end: 12px;
  }
  .lead {
    padding-inline-start: 12px;
    margin-block-end: 14px;
    border-inline-start: 3px solid rgb(var(--v-theme-primary));
  }
  .lead strong,
  .action-date {
    display: block;
    color: rgb(var(--v-theme-primary));
  }
  .lead strong {
    font-size: 1.0625rem;
  }
  .location {
    font-weight: 600;
    margin-block-end: 8px;
  }
  .session-facts > div {
    display: grid;
    grid-template-columns: 4.5em minmax(0, 1fr);
    gap: 8px;
    margin-block-end: 6px;
  }
  dt,
  .role-count,
  .verification {
    color: var(--muted-ink);
  }
  .source-links,
  .action-buttons,
  .session-export {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .source-links:not(:empty),
  .action-buttons:not(:empty) {
    margin-block-start: 8px;
  }
  summary {
    cursor: pointer;
    min-block-size: 44px;
    padding-block: 10px;
  }
  summary:hover,
  summary:focus-visible,
  a:not(.v-btn) {
    color: rgb(var(--v-theme-primary));
    text-decoration: underline;
    text-underline-offset: 0.2em;
  }
  .role-group,
  .session-export {
    margin-block-start: 12px;
    border-block-start: var(--panel-line);
  }
  .role-group > summary {
    display: flex;
    align-items: center;
    gap: 6px;
    font-weight: 650;
    font-size: 1rem;
    padding-block: 12px;
  }
  .role-group > summary::-webkit-details-marker {
    display: none;
  }
  .role-group[open] > summary .v-icon {
    transform: rotate(90deg);
  }
  .role-count {
    margin-inline-start: auto;
    white-space: nowrap;
    font-size: 0.875rem;
    font-weight: 500;
  }
  .action {
    position: relative;
    padding: 8px 0 8px 18px;
  }
  .action::before {
    content: '';
    position: absolute;
    inset-block-start: calc(8px + 0.55rem);
    inset-inline-start: 0;
    inline-size: 8px;
    block-size: 8px;
    border-radius: 50%;
    background: rgb(var(--v-theme-primary));
  }
  .action + .action {
    border-block-start: var(--panel-line);
  }
  .action[aria-current] {
    padding-inline-end: 10px;
    background: var(--accent-wash);
    border-radius: 8px;
  }
  .action[aria-current]::before {
    inset-block: 8px;
    inline-size: 3px;
    block-size: auto;
    border-radius: 3px;
  }
  .action h3 {
    font-size: 1rem;
    font-weight: 650;
  }
  .action-date {
    font-weight: 600;
  }
  .verification {
    font-size: 0.875rem;
    margin-block-start: 4px;
  }
  .action-change {
    margin-block: 8px;
    color: rgb(var(--v-theme-warning));
    font-weight: 600;
  }
  .session-export {
    padding-block-start: 12px;
  }
  .session :deep(.v-btn) {
    height: auto;
    min-height: 44px;
    max-width: 100%;
    padding-inline: 12px;
    white-space: normal;
  }
  .confirmation {
    flex-basis: 100%;
    min-inline-size: 0;
  }
  .session :deep(.v-btn__content) {
    white-space: normal;
    min-width: 0;
    padding-block: 0.4rem;
  }
}
</style>
