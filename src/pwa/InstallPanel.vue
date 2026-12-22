<script setup lang="ts">
import { mdiCellphoneArrowDown, mdiCloudCheckOutline } from '@mdi/js'
import { applyUpdate, checkForUpdate, installApp, pwa } from './runtime'
</script>

<template>
  <section class="settings-panel install-panel" aria-labelledby="install-title">
    <h2 id="install-title" class="group-title">安装与离线使用</h2>
    <div class="install-row">
      <v-icon :icon="mdiCellphoneArrowDown" aria-hidden="true" />
      <div>
        <p v-if="pwa.installed" role="status">已安装 NotifAI</p>
        <template v-else>
          <p>添加到主屏幕或桌面</p>
          <v-btn
            v-if="pwa.prompt || pwa.installing"
            class="mt-2"
            variant="tonal"
            color="primary"
            min-height="44"
            :loading="pwa.installing"
            @click="installApp"
            >安装 NotifAI</v-btn
          >
          <p v-else class="hint">
            在浏览器菜单中查找“安装应用”。使用 iPhone 或 iPad 时，在 Safari
            的分享菜单中选择“添加到主屏幕”。
          </p>
          <p v-if="pwa.installMessage" class="hint" role="status">{{ pwa.installMessage }}</p>
        </template>
      </div>
    </div>
    <div class="install-row">
      <v-icon :icon="mdiCloudCheckOutline" aria-hidden="true" />
      <div>
        <p role="status">
          <template v-if="pwa.shell === 'unsupported'">当前环境不支持离线启动</template>
          <template v-else-if="pwa.shell === 'failed'">离线资源未能保存</template>
          <template v-else-if="pwa.shell === 'preparing'">正在准备离线资源…</template>
          <template v-else-if="pwa.update !== 'none'">新版本已就绪</template>
          <template v-else>离线启动已就绪</template>
        </p>
        <p v-if="pwa.shell === 'unsupported'" class="hint">
          请使用支持离线存储的浏览器访问 HTTPS 正式站点。
        </p>
        <p v-else-if="pwa.shell === 'failed'" class="hint">
          请检查网络和浏览器存储空间。联网时仍可使用网页版。
        </p>
        <p v-else class="hint">
          离线可查看已缓存的通知和收藏、本机游客待办。最新内容和账号同步需要联网。
        </p>
        <v-btn
          v-if="pwa.update !== 'none'"
          variant="text"
          color="primary"
          min-height="44"
          :loading="pwa.update === 'activating'"
          @click="applyUpdate"
          >更新并刷新</v-btn
        >
        <v-btn
          v-else-if="pwa.shell === 'ready' || pwa.shell === 'failed'"
          variant="text"
          color="primary"
          min-height="44"
          :disabled="pwa.offline"
          :loading="pwa.checking"
          @click="checkForUpdate"
          >{{ pwa.shell === 'failed' ? '重新准备离线资源' : '检查更新' }}</v-btn
        >
        <p v-if="pwa.checkMessage" role="status" class="hint">{{ pwa.checkMessage }}</p>
      </div>
    </div>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .install-panel {
    padding: var(--inset, 16px);
  }
  .group-title {
    font-size: 1.125rem;
    line-height: 1.5;
  }
  .install-row {
    display: grid;
    grid-template-columns: auto minmax(0, 1fr);
    gap: 16px;
    margin-block-start: 16px;
    line-height: 1.6;
  }
  .install-row .v-icon {
    color: rgb(var(--v-theme-primary));
    font-size: 1.25rem;
    margin-block-start: 3px;
  }
  .hint {
    margin-block-start: 4px;
    font-size: 0.875rem;
    color: var(--muted-ink);
  }
}
</style>
