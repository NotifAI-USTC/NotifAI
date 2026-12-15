<script setup lang="ts">
import { useRoute } from 'vue-router'
import FeedSubscriptions from '../components/FeedSubscriptions.vue'

const route = useRoute()
</script>

<template>
  <v-app-bar color="surface" elevation="1">
    <v-btn
      icon="$arrowLeft"
      variant="text"
      aria-label="返回个人中心"
      title="返回个人中心"
      :to="{ name: 'User' }"
      replace
    />
    <v-app-bar-title><h1 class="text-title-large">智能订阅</h1></v-app-bar-title>
  </v-app-bar>
  <v-container max-width="920">
    <FeedSubscriptions :session="route.query.session" />
  </v-container>
</template>
