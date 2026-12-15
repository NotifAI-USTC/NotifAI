<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import ShareDialog from '../components/ShareDialog.vue'
import { fetchNoticeById } from '../utils/request'
import { useResource } from './useResource'
import { mdiMapMarkerOutline, mdiEyeOutline } from '@mdi/js'
import NoticeCard from '../components/NoticeCard.vue'
import type { NoticeItem } from '../types/notice'
import type { Hit } from './api'
import { useRouter } from 'vue-router'
import {
  actionTime,
  deadlineState,
  statusLabels,
  verificationLabels,
} from '../components/detailSchedule'
import { useAgenda } from '../composables/useAgenda'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { actionable, beijingMinute, type Action } from '../schedule/api'
import { features } from '../schedule/features'
import { useUserSettingsStore } from '../stores/userSettings'
import { buildNoticeUrl } from '../utils/appUrl'
import { copyText } from '../utils/share'
import { hitKey, type FeedHit } from './campus'

const props = withDefaults(defineProps<{ hit: FeedHit | Hit; now?: string }>(), {
  now: () => beijingMinute(),
})
const emit = defineEmits<{ preview: [hit: FeedHit, anchor: HTMLElement] }>()
const router = useRouter()
const agenda = useAgenda()
const store = useUserSettingsStore()
const { starredSources, toggleSource } = useCampusPreferences()
const feed = computed(() => ('kind' in props.hit ? props.hit : null))
const activity = computed(() => (feed.value?.kind === 'activity' ? feed.value.session : null))
const session = computed(() => feed.value?.session)
const chosen = computed(() => session.value?.actions.find((a) => a.id === feed.value?.actionId))
const notice = computed<NoticeItem>(() => {
  const hit = props.hit
  const current = session.value
  const prefix = current && current.status !== 'active' ? `【${statusLabels[current.status]}】` : ''
  return {
    id: hit.id,
    title: prefix + (activity.value?.title || hit.title),
    source: hit.source,
    sourceId: hit.sourceId,
    publishDate: hit.publishDate,
    categories: hit.categories,
    contentType: hit.contentType,
    originUrl: hit.originUrl,
    aiSummary: activity.value ? '' : feed.value?.summary || '',
    targetAudience: chosen.value?.audience || current?.audience || hit.targetAudience,
    // Discovery supplies the matched stage separately, not a full deadline list.
    deadline: null,
    coreAction: '',
    cleanContent: '',
    attachments: [],
  }
})
const signups = computed(
  () =>
    activity.value?.actions.filter((a) => a.kind === 'registration' && a.status === 'active') ?? [],
)
const registration = computed(() => (signups.value.length === 1 ? signups.value[0] : undefined))
const registrationState = computed(() => {
  if (!features.dates || activity.value?.status !== 'active') return '报名状态待核对'
  if (signups.value.length && signups.value.every((a) => deadlineState(a, props.now) === '已截止'))
    return '报名已截止'
  if (signups.value.some((a) => !actionable(a))) return '报名状态待核对'
  if (registration.value) {
    const state = deadlineState(registration.value, props.now)
    if (state) return state
  }
  return activity.value.registration || '报名状态待核对'
})
const extra = computed(
  () => session.value?.sources.filter((item) => item.noticeId !== session.value?.noticeId) ?? [],
)
const starred = computed(() => starredSources.value.includes(props.hit.sourceId))
const coverFailed = ref(false)
const message = ref('')
const detail = computed(() => ({
  path: `/detail/${session.value?.noticeId || props.hit.id}`,
  query: { session: session.value?.id, action: chosen.value?.id },
}))
const registrationLink = computed(() => ({
  path: detail.value.path,
  query: { session: session.value?.id, action: registration.value?.id },
}))
const origin = computed(() => session.value?.originUrl || props.hit.originUrl)
const field = new Map(
  Object.entries({
    title: '标题',
    source: '来源',
    aiSummary: '摘要',
    cleanContent: '正文',
    targetAudience: '适用对象',
  }),
)

function canAdd(action?: Action) {
  return features.dates && session.value?.status === 'active' && !!action && actionable(action)
}
function add(action: Action) {
  if (!session.value) return
  const id = agenda.addAction(session.value, action)
  if (id) void router.push({ path: '/agenda', query: { task: id } })
  else message.value = agenda.error || '未能保存，请检查本机存储和账号状态。'
}
const {
  data: shareDetail,
  pending: sharing,
  error: shareError,
  load,
  clear,
} = useResource<NoticeItem>()
watch(() => props.hit, clear, { flush: 'sync' })
function openShare() {
  if (sharing.value) return
  const id = props.hit.id
  void load(async (signal) => {
    const detail = await fetchNoticeById(id, signal)
    if (detail.id !== id) throw new Error('通知不匹配')
    return detail
  })
}
async function share() {
  const item = activity.value
  if (!item) return
  const url = `${buildNoticeUrl(item.noticeId)}?session=${item.id}`
  message.value = (await copyText(url)) ? '已复制本场链接。' : `复制失败，请手动复制：${url}`
}
function preview(event: MouseEvent) {
  if (feed.value && event.currentTarget instanceof HTMLElement)
    emit('preview', feed.value, event.currentTarget)
}
</script>

<template>
  <NoticeCard
    :notice="notice"
    :now="now"
    :is-updated="feed?.updated"
    :is-read="store.isRead(hit.id)"
    :show-read-action="false"
    :source-starred="starred"
    :title-id="feed ? `title-${hitKey(feed)}` : undefined"
    :detail-href="router.resolve(detail).href"
    @source-star="toggleSource"
    @click="router.push(detail)"
    @star="store.toggleStar(hit.id)"
  >
    <template #cover>
      <a
        v-if="activity?.cover && !coverFailed"
        :href="activity.cover"
        target="_blank"
        rel="noopener noreferrer"
        class="cover"
      >
        <img
          :src="activity.cover"
          :alt="`${notice.title}海报，打开原图（新窗口）`"
          loading="lazy"
          referrerpolicy="no-referrer"
          @error="coverFailed = true"
        />
      </a>
    </template>
    <template #tags>
      <v-chip v-if="feed?.category" size="small" variant="tonal">{{ feed.category }}</v-chip>
      <v-chip v-if="feed?.channel" size="small" variant="tonal">{{ feed.channel }}</v-chip>
    </template>
    <div class="px-4 text-body-medium">
      <template v-if="activity">
        <p class="fact font-weight-bold">
          <v-icon icon="$calendarClock" size="18" />
          <span>
            <template v-if="chosen && features.dates && actionable(chosen)">
              开场 <time :datetime="chosen.date">{{ actionTime(chosen) }}</time
              >{{ chosen.time ? '' : ' · 具体时刻待核对' }}
            </template>
            <template v-else>开场时间待核对</template>
          </span>
        </p>
        <p class="fact">
          <v-icon :icon="mdiMapMarkerOutline" size="18" />
          <span>{{
            [
              activity.mode,
              activity.mode !== '线上' &&
                (!activity.campus || !activity.location.includes(activity.campus)) &&
                (activity.campus || '校区未注明'),
              activity.location || (activity.mode === '线上' ? '平台未注明' : '场地未注明'),
            ]
              .filter(Boolean)
              .join(' · ')
          }}</span>
        </p>
        <p v-if="activity.organizer || activity.speaker" class="text-on-surface-variant">
          {{
            [
              activity.organizer && `主办：${activity.organizer}`,
              activity.speaker && `主讲：${activity.speaker}`,
            ]
              .filter(Boolean)
              .join(' · ')
          }}
        </p>
        <p>
          <strong>{{ registrationState }}</strong>
          <span v-if="registration && canAdd(registration)">
            · 报名截止 {{ actionTime(registration) }}</span
          >
          <span v-if="signups.some((a) => a.capacityLimited)"> · 名额有限</span>
        </p>
      </template>
      <p v-else-if="feed?.stage || (features.dates && (chosen || hit.deadline))">
        <strong v-if="feed?.stage === '公示'">公示</strong>
        <strong v-else-if="features.dates && feed?.stage">{{
          (chosen && deadlineState(chosen, now)) || feed.stage
        }}</strong>
        <template v-if="chosen && features.dates">
          {{ feed?.stage ? ' · ' : '' }}{{ chosen.label }} ·
          {{
            actionable(chosen)
              ? `截止 ${actionTime(chosen)}`
              : verificationLabels[chosen.verification]
          }}
          <span v-if="!feed?.stage && deadlineState(chosen, now)">
            · {{ deadlineState(chosen, now) }}</span
          >
        </template>
        <template v-else-if="hit.deadline && features.dates">截止：{{ hit.deadline }}</template>
      </p>
      <p v-if="hit.places.length && !activity">提及：{{ hit.places.join('、') }}</p>
      <strong v-if="feed?.missing.length" class="text-warning"
        >待核对：{{ feed.missing.join('、') }}</strong
      >
      <div
        class="sources d-flex flex-wrap align-center ga-2 text-body-small text-on-surface-variant"
      >
        <details v-if="extra.length">
          <summary>另有 {{ extra.length }} 个来源</summary>
          <p v-for="item in extra" :key="item.noticeId">
            <RouterLink :to="{ path: '/discover', query: { sourceId: item.sourceId } }">{{
              item.source
            }}</RouterLink>
            <a
              v-if="item.originUrl"
              :href="item.originUrl"
              target="_blank"
              rel="noopener noreferrer"
              class="ms-2"
              >原文（新窗口）</a
            >
            <RouterLink v-else :to="`/detail/${item.noticeId}`" class="ms-2">详情</RouterLink>
          </p>
        </details>
        <details
          v-if="hit.reasons.length || hit.matchSnippet || hit.score || origin"
          class="ms-auto"
        >
          <summary>匹配说明</summary>
          <p v-if="hit.reasons.length">{{ hit.reasons.join(' · ') }}</p>
          <p v-if="hit.matchSnippet">
            {{ field.get(hit.matchField) || '摘录' }}：{{ hit.matchSnippet }}
          </p>
          <p>排序分 {{ hit.score }}</p>
          <a v-if="origin" :href="origin" target="_blank" rel="noopener noreferrer">查看来源页面</a>
        </details>
      </div>
      <div v-if="activity" class="d-flex flex-wrap align-center ga-1">
        <v-btn :to="registrationLink" variant="tonal">{{
          activity.registration === '无需报名' ? '参与方式' : '查看报名'
        }}</v-btn>
        <v-btn
          v-if="registration && canAdd(registration) && registrationState !== '报名已截止'"
          variant="text"
          @click="add(registration)"
          >报名提醒</v-btn
        >
        <v-btn
          v-if="origin && ['线上', '混合'].includes(activity.mode)"
          :href="origin"
          target="_blank"
          rel="noopener noreferrer"
          variant="text"
          >入会方式</v-btn
        >
        <v-btn
          v-if="features.calendar && canAdd(chosen)"
          variant="text"
          :to="{ path: '/user/feeds', query: { session: activity.id } }"
          >订阅本场</v-btn
        >
      </div>
      <p v-if="message" role="status">{{ message }}</p>
      <p v-if="shareError" role="alert" class="text-error">无法加载通知详情，请重新点击分享。</p>
    </div>
    <template v-if="activity || (chosen && canAdd(chosen))" #task>
      <v-btn v-if="chosen && canAdd(chosen)" variant="text" color="primary" @click="add(chosen)">{{
        activity ? '加入日历' : '加入待办'
      }}</v-btn>
    </template>
    <template v-if="feed && !activity" #actions>
      <v-btn
        :id="`preview-${hitKey(feed)}`"
        :icon="mdiEyeOutline"
        size="small"
        variant="text"
        aria-label="预览详情"
        title="预览详情"
        @click="preview"
      />
    </template>
    <template #share>
      <v-btn v-if="activity" icon size="small" variant="text" title="复制本场链接" @click="share">
        <v-icon icon="$shareVariant" />
        <span class="sr-only">复制本场链接</span>
      </v-btn>
      <v-btn
        v-else
        icon="$shareVariant"
        size="small"
        variant="text"
        aria-label="分享通知"
        title="分享"
        :loading="sharing"
        @click="openShare"
      />
      <ShareDialog v-if="shareDetail" :notice="shareDetail" @close="clear" />
    </template>
  </NoticeCard>
</template>

<style scoped>
.cover {
  margin-bottom: 8px;
  display: block;
  aspect-ratio: 16 / 9;
  max-height: 12rem;
  width: 100%;
  overflow: hidden;
  border-radius: 8px;
}
.cover img {
  width: 100%;
  height: 100%;
  object-fit: cover;
  display: block;
}
.sources a,
summary {
  cursor: pointer;
  padding-block: 12px;
  min-height: 44px;
  color: inherit;
}
.sources a {
  display: inline-block;
  text-underline-offset: 3px;
}
details[open] {
  flex-basis: 100%;
}
.fact {
  display: flex;
  align-items: baseline;
  gap: 8px;
}
.fact .v-icon {
  align-self: flex-start;
  margin-top: 2px;
}
</style>
