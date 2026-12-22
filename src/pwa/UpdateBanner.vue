<script setup lang="ts">
import { ref, watch } from 'vue'
import { mdiWifiOff } from '@mdi/js'
import AppBanner from '../components/AppBanner.vue'
import { applyUpdate, pwa } from './runtime'

const deferred = ref(false)
watch(
  () => pwa.update,
  () => (deferred.value = false),
)
</script>

<template>
  <div v-if="pwa.offline || (pwa.update !== 'none' && !deferred)" class="pwa-notices">
    <AppBanner v-if="pwa.offline" type="info" :icon="mdiWifiOff" role="status">
      当前离线，通知和收藏仅显示已缓存的内容。联网后可重试加载。
    </AppBanner>
    <AppBanner v-if="pwa.update !== 'none' && !deferred" type="info" role="status">
      <div class="d-flex align-center flex-wrap ga-2">
        <span class="flex-grow-1">新版本已就绪，请保存更改后刷新。</span>
        <v-btn
          variant="tonal"
          min-height="44"
          :loading="pwa.update === 'activating'"
          @click="applyUpdate"
          >刷新使用新版</v-btn
        >
        <v-btn
          variant="text"
          min-height="44"
          :disabled="pwa.update === 'activating'"
          @click="deferred = true"
          >稍后</v-btn
        >
      </div>
    </AppBanner>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .pwa-notices {
    display: grid;
    gap: 8px;
    max-inline-size: var(--page-width);
    margin-inline: auto;
    padding: 12px var(--page-gutter) 0;
  }
}
</style>
