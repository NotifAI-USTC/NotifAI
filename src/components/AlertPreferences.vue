<script setup lang="ts">
import { computed, onMounted, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { features } from '../schedule/features'
import { useUserSettingsStore } from '../stores/userSettings'
import { hapticMedium } from '../utils/haptics'
import {
  getNotificationPermission,
  requestNotificationPermission,
  sendNotification,
} from '../utils/notification'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import { useAccountStore } from '../stores/account'
import { NOTICE_CATEGORY_DEFINITIONS } from '../types/notice'
import {
  alertError,
  authorize,
  getAlerts,
  localDevice,
  removeDevice,
  supportsPush,
  updateAlerts,
  type AlertState,
  type Preferences,
  type LocalDevice,
} from '../utils/alerts'

const account = useAccountStore()
const settings = useUserSettingsStore()
const permission = ref(getNotificationPermission())
const requesting = ref(false)
const localMessage = ref('')
const localReady = computed(
  () =>
    settings.scopeReady &&
    settings.accountId === (account.user?.id ?? null) &&
    !account.transitioning &&
    !account.loggingOut &&
    !account.startupUnavailable &&
    (!account.user || account.cloudReady),
)
const permissionText = computed(() => {
  if (permission.value === 'granted') return '本设备已授权'
  if (permission.value === 'denied') return '已阻止，请在浏览器的网站设置中允许通知'
  if (permission.value === 'default') return '尚未授权。授权后会开启本机前台提醒。'
  return '当前浏览器不支持网页通知'
})
let permissionStatus: PermissionStatus | undefined
let testNotification: Notification | null = null
let localGeneration = 0
let disposed = false

function resetTest() {
  if (testNotification) testNotification.onerror = null
  testNotification = null
  localMessage.value = ''
}

function refreshPermission() {
  const next = getNotificationPermission()
  if (next !== permission.value) resetTest()
  permission.value = next
}

onMounted(async () => {
  window.addEventListener('focus', refreshPermission)
  document.addEventListener('visibilitychange', refreshPermission)
  if (permission.value === null || !navigator.permissions?.query) return
  // Some browsers expose Notification but cannot query its permission.
  const status = await navigator.permissions.query({ name: 'notifications' }).catch(() => null)
  if (!disposed && status) {
    permissionStatus = status
    status.addEventListener('change', refreshPermission)
    refreshPermission()
  }
})

async function enableNotifications() {
  if (!localReady.value || requesting.value) return
  const current = localGeneration
  hapticMedium()
  requesting.value = true
  localMessage.value = ''
  const result = await requestNotificationPermission()
  if (current !== localGeneration) return
  requesting.value = false
  refreshPermission()
  if (result === 'granted' && permission.value === 'granted' && localReady.value) {
    settings.setNotificationEnabled(true)
  } else if (result === null) localMessage.value = '无法请求浏览器通知权限，请检查网站设置。'
  else if (permission.value === 'default') localMessage.value = '尚未授予通知权限。'
}

function sendTestNotification() {
  hapticMedium()
  resetTest()
  refreshPermission()
  if (permission.value !== 'granted') return
  testNotification = sendNotification('NotifAI 测试通知', {
    body: '这是一条本机前台测试通知。',
    tag: 'notifai-permission-test',
  })
  const failed = '浏览器未能显示测试通知，请检查网站权限、系统通知设置和浏览器支持情况。'
  if (!testNotification) {
    localMessage.value = failed
    return
  }
  localMessage.value = '已请求浏览器显示测试通知，请查看系统通知栏。此测试无法确认后台推送送达。'
  testNotification.onerror = () => {
    refreshPermission()
    localMessage.value = failed
  }
}

const { sourceItems, loadSources } = useSourceCatalog()
const state = shallowRef<AlertState>()
const draft = ref<Preferences>()
const device = shallowRef<LocalDevice | null>()
const label = ref('个人浏览器')
const words = ref('')
const busy = ref(false)
const subscribing = ref(false)
const error = ref('')
const message = ref('')
const supported = supportsPush()
const denied = computed(() => permission.value === 'denied')
const bound = computed(() =>
  state.value?.devices.some((d) => d.fingerprint && d.fingerprint === device.value?.fingerprint),
)
const policy = [
  { title: '最近授权的设备', value: 'latest' },
  { title: '全部设备', value: 'all' },
]
let generation = 0

function apply(result: AlertState) {
  state.value = result
  draft.value = structuredClone(result.preferences)
  words.value = result.preferences.keywords.join('，')
}

async function run(action: 'read' | 'save' | 'subscribe' | 'disable' | 'delete', id?: string) {
  const user = account.user?.id
  if (!user || busy.value || account.transitioning || account.loggingOut) return
  if (action === 'save' && !state.value?.enabled) return
  if (action === 'subscribe' && (requesting.value || !label.value.trim())) return
  const current = ++generation
  const matches = () => generation === current && account.user?.id === user
  busy.value = true
  subscribing.value = action === 'subscribe'
  error.value = message.value = ''
  try {
    const original = state.value
    const preferences = draft.value
    let result: AlertState
    let success = ''
    if (action === 'read') {
      result = await getAlerts(user)
    } else if (!original || !preferences) return
    else if (action === 'delete' && id) {
      result = await removeDevice(user, id)
      success = '已取消该设备的订阅。'
    } else if (action === 'disable') {
      result = await updateAlerts(user, original, original.preferences, false)
      success = result.devices.length ? '已关闭后台推送。' : '已关闭后台推送，并移除全部设备。'
    } else {
      preferences.keywords = [
        ...new Set(
          words.value
            .split(/[，,]/)
            .map((v) => v.trim())
            .filter(Boolean),
        ),
      ]
      if (
        !preferences.new &&
        !preferences.changes &&
        !preferences.deadlines &&
        !preferences.digest
      ) {
        error.value = '请至少选择一种推送类型，或直接关闭后台推送。'
        return
      }
      if (preferences.keywords.length > 30 || preferences.keywords.some((k) => [...k].length > 60)) {
        error.value = '最多 30 个关键词，每个不超过 60 字。'
        return
      }
      if (action === 'subscribe') {
        result = await authorize(user, original, preferences, label.value.trim(), matches)
        success = '已授权此浏览器并保存设置。'
      } else {
        result = await updateAlerts(user, original, preferences, original.enabled)
        success = '已保存推送设置。'
      }
    }
    if (!matches()) return
    const local = device.value
    const removed =
      (action === 'disable' && bound.value) ||
      (action === 'delete' &&
        original?.devices.some((d) => d.id === id && d.fingerprint === local?.fingerprint))
    apply(result)
    message.value = success
    if (removed && local && !(await local.sub.unsubscribe().catch(() => false)) && matches()) {
      error.value = '服务端已取消本机订阅，但未能确认浏览器已移除订阅。可在网站设置中撤回权限。'
    }
    const latest = await localDevice().catch(() => undefined)
    if (matches()) {
      device.value = latest
      if (latest === undefined && !error.value) {
        error.value = '无法核对本机的推送订阅，请重新读取。'
      }
    }
  } catch (e) {
    if (matches()) error.value = alertError(e)
  } finally {
    if (matches()) {
      busy.value = subscribing.value = false
      refreshPermission()
    }
  }
}

watch(
  () => account.user?.id,
  (user) => {
    generation++
    localGeneration++
    requesting.value = false
    resetTest()
    busy.value = subscribing.value = false
    state.value = draft.value = device.value = undefined
    words.value = error.value = message.value = ''
    label.value = '个人浏览器'
    if (user) {
      void run('read')
      void loadSources()
    }
  },
  { immediate: true, flush: 'sync' },
)
onScopeDispose(() => {
  generation++
  localGeneration++
  disposed = true
  resetTest()
  permissionStatus?.removeEventListener('change', refreshPermission)
  window.removeEventListener('focus', refreshPermission)
  document.removeEventListener('visibilitychange', refreshPermission)
})
</script>

<template>
  <v-card class="mb-4">
    <v-card-title tag="h2">通知设置</v-card-title>
    <v-divider />
    <v-card-text>
      <h3 class="text-title-medium">浏览器通知权限</h3>
      <p role="status">{{ permissionText }}</p>
      <p v-if="!localReady">账号与偏好尚未就绪，暂不能修改本机提醒设置。</p>
      <div class="d-flex flex-wrap align-center ga-2 my-2">
        <v-btn
          v-if="permission === 'default'"
          variant="tonal"
          color="primary"
          min-height="44"
          prepend-icon="$bellPlusOutline"
          :loading="requesting"
          :disabled="requesting || subscribing || !localReady"
          @click="enableNotifications"
          >授权</v-btn
        >
        <template v-else-if="permission === 'granted'">
          <v-btn
            variant="tonal"
            color="primary"
            :disabled="!localReady"
            @click="settings.setNotificationEnabled(!settings.notificationEnabled)"
            >{{ settings.notificationEnabled ? '关闭前台提醒' : '开启前台提醒' }}</v-btn
          >
          <v-btn
            prepend-icon="$bellRingOutline"
            variant="text"
            @click="sendTestNotification"
            >发送测试通知</v-btn
          >
        </template>
      </div>
      <p role="status">{{ localMessage }}</p>
      <p v-if="settings.persistenceError" role="alert">{{ settings.persistenceError }}</p>
      <h3 class="text-title-medium mt-3">前台提醒</h3>
      <p v-if="permission === 'granted' && localReady" role="status">
        本机浏览器提醒{{ settings.notificationEnabled ? '已开启' : '已关闭' }}。
      </p>
      <p v-if="features.dates">
        开启后，页面打开时约每 30 分钟检查订阅来源中今明两天的已核实截止事项，按北京时间计算，遵循屏蔽词。
      </p>
      <p>
        个人待办只在本机页面可见时检查。关掉前台提醒后仍有页内提示。关闭页面后不再检查，设备休眠或离线可能延误提醒。
      </p>
      <v-btn variant="text" to="/agenda">管理本机待办</v-btn>
      <v-divider class="my-3" />
      <h3 class="text-title-medium">后台推送</h3>
      <p>
        页面关闭后，Web Push 仍可尝试推送。需登录、服务端配置和设备授权，网络、系统和静默设置都会影响送达。
      </p>
      <p v-if="!account.user">登录后可管理推送内容和设备。授权前台提醒不会自动订阅推送。</p>
      <template v-else>
        <p v-if="busy && !state" role="status">正在读取推送设置…</p>
        <template v-if="state && draft">
          <p class="text-body-medium mb-2">
            <strong>账号推送{{ state.enabled ? '已开启' : '未开启' }}</strong>
            <span v-if="supported && device !== undefined">
              · {{ bound ? '本机已绑定' : '本机未绑定此账号' }}</span
            >
          </p>
          <p>
            前台提醒和后台推送共用网站通知权限，开关相互独立。退出账号后锁屏仍可能显示标题，请只授权私人设备。
          </p>
          <p v-if="!state.publicKey" role="status">服务端尚未配置 Web Push，仍可管理已授权设备。</p>
          <p v-else-if="!supported" role="status">
            当前浏览器或连接不支持 Web Push，请使用支持推送的 HTTPS 浏览器。
          </p>
          <p v-else-if="denied" role="status">浏览器已禁止通知，请在网站设置中修改权限。</p>
          <p v-else-if="bound && permission !== 'granted'">本机未获通知权限，无法确认推送送达。</p>
          <p v-if="state.enabled && state.preferences.devicePolicy === 'latest'">
            仅推送到最近授权的设备。已绑定的其他设备可能收不到通知。
          </p>
          <ul v-if="state.devices.length" aria-label="已授权的设备" class="my-2">
            <li v-for="d in state.devices" :key="d.id" class="d-flex flex-wrap align-center ga-2">
              <span class="device-label"
                >{{ d.label }} ·
                {{
                  d.status === 'expired'
                    ? '已失效'
                    : d.fingerprint === device?.fingerprint
                      ? '本机'
                      : '已授权'
                }}</span
              >
              <v-btn
                variant="text"
                :disabled="busy"
                :aria-label="`${d.status === 'expired' ? '移除' : '取消订阅'}：${d.label}`"
                @click="run('delete', d.id)"
              >
                {{ d.status === 'expired' ? '移除' : '取消订阅' }}
              </v-btn>
            </li>
          </ul>
          <v-btn
            v-if="state.enabled"
            color="error"
            variant="text"
            :disabled="busy"
            @click="run('disable')"
            >关闭推送并移除全部设备</v-btn
          >
          <v-expansion-panels
            v-if="state.publicKey && (state.enabled || (supported && !denied && device !== undefined))"
            class="mt-2"
            flat
          >
            <v-expansion-panel bg-color="background" title="推送内容与授权">
              <v-expansion-panel-text>
                <form @submit.prevent="run('save')">
                  <fieldset :disabled="busy" class="border-0">
                    <legend class="text-title-small">接收内容</legend>
                    <div class="alerts-grid">
                      <v-checkbox v-model="draft.new" label="新通知" hide-details />
                      <v-checkbox v-model="draft.changes" label="变更与撤回" hide-details />
                      <v-checkbox v-model="draft.deadlines" label="临近截止日" hide-details />
                      <v-checkbox v-model="draft.digest" label="每日摘要" hide-details />
                    </div>
                    <p class="text-body-small mb-4">
                      筛选同时生效，留空为不限。只收汇总时，仅勾选每日摘要。
                    </p>
                    <v-autocomplete
                      v-model="draft.sources"
                      :items="sourceItems"
                      item-title="name"
                      item-value="id"
                      multiple
                      chips
                      closable-chips
                      label="来源"
                    />
                    <v-select
                      v-model="draft.categories"
                      :items="NOTICE_CATEGORY_DEFINITIONS"
                      item-title="name"
                      item-value="key"
                      multiple
                      chips
                      closable-chips
                      label="分类"
                    />
                    <v-text-field
                      v-model="words"
                      label="关键词（任一匹配）"
                      hint="用逗号分隔，最多 30 个"
                      persistent-hint
                    />
                    <p class="text-body-small my-3">
                      均为北京时间。静默可跨午夜，起止相同表示不静默。
                    </p>
                    <div class="alerts-grid">
                      <v-text-field
                        v-model="draft.quietStart"
                        label="静默开始"
                        type="time"
                        required
                      />
                      <v-text-field
                        v-model="draft.quietEnd"
                        label="静默结束"
                        type="time"
                        required
                      />
                      <v-text-field
                        v-if="draft.digest"
                        v-model="draft.digestAt"
                        label="摘要时间"
                        type="time"
                        required
                      />
                      <v-text-field
                        v-model.number="draft.dailyLimit"
                        label="每日上限"
                        type="number"
                        min="1"
                        max="50"
                        required
                      />
                    </div>
                    <v-select v-model="draft.devicePolicy" label="推送至" :items="policy" />
                    <template v-if="supported && !denied && device !== undefined && !bound">
                      <p class="text-body-small mb-3">
                        授权会将本机名称、推送订阅信息和上面的筛选条件提交给服务端。
                      </p>
                      <v-text-field v-model="label" label="本机名称" maxlength="60" />
                      <v-btn
                        color="primary"
                        type="button"
                        class="me-2 mb-2"
                        :disabled="busy || requesting || !label.trim()"
                        @click="run('subscribe')"
                        >授权本机并开启推送</v-btn
                      >
                    </template>
                    <v-btn
                      v-if="state.enabled"
                      type="submit"
                      variant="tonal"
                      :disabled="busy"
                      class="mb-2"
                      >保存设置</v-btn
                    >
                  </fieldset>
                </form>
              </v-expansion-panel-text>
            </v-expansion-panel>
          </v-expansion-panels>
        </template>
        <p v-if="message" role="status" class="mt-2">{{ message }}</p>
        <div v-if="error" role="alert" class="mt-2 text-error">
          {{ error }} <v-btn variant="text" :disabled="busy" @click="run('read')">重新读取</v-btn>
        </div>
      </template>
      <v-divider class="my-3" />
      <h3 class="text-title-medium">订阅与日历</h3>
      <p>
        已保存的搜索在打开时更新。Atom 和日历订阅由阅读器或日历客户端定期拉取，刷新时间由客户端决定。导入单次 ICS 文件后不会自动更新。
      </p>
      <div class="d-flex flex-wrap ga-2">
        <v-btn variant="text" to="/user/subscription">管理订阅与屏蔽</v-btn>
        <v-btn variant="text" to="/user/feeds">管理智能订阅和日历</v-btn>
      </div>
    </v-card-text>
  </v-card>
</template>

<style scoped>
.device-label {
  overflow-wrap: anywhere;
}
.alerts-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(min(100%, 10rem), 1fr));
  column-gap: 12px;
}
fieldset {
  min-inline-size: 0;
}
</style>
