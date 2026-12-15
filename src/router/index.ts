import { createRouter, createWebHashHistory } from 'vue-router'
import type { RouteRecordRaw } from 'vue-router'

const routes: RouteRecordRaw[] = [
  {
    path: '/',
    name: 'Home',
    component: () => import('../views/Home.vue'),
    meta: { title: '通知看板' },
  },
  {
    path: '/detail/:id',
    name: 'Detail',
    component: () => import('../views/Detail.vue'),
    meta: { title: '通知详情' },
  },
  {
    path: '/user/subscription',
    name: 'Subscription',
    component: () => import('../views/Subscription.vue'),
    meta: { title: '订阅与屏蔽' },
  },
  {
    path: '/user/feeds',
    name: 'UserFeeds',
    component: () => import('../views/UserFeeds.vue'),
    meta: { title: '智能订阅' },
  },
  {
    // Keep old bookmarks and shared links working after moving the page under User.
    path: '/subscription',
    redirect: { name: 'Subscription' },
  },
  {
    path: '/user',
    name: 'User',
    component: () => import('../views/User.vue'),
    meta: { title: '个人中心' },
  },
  {
    path: '/discover',
    name: 'Discovery',
    component: () => import('../views/Discovery.vue'),
    meta: { title: '校园发现' },
  },
  {
    path: '/agenda',
    name: 'Agenda',
    component: () => import('../views/Agenda.vue'),
    meta: { title: '我的待办' },
  },
  {
    path: '/calendar',
    name: 'Calendar',
    component: () => import('../views/Calendar.vue'),
    meta: { title: '通知日历' },
  },
  {
    path: '/favorites',
    name: 'Favorites',
    component: () => import('../views/Favorites.vue'),
    meta: { title: '我的收藏' },
  },
  {
    path: '/:pathMatch(.*)*',
    redirect: '/',
  },
]

// SSO lands on the explicit entry file to bypass Android App Links. Normalize
// it before hash history captures the current pathname for subsequent links.
if (window.location.pathname.endsWith('/index.html')) {
  const url = new URL(window.location.href)
  url.pathname = url.pathname.slice(0, -'index.html'.length)
  window.history.replaceState(window.history.state, '', url)
}

const router = createRouter({
  history: createWebHashHistory(),
  routes,
  scrollBehavior(_to, _from, savedPosition) {
    if (savedPosition) {
      return savedPosition
    }
    return { top: 0 }
  },
})

router.afterEach((to) => {
  const title = typeof to.meta.title === 'string' ? to.meta.title : '校园通知'
  document.title = `${title} | NotifAI-USTC`
})

export default router
