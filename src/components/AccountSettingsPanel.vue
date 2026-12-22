<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore } from '../stores/userSettings'
import { defaultCloudSettings } from '../utils/cloudSettings'
import AppBanner from './AppBanner.vue'
import AccountPrivacyPanel from './AccountPrivacyPanel.vue'
import type { MergeSide } from '../utils/cloudMerge'

const account = useAccountStore()
const store = useUserSettingsStore()
const confirmation = ref<'logout' | 'overwrite' | 'remote' | 'merge' | null>(null)
const side = ref<MergeSide>()
const plan = computed(() => account.previewMerge(store.resolveSourceName, side.value))
const conflictBusy = computed(() => account.loadingCloud || account.loggingOut || account.transitioning)
watch(() => account.conflict, () => {
  side.value = undefined
  if (confirmation.value !== 'logout') confirmation.value = null
}, { flush: 'sync' })
const errorMessage = ref('')
const syncLabel = computed(() => {
  switch (account.syncStatus) {
    case 'saving': return '正在同步'
    case 'dirty': return '未同步'
    case 'conflict': return '其他设备已更新设置'
    default: return ''
  }
})

async function signOut() {
  errorMessage.value = ''
  try {
    await account.signOut()
  } catch {
    errorMessage.value = '退出登录失败，请重试'
  }
}

async function applyRemote() {
  errorMessage.value = ''
  try {
    const settings = await account.useCloudVersion()
    store.applyCloudSettings(settings ?? defaultCloudSettings())
  } catch {
    errorMessage.value = '读取失败或设置已变化，请检查差异后重试。'
  }
}

function importLocal() {
  const candidate = account.importCandidate
  if (!candidate || account.unsynced || account.loadingCloud || account.loggingOut) return
  store.applyCloudSettings(candidate)
  void account.importLocal(candidate)
}

function confirm() {
  const action = confirmation.value
  confirmation.value = null
  if (action === 'logout') void signOut()
  else if (action === 'overwrite') void account.overwriteCloud()
  else if (action === 'remote') void applyRemote()
  else if (action === 'merge') {
    const settings = account.mergeConflict(account.conflict, store.resolveSourceName, side.value)
    if (settings) store.applyCloudSettings(settings)
    else errorMessage.value = '未能合并，请检查当前版本和冲突选项。'
  }
}
</script>

<template>
  <div class="mt-4 text-center">
    <p v-if="syncLabel" role="status" class="mb-2">{{ syncLabel }}</p>
    <div v-if="account.unsynced" class="d-flex flex-wrap justify-center ga-2">
      <v-btn
        v-if="account.syncStatus === 'dirty'"
        variant="tonal"
        :disabled="account.loggingOut"
        @click="account.retrySave()"
      >重试同步</v-btn>
      <template v-else-if="account.syncStatus === 'conflict'">
        <section v-if="plan" class="text-start w-100 conflict-review" aria-label="同步差异">
          <h3 class="text-title-medium">与上次同步相比 · 云端版本 {{ account.conflict?.revision }}</h3>
          <details v-for="row in plan.diffs" :key="row.field">
            <summary class="py-3">{{ row.field }} · 本机 {{ row.local.length }} 项，云端 {{ row.remote.length }} 项</summary>
            <p>本机：{{ row.local.join('；') || '未修改' }}</p>
            <p>云端：{{ row.remote.join('；') || '未修改' }}</p>
          </details>
          <fieldset v-if="plan.conflicts.length" class="pa-3 my-2 rounded-lg">
            <legend>请选择冲突项的处理方式</legend>
            <p>{{ plan.conflicts.join('、') }}</p>
            <label class="d-flex align-center ga-2 py-3"><input v-model="side" type="radio" value="local">冲突项采用本机修改</label>
            <label class="d-flex align-center ga-2 py-3"><input v-model="side" type="radio" value="remote">冲突项采用云端修改</label>
          </fieldset>
          <p v-if="plan.overflow" role="alert">合并结果超出容量或引用无效。请调整设置，系统不会截断数据。</p>
          <p v-else>合并会保留双方不冲突的修改，请先核对上方各项。</p>
        </section>
        <v-btn v-if="plan" color="primary" :disabled="conflictBusy || !plan.settings" @click="confirmation = 'merge'">合并双方修改</v-btn>
        <v-btn v-if="account.conflictReadable" :disabled="conflictBusy" @click="confirmation = 'remote'">使用云端版本</v-btn>
        <v-btn
          v-if="account.conflictReadable"
          :disabled="account.loadingCloud || account.loggingOut"
          @click="confirmation = 'overwrite'"
        >用本机版本覆盖</v-btn>
        <v-btn
          v-else
          variant="tonal"
          :loading="account.loadingCloud"
          :disabled="account.loadingCloud || account.loggingOut"
          @click="account.fetchConflict()"
        >重试读取云端版本</v-btn>
      </template>
    </div>
    <AppBanner v-if="errorMessage" type="error" class="mb-3" role="status">{{ errorMessage }}</AppBanner>
    <AppBanner v-if="account.importCandidate && !account.unsynced" class="mb-3 text-start" :icon="false">
      <p>云端还没有设置。导入不会删除本机游客偏好。</p>
      <div class="d-flex flex-wrap ga-2 mt-2">
        <v-btn variant="tonal" :disabled="account.loadingCloud || account.loggingOut" @click="importLocal">导入本机偏好</v-btn>
        <v-btn variant="text" @click="account.dismissImport()">不导入</v-btn>
      </div>
    </AppBanner>
    <AccountPrivacyPanel :key="account.user?.id" />
    <v-btn
      :class="{ 'mt-3': account.unsynced }"
      block
      color="error"
      rounded="lg"
      height="48"
      variant="flat"
      :loading="account.loggingOut"
      :disabled="account.loggingOut || account.managing || account.transitioning"
      @click="account.unsynced ? (confirmation = 'logout') : signOut()"
    >退出登录</v-btn>
  </div>

  <v-dialog
    :model-value="confirmation !== null"
    max-width="430"
    aria-labelledby="account-confirmation-title"
    @update:model-value="(open: boolean) => { if (!open) confirmation = null }"
  >
    <v-card>
      <v-card-title id="account-confirmation-title">
        {{ confirmation === 'logout' ? '退出登录？' : confirmation === 'merge' ? '合并双方修改？' : confirmation === 'remote' ? '使用云端版本？' : '覆盖云端设置？' }}
      </v-card-title>
      <v-card-text>
        <p v-if="confirmation === 'merge'">
          将同步双方的新增、删除、重命名与移动操作。{{ side ? `有冲突的项目以${side === 'local' ? '本机' : '云端'}为准。` : '' }}确认已核对差异？
        </p>
        <p v-else-if="confirmation === 'remote'">将丢弃所有尚未同步的本机修改，改用云端设置。</p>
        <p v-else>{{ confirmation === 'logout' ? '尚未保存的修改可能丢失。' : '此操作会用当前本机偏好替换已读取的云端版本。' }}</p>
      </v-card-text>
      <v-card-actions class="justify-end">
        <v-btn @click="confirmation = null">取消</v-btn>
        <v-btn color="error" variant="tonal" @click="confirm">
          {{ confirmation === 'logout' ? '确认退出' : confirmation === 'merge' ? '确认合并' : confirmation === 'remote' ? '确认使用云端' : '确认覆盖' }}
        </v-btn>
      </v-card-actions>
    </v-card>
  </v-dialog>
</template>

<style scoped>
.conflict-review { overflow-wrap: anywhere; }
.conflict-review summary, .conflict-review label { cursor: pointer; }
.conflict-review fieldset { min-inline-size: 0; }
</style>
