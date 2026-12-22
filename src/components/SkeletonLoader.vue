<script setup lang="ts">
defineProps<{
  type?: 'card' | 'detail'
}>()
</script>

<template>
  <div class="skeleton-wrapper">
    <!-- 卡片骨架屏 -->
    <v-row v-if="type === 'card'">
      <v-col v-for="i in 6" :key="i" cols="12" sm="6" lg="4">
        <v-skeleton-loader type="article, actions" rounded="lg" loading aria-label="正在加载通知" />
      </v-col>
    </v-row>

    <!-- 详情页骨架屏 -->
    <template v-else>
      <v-container>
        <v-row class="justify-center">
          <v-col cols="12" md="8" lg="6">
            <v-card class="mb-4" rounded="lg">
              <v-skeleton-loader type="image, article" :loading="true" />
            </v-card>
            <v-card rounded="lg">
              <v-skeleton-loader type="article, article" :loading="true" />
            </v-card>
          </v-col>
        </v-row>
      </v-container>
    </template>
  </div>
</template>

<style scoped>
@layer notifai-components {
  .skeleton-wrapper {
    padding: 16px;
    overflow: hidden;
  }
}
</style>
