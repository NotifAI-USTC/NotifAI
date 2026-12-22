<script setup lang="ts">
import { computed, onScopeDispose, ref, useId } from 'vue'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore } from '../stores/userSettings'
import { useRecommendationFeedbackStore } from '../stores/recommendationFeedback'
import { useRecommendationConsentStore } from '../stores/recommendationFeedbackConsent'
import { PrivacyError, type DeviceSession } from '../utils/accountPrivacy'
import { clearSearchHistory } from '../utils/searchHistory'
import { clearNoticeDetailCache, clearNoticeFeedCache } from '../utils/noticeFeedCache'
import { clearSourceCatalogCache } from '../utils/sourceCatalogCache'

const account = useAccountStore()
const settings = useUserSettingsStore()
const consent = useRecommendationConsentStore()
const feedback = useRecommendationFeedbackStore()
const title = useId()
const notice = ref('')
const sessions = ref<DeviceSession[] | null>(null)
const running = ref(false)
const busy = computed(() => running.value || account.loggingOut || account.managing || account.transitioning)
const confirmation = ref('')
const expiry = ref('')
const actions = {
  read: ['清空已读历史', '仅清空当前账号在此浏览器的已读记录。'],
  search: ['清空搜索历史', '清空此浏览器所有账号和游客共用的搜索记录。'],
  cache: ['清理通知缓存', '删除此浏览器共享的通知列表、正文、离线收藏卡片和来源目录缓存。不会取消收藏。'],
  feedback: ['清空推荐反馈', '撤回当前账号的推荐授权，并清除云端反馈与本机反馈缓存，影响所有设备。如需继续使用推荐，请重新授权。'],
  revoke: ['注销其他会话', '其他设备需要重新登录。此浏览器的当前会话将保留。'],
  delete: ['删除本人账号', '永久删除当前账号、云端偏好、反馈和会话，订阅链接也将失效。操作不可恢复，不会删除学校统一身份账号或游客偏好。'],
} as const
type Action = keyof typeof actions
const pending = ref<Action | null>(null)
let disposed = false
onScopeDispose(() => {
  disposed = true
  account.cancelDelete()
})

function close() {
  pending.value = null
  confirmation.value = ''
  account.cancelDelete()
}

async function run(action: Action | 'sessions' | 'export' | 'challenge') {
  const id = account.user?.id
  if (!id || busy.value || settings.accountId !== id) return
  running.value = true
  notice.value = ''
  try {
    switch (action) {
      case 'export': {
        const data = await account.exportAccount()
        if (disposed || account.transitioning || account.user?.id !== id) return
        const link = document.createElement('a')
        const url = URL.createObjectURL(data)
        try {
          link.href = url
          link.download = 'notifai-account.json'
          link.click()
          notice.value = '已请求下载账号数据。'
        } finally {
          window.setTimeout(() => URL.revokeObjectURL(url), 1000)
        }
        return
      }
      case 'sessions':
        sessions.value = await account.listSessions()
        return
      case 'revoke': {
        const count = await account.revokeOthers()
        sessions.value = sessions.value?.filter((item) => item.current) ?? null
        notice.value = `已注销 ${count} 个其他会话。`
        return
      }
      case 'challenge':
        expiry.value = new Date(await account.beginDelete()).toLocaleString()
        if (disposed) account.cancelDelete()
        else pending.value = 'delete'
        return
      case 'delete':
        await account.deleteSelf(confirmation.value)
        return
      case 'read':
        settings.clearReadHistory()
        if (settings.persistenceError) throw new Error()
        break
      case 'search':
        clearSearchHistory()
        if (window.localStorage.getItem('notifai-search-history') !== null) throw new Error()
        break
      case 'feedback':
        await consent.check(id)
        if (consent.settings?.enabled) await consent.save(id, false)
        if (!consent.settings || consent.issue || consent.settings.enabled) throw new Error()
        feedback.reset()
        break
      case 'cache':
        settings.noticeCache.clear()
        await Promise.all([clearNoticeFeedCache(), clearNoticeDetailCache(), clearSourceCatalogCache()])
        notice.value = '已清理内存缓存并请求删除浏览器缓存。'
        return
    }
    notice.value = `${actions[action][0]}完成。`
  } catch (error) {
    notice.value = error instanceof PrivacyError
      ? error.message === 'REAUTH_REQUIRED' ? '请退出后重新登录，并在五分钟内申请删除。' : '确认已失效，请重新申请删除。'
      : '无法确认操作结果，请检查网络和存储权限后重试。'
  } finally {
    running.value = false
  }
}

function confirm() {
  if (!pending.value || busy.value) return
  void run(pending.value)
  close()
}
</script>

<template>
  <details class="text-start my-4 privacy">
    <summary class="font-weight-bold py-3">隐私与账号数据</summary>
    <p>导出文件包含云端偏好、推荐反馈、日历订阅、纠错和会话记录，不包含本机待办或搜索历史。下载后请妥善保管。</p>
    <p class="my-2">注销其他会话会要求其他设备重新登录。如需停止后台推送，请到「通知设置」取消对应设备的订阅。</p>
    <div class="d-flex flex-wrap ga-2 my-3">
      <v-btn color="primary" variant="tonal" :disabled="busy" @click="run('export')">导出账号数据</v-btn>
      <v-btn variant="tonal" :disabled="busy" @click="run('sessions')">查看登录会话</v-btn>
      <v-btn variant="tonal" :disabled="busy" @click="pending = 'revoke'">注销其他会话</v-btn>
    </div>
    <ul v-if="sessions" class="ps-5 mb-3">
      <li v-for="(item, index) in sessions" :key="index">
        {{ item.current ? '当前会话' : '其他会话' }} · {{ new Date(item.createdAt).toLocaleString() }} 登录，{{ new Date(item.expiresAt).toLocaleString() }} 到期
      </li>
    </ul>
    <v-divider />
    <h3 class="text-title-small mt-3">清理本机数据</h3>
    <p>已读记录按账号保存。搜索历史和通知缓存由本浏览器的所有账号及游客共用，清空后不会删除云端收藏。</p>
    <div class="d-flex flex-wrap ga-2 my-3">
      <v-btn
        v-for="action in (['read', 'search', 'cache'] as const)" :key="action" variant="text"
        :disabled="busy" @click="pending = action">{{ actions[action][0] }}</v-btn>
    </div>
    <h3 class="text-title-small">管理云端数据</h3>
    <p>清空推荐反馈会同时关闭此账号在所有设备上的个性化推荐。</p>
    <v-btn class="my-2" variant="text" :disabled="busy || consent.busy" @click="pending = 'feedback'">清空推荐反馈</v-btn>
    <p>删除前建议先导出数据。请在登录后五分钟内申请删除。</p>
    <p v-if="account.unsynced">请先完成云端同步，再申请删除。</p>
    <v-btn class="my-2" color="error" variant="outlined" :disabled="busy || account.unsynced" @click="run('challenge')">删除本人账号</v-btn>
    <p role="status">{{ running ? '正在处理…' : notice }}</p>
  </details>
  <v-dialog :model-value="!!pending" :aria-labelledby="title" max-width="460" @update:model-value="(open: boolean) => { if (!open) close() }">
    <v-card v-if="pending">
      <v-card-title :id="title">{{ actions[pending][0] }}？</v-card-title>
      <v-card-text>
        <p>{{ actions[pending][1] }}</p>
        <template v-if="pending === 'delete'">
          <p class="my-3">账号：{{ account.user?.displayName }}。请在 {{ expiry }} 前确认。</p>
          <v-text-field v-model="confirmation" label="输入 DELETE 确认永久删除" autocomplete="off" />
        </template>
      </v-card-text>
      <v-card-actions class="justify-end flex-wrap">
        <v-btn @click="close">取消</v-btn>
        <v-btn color="error" variant="tonal" :disabled="busy || (pending === 'delete' && (confirmation !== 'DELETE' || account.unsynced))" @click="confirm">确认{{ actions[pending][0] }}</v-btn>
      </v-card-actions>
    </v-card>
  </v-dialog>
</template>

<style scoped>
.privacy { line-height: 1.65; overflow-wrap: anywhere; }
.privacy summary { cursor: pointer; }
.privacy :deep(.v-btn) { min-height: 44px; }
</style>
