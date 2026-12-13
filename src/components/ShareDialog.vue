<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import QRCode from 'qrcode'
import type { NoticeItem } from '../types/notice'
import { buildNoticeUrl } from '../utils/appUrl'
import { buildMonthIcs } from '../utils/ics'
import { downloadFile, noticeEvents, originalLink, singleLine } from '../utils/noticeExport'
import { deadlinePoints, deadlineText } from '../utils/deadlines'
import { createShareCard } from '../utils/shareCard'
import {
  copyNoticeContent,
  copyNoticeLink,
  copyText,
  generateGroupText,
  generateMobileText,
  generateShareText,
  isShareSupported,
  shareNotice,
} from '../utils/share'

const props = defineProps<{ notice: NoticeItem }>()
const emit = defineEmits<{ close: [] }>()
const events = computed(() => noticeEvents(props.notice))
const deadlines = computed(() => deadlinePoints(props.notice))
const original = computed(() => originalLink(props.notice))
const noticeUrl = computed(() => buildNoticeUrl(props.notice.id))
const qr = ref('')
const actionPending = ref(false)
const message = ref('')
const failed = ref(false)
let closeTimer: number | undefined
let generation = 0

function reset() {
  generation++
  window.clearTimeout(closeTimer)
  actionPending.value = false
  message.value = ''
  qr.value = ''
}
watch(() => props.notice.id, reset, { flush: 'sync' })
onBeforeUnmount(reset)

async function run(action: () => Promise<string>, failure: string, autoClose = false) {
  if (actionPending.value) return
  const token = generation
  window.clearTimeout(closeTimer)
  actionPending.value = true
  failed.value = false
  message.value = ''
  try {
    const result = await action()
    if (token !== generation) return
    message.value = result
    if (autoClose) closeTimer = window.setTimeout(() => emit('close'), 1500)
  } catch {
    if (token !== generation) return
    failed.value = true
    message.value = failure
  } finally {
    if (token === generation) actionPending.value = false
  }
}

function nativeShare() {
  const token = generation
  return run(async () => {
    const result = await shareNotice(props.notice)
    if (result === 'shared' && token === generation) emit('close')
    if (result === 'failed' || result === 'unsupported') throw new Error()
    return ''
  }, '系统分享失败，请改用复制链接')
}

function copy(action: () => Promise<boolean>, label: string) {
  return run(
    async () => {
      if (!(await action())) throw new Error()
      return `${label}已复制到剪贴板`
    },
    '复制失败，请检查浏览器剪贴板权限',
    true,
  )
}

function toggleQr() {
  const token = generation
  return run(async () => {
    const url = qr.value
      ? ''
      : await QRCode.toDataURL(noticeUrl.value, {
          width: 320,
          margin: 2,
          errorCorrectionLevel: 'M',
        })
    if (token === generation) qr.value = url
    return ''
  }, '二维码生成失败，请重试')
}

function download(kind: 'qr' | 'card' | 'calendar') {
  const token = generation
  return run(async () => {
    const filename = `notifai-${kind}-${props.notice.id}`
    if (kind === 'calendar') {
      if (!events.value.length) throw new Error()
      downloadFile(
        `${filename}.ics`,
        new Blob([buildMonthIcs(events.value)], { type: 'text/calendar;charset=utf-8' }),
      )
    } else {
      const png = kind === 'qr' ? qr.value : await createShareCard(props.notice)
      if (token !== generation) return ''
      downloadFile(`${filename}.png`, png)
    }
    return '已请求下载，请查看浏览器下载记录'
  }, '下载失败，请重试或复制链接')
}
</script>

<template>
  <v-dialog
    :model-value="true"
    aria-label="分享通知"
    max-width="460"
    scrollable
    @update:model-value="emit('close')"
  >
    <v-card>
      <v-card-title class="d-flex align-center justify-space-between">
        <span>分享通知</span>
        <v-btn icon variant="text" aria-label="关闭分享弹窗" @click="emit('close')">
          <v-icon>$close</v-icon>
        </v-btn>
      </v-card-title>
      <v-divider />
      <v-card-text>
        <div class="share-preview">
          <div class="text-title-small">{{ notice.title }}</div>
          <div class="text-body-small my-1">
            {{ notice.source }}
            <p v-for="point in deadlines" :key="point.occurrenceId ?? point.date">
              <strong>截止 {{ deadlineText(point) }}</strong>
            </p>
          </div>
          <div class="text-body-small">
            {{ singleLine(notice.coreAction || notice.aiSummary, 120) }}
          </div>
        </div>
        <v-list density="compact" :aria-busy="actionPending">
          <v-list-item
            v-if="isShareSupported()"
            prepend-icon="$shareVariant"
            title="系统分享"
            :disabled="actionPending"
            @click="nativeShare"
          />
          <v-list-item
            prepend-icon="$textBox"
            title="复制群聊短文本"
            subtitle="来源、事项、截止日期和链接"
            :disabled="actionPending"
            @click="copy(() => copyText(generateGroupText(notice)), '群聊短文本')"
          />
          <v-list-item
            prepend-icon="$link"
            title="复制链接"
            subtitle="在网页查看最新通知"
            :disabled="actionPending"
            @click="copy(() => copyNoticeLink(notice), '链接')"
          />
          <v-list-item
            prepend-icon="$link"
            title="复制 App 深链"
            subtitle="同时附上网页链接"
            :disabled="actionPending"
            @click="copy(() => copyText(generateMobileText(notice)), 'App 深链')"
          />
          <v-list-item
            v-if="original"
            prepend-icon="$link"
            title="复制原文链接"
            :disabled="actionPending"
            @click="copy(() => copyText(original), '原文链接')"
          />
          <v-list-item
            prepend-icon="$contentCopy"
            title="复制内容"
            subtitle="标题、摘要、来源和发布日期"
            :disabled="actionPending"
            @click="copy(() => copyNoticeContent(notice), '内容')"
          />
          <v-list-item
            prepend-icon="$textBox"
            title="复制分享文本"
            :disabled="actionPending"
            @click="copy(() => copyText(generateShareText(notice)), '分享文本')"
          />
          <v-list-item
            prepend-icon="$calendar"
            title="下载日历事项"
            :subtitle="
              !events.length
                ? '暂无有效日期'
                : deadlines.length > 1
                  ? `${deadlines.length} 项截止 · ICS`
                  : `${events[0]?.start} · ${deadlines.length ? '截止' : '发布'} · ICS`
            "
            :disabled="actionPending || !events.length"
            @click="download('calendar')"
          />
          <v-list-item
            prepend-icon="$fileDownload"
            title="下载分享卡片"
            subtitle="含网页二维码的 PNG 图片"
            :disabled="actionPending"
            @click="download('card')"
          />
          <v-list-item
            prepend-icon="$qrcode"
            title="二维码分享"
            :aria-expanded="!!qr"
            :disabled="actionPending"
            @click="toggleQr"
          />
        </v-list>
        <div v-if="qr" class="text-center">
          <img :src="qr" alt="通知分享二维码" class="qr-image" />
          <div class="text-body-small text-medium-emphasis qr-link">{{ noticeUrl }}</div>
          <v-btn
            color="primary"
            variant="tonal"
            prepend-icon="$fileDownload"
            class="mt-2"
            :disabled="actionPending"
            @click="download('qr')"
            >保存二维码图片</v-btn
          >
        </div>
      </v-card-text>
      <div role="status" aria-live="polite" :class="{ 'text-error': failed, 'pa-3': message }">
        {{ message }}
      </div>
    </v-card>
  </v-dialog>
</template>

<style scoped>
@layer notifai-components {
  .share-preview {
    padding: 12px;
    background: rgb(var(--v-theme-surface-variant));
    color: rgb(var(--v-theme-on-surface-variant));
    border-radius: 8px;
  }

  .share-preview,
  .qr-link {
    overflow-wrap: anywhere;
  }
  .qr-image {
    width: min(200px, 100%);
    image-rendering: pixelated;
  }
}
</style>
