<script setup lang="ts">
import AppBanner from './AppBanner.vue'
defineProps<{ kind: 'loading' | 'error' | 'empty'; text: string }>()
defineEmits<{ retry: [] }>()
</script>
<template>
  <AppBanner v-if="kind === 'error'" type="error" role="alert" class="mb-3">
    {{ text }}
    <template #append
      ><v-btn variant="text" min-height="44" @click="$emit('retry')">重试</v-btn></template
    >
  </AppBanner>
  <div
    v-else-if="kind === 'loading'"
    role="status"
    class="d-flex align-center justify-center ga-3 py-6 text-on-surface-variant"
  >
    <v-progress-circular indeterminate size="22" width="2" color="primary" />{{ text }}
  </div>
  <section v-else class="empty-feed">
    <v-icon icon="$inboxOutline" size="40" color="primary" />
    <h2>{{ text }}</h2>
    <slot />
  </section>
</template>
<style scoped>
@layer notifai-components {
  .empty-feed {
    padding: 28px 16px;
    display: flex;
    flex-direction: column;
    gap: 10px;
    text-align: center;
    align-items: center;
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    background: rgb(var(--v-theme-surface));
    overflow-wrap: anywhere;
  }
  h2 {
    font-size: 1.125rem;
  }
  .empty-feed :deep(.v-btn) {
    white-space: normal;
    height: auto;
    min-height: 44px;
    max-width: 100%;
  }
}
</style>
