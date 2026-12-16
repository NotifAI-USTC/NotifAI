<script setup lang="ts">
import { computed, onMounted, useId } from 'vue'
import { useRecommendationConsentStore } from '../stores/recommendationFeedbackConsent'
import AppBanner from './AppBanner.vue'

const props = defineProps<{ userId: string; revokeOnly?: boolean }>()
const consent = useRecommendationConsentStore()
const descriptionId = useId()
const modeId = useId()
const visible = computed(
  () => consent.issue || consent.settings?.available || consent.settings?.enabled,
)

function restoreConfirmed(event: Event) {
  // A native checkbox toggles before the request settles, even with a controlled model.
  if (event.target instanceof HTMLInputElement)
    event.target.checked = consent.settings?.enabled === true
}

onMounted(() => void consent.check(props.userId))
</script>

<template>
  <v-card v-if="visible" class="mb-4">
    <v-card-title tag="h2">隐私与个性化</v-card-title>
    <v-divider />
    <v-card-text>
      <AppBanner
        v-if="consent.issue === 'load' || consent.issue === 'unknown'"
        type="error"
        role="alert"
      >
        <template v-if="consent.issue === 'unknown'">
          {{
            consent.busy
              ? '正在核实推荐是否已关闭…'
              : '无法确认推荐是否已关闭。已隐藏推荐和反馈，请重试核实。'
          }}
        </template>
        <template v-else>无法读取推荐设置，请重试。</template>
        <template #append>
          <v-btn variant="text" :disabled="consent.busy" @click="consent.check(userId)">重试</v-btn>
        </template>
      </AppBanner>
      <template v-if="consent.settings">
        <p :id="descriptionId" class="text-body-medium">
            根据「感兴趣」标记、收藏和订阅推荐，不使用点击或已读记录。关闭推荐会清除这些标记。
        </p>
        <p v-if="revokeOnly" class="text-body-medium mt-2">云端偏好暂不可用，仍可关闭推荐。</p>
        <div @change="restoreConfirmed">
          <v-switch
            label="个性化通知推荐"
            role="switch"
            :aria-describedby="descriptionId"
            :model-value="consent.settings.enabled"
            :disabled="
              consent.busy ||
              (!consent.settings.enabled && (revokeOnly || !consent.settings.available))
            "
            :loading="consent.busy"
            color="primary"
            hide-details
            @update:model-value="consent.save(userId, $event === true)"
          />
        </div>
        <AppBanner v-if="consent.issue === 'still-enabled'" type="warning" role="alert">
          推荐仍处于开启状态，请重试关闭。已暂停显示推荐和反馈。
          <template #append>
            <v-btn variant="text" :disabled="consent.busy" @click="consent.save(userId, false)"
              >重试关闭</v-btn
            >
          </template>
        </AppBanner>
        <AppBanner v-else-if="consent.issue === 'save'" type="error" role="alert">
          无法保存推荐设置，请重试。
        </AppBanner>
        <AppBanner v-else-if="consent.issue === 'changed'" type="warning" role="status">
          推荐设置已变更，已重新读取。请确认后再操作。
        </AppBanner>
        <template v-if="consent.settings.enabled && consent.settings.available && !revokeOnly">
          <v-switch
            label="严格按订阅推荐"
            role="switch"
            :aria-describedby="modeId"
            :model-value="consent.mode === 'strict'"
            color="primary"
            hide-details
            @update:model-value="consent.setMode($event === true ? 'strict' : 'discover')"
          />
          <p :id="modeId" class="text-body-small">
            开启后只在已订阅的来源和分类里推荐。此设置只保存在本机。
          </p>
          <p v-if="!consent.modeSaved" class="text-body-small text-error" role="alert">
            本机无法保存此偏好，仅本次访问生效。
          </p>
        </template>
      </template>
    </v-card-text>
  </v-card>
</template>
