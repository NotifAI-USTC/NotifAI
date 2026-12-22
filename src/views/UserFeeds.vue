<script setup lang="ts">
import { useRoute } from 'vue-router'
import FeedSubscriptions from '../components/FeedSubscriptions.vue'

const route = useRoute()
</script>

<template>
  <div class="feed-subscriptions">
    <header>
      <v-btn
        icon="$arrowLeft"
        variant="text"
        aria-label="返回个人中心"
        title="返回个人中心"
        :to="{ name: 'User' }"
        replace
      />
      <h1>智能订阅</h1>
    </header>
    <FeedSubscriptions :session="route.query.session" />
  </div>
</template>

<style scoped>
@layer notifai-components {
  .feed-subscriptions {
    max-width: 1000px;
    margin-inline: auto;
    padding: 20px var(--page-gutter) 48px;
  }
  header {
    display: flex;
    align-items: center;
    gap: 12px;
    margin-bottom: 20px;
  }
  h1 {
    font-size: var(--page-heading);
  }
  .feed-subscriptions > :deep(.v-card) {
    border-radius: var(--panel-radius);
    border: var(--panel-line);
    box-shadow: var(--panel-shadow);
  }
  .feed-subscriptions :deep(.v-card-title) {
    padding-block: 16px;
    font-size: 1.125rem;
    font-weight: 700;
    white-space: normal;
  }
}
</style>
