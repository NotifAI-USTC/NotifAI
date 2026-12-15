<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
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
    <h1 class="sr-only">个人中心</h1>
    <v-app-bar color="surface" elevation="0" border="b">
      <v-app-bar-title>个人中心</v-app-bar-title>
    </v-app-bar>

    <v-container fluid max-width="1160" class="settings">
      <v-card
        variant="flat"
        border
        rounded="lg"
        class="d-flex flex-wrap align-center ga-4 pa-4 mb-4"
      >
        <div class="identity d-flex flex-wrap align-center ga-3">
          <v-avatar color="surface-variant" size="48" icon="$school" />
          <div class="identity-text">
            <h2 class="text-title-large font-weight-bold">
              {{ account.user?.displayName ?? '科大新同学' }}
            </h2>
            <p class="text-body-medium text-on-surface-variant">
              {{ account.user ? '已登录' : '游客 · 偏好仅保存在本机' }}
            </p>
          </div>
          <v-btn
            v-if="!account.user"
            color="primary"
            variant="flat"
            min-height="44"
            aria-haspopup="dialog"
            @click="account.loginDialogOpen = true"
            >登录</v-btn
          >
        </div>
        <div
          class="appearance d-flex flex-wrap align-center ga-2"
          role="group"
          aria-label="深色模式"
        >
          <span class="text-title-small me-1">外观</span>
          <v-btn
            v-for="mode in appearances"
            :key="mode.value"
            :prepend-icon="mode.icon"
            :variant="store.darkMode === mode.value ? 'tonal' : 'text'"
            :color="store.darkMode === mode.value ? 'primary' : undefined"
            :aria-pressed="store.darkMode === mode.value"
            min-height="44"
            class="px-3"
            @click="store.setDarkMode(mode.value)"
            >{{ mode.label }}</v-btn
          >
        </div>
      </v-card>

      <div class="settings-columns">
        <div>
          <v-card variant="flat" border rounded="lg" class="mb-4 pb-2">
            <v-card-title tag="h2">快捷操作</v-card-title>
            <v-divider class="mb-1" />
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
          </v-card>

          <v-card variant="flat" border rounded="lg" class="mb-4 pb-2">
            <v-card-title tag="h2">{{
              account.user ? '帮助与反馈' : '本机偏好与帮助'
            }}</v-card-title>
            <v-divider class="mb-1" />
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
          </v-card>
        </div>

        <div>
          <v-card variant="flat" border rounded="lg" class="mb-4">
            <v-card-title tag="h2">通知设置</v-card-title>
            <v-divider />
            <v-card-text class="d-flex flex-wrap align-center ga-3">
              <div class="notification-info">
                <h3 class="text-title-medium">浏览器通知权限</h3>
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
              <template v-else-if="notificationPermission === 'granted'">
                <v-chip color="success" size="small">本设备已授权</v-chip>
                <v-btn
                  prepend-icon="$bellRingOutline"
                  variant="tonal"
                  min-height="44"
                  @click="sendTestNotification"
                  >发送测试通知</v-btn
                >
              </template>
              <v-chip v-else-if="notificationPermission === 'denied'" color="error" size="small">
                已阻止
              </v-chip>
              <v-chip v-else size="small">不支持</v-chip>
            </v-card-text>
          </v-card>

          <AlertPreferences variant="flat" border rounded="lg" />
          <RecommendationPreferences
            v-if="recommendationUserId"
            :key="recommendationUserId"
            :user-id="recommendationUserId"
            :revoke-only="!account.cloudReady"
            variant="flat"
            border
            rounded="lg"
          />
        </div>
      </div>

      <AccountSettingsPanel v-if="account.user && account.cloudReady" />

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
    </v-container>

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
    overflow-wrap: anywhere;
  }

  @container settings (max-width: 24rem) {
    .appearance {
      inline-size: 100%;
    }

    .appearance > span {
      flex-basis: 100%;
    }

    .appearance .v-btn {
      flex: 1 1 auto;
    }
  }

  .settings-columns {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 22rem), 1fr));
    column-gap: 16px;
  }

  .identity {
    flex: 1 1 21rem;
  }

  .identity-text {
    flex: 1 1 7rem;
  }

  .notification-info {
    flex: 1 1 14rem;
  }

  .settings :deep(.v-list-item-title),
  .settings :deep(.v-list-item-subtitle),
  .settings :deep(.v-card-title),
  .settings :deep(.v-btn__content) {
    white-space: normal;
    -webkit-line-clamp: unset;
    overflow-wrap: anywhere;
  }

  .settings :deep(.v-card-title) {
    font-size: 1.25rem;
    font-weight: 600;
    padding-block: 12px;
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
}
</style>
