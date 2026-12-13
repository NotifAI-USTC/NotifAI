<script setup lang="ts">
import { computed, onScopeDispose, ref, shallowRef, watch } from 'vue'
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
const { sourceItems, loadSources } = useSourceCatalog()
const state = shallowRef<AlertState>()
const draft = ref<Preferences>()
const device = shallowRef<LocalDevice | null>()
const label = ref('个人浏览器')
const words = ref('')
const busy = ref(false)
const error = ref('')
const message = ref('')
const supported = supportsPush()
const denied = supported && Notification.permission === 'denied'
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
  if (!user || busy.value) return
  const current = ++generation
  const matches = () => generation === current && account.user?.id === user
  busy.value = true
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
      success = '已关闭后台推送，并移除全部设备。'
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
      if (preferences.keywords.length > 30 || preferences.keywords.some((k) => k.length > 60)) {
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
      error.value = '服务端已停止推送，浏览器仍保留订阅。可在网站设置中撤回权限。'
    }
    const latest = await localDevice().catch(() => null)
    if (matches()) device.value = latest
  } catch (e) {
    if (matches()) error.value = alertError(e)
  } finally {
    if (matches()) busy.value = false
  }
}

watch(
  () => account.user?.id,
  (user) => {
    generation++
    busy.value = false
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
})
</script>

<template>
  <v-card class="mb-4">
    <v-card-title tag="h2">后台推送</v-card-title>
    <v-divider />
    <v-card-text>
      <p v-if="!account.user">登录后可授权设备，在页面关闭后接收通知。</p>
      <template v-else>
        <p v-if="busy && !state" role="status">正在读取推送设置…</p>
        <template v-if="state && draft">
          <p class="text-body-medium mb-2">
            <strong>{{ state.enabled ? '已开启' : '未开启' }}</strong> ·
            与前台提醒相互独立。退出账号后仍可能在锁屏上显示通知标题，请仅授权私人设备。
          </p>
          <p v-if="!state.publicKey" role="status">服务端尚未配置 Web Push，仍可管理已授权设备。</p>
          <p v-else-if="!supported" role="status">
            当前浏览器或连接不支持 Web Push，请使用支持推送的 HTTPS 浏览器。
          </p>
          <p v-else-if="denied" role="status">浏览器已禁止通知，请在网站设置中修改权限。</p>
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
                :aria-label="`取消订阅：${d.label}`"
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
          <v-expansion-panels v-if="state.publicKey" class="mt-2" flat>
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
                      以下筛选同时生效，留空表示不限。只想接收汇总时，仅勾选每日摘要。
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
                    <template v-if="supported && !denied && !bound">
                      <v-text-field v-model="label" label="本机名称" maxlength="60" />
                      <v-btn
                        color="primary"
                        type="button"
                        class="me-2 mb-2"
                        :disabled="busy || !label.trim()"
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
