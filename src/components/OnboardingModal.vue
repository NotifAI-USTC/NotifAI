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
    description: '教务处、质量工程 · 选课、奖学金、竞赛等',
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
    description: '研究生院 · 讲座、科研、毕业等',
    icon: '$flask',
    sources: ['gradschool'],
    categories: ['academic_lecture', 'research', 'graduation', 'internship_job', 'abroad'],
  },
  {
    value: 'freshman',
    title: '新生',
    description: '教务处、本科招生网、瀚海教学网 · 课程与校园生活等',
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
  <v-dialog
    :model-value="!account.loginDialogOpen"
    scrollable
    max-width="520"
    aria-labelledby="onboarding-title"
    content-class="onboarding-dialog"
    @update:model-value="!$event && !account.loginDialogOpen && enter()"
  >
    <v-card rounded="xl">
      <v-card-text class="onboarding-body">
        <header class="onboarding-header mb-4">
          <img src="/icons/icon.svg" alt="" width="40" height="40" class="app-logo" />
          <h2 id="onboarding-title" class="text-title-large font-weight-bold">
            欢迎使用 NotifAI-USTC
          </h2>
        </header>
        <p class="text-body-medium mb-1">选择身份，优先查看与你相关的通知。</p>
        <p class="text-body-small text-on-surface-variant mb-4">
          无需登录。偏好保存在本设备，可在首页「学院与屏蔽词」中调整。
        </p>
        <div class="d-flex flex-column ga-2" role="group" aria-label="选择身份并进入首页">
          <v-btn
            v-for="preset in identities"
            :key="preset.value"
            class="identity-option"
            variant="outlined"
            rounded="lg"
            :prepend-icon="preset.icon"
            append-icon="$chevronRight"
            @click="enter(preset)"
          >
            <span>
              <strong class="d-block">{{ preset.title }}</strong>
              <span class="text-body-small text-on-surface-variant">{{ preset.description }}</span>
            </span>
          </v-btn>
          <v-btn
            rounded="lg"
            min-height="48"
            class="identity-option text-center"
            color="primary"
            variant="tonal"
            @click="enter()"
          >
            暂不设置，直接浏览
          </v-btn>
        </div>
        <AppBanner v-if="error" type="warning" variant="tonal" class="mt-3" role="status">
          {{ error }}
          <v-btn variant="text" :loading="loading" @click="loadSources(true)"
            >重试加载来源列表</v-btn
          >
        </AppBanner>
        <p v-if="account.startupUnavailable" role="status">
          账号服务暂不可用，仍可继续设置游客偏好。
        </p>
        <p v-if="account.pageNotice === 'discarded'" role="status">
          账号已切换，未同步修改未保存。
        </p>
        <v-btn
          class="mt-3"
          variant="text"
          min-height="44"
          block
          @click="account.loginDialogOpen = true"
        >
          登录已有账号
        </v-btn>
      </v-card-text>
    </v-card>
  </v-dialog>
</template>

<style scoped>
@layer notifai-components {
  .onboarding-body {
    overflow-wrap: anywhere;
    overscroll-behavior: contain;
  }
  .onboarding-header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.75rem;
  }
  .identity-option {
    min-height: 44px;
    height: auto;
    padding-block: 0.75rem;
    text-align: start;
    white-space: normal;
    grid-template-columns: auto minmax(0, 1fr) auto;
    letter-spacing: normal;
    border-color: rgba(var(--v-theme-on-surface), 0.16);
  }
  .identity-option:is(:hover, :focus-visible) {
    border-color: rgb(var(--v-theme-primary));
  }
  .identity-option :deep(.v-btn__append) {
    color: rgb(var(--v-theme-on-surface-variant));
  }
  .identity-option.v-btn--variant-outlined :deep(.v-btn__content) {
    justify-content: start;
  }
  .onboarding-body :deep(.v-btn__content) {
    white-space: normal;
    min-width: 0;
  }
}
</style>
