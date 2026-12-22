<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { mdiCellphone, mdiCloudOutline } from '@mdi/js'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore } from '../stores/userSettings'
import {
  getNotificationPermission,
  requestNotificationPermission,
  sendNotification,
} from '../utils/notification'
import FolderDialog from '../components/FolderDialog.vue'
import { hapticMedium } from '../utils/haptics'
import { useSnackbar } from '../composables/useSnackbar'
import AccountSettingsPanel from '../components/AccountSettingsPanel.vue'
import RecommendationPreferences from '../components/RecommendationPreferences.vue'
import AlertPreferences from '../components/AlertPreferences.vue'

const router = useRouter()
const store = useUserSettingsStore()
const account = useAccountStore()
const recommendationUserId = computed(() =>
  store.scopeReady && !account.transitioning && !account.loggingOut
    ? (account.user?.id ?? null)
    : null,
)
const snackbar = useSnackbar()

const FEEDBACK_EMAIL = 'cuijunxi@mail.ustc.edu.cn'

const showFeedbackPopup = ref(false)
const showFolderDialog = ref(false)
const importInput = ref<HTMLInputElement | null>(null)
const notificationPermission = ref<NotificationPermission | null>(null)

const appearances = [
  { value: 'auto', label: '跟随系统', icon: '$themeAuto' },
  { value: 'light', label: '浅色', icon: '$themeLight' },
  { value: 'dark', label: '深色', icon: '$themeDark' },
] as const

const notificationPermissionLabel = computed(() => {
  if (notificationPermission.value === null) return '当前浏览器不支持网页通知'
  if (notificationPermission.value === 'granted') {
    return '仅当前设备已授权；页面打开时提醒订阅来源中即将截止的通知'
  }
  if (notificationPermission.value === 'denied') {
    return '已被浏览器阻止，请在站点设置中修改'
  }
  return '尚未授权，不包含后台定时推送'
})

function refreshNotificationPermission() {
  notificationPermission.value = getNotificationPermission()
  store.setNotificationEnabled(notificationPermission.value === 'granted')
}

function handleImportFile(event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0]
  if (!file) return
  const reader = new FileReader()
  reader.onload = () => {
    const json = typeof reader.result === 'string' ? reader.result : ''
    const result = store.importSettings(json)
    if (result.ok) {
      snackbar.showSuccess(result.message)
    } else {
      snackbar.showError(result.message)
    }
    input.value = ''
  }
  reader.onerror = () => snackbar.showError('读取文件失败')
  reader.readAsText(file)
}

onMounted(() => {
  refreshNotificationPermission()
  window.addEventListener('focus', refreshNotificationPermission)
})

onBeforeUnmount(() => {
  window.removeEventListener('focus', refreshNotificationPermission)
})

async function enableNotifications() {
  hapticMedium()
  const permission = await requestNotificationPermission()
  notificationPermission.value = permission ?? getNotificationPermission()
  store.setNotificationEnabled(permission === 'granted')

  if (permission === null) {
    snackbar.showError('无法请求浏览器通知权限')
  }
}

function sendTestNotification() {
  hapticMedium()
  const notification = sendNotification('NotifAI 测试通知', {
    body: '当前设备的浏览器通知已可用。',
    tag: 'notifai-permission-test',
  })

  if (notification) {
    snackbar.showSuccess('测试通知已触发')
  } else {
    refreshNotificationPermission()
    snackbar.showError('测试通知发送失败，请检查浏览器权限')
  }
}

async function copyFeedbackEmail(): Promise<void> {
  const { copyText } = await import('../utils/share')
  if (await copyText(FEEDBACK_EMAIL)) {
    snackbar.showSuccess('邮箱已复制')
  } else {
    snackbar.showError('复制失败，请检查浏览器剪贴板权限')
  }
}

async function restartOnboarding(): Promise<void> {
  if (await router.push({ name: 'Home' })) return
  store.resetOnboarding()
  snackbar.showSuccess('已重新打开入门引导')
}
</script>

<template>
  <div class="user-page">
    <div class="settings">
      <v-app-bar-title tag="h1" class="page-title">个人中心</v-app-bar-title>
      <section class="profile settings-panel">
        <div class="identity">
          <v-avatar class="profile-icon" size="56" :icon="account.user ? '$account' : '$school'" />
          <div class="identity-text">
            <h2>{{ account.user?.displayName ?? '科大新同学' }}</h2>
            <p class="mt-1">
              {{ account.user ? '已登录' : '游客 · 偏好仅保存在本机' }}
            </p>
          </div>
          <v-btn
            v-if="!account.user"
            color="primary"
            variant="flat"
            aria-haspopup="dialog"
            @click="account.loginDialogOpen = true"
            >登录</v-btn
          >
        </div>
        <div class="storage-info">
          <p>
            <v-icon :icon="mdiCloudOutline" />
            <span v-if="!account.user">登录后可同步订阅、屏蔽词和收藏。游客偏好不会自动合并。</span>
            <span v-else-if="!account.cloudReady">云端偏好暂不可用，未切换到游客偏好。</span>
            <span v-else>订阅、屏蔽词、收藏、置顶和标签随账号同步。</span>
          </p>
          <p>
            <v-icon :icon="mdiCellphone" />
            <span>已读记录、待办、备注、外观和浏览器通知权限仅保存在本机。</span>
          </p>
        </div>
      </section>

      <div class="settings-columns">
        <div class="settings-column">
          <section class="settings-panel shortcuts">
            <h2 class="group-title">快捷操作</h2>
            <v-list-item
              :to="{ name: 'Subscription' }"
              title="订阅与屏蔽"
              subtitle="关注来源、通知分类、屏蔽关键词和校园偏好"
              prepend-icon="$tagMultiple"
              append-icon="$chevronRight"
            />
            <v-list-item
              :to="{ name: 'UserFeeds' }"
              title="智能订阅"
              subtitle="本机订阅、公开订阅链接和私有日历"
              prepend-icon="$rss"
              append-icon="$chevronRight"
            />
            <v-list-item
              role="button"
              title="管理收藏夹"
              aria-label="管理收藏夹"
              :subtitle="
                store.scopeReady && (!account.user || account.cloudReady)
                  ? `${store.folders.length} 个收藏夹 · ${store.starredIds.length} 条收藏`
                  : undefined
              "
              prepend-icon="$folderCog"
              append-icon="$chevronRight"
              aria-haspopup="dialog"
              @click="showFolderDialog = true"
            />
            <v-list-item
              role="button"
              title="将已加载通知标为已读"
              :subtitle="`仅限当前设备内存中的 ${store.noticeCache.size} 条通知`"
              :disabled="!store.scopeReady || !store.noticeCache.size || account.transitioning"
              prepend-icon="$checkAll"
              @click="store.markCachedNoticesRead()"
            />
            <h2 class="group-title">{{ account.user ? '帮助与反馈' : '本机偏好与帮助' }}</h2>
            <v-list-item
              v-if="!account.user"
              role="button"
              title="导入偏好设置"
              subtitle="从本机选择 JSON 文件"
              prepend-icon="$trayArrowUp"
              @click="importInput?.click()"
            />
            <v-list-item
              v-if="!account.user"
              role="button"
              title="重新进行入门引导"
              subtitle="重新设置身份、订阅来源和屏蔽关键词"
              prepend-icon="$robot"
              append-icon="$chevronRight"
              @click="restartOnboarding"
            />
            <v-list-item
              role="button"
              title="意见反馈"
              prepend-icon="$emailOutline"
              append-icon="$chevronRight"
              aria-haspopup="dialog"
              @click="showFeedbackPopup = true"
            />
          </section>
          <section v-if="account.user && account.cloudReady" class="settings-panel account-panel">
            <h2 class="group-title">账号与同步</h2>
            <AccountSettingsPanel />
          </section>
        </div>

        <div class="settings-column">
          <section class="settings-panel device-settings">
            <h2 class="group-title">外观</h2>
            <div class="appearance" role="group" aria-label="深色模式">
              <v-btn
                v-for="mode in appearances"
                :key="mode.value"
                :prepend-icon="mode.icon"
                variant="text"
                :aria-pressed="store.darkMode === mode.value"
                @click="store.setDarkMode(mode.value)"
                >{{ mode.label }}</v-btn
              >
            </div>
            <h2 class="group-title">通知设置</h2>
            <div class="permission d-flex flex-wrap align-center ga-3">
              <div class="notification-info">
                <div class="permission-title">
                  <h3>浏览器通知权限</h3>
                  <span v-if="notificationPermission === 'granted'" class="text-success">
                    本设备已授权
                  </span>
                  <span v-else-if="notificationPermission === 'denied'" class="text-error">
                    已阻止
                  </span>
                  <span v-else-if="notificationPermission === null">不支持</span>
                </div>
                <p class="text-body-medium text-on-surface-variant mt-1">
                  {{ notificationPermissionLabel }}
                </p>
              </div>
              <v-btn
                v-if="notificationPermission === 'default'"
                variant="tonal"
                color="primary"
                min-height="44"
                prepend-icon="$bellPlusOutline"
                @click="enableNotifications"
                >授权</v-btn
              >
              <v-btn
                v-else-if="notificationPermission === 'granted'"
                prepend-icon="$bellRingOutline"
                variant="tonal"
                @click="sendTestNotification"
                >发送测试通知</v-btn
              >
            </div>
          </section>
          <AlertPreferences variant="flat" class="settings-panel" />
          <RecommendationPreferences
            v-if="recommendationUserId"
            :key="recommendationUserId"
            :user-id="recommendationUserId"
            :revoke-only="!account.cloudReady"
            variant="flat"
            class="settings-panel"
          />
        </div>
      </div>

      <!-- 隐藏的文件选择器（导入偏好） -->
      <input
        v-if="!account.user"
        ref="importInput"
        type="file"
        accept="application/json,.json"
        class="d-none"
        aria-label="选择偏好设置 JSON 文件"
        @change="handleImportFile"
      />
    </div>

    <!-- 反馈弹窗 -->
    <v-dialog v-model="showFeedbackPopup" max-width="400" aria-label="意见反馈">
      <v-card rounded="lg">
        <v-card-title class="d-flex align-center justify-space-between">
          意见反馈
          <v-btn
            icon="$close"
            variant="text"
            aria-label="关闭意见反馈"
            @click="showFeedbackPopup = false"
          />
        </v-card-title>
        <v-divider />
        <v-card-text class="text-center pa-6">
          <div class="text-body-medium text-medium-emphasis mb-2">
            欢迎通过邮件反馈你的想法或建议
          </div>
          <a
            :href="`mailto:${FEEDBACK_EMAIL}`"
            class="feedback-email text-title-medium text-primary"
          >
            {{ FEEDBACK_EMAIL }}
          </a>
        </v-card-text>
        <v-card-actions class="justify-center flex-wrap ga-2 pa-4 pt-0">
          <v-btn
            variant="tonal"
            min-height="44"
            prepend-icon="$contentCopy"
            @click="copyFeedbackEmail"
          >
            复制邮箱
          </v-btn>
          <v-btn
            color="primary"
            variant="flat"
            min-height="44"
            :href="`mailto:${FEEDBACK_EMAIL}`"
            prepend-icon="$emailOutline"
          >
            发邮件
          </v-btn>
        </v-card-actions>
      </v-card>
    </v-dialog>

    <!-- 收藏夹管理对话框 -->
    <FolderDialog v-if="showFolderDialog" mode="manage" @close="showFolderDialog = false" />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .settings {
    container: settings / inline-size;
    --inset: clamp(16px, 2vw, 26px);
    max-inline-size: var(--page-width);
    padding: clamp(18px, 2.5vw, 32px) var(--page-gutter) 36px;
    margin-inline: auto;
    overflow-wrap: anywhere;
  }
  .settings .page-title {
    margin: 0 0 18px;
    font-weight: 750;
    font-size: var(--page-heading);
    line-height: 1.35;
  }
  .settings-columns {
    display: grid;
    align-items: start;
    gap: 20px;
    grid-template-columns: minmax(0, 1fr) minmax(0, 1.12fr);
  }
  .settings-column {
    min-inline-size: 0;
  }
  .settings .settings-panel {
    background: rgb(var(--v-theme-surface));
    color: rgb(var(--v-theme-on-surface));
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    box-shadow: var(--panel-shadow);
  }
  .profile {
    display: grid;
    grid-template-columns: minmax(0, 1fr) minmax(0, 1.12fr);
    align-items: center;
    gap: 20px;
    padding-block: var(--inset);
    margin-block-end: 20px;
  }
  .identity {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 16px;
    padding-inline: var(--inset);
  }
  .profile .profile-icon {
    color: rgb(var(--v-theme-primary));
    background: var(--accent-wash);
  }
  .identity-text {
    flex: 1 1 9rem;
    min-inline-size: 0;
  }
  .identity-text h2 {
    font-size: 1.25rem;
    line-height: 1.35;
  }
  .profile p {
    font-size: 0.875rem;
    color: var(--muted-ink);
    line-height: 1.6;
  }
  .storage-info {
    padding-inline: var(--inset);
    border-inline-start: var(--panel-line);
  }
  .storage-info p {
    display: flex;
    align-items: start;
    gap: 10px;
  }
  .storage-info p + p {
    margin-block-start: 8px;
  }
  .storage-info .v-icon {
    margin-block-start: 2px;
    font-size: 1.125rem;
  }
  .settings-column > section {
    margin-block-end: 16px;
    padding-block-end: var(--inset);
  }
  .shortcuts :deep(.v-list-item) {
    min-block-size: 58px;
    padding: 12px var(--inset);
  }
  .shortcuts :deep(.v-list-item__prepend .v-icon) {
    opacity: 1;
    color: rgb(var(--v-theme-primary));
    font-size: 1.25rem;
  }
  .shortcuts :deep(.v-list-item__prepend .v-list-item__spacer) {
    inline-size: 16px;
  }
  .shortcuts :deep(.v-list-item-title) {
    font-weight: 550;
    line-height: 1.5;
  }
  .shortcuts :deep(.v-list-item-subtitle) {
    margin-block-start: 3px;
    line-height: 1.5;
  }
  .account-panel {
    padding-inline: var(--inset);
  }
  .account-panel .group-title {
    margin-inline: 0;
  }
  .group-title {
    margin-inline: var(--inset);
    padding-block: var(--inset) 8px;
  }
  .group-title:not(:first-child) {
    margin-block-start: 12px;
    border-block-start: var(--panel-line);
  }
  .appearance {
    display: grid;
    grid-template-columns: 1.3fr 1fr 1fr;
    margin: 8px var(--inset) var(--inset);
    background: rgb(var(--v-theme-background));
    padding: 4px;
    border-radius: 14px;
  }
  .appearance .v-btn {
    min-inline-size: 0;
    border-radius: 10px;
    padding-inline: 6px;
    color: var(--muted-ink);
    border: 1px solid transparent;
  }
  .appearance .v-btn[aria-pressed='true'] {
    background: rgb(var(--v-theme-surface));
    color: rgb(var(--v-theme-primary));
    font-weight: 700;
    border-color: currentColor;
  }
  .permission {
    padding-inline: var(--inset);
    margin-block-start: 8px;
  }
  .notification-info {
    flex: 1 1 14rem;
  }
  .permission-title {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 12px;
    align-items: baseline;
  }
  .permission-title h3 {
    font-size: 1rem;
    font-weight: 550;
  }
  .permission-title span {
    font-size: 0.875rem;
    font-weight: 500;
    color: var(--muted-ink);
  }

  .settings :deep(.v-list-item-title),
  .settings :deep(.v-list-item-subtitle),
  .settings :deep(.v-card-title),
  .settings :deep(.v-btn__content) {
    white-space: normal;
    -webkit-line-clamp: unset;
    overflow-wrap: anywhere;
  }

  .settings .group-title,
  .settings :deep(.settings-panel > .v-card-title) {
    font-size: 1.125rem;
    font-weight: 700;
    line-height: 1.5;
  }
  .settings :deep(.settings-panel > .v-card-title) {
    padding: 16px var(--inset);
  }
  .settings :deep(.settings-panel > .v-card-text) {
    padding: 16px var(--inset);
    line-height: 1.65;
  }

  .settings :deep(.v-btn:not(.v-btn--icon)) {
    max-inline-size: 100%;
    min-block-size: 44px;
    block-size: auto;
    padding-block: 8px;
  }

  .feedback-email {
    overflow-wrap: anywhere;
  }
  @container settings (max-width: 49rem) {
    .profile,
    .settings-columns {
      grid-template-columns: minmax(0, 1fr);
    }
    .settings-columns {
      gap: 0;
    }
    .profile {
      gap: 14px;
      margin-block-end: 16px;
    }
    .identity {
      gap: 10px;
    }
    .storage-info {
      padding: 12px 0 0;
      margin-inline: var(--inset);
      border-inline-start: none;
      border-block-start: var(--panel-line);
    }
  }
  @container settings (max-width: 22rem) {
    .identity-text {
      flex-basis: 7rem;
    }
    .appearance :deep(.v-btn__prepend) {
      display: none;
    }
  }
}
</style>
