<script setup lang="ts">
import { computed, ref } from 'vue'
import { mdiBookmark, mdiBookmarkOutline, mdiMapMarkerOutline } from '@mdi/js'
import { useRouter } from 'vue-router'
import {
  actionTime,
  deadlineState,
  statusLabels,
  verificationLabels,
} from '../components/detailSchedule'
import { useAgenda } from '../composables/useAgenda'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { actionable, type Action } from '../schedule/api'
import { features } from '../schedule/features'
import { useUserSettingsStore } from '../stores/userSettings'
import { buildNoticeUrl } from '../utils/appUrl'
import { copyText } from '../utils/share'
import { hitKey, type FeedHit } from './campus'

const props = defineProps<{ hit: FeedHit; now: string }>()
const emit = defineEmits<{ preview: [hit: FeedHit, anchor: HTMLElement] }>()
const router = useRouter()
const agenda = useAgenda()
const store = useUserSettingsStore()
const { starredSources, toggleSource } = useCampusPreferences()
const activity = computed(() => (props.hit.kind === 'activity' ? props.hit.session : null))
const session = computed(() => props.hit.session)
const title = computed(() => activity.value?.title || props.hit.title)
const chosen = computed(() => session.value?.actions.find((a) => a.id === props.hit.actionId))
const signups = computed(
  () =>
    activity.value?.actions.filter((a) => a.kind === 'registration' && a.status === 'active') ?? [],
)
const registration = computed(() => (signups.value.length === 1 ? signups.value[0] : undefined))
const registrationState = computed(() => {
  if (!features.dates || activity.value?.status !== 'active') return '请核对报名说明'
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
const saved = computed(() => store.isStarred(props.hit.id))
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
async function share() {
  const item = activity.value
  if (!item) return
  const url = `${buildNoticeUrl(item.noticeId)}?session=${item.id}`
  message.value = (await copyText(url)) ? '已复制本场链接。' : `复制失败，请手动复制：${url}`
}
function preview(event: MouseEvent) {
  if (event.currentTarget instanceof HTMLElement) emit('preview', props.hit, event.currentTarget)
}
</script>

<template>
  <v-card tag="article" class="entry" variant="flat" border rounded="lg">
    <div class="content px-4 pt-2 pb-3 text-body-medium">
      <header class="meta text-body-small text-on-surface-variant">
        <v-chip v-if="hit.category" size="small" label>{{ hit.category }}</v-chip>
        <span v-if="hit.channel">{{ hit.channel }}</span>
        <span v-if="!activity">发布：{{ hit.publishDate || '未知' }}</span>
        <strong v-if="hit.updated">已更新</strong>
        <span v-if="!activity">{{ store.isRead(hit.id) ? '已读' : '未读' }}</span>
        <v-btn
          class="ms-auto"
          variant="text"
          :icon="saved ? mdiBookmark : mdiBookmarkOutline"
          :color="saved ? 'primary-darken-1' : 'on-surface-variant'"
          :aria-label="saved ? '已收藏' : '收藏'"
          :title="saved ? '取消收藏' : '收藏'"
          :aria-pressed="saved"
          size="44"
          @click="store.toggleStar(hit.id)"
        />
      </header>
      <a
        v-if="activity?.cover && !coverFailed"
        :href="activity.cover"
        target="_blank"
        rel="noopener noreferrer"
        class="cover"
      >
        <img
          :src="activity.cover"
          :alt="`${title}海报，打开原图（新窗口）`"
          loading="lazy"
          referrerpolicy="no-referrer"
          @error="coverFailed = true"
        />
      </a>
      <h3>
        <RouterLink :id="`title-${hitKey(hit)}`" :to="detail">
          <strong v-if="session && session.status !== 'active'"
            >【{{ statusLabels[session.status] }}】</strong
          >{{ title }}
        </RouterLink>
      </h3>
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
              activity.location || (activity.mode === '线上' ? '平台请查原文' : '场地未注明'),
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
          <span v-if="signups.some((a) => a.capacityLimited)"> · 余量请查主办方</span>
        </p>
      </template>
      <p v-else>
        <strong v-if="hit.stage === '公示'">公示</strong>
        <strong v-else-if="features.dates && hit.stage">{{
          (chosen && deadlineState(chosen, now)) || hit.stage
        }}</strong>
        <template v-if="chosen && features.dates">
          {{ hit.stage ? ' · ' : '' }}{{ chosen.label }} ·
          {{
            actionable(chosen)
              ? `截止 ${actionTime(chosen)}`
              : verificationLabels[chosen.verification]
          }}
          <span v-if="!hit.stage && deadlineState(chosen, now)">
            · {{ deadlineState(chosen, now) }}</span
          >
        </template>
        <template v-else-if="hit.deadline && features.dates"
          >截止：{{ hit.deadline }}，具体时刻请核对</template
        >
        <template v-else-if="!hit.stage || (!features.dates && hit.stage !== '公示')"
          >办理要求请查看原文</template
        >
      </p>
      <p class="text-on-surface-variant">
        对象：{{
          chosen?.audience || session?.audience || hit.targetAudience || '未注明，请核对原文'
        }}
      </p>
      <p v-if="!activity && hit.summary" class="summary">{{ hit.summary }}</p>
      <strong v-if="hit.missing.length" class="text-warning"
        >待核对：{{ hit.missing.join('、') }}</strong
      >
      <div class="meta sources text-body-small text-on-surface-variant">
        <RouterLink :to="{ path: '/discover', query: { sourceId: hit.sourceId } }">{{
          hit.source
        }}</RouterLink>
        <v-btn
          variant="text"
          size="44"
          :icon="starred ? '$star' : '$starOutline'"
          :color="starred ? 'primary-darken-1' : 'on-surface-variant'"
          :aria-label="`星标来源：${hit.source}`"
          :title="starred ? '移除来源星标' : '星标来源'"
          :aria-pressed="starred"
          @click="toggleSource(hit.sourceId)"
        />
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
        <details class="ms-auto">
          <summary>匹配说明</summary>
          <p v-if="hit.reasons.length">{{ hit.reasons.join(' · ') }}</p>
          <p v-if="hit.matchSnippet">
            {{ field.get(hit.matchField) || '摘录' }}：{{ hit.matchSnippet }}
          </p>
          <p>排序分 {{ hit.score }}，仅用于本次检索。</p>
        </details>
      </div>
      <v-divider />
      <div class="actions">
        <v-btn v-if="activity" :to="registrationLink" variant="tonal">{{
          activity.registration === '无需报名' ? '参与方式' : '查看报名'
        }}</v-btn>
        <v-btn
          v-if="registration && canAdd(registration) && registrationState !== '报名已截止'"
          variant="text"
          @click="add(registration)"
          >报名提醒</v-btn
        >
        <v-btn
          v-if="chosen && canAdd(chosen)"
          variant="tonal"
          color="primary-darken-1"
          @click="add(chosen)"
          >{{ activity ? '加入日历' : '加入待办' }}</v-btn
        >
        <v-btn v-if="!activity" :id="`preview-${hitKey(hit)}`" variant="text" @click="preview">{{
          canAdd(chosen) ? '预览详情' : '预览与手动待办'
        }}</v-btn>
        <v-btn
          v-if="origin"
          :href="origin"
          target="_blank"
          rel="noopener noreferrer"
          variant="text"
          >{{
            activity && ['线上', '混合'].includes(activity.mode) ? '原文与入会方式' : '原文'
          }}</v-btn
        >
        <v-btn v-if="activity" icon size="44" variant="text" title="复制本场链接" @click="share">
          <v-icon icon="$contentCopy" />
          <span class="sr-only">复制本场链接</span>
        </v-btn>
        <v-btn
          v-if="activity && features.calendar && canAdd(chosen)"
          variant="text"
          :to="{ path: '/user/feeds', query: { session: activity.id } }"
          >订阅本场</v-btn
        >
      </div>
      <p v-if="message" role="status">{{ message }}</p>
    </div>
  </v-card>
</template>

<style scoped>
.entry {
  min-width: 0;
  overflow-wrap: anywhere;
  display: flex;
  container: entry / inline-size;
}
.content {
  flex: 1 1 auto;
  min-width: 0;
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.cover {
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
.actions,
.meta {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px 8px;
}
.meta .v-chip {
  height: auto;
  min-height: 24px;
  padding-block: 2px;
  white-space: normal;
}
.actions .v-btn:not(.v-btn--icon) {
  padding-inline: 10px;
}
.sources {
  margin-top: auto;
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
.summary {
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
  overflow: hidden;
}
h3 {
  font-size: 1.125rem;
  line-height: 1.45;
}
h3 a {
  display: block;
  color: inherit;
  min-height: 44px;
  padding-block: 8px;
  text-decoration: none;
  scroll-margin-block: 6rem;
}
h3 a:is(:hover, :focus-visible) {
  color: rgb(var(--v-theme-primary));
  text-decoration: underline;
}
@container entry (min-width: 44rem) {
  .content {
    display: grid;
    grid-template-columns: minmax(0, 1fr) minmax(13rem, 25%);
    column-gap: 24px;
  }
  .content > :not(.actions) {
    grid-column: 1;
  }
  .content > .v-divider {
    display: none;
  }
  .actions {
    grid-area: 1 / 2 / 7 / 3;
    align-content: center;
    justify-content: end;
  }
}
</style>
