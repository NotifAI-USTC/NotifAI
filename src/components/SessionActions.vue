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
import { normalizeTrustedNoticeUrl } from '../utils/validation'
import {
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
const poster = computed(() => normalizeTrustedNoticeUrl(props.session.cover))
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
    ['报名期内', '尚未到截止日', '今日截止', '尚未开放', '今日截止，具体时刻请核对', '待核对'].find(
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
  <v-card tag="section" flat border rounded="lg" class="session pa-4 mb-4">
    <h2 class="text-title-medium font-weight-bold">
      <v-icon icon="$calendarClock" size="21" class="me-1" />
      <span v-if="!active">【{{ statusLabels[session.status] }}】</span>
      <span v-if="ordinal">场次 {{ ordinal }} · </span
      >{{ ordinal || session.category ? session.title : '办理时间与依据' }}
    </h2>
    <p v-if="!active" class="mt-1">此场次已失效，不再生成提醒。请核对主办方最新说明。</p>
    <p v-else-if="lead" class="my-3 bg-background rounded-lg pa-3 font-weight-medium">
      {{ lead.audience }} · {{ lead.action.label }} · {{ actionTime(lead.action) }}
      <span v-if="lead.action.status !== 'active'">（{{ statusLabels[lead.action.status] }}）</span>
      <span v-else-if="!actionable(lead.action)"
        >（{{ verificationLabels[lead.action.verification] }}）</span
      >
    </p>
    <p v-if="session.category" class="mt-1">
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
    <p v-if="session.organizer">主办方：{{ session.organizer }}</p>
    <p v-if="session.speaker">报告人：{{ session.speaker }}</p>
    <p v-if="session.category">资格范围：{{ session.audience || '未注明，请查看原文' }}</p>
    <p v-if="active && (registration || session.category)">
      报名：{{ registration || '待核对' }}
      <span v-if="session.actions.some((a) => a.capacityLimited)"> · 余量请查主办方</span>
    </p>
    <p v-if="attendance">旁听规则（原文）：{{ attendance }}</p>
    <p v-if="active && session.category && !event">开场时间待核对，请查看原文或海报。</p>
    <p v-else-if="event && event.id !== lead?.action.id">开场：{{ actionTime(event) }}</p>
    <div class="d-flex align-center flex-wrap ga-2 mt-2">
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
      <a v-if="poster" :href="poster" target="_blank" rel="noopener noreferrer">查看海报原图</a>
      <template v-for="source in sources" :key="source.noticeId">
        <a
          v-if="source.originUrl"
          :href="source.originUrl"
          target="_blank"
          rel="noopener noreferrer"
          >{{ source.source }}原文</a
        >
        <RouterLink v-else-if="source.noticeId !== notice.id" :to="'/detail/' + source.noticeId"
          >{{ source.source }}通知</RouterLink
        >
      </template>
    </div>
    <details
      v-for="group in groups"
      :key="group.audience"
      :open="!group.other || group.priority === 0"
      class="mt-2"
    >
      <summary class="font-weight-bold">
        {{ group.other ? '其他角色 · ' : '' }}{{ group.audience }}
        <v-chip size="small" variant="tonal" class="ms-1">{{ group.actions.length }} 项</v-chip>
      </summary>
      <article
        v-for="a in group.actions"
        :key="a.id"
        class="action py-3"
        :aria-current="a.id === selected ? 'true' : undefined"
      >
        <h3 class="text-title-medium">
          <span v-if="a.status !== 'active'">【{{ statusLabels[a.status] }}】</span>
          {{ a.label }} · {{ actionTime(a) }}
        </h3>
        <p
          class="text-body-medium my-1"
          :class="active && actionable(a) ? 'text-on-surface-variant' : 'text-warning'"
        >
          <v-icon
            :icon="active && actionable(a) ? '$checkCircleOutline' : '$alertCircleOutline'"
            size="16"
          />
          {{ verificationLabels[a.verification] }}
          <span v-if="active && deadlineState(a, now)"> · {{ deadlineState(a, now) }}</span>
          <span v-else-if="a.date && !a.time"> · 具体时刻请核对</span>
          <span v-if="a.capacityLimited"> · 名额有限</span>
        </p>
        <p v-if="a.previousDate" class="font-weight-bold my-1">
          时间有变：原 {{ a.previousDate }} {{ a.previousTime }} → 现 {{ actionTime(a) }}（{{
            session.source
          }}）。请核对自定提醒。
        </p>
        <p v-if="a.reason" class="my-1">{{ a.reason }}</p>
        <p v-if="a.kind === 'window' && irreversible" class="my-1 font-weight-bold">
          原文提醒：{{ irreversible }}
        </p>
        <p v-if="!actionable(a) || !active">不用于自动提醒。</p>
        <div v-if="a.kind !== 'publication'" class="d-flex flex-wrap ga-2 mt-2">
          <v-btn
            v-if="tasks.has(a.id)"
            :to="{ path: '/agenda', query: { task: tasks.get(a.id) } }"
            variant="tonal"
            color="primary"
            >查看已有待办</v-btn
          >
          <v-btn
            v-else-if="active && actionable(a)"
            color="primary"
            variant="tonal"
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
            <p>请先核对原文。确认仅用于自己的待办，不会改动公共日期。</p>
            <v-btn color="primary" variant="tonal" :disabled="!agenda.ready" @click="add(a, true)"
              >已核对，加入个人待办</v-btn
            >
          </details>
        </div>
        <details :open="a.id === selected" class="text-body-medium">
          <summary>查看依据 · 第 {{ a.version }} 版</summary>
          <blockquote
            v-if="a.evidence"
            :cite="origin || undefined"
            class="bg-background rounded pa-3"
          >
            {{ a.evidence }}
          </blockquote>
          <p v-else>暂无可定位的原句，请核对原文、海报或附件。</p>
          <div class="d-flex flex-wrap ga-2 align-center">
            <v-btn
              v-if="a.evidence && a.noticeId === notice.id && notice.cleanContent"
              variant="text"
              color="primary"
              @click="emit('locate', a.evidence)"
              >定位原文</v-btn
            >
            <a v-if="origin" :href="origin" target="_blank" rel="noopener noreferrer">打开原文</a>
            <a v-if="poster" :href="poster" target="_blank" rel="noopener noreferrer">查看原图</a>
          </div>
        </details>
      </article>
    </details>
    <div
      v-if="(ordinal || session.category) && features.events"
      class="d-flex flex-wrap align-center ga-2 mt-1"
    >
      <v-btn variant="text" prepend-icon="$link" @click="copyLink()">复制单场链接</v-btn>
      <details v-if="active && event && session.category && features.calendar">
        <summary>订阅本场活动</summary>
        <p>
          公开日程：{{ session.title }} · {{ actionTime(event) }} ·
          {{ session.location || '地点待核对' }}。含来源，不含个人标记或备注。
        </p>
        <p>在日历客户端添加订阅，更新频率由客户端决定。一次性下载的文件不会自动更新。</p>
        <div class="d-flex flex-wrap ga-2 mt-2">
          <v-btn variant="tonal" color="primary" @click="copyLink(true)">复制订阅地址</v-btn>
          <v-btn variant="text" @click="download">一次性下载 ICS</v-btn>
        </div>
      </details>
    </div>
  </v-card>
</template>

<style scoped>
.session {
  overflow-wrap: anywhere;
  line-height: 1.65;
  font-variant-numeric: tabular-nums;
}
summary {
  cursor: pointer;
  min-height: 44px;
  padding-block: 0.6rem;
}
summary:hover,
a:not(.v-btn) {
  color: rgb(var(--v-theme-primary));
  text-decoration: underline;
}
.session > details,
.action + .action {
  border-top: thin solid rgba(var(--v-border-color), var(--v-border-opacity));
}
.action {
  padding-inline-start: 12px;
  border-inline-start: 3px solid rgb(var(--v-theme-surface-variant));
}
.action[aria-current] {
  border-inline-start: 3px solid rgb(var(--v-theme-primary));
  padding-inline-start: 0.8rem;
}
.session :deep(.v-btn) {
  height: auto;
  min-height: 44px;
  max-width: 100%;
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
</style>
