<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore } from '../stores/userSettings'
import type { DarkMode } from '../stores/userSettings'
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
    <v-app-bar color="surface" elevation="1">
      <v-app-bar-title>个人中心</v-app-bar-title>
    </v-app-bar>

    <v-container max-width="920">
      <v-card class="mb-4" flat border rounded="lg">
        <v-list-item class="pa-4" lines="two">
          <template #prepend>
            <v-avatar color="primary" variant="tonal" size="52" icon="$school" />
          </template>
          <v-list-item-title class="text-title-large font-weight-bold text-wrap">{{
            account.user?.displayName ?? '科大新同学'
          }}</v-list-item-title>
          <v-list-item-subtitle>{{
            account.user ? '已登录' : '游客 · 偏好仅保存在本机'
          }}</v-list-item-subtitle>
          <template #append>
            <v-btn
              v-if="!account.user"
              color="primary"
              variant="flat"
              @click="account.loginDialogOpen = true"
              >登录</v-btn
            >
          </template>
        </v-list-item>
        <v-divider />
        <div class="d-flex flex-wrap align-center justify-space-between ga-3 pa-4">
          <span class="text-title-small">外观</span>
          <v-btn-toggle
            :model-value="store.darkMode"
            @update:model-value="store.setDarkMode($event as DarkMode)"
            mandatory
            aria-label="深色模式"
            variant="tonal"
            color="primary"
            rounded="xl"
            density="comfortable"
          >
            <v-btn
              v-for="mode in appearances"
              :key="mode.value"
              :value="mode.value"
              class="px-3"
              :aria-pressed="store.darkMode === mode.value"
            >
              <v-icon :icon="mode.icon" start class="d-none d-sm-inline-flex" />{{ mode.label }}
            </v-btn>
          </v-btn-toggle>
        </div>
      </v-card>
      <v-card class="mb-4" flat border rounded="lg">
        <v-list>
          <v-list-subheader>快捷操作</v-list-subheader>
          <v-list-item
            title="订阅与屏蔽"
            subtitle="管理通知来源和屏蔽关键词"
            prepend-icon="$tagMultiple"
            append-icon="$chevronRight"
            @click="router.push({ name: 'Subscription' })"
          />
          <v-list-item
            title="智能订阅"
            subtitle="管理本机订阅、公开订阅链接和私有日历"
            prepend-icon="$rss"
            append-icon="$chevronRight"
            @click="router.push({ name: 'UserFeeds' })"
          />
          <v-list-item
            v-if="!account.user"
            title="导入偏好设置"
            prepend-icon="$trayArrowUp"
            @click="importInput?.click()"
          />
          <v-list-item
            title="将已加载通知标为已读"
            :subtitle="'仅限当前设备内存中的 ' + store.noticeCache.size + ' 条通知'"
            :disabled="!store.scopeReady || !store.noticeCache.size || account.transitioning"
            prepend-icon="$checkAll"
            @click="store.markCachedNoticesRead()"
          />
          <v-list-item
            title="管理收藏夹"
            prepend-icon="$folderCog"
            append-icon="$chevronRight"
            @click="showFolderDialog = true"
          />
          <v-list-item
            v-if="!account.user"
            title="重新进行入门引导"
            subtitle="重新设置身份、订阅来源和屏蔽关键词"
            prepend-icon="$robot"
            append-icon="$chevronRight"
            @click="restartOnboarding"
          />
        </v-list>
      </v-card>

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

      <!-- 通知设置 -->
      <v-card class="mb-4" flat border rounded="lg">
        <v-card-title>通知设置</v-card-title>
        <v-divider />
        <v-list>
          <v-list-item>
            <template #prepend>
              <v-icon>$bell</v-icon>
            </template>
            <v-list-item-title>浏览器通知权限</v-list-item-title>
            <v-list-item-subtitle>
              {{ notificationPermissionLabel }}
            </v-list-item-subtitle>
            <template #append>
              <v-btn
                v-if="notificationPermission === 'default'"
                size="small"
                color="primary"
                prepend-icon="$bellPlusOutline"
                @click="enableNotifications"
              >
                授权
              </v-btn>
              <div
                v-else-if="notificationPermission === 'granted'"
                class="d-flex align-center ga-2"
              >
                <v-chip color="success" size="small">本设备已授权</v-chip>
                <v-btn
                  icon="$bellRingOutline"
                  variant="text"
                  size="small"
                  aria-label="发送测试通知"
                  title="发送测试通知"
                  @click="sendTestNotification"
                />
              </div>
              <v-chip v-else-if="notificationPermission === 'denied'" color="error" size="small">
                已阻止
              </v-chip>
              <v-chip v-else size="small">不支持</v-chip>
            </template>
          </v-list-item>
        </v-list>
      </v-card>

      <RecommendationPreferences
        v-if="recommendationUserId"
        :key="recommendationUserId"
        :user-id="recommendationUserId"
        :revoke-only="!account.cloudReady"
      />

      <AlertPreferences />

      <AccountSettingsPanel v-if="account.user && account.cloudReady" />
      <v-btn
        class="mt-2"
        variant="text"
        color="primary"
        prepend-icon="$emailOutline"
        @click="showFeedbackPopup = true"
        >意见反馈</v-btn
      >
    </v-container>

    <!-- 反馈弹窗 -->
    <v-dialog v-model="showFeedbackPopup" max-width="400">
      <v-card>
        <v-card-title class="text-center">
          <v-icon class="mr-1">$emailOutline</v-icon>
          意见反馈
        </v-card-title>
        <v-divider />
        <v-card-text class="text-center pa-6">
          <div class="text-body-medium text-medium-emphasis mb-2">
            欢迎通过邮件反馈你的想法或建议
          </div>
          <a
            :href="`mailto:${FEEDBACK_EMAIL}`"
            class="feedback-email text-title-large font-weight-bold text-primary text-decoration-none"
          >
            {{ FEEDBACK_EMAIL }}
          </a>
        </v-card-text>
        <v-card-actions class="justify-center pa-4">
          <v-btn
            color="primary"
            variant="tonal"
            prepend-icon="$contentCopy"
            @click="copyFeedbackEmail"
          >
            复制邮箱
          </v-btn>
          <v-btn color="primary" :href="`mailto:${FEEDBACK_EMAIL}`" prepend-icon="$emailOutline">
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
  .user-page {
    min-height: 100vh;
    background: rgb(var(--v-theme-background));
  }

  .user-page :deep(.v-list-item-subtitle) {
    white-space: normal;
    -webkit-line-clamp: unset;
    overflow-wrap: anywhere;
  }

  .feedback-email {
    word-break: break-all;
  }
}
</style>
