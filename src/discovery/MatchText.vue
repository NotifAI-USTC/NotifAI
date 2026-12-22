<script setup lang="ts">
import { computed } from 'vue'

const props = defineProps<{ text: string; query: string }>()
// Keep original spelling and offsets even when case folding changes string length.
const pattern = computed(() => {
  const terms = [...new Set(props.query.trim().split(/\s+/u).filter(Boolean))]
  if (!terms.length) return null
  const words = terms
    .sort((a, b) => b.length - a.length)
    .map((term) => term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
  return new RegExp(`(${words.join('|')})`, 'giu')
})
const parts = computed(() => pattern.value && props.text.split(pattern.value))
</script>

<template>
  <template v-if="parts">
    <template v-for="(part, index) in parts" :key="index">
      <mark v-if="index % 2">{{ part }}</mark
      ><template v-else>{{ part }}</template>
    </template>
  </template>
  <template v-else>{{ text }}</template>
</template>

<style scoped>
@layer notifai-components {
  mark {
    color: rgb(var(--v-theme-on-surface));
    background: rgba(var(--v-theme-primary), 0.16);
    text-decoration: underline;
    text-underline-offset: 0.16em;
    border-radius: 2px;
  }
  @media (forced-colors: active) {
    mark {
      color: HighlightText;
      background: Highlight;
    }
  }
}
</style>
