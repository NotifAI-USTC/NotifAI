<script setup lang="ts">
import {
  computed,
  defineComponent,
  inject,
  nextTick,
  onBeforeUnmount,
  onMounted,
  ref,
  watch,
} from 'vue'
import { useTheme } from 'vuetify'
import {
  mdiAccountOutline,
  mdiBookmark,
  mdiBookmarkOutline,
  mdiCalendarCheckOutline,
  mdiHomeOutline,
} from '@mdi/js'
import { useRouter } from 'vue-router'
import { ACCOUNT_STARTUP_READY, useUserSettingsStore } from './stores/userSettings'
import { useAccountStore } from './stores/account'
import { useWindowSize } from './composables/useWindowSize'
import { useSnackbar } from './composables/useSnackbar'
import { useForegroundDdlReminder } from './composables/useForegroundDdlReminder'
import { useAgendaReminders } from './composables/useAgenda'
import OnboardingPanel from './components/OnboardingPanel.vue'
import AccountLoginDialog from './components/AccountLoginDialog.vue'
import SsoSignupDialog from './components/SsoSignupDialog.vue'
import AppBanner from './components/AppBanner.vue'
import UpdateBanner from './pwa/UpdateBanner.vue'

const icpRecordNumber = import.meta.env.VITE_ICP_RECORD_NUMBER?.trim()
const policeRecordNumber = import.meta.env.VITE_POLICE_RECORD_NUMBER?.trim()
const policeRecordCode = policeRecordNumber?.match(/\d+(?=\s*号?$)/)?.[0]
const policeRecordUrl = policeRecordCode
  ? `https://beian.mps.gov.cn/#/query/webSearch?code=${policeRecordCode}`
  : 'https://beian.mps.gov.cn/'

const router = useRouter()
useAgendaReminders()
const store = useUserSettingsStore()
const account = useAccountStore()
const accountStartupReady = inject(ACCOUNT_STARTUP_READY, () => ref(false), true)
const theme = useTheme()
const { width, isMobile } = useWindowSize()
// Reserve space before layout. Auto-measuring a wrapping footer changes the
// observed app height during the same ResizeObserver delivery on rotation.
const recordHeight = computed(() =>
  icpRecordNumber && policeRecordNumber && width.value < 390 ? 64 : 40,
)
const snackbar = useSnackbar()
const ForegroundDdlReminder = defineComponent({
  setup() {
    useForegroundDdlReminder()
    return () => null
  },
})

const startupLogoutFailed = ref(false)
const ssoError = ref('')
const accountOverlaysReady = ref(false)
const showGuestOverlays = computed(
  () => accountOverlaysReady.value && !account.user && !account.transitioning,
)
const showRoute = computed(
  () =>
    !account.transitioning &&
    (store.scopeReady ||
      ['Home', 'Calendar', 'Detail'].includes(String(router.currentRoute.value.name))),
)
let sessionCheckPending = false
const showSsoSignup = computed(() => {
  const { name, query } = router.currentRoute.value
  return showGuestOverlays.value && name === 'User' && query.sso === 'signup'
})

async function logoutUnavailableAccount() {
  startupLogoutFailed.value = false
  try {
    await account.signOut()
  } catch {
    startupLogoutFailed.value = true
  }
}

function checkCurrentSession() {
  if (accountStartupReady.value) void account.checkSession()
  else sessionCheckPending = true
}

async function startAccount() {
  // The app shell and public routes do not wait for the account network.
  await nextTick()
  await account.bootstrap()
  // Reconcile changes received during bootstrap before activating any scope.
  while (sessionCheckPending && !account.transitioning) {
    sessionCheckPending = false
    await account.checkSession()
  }
  accountStartupReady.value = true
}

function onStorage(event: StorageEvent) {
  if (event.key === account.sessionChangeKey) checkCurrentSession()
}

function onVisibility() {
  if (document.visibilityState === 'visible') checkCurrentSession()
}

function onPageShow(event: PageTransitionEvent) {
  if (event.persisted) checkCurrentSession()
}

function retryAccountStartup() {
  window.location.reload()
}

async function clearSsoReturn() {
  const route = router.currentRoute.value
  const query = { ...route.query }
  delete query.sso
  await router.replace({ name: 'User', query, hash: route.hash })
}

async function dismissSsoSignup(message?: string) {
  if (!showSsoSignup.value) return
  if (message && !account.user && !account.transitioning) {
    ssoError.value = message
    account.loginDialogOpen = true
  }
  await clearSsoReturn()
}

async function handleSsoReturn() {
  await router.isReady()
  const route = router.currentRoute.value
  const result = route.query.sso
  if (route.name !== 'User') return
  if (result === 'signup') {
    if (account.user) await clearSsoReturn()
    else account.loginDialogOpen = false
    return
  }
  if (result !== 'ok' && result !== 'failed') return
  await clearSsoReturn()
  if (result === 'ok' && account.user) {
    account.notifySessionChange()
    return
  }
  const message = '单点登录未完成，请重试。'
  if (account.user) {
    snackbar.showError(message)
  } else {
    ssoError.value = message
    account.loginDialogOpen = true
  }
}

onMounted(() => {
  window.addEventListener('storage', onStorage)
  window.addEventListener('pageshow', onPageShow)
  document.addEventListener('visibilitychange', onVisibility)
  void startAccount()
})
onBeforeUnmount(() => {
  window.removeEventListener('storage', onStorage)
  window.removeEventListener('pageshow', onPageShow)
  document.removeEventListener('visibilitychange', onVisibility)
})

watch(
  () => store.scopeReady,
  async (ready) => {
    if (!ready) return
    await handleSsoReturn()
    accountOverlaysReady.value = true
  },
  { immediate: true },
)

// Preserve the reading position through the dashboard's short action paths.
const retainedPages = computed(() =>
  ['Home', 'Detail', 'Discovery', 'Agenda', 'Subscription'].includes(
    String(router.currentRoute.value.name),
  )
    ? ['Home']
    : [],
)

const activeTab = ref('Home')
const isDetailRoute = computed(() => router.currentRoute.value.name === 'Detail')
const detailActionTarget = ref<HTMLElement | null>(null)
const tabs = [
  { name: 'Home', path: '/', icon: '$home', outline: mdiHomeOutline, label: '首页' },
  {
    name: 'Calendar',
    path: '/calendar',
    icon: '$calendar',
    outline: '$calendarBlankOutline',
    label: '日历',
  },
  {
    name: 'Agenda',
    path: '/agenda',
    icon: '$calendarCheck',
    outline: mdiCalendarCheckOutline,
    label: '待办',
  },
  {
    name: 'Favorites',
    path: '/favorites',
    icon: mdiBookmark,
    outline: mdiBookmarkOutline,
    label: '收藏',
  },
  { name: 'User', path: '/user', icon: '$account', outline: mdiAccountOutline, label: '我的' },
]

const desktopTabs = [
  tabs[0]!,
  {
    name: 'Discovery',
    path: '/discover',
    icon: '$compass',
    outline: '$compass',
    label: '校园发现',
  },
  ...tabs.slice(1),
]
const desktopTab = computed(() =>
  router.currentRoute.value.name === 'Discovery' ? 'Discovery' : activeTab.value,
)
const main = ref<HTMLElement>()
function getActiveTab(path: string): string | undefined {
  if (path === '/discover') return 'Home'
  if (path === '/user' || path.startsWith('/user/')) return 'User'
  return tabs.find((tab) => tab.path === path)?.name
}

// 路由变化时同步激活标签
watch(
  () => router.currentRoute.value.path,
  (path) => {
    if (path.startsWith('/detail')) return
    const tab = getActiveTab(path)
    if (tab) activeTab.value = tab
  },
  { immediate: true },
)

// 深色模式同步
watch(
  () => store.isDark,
  (dark) => {
    theme.change(dark ? 'dark' : 'light')
  },
  { immediate: true },
)

watch(
  () => store.persistenceError,
  (message) => {
    if (!message) return
    snackbar.showError(message)
    store.clearPersistenceError()
  },
  { immediate: true },
)
</script>

<template>
  <v-app>
    <button class="skip-nav" @click="main?.focus()">跳到主要内容</button>
    <v-layout-item
      v-if="!isMobile && !isDetailRoute"
      :model-value="true"
      position="top"
      :order="-10"
      :size="68"
      class="site-header"
    >
      <header class="masthead-content">
        <router-link to="/" class="brand" aria-label="NotifAI 首页">
          <img src="/icons/icon.svg" alt="" width="52" height="52" class="app-logo" />
          <span>Notif<span>AI</span></span>
          <small>USTC</small>
        </router-link>
        <nav class="app-nav" aria-label="主导航">
          <router-link
            v-for="tab in desktopTabs"
            :key="tab.name"
            :to="tab.path"
            :class="{ 'nav-current': desktopTab === tab.name }"
          >
            <v-icon :icon="desktopTab === tab.name ? tab.icon : tab.outline" size="20" />
            {{ tab.label }}
          </router-link>
        </nav>
        <v-btn
          :icon="store.isDark ? '$themeLight' : '$themeDark'"
          :aria-label="store.isDark ? '切换至浅色模式' : '切换至深色模式'"
          variant="text"
          size="44"
          :disabled="!store.scopeReady"
          @click="store.setDarkMode(store.isDark ? 'light' : 'dark')"
        />
      </header>
    </v-layout-item>
    <v-navigation-drawer
      v-else-if="!isMobile"
      permanent
      :width="56"
      aria-label="通知操作"
      class="app-nav"
    >
      <div ref="detailActionTarget" class="detail-rail" />
    </v-navigation-drawer>

    <!-- 主内容区 -->
    <v-main class="app-main">
      <UpdateBanner />
      <div ref="main" tabindex="-1" />
      <v-container
        v-if="
          store.scopeReady &&
          !account.transitioning &&
          (account.pageNotice ||
            (account.startupUnavailable && (store.hasOnboarded || account.user)))
        "
      >
        <AppBanner v-if="account.pageNotice" type="warning" class="mb-2" role="status">
          {{
            account.pageNotice === 'discarded'
              ? '账号已切换，未同步修改未保存'
              : '本机偏好仍保留，但无法在此标签页提供导入。'
          }}
          <template #append>
            <v-btn variant="text" @click="account.pageNotice = null">关闭</v-btn>
          </template>
        </AppBanner>
        <AppBanner v-if="account.startupUnavailable" type="warning" role="status">
          <p v-if="startupLogoutFailed">退出登录失败，请重试。</p>
          <p v-else-if="account.user">
            无法加载 {{ account.user.displayName }} 的云端设置。可继续浏览通知，偏好暂不可编辑。
          </p>
          <p v-else>账号服务暂不可用。仍可使用本机游客设置。</p>
          <div class="d-flex flex-wrap ga-2 mt-2">
            <v-btn variant="tonal" :disabled="account.loggingOut" @click="retryAccountStartup"
              >重试连接</v-btn
            >
            <v-btn
              v-if="account.user"
              variant="text"
              :disabled="account.loggingOut"
              :loading="account.loggingOut"
              @click="logoutUnavailableAccount"
              >退出登录</v-btn
            >
          </div>
        </AppBanner>
      </v-container>
      <router-view v-if="showRoute" v-slot="{ Component }">
        <keep-alive :include="retainedPages">
          <component
            :is="Component"
            v-bind="isDetailRoute ? { actionTarget: detailActionTarget } : {}"
          >
            <template #onboarding>
              <OnboardingPanel v-if="showGuestOverlays && !store.hasOnboarded" />
            </template>
          </component>
        </keep-alive>
      </router-view>
    </v-main>

    <ForegroundDdlReminder v-if="store.scopeReady && !account.transitioning" />
    <SsoSignupDialog v-if="showSsoSignup" @dismiss="dismissSsoSignup" />
    <AccountLoginDialog
      v-if="showGuestOverlays && !showSsoSignup"
      :sso-error="ssoError"
      @clear-sso-error="ssoError = ''"
    />

    <!-- 移动端：底部导航栏；详情页改为当前通知的操作按钮 -->
    <v-bottom-navigation
      v-if="isMobile"
      v-model="activeTab"
      tag="nav"
      class="primary-navigation"
      :grow="!isDetailRoute"
      color="primary"
      :aria-label="isDetailRoute ? '通知操作' : '主导航'"
    >
      <div v-if="isDetailRoute" ref="detailActionTarget" class="detail-bottom-bar" />
      <template v-else>
        <v-btn v-for="tab in tabs" :key="tab.name" :to="tab.path" :value="tab.name">
          <v-icon :icon="activeTab === tab.name ? tab.icon : tab.outline" />
          <span>{{ tab.label }}</span>
        </v-btn>
      </template>
    </v-bottom-navigation>
    <v-layout-item
      v-if="icpRecordNumber || policeRecordNumber"
      position="bottom"
      :model-value="true"
      :order="1"
      :size="recordHeight"
    >
      <footer
        class="record-links d-flex flex-wrap align-center justify-center ga-2 overflow-auto h-100 bg-surface px-2"
      >
        <a
          v-if="icpRecordNumber"
          href="https://beian.miit.gov.cn/"
          class="text-on-surface-variant"
          target="_blank"
          rel="noopener noreferrer"
        >
          {{ icpRecordNumber }}
        </a>
        <a
          v-if="policeRecordNumber"
          :href="policeRecordUrl"
          target="_blank"
          rel="noopener noreferrer"
          class="d-inline-flex align-center ga-1 text-on-surface-variant"
        >
          <img src="/icons/police-record.png" alt="" width="20" height="20" />
          {{ policeRecordNumber }}
        </a>
      </footer>
    </v-layout-item>
    <!-- 全局提示 -->
    <v-snackbar
      v-model="snackbar.show.value"
      :color="snackbar.color.value"
      :timeout="snackbar.timeout.value"
      location="top"
    >
      {{ snackbar.text.value }}
      <template #actions>
        <v-btn variant="text" color="inherit" @click="snackbar.hide()">关闭</v-btn>
      </template>
    </v-snackbar>
  </v-app>
</template>

<style>
@layer notifai-components {
  /* Route app bars change layout padding. Apply it immediately so v4's
     layout observer doesn't interrupt a padding transition mid-resize. */
  .app-main {
    transition: none;
  }

  .app-main .v-app-bar {
    box-shadow: none;
    border-block-end: thin solid rgba(var(--v-border-color), var(--v-border-opacity));
  }
  .app-main .v-app-bar-title {
    font-weight: 650;
  }
  .skip-nav {
    position: fixed;
    z-index: 1100;
    top: 8px;
    left: 12px;
    transform: translateY(-160%);
    color: rgb(var(--v-theme-on-primary));
    background: rgb(var(--v-theme-primary));
    border-radius: 10px;
    padding: 12px 18px;
  }
  .skip-nav:focus-visible {
    transform: none;
  }
  .site-header {
    border-block-end: var(--panel-line);
    background: rgb(var(--v-theme-surface));
  }
  .masthead-content {
    height: 100%;
    width: min(100%, var(--page-width));
    padding-inline: var(--page-gutter);
    margin-inline: auto;
    display: flex;
    align-items: center;
    gap: clamp(16px, 2.5vw, 40px);
  }
  .brand {
    display: inline-flex;
    align-items: center;
    color: inherit;
    font:
      800 1.55rem/1 Arial,
      sans-serif;
    letter-spacing: -0.055em;
    text-decoration: none;
  }
  .brand img {
    margin-inline: -10px -4px;
  }
  .brand span span {
    color: rgb(var(--v-theme-primary));
  }
  .brand small {
    margin-inline-start: 9px;
    font-size: 0.69rem;
    letter-spacing: 0.09em;
    color: var(--muted-ink);
    padding: 5px 7px;
    background: rgb(var(--v-theme-background));
    border-radius: 6px;
  }
  .site-header .app-nav {
    flex: 1;
    display: flex;
    gap: clamp(2px, 0.5vw, 10px);
  }
  .site-header .app-nav a {
    display: inline-flex;
    align-items: center;
    gap: 7px;
    border-radius: 12px;
    min-height: 44px;
    padding-inline: clamp(10px, 1.2vw, 19px);
    text-decoration: none;
    font-size: 0.94rem;
    font-weight: 550;
    color: var(--muted-ink);
    white-space: nowrap;
  }
  .site-header .app-nav a:last-child {
    margin-inline-start: auto;
  }
  .site-header .app-nav a:is(:hover, :focus-visible, .nav-current) {
    color: rgb(var(--v-theme-primary));
    background: var(--accent-wash);
  }
  .site-header .app-nav .nav-current {
    font-weight: 750;
  }
  .primary-navigation {
    border-block-start: var(--panel-line);
    box-shadow: 0 -4px 18px rgba(var(--v-theme-on-surface), 0.035);
  }
  .primary-navigation .v-btn--active {
    font-weight: 750;
  }
  .primary-navigation .v-btn:not(.v-btn--active),
  .record-links a {
    color: rgb(var(--v-theme-on-surface-variant));
  }
  .record-links a:not(:hover, :focus-visible) {
    text-decoration: none;
  }
  .record-links {
    border-block-start: thin solid rgba(var(--v-border-color), var(--v-border-opacity));
  }
  .primary-navigation .v-btn {
    min-inline-size: 0;
    flex: 1 1 0;
    padding-inline: 0;
    font-size: min(0.75rem, 5vw);
  }
  .record-links {
    font-size: min(0.75rem, 3.6vw);
    line-height: 1.35;
  }
  .v-theme--dark .app-logo {
    filter: brightness(1.6) contrast(0.4) saturate(1.6);
  }

  .detail-rail {
    height: 100%;
    padding-block: 8px;
    overflow-y: auto;
  }

  .detail-bottom-bar {
    --detail-action-direction: row;
    display: flex;
    width: 100%;
    padding-inline: 8px;
  }
}
</style>
