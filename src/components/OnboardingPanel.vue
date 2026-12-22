<script setup lang="ts">
import { onMounted } from 'vue'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore, type OnboardingIdentity } from '../stores/userSettings'
import { SOURCE_CATALOG_FALLBACK, type NoticeCategoryKey } from '../types/notice'
import { useCampusPreferences } from '../composables/useCampusPreferences'
import { useSourceCatalog } from '../composables/useSourceCatalog'
import AppBanner from './AppBanner.vue'

interface IdentityPreset {
  value: OnboardingIdentity
  title: string
  description: string
  icon: string
  sources: string[]
  categories: NoticeCategoryKey[]
}

const identities: IdentityPreset[] = [
  {
    value: 'undergraduate',
    title: '本科生',
    description: '选课、奖学金、竞赛',
    icon: '$school',
    sources: ['teach', 'pms'],
    categories: [
      'course_selection',
      'exam',
      'scholarship',
      'competition',
      'abroad',
      'internship_job',
    ],
  },
  {
    value: 'postgraduate',
    title: '研究生',
    description: '讲座、科研、毕业',
    icon: '$flask',
    sources: ['gradschool'],
    categories: ['academic_lecture', 'research', 'graduation', 'internship_job', 'abroad'],
  },
  {
    value: 'freshman',
    title: '新生',
    description: '课程与校园生活',
    icon: '$domain',
    sources: ['teach', 'zsb', 'course'],
    categories: [
      'course_selection',
      'exam',
      'scholarship',
      'course_info',
      'campus_event',
      'logistics',
    ],
  },
]

const store = useUserSettingsStore()
const account = useAccountStore()
const { setRole } = useCampusPreferences()
const { sourceItems, loadSources, error, loading } = useSourceCatalog()
onMounted(() => void loadSources())

function enter(preset?: IdentityPreset) {
  // 不等待网络。优先按稳定 ID 匹配改名来源；旧目录没有 ID 时按内置名称匹配。
  const channels = preset
    ? preset.sources.flatMap((id) => {
        const original = SOURCE_CATALOG_FALLBACK.find((item) => item.id === id)?.name
        const current = sourceItems.value.find((item) =>
          item.id ? item.id === id : item.name === original,
        )
        return current ? [current.name] : []
      })
    : store.subscribedChannels
  store.completeOnboarding({
    identity: preset?.value ?? 'custom',
    channels:
      preset && !channels.length
        ? SOURCE_CATALOG_FALLBACK.filter(
            (source) => source.id && preset.sources.includes(source.id),
          ).map((source) => source.name)
        : channels,
    categories: preset?.categories ?? store.subscribedCategories,
    keywords: store.blackKeywords,
  })
  if (store.hasOnboarded) setRole(preset?.title ?? '暂不设置')
}
</script>

<template>
  <section class="welcome" aria-labelledby="onboarding-title">
    <header class="onboarding-header">
      <h2 id="onboarding-title">选择身份</h2>
      <p>优先看与你有关的通知。偏好仅存本机，随时可改。</p>
      <v-btn variant="text" color="primary" @click="account.loginDialogOpen = true">
        登录已有账号
      </v-btn>
    </header>
    <div class="identity-options" role="group" aria-label="选择身份并进入首页">
      <v-btn
        v-for="preset in identities"
        :key="preset.value"
        class="identity-option"
        variant="text"
        :prepend-icon="preset.icon"
        @click="enter(preset)"
      >
        <span>
          <strong>{{ preset.title }}</strong>
          <span class="description">{{ preset.description }}</span>
        </span>
      </v-btn>
      <v-btn class="identity-option" color="primary" variant="text" @click="enter()">
        暂不设置，直接浏览
      </v-btn>
    </div>
    <AppBanner v-if="error" type="warning" variant="tonal" class="mt-3" role="status">
      {{ error }}
      <v-btn variant="text" :loading="loading" @click="loadSources(true)">重试加载来源列表</v-btn>
    </AppBanner>
    <p v-if="account.startupUnavailable" role="status">账号服务暂不可用，仍可继续设置游客偏好。</p>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .welcome {
    background: rgb(var(--v-theme-surface));
    border: var(--panel-line);
    border-radius: var(--panel-radius);
    padding: 8px clamp(14px, 2vw, 22px) 18px;
    margin-block-end: 18px;
    overflow-wrap: anywhere;
  }
  .onboarding-header {
    display: flex;
    align-items: center;
    gap: 0 16px;
    flex-wrap: wrap;
    margin-bottom: 8px;
  }
  .onboarding-header h2 {
    font-size: 1.125rem;
  }
  .onboarding-header p,
  .description {
    font-size: 0.875rem;
    color: var(--muted-ink);
  }
  .onboarding-header .v-btn {
    margin-inline-start: auto;
    min-height: 44px;
    padding-inline: 4px;
  }
  .identity-options {
    display: grid;
    grid-template-columns: repeat(3, 1fr) auto;
    gap: 10px;
  }
  .identity-option {
    background: var(--accent-wash);
    min-height: 44px;
    min-width: 0;
    height: auto;
    white-space: normal;
    text-align: start;
    padding: 12px;
  }
  .identity-option:last-child {
    background: transparent;
  }
  .identity-option :deep(.v-btn__prepend) {
    color: rgb(var(--v-theme-primary));
  }
  .identity-option :deep(.v-btn__content) {
    min-width: 0;
    white-space: normal;
  }
  .description {
    margin-inline-start: 10px;
    font-size: 0.8rem;
  }
  @media (max-width: 1099px) {
    .description {
      display: block;
      margin: 2px 0 0;
    }
  }
  @media (max-width: 780px) {
    .identity-options {
      grid-template-columns: repeat(3, minmax(0, 1fr));
      gap: 6px;
    }
    .identity-option:last-child {
      grid-column: 1 / -1;
    }
    .welcome {
      padding-bottom: 5px;
    }
    .description {
      display: none;
    }
    .onboarding-header p {
      order: 1;
      flex-basis: 100%;
      font-size: 0.8125rem;
    }
    .identity-option {
      padding: 6px;
    }
  }
  @media (max-width: 380px) {
    .identity-option :deep(.v-btn__prepend) {
      display: none;
    }
  }
}
</style>
