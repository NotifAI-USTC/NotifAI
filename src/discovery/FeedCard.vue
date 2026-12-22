<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import ShareDialog from '../components/ShareDialog.vue'
import { fetchNoticeById } from '../utils/request'
import { useResource } from './useResource'
import { mdiEyeOutline, mdiMapMarkerOutline, mdiOpenInNew } from '@mdi/js'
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
import MatchText from './MatchText.vue'

const props = withDefaults(defineProps<{ hit: FeedHit | Hit; now?: string; query?: string }>(), {
  now: () => beijingMinute(),
  query: '',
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
    matchSnippet: activity.value || feed.value?.summary ? null : hit.matchSnippet,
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
const matchLabels: Record<string, string> = {
  title: '标题',
  source: '来源',
  aiSummary: '摘要',
  cleanContent: '正文',
  targetAudience: '适用对象',
}
const matchLabel = computed(() =>
  Object.hasOwn(matchLabels, props.hit.matchField) ? matchLabels[props.hit.matchField] : '摘录',
)

// Only highlight aliases the server actually found in this record. Keep all
// evidence as text, including unrecognized reason formats from older servers.
const evidence = computed(() => {
  const terms = []
  const aliases = []
  for (const reason of props.hit.reasons) {
    const match = reason.match(
      /^(?:标题|来源|AI 摘要|摘要|正文|适用对象|面向对象)包含：(.{1,160})$/u,
    )
    if (!match) continue
    const [original, alias] = match[1]!.split(' → ')
    if (alias) aliases.push(match[1])
    terms.push(alias || original)
  }
  return { query: [props.query, ...terms].join(' ').trim(), aliases: aliases.join('、') }
})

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
    :query="evidence.query"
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
      <span v-if="feed?.category || feed?.channel" class="classification">
        {{ [feed.category, feed.channel].filter(Boolean).join(' · ') }}
      </span>
    </template>
    <div class="hit-details px-4">
      <template v-if="activity">
        <div class="event-facts">
          <p class="fact event-start">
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
        </div>
        <p v-if="activity.organizer || activity.speaker" class="organizer">
          {{
            [
              activity.organizer && `主办：${activity.organizer}`,
              activity.speaker && `主讲：${activity.speaker}`,
            ]
              .filter(Boolean)
              .join(' · ')
          }}
        </p>
        <p class="registration">
          <strong>{{ registrationState }}</strong>
          <span v-if="registration && canAdd(registration)">
            · 报名截止 {{ actionTime(registration) }}</span
          >
          <span v-if="signups.some((a) => a.capacityLimited)"> · 名额有限</span>
        </p>
      </template>
      <p
        v-else-if="
          feed?.stage === '公示' || (features.dates && (feed?.stage || chosen || hit.deadline))
        "
        class="fact deadline"
      >
        <v-icon :icon="feed?.stage === '公示' ? '$bullhornOutline' : '$calendarClock'" size="18" />
        <span>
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
          <template v-else-if="hit.deadline && features.dates">
            {{ feed?.stage ? ' · ' : '' }}截止：<time :datetime="hit.deadline">{{
              hit.deadline
            }}</time>
          </template>
        </span>
      </p>
      <p v-if="hit.places.length && !activity" class="fact places">
        <v-icon :icon="mdiMapMarkerOutline" size="18" />
        <span>提及：{{ hit.places.join('、') }}</span>
      </p>
      <p v-if="feed?.missing.length" class="fact text-warning">
        <v-icon icon="$alertCircleOutline" size="18" />
        <strong>待核对：{{ feed.missing.join('、') }}</strong>
      </p>
      <p v-if="evidence.aliases">
        相关词匹配 · <MatchText :text="evidence.aliases" :query="evidence.query" />
      </p>
      <div v-if="extra.length || hit.reasons.length || hit.matchSnippet || origin" class="sources">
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
        <details v-if="hit.reasons.length || hit.matchSnippet">
          <summary>匹配说明</summary>
          <p v-if="hit.reasons.length">
            <MatchText :text="hit.reasons.join(' · ')" :query="evidence.query" />
          </p>
          <p v-if="hit.matchSnippet">
            {{ matchLabel }}：<MatchText :text="hit.matchSnippet" :query="evidence.query" />
          </p>
          <p v-if="chosen?.evidence">
            时间原句 · <MatchText :text="chosen.evidence" :query="evidence.query" />
          </p>
        </details>
        <a v-if="origin" :href="origin" target="_blank" rel="noopener noreferrer" class="original">
          查看来源页面<v-icon :icon="mdiOpenInNew" size="15" />
          <span class="sr-only">（新窗口）</span>
        </a>
      </div>
      <div v-if="activity" class="event-actions">
        <v-btn :to="registrationLink" variant="tonal" color="primary-darken-1">{{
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
@layer notifai-components {
  .cover {
    margin-block-end: 12px;
    display: block;
    aspect-ratio: 16 / 9;
    max-height: 12rem;
    width: 100%;
    overflow: hidden;
    border-radius: 10px;
    background: var(--accent-wash);
  }
  .cover img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
  }
  .classification {
    color: rgb(var(--v-theme-primary-darken-1));
    font-size: 0.8125rem;
    font-weight: 600;
    margin-inline-end: 4px;
  }
  .hit-details {
    font-size: 0.875rem;
    line-height: 1.6;
    overflow-wrap: anywhere;
  }
  .fact {
    display: flex;
    gap: 8px;
    align-items: flex-start;
  }
  .fact .v-icon {
    margin-block-start: 2px;
    flex-shrink: 0;
  }
  .event-facts {
    display: grid;
    gap: 5px;
    padding: 12px;
    margin-block: 10px;
    background: var(--accent-wash);
    border-radius: 12px;
  }
  .event-start,
  .deadline {
    color: rgb(var(--v-theme-primary-darken-1));
    font-variant-numeric: tabular-nums;
    font-weight: 600;
  }
  .organizer,
  .places,
  .sources {
    color: var(--muted-ink);
  }
  .registration,
  .hit-details > .fact + .fact {
    margin-block-start: 4px;
  }
  .sources,
  .event-actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0 12px;
  }
  .sources {
    font-size: 0.8125rem;
  }
  .sources a,
  summary {
    cursor: pointer;
    padding-block: 10px;
    min-height: 44px;
    color: inherit;
  }
  .sources a {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    text-underline-offset: 3px;
  }
  .original {
    margin-inline-start: auto;
    text-decoration: none;
  }
  .sources a:is(:hover, :focus-visible),
  summary:is(:hover, :focus-visible),
  details[open] summary {
    color: rgb(var(--v-theme-primary-darken-1));
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  details[open] {
    flex-basis: 100%;
  }
  details p {
    margin-block-end: 6px;
    padding-inline-start: 12px;
    border-inline-start: 2px solid rgba(var(--v-theme-primary), 0.3);
  }
  .event-actions {
    gap: 4px;
    margin-block: 2px 8px;
  }
  .event-actions .v-btn {
    padding-inline: 10px;
    min-height: 44px;
  }
  @container (min-width: 42rem) {
    .event-facts {
      display: flex;
      flex-wrap: wrap;
      gap: 8px 24px;
    }
  }
}
</style>
