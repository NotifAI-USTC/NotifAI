/// <reference lib="es2024.promise" />

import { expect, test, type Page } from '@playwright/test'
import { mockNotices } from '../../src/mock/notices'

const alice = { id: 'a'.repeat(32), username: 'alice', displayName: 'Alice' }
const bob = { id: 'b'.repeat(32), username: 'bob', displayName: 'Bob' }
const preferencesUrl = '**/api/me/recommendation-settings'
const recommendationsUrl = '**/api/me/recommendations'
const feedbackUrl = '**/api/me/recommendation-feedback/*'
const ranked = [mockNotices[1]!, mockNotices[0]!]
const rankedLinks = ranked.map(({ title }) => `打开通知：${title}`)

function pausedResponse() {
  const { promise: pending, resolve: release } = Promise.withResolvers<void>()
  return { pending, release }
}

const region = (page: Page) => page.getByRole('region', { name: '为你推荐' })
const switchControl = (page: Page) => page.getByRole('switch', { name: '个性化通知推荐' })

function tab(page: Page, name: '首页' | '我的') {
  return page.locator('.app-nav .v-list-item').filter({ hasText: name })
    .or(page.locator('.v-bottom-navigation').getByRole('link', { name, exact: true }))
}

async function installAccount(page: Page, initialUser: typeof alice | null = alice, enabled = false) {
  const state = { user: initialUser, enabled, available: true, listCalls: [] as string[] }
  await page.addInitScript(() => localStorage.setItem('notifai_has_onboarded', 'true'))
  await page.route('**/api/auth/session', (route) => state.user
    ? route.fulfill({ json: state.user })
    : route.fulfill({ status: 401, json: { detail: 'AUTH_REQUIRED' } }))
  await page.route('**/api/me/settings', (route) => route.fulfill({
    headers: { etag: '"0"' }, json: { schemaVersion: 1, revision: 0, settings: null },
  }))
  await page.route(preferencesUrl, (route) => route.fulfill({
    json: { available: state.available, enabled: state.enabled },
  }))
  await page.route(feedbackUrl, (route) => route.fulfill({ status: 404 }))
  page.on('request', (request) => {
    if (new URL(request.url()).pathname === '/api/me/recommendations') {
      state.listCalls.push(request.headers()['x-notifai-account'] ?? '')
    }
  })
  await page.route(recommendationsUrl, (route) => route.fulfill({ json: { source: 'gorse', items: ranked } }))
  return state
}

function checkPreferencesOnVisibility(page: Page) {
  return page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')))
}

test('does not request a recommendation list for guests or accounts that have not opted in', async ({ page }) => {
  const state = await installAccount(page, null)
  const session = page.waitForResponse('**/api/auth/session')
  await page.goto('/#/')
  expect((await session).status()).toBe(401)
  await expect(page.getByRole('link', { name: /^打开通知：/ }).first()).toBeVisible()
  await expect(region(page)).toHaveCount(0)
  expect(state.listCalls).toEqual([])

  state.user = alice
  const settings = page.waitForResponse(preferencesUrl)
  await page.reload()
  await settings
  await expect(region(page)).toHaveCount(0)
  await tab(page, '我的').click()
  await expect(switchControl(page)).toBeVisible()
  await expect(switchControl(page)).not.toBeChecked()
  expect(state.listCalls).toEqual([])
})

test('commits keyboard opt-in before showing a ranked section; search and detail keep the feed independent', async ({ page }) => {
  const state = await installAccount(page)
  const write = pausedResponse()
  await page.route(preferencesUrl, async (route) => {
    if (route.request().method() !== 'PUT') return route.fallback()
    expect(route.request().headers()['x-notifai-account']).toBe(alice.id)
    expect(route.request().postDataJSON()).toEqual({ enabled: true })
    await write.pending
    state.enabled = true
    await route.fulfill({ json: { available: true, enabled: true } })
  })
  await page.goto('/#/user')
  const control = switchControl(page)
  await expect(control).toBeEnabled()
  await control.focus()
  await expect(control).toBeFocused()
  await control.press('Space')
  try {
    await expect(control).toBeDisabled()
    await expect(control).not.toBeChecked()
  } finally {
    write.release()
  }
  await expect(control).toBeChecked()
  await tab(page, '首页').click()
  const section = region(page)
  await expect(section.getByRole('link')).toHaveCount(2)
  expect(await section.getByRole('link').evaluateAll((links) => links.map((link) => link.getAttribute('aria-label')))).toEqual(rankedLinks)
  const search = page.getByPlaceholder(/搜索通知/)
  await search.fill('无匹配的搜索词')
  await expect(section).toHaveCount(0)
  await search.fill('')
  await expect(section.getByRole('link')).toHaveCount(2)
  await section.getByRole('link', { name: rankedLinks[0] }).press('Enter')
  await expect(page).toHaveURL(new RegExp(`#/detail/${ranked[0].id}$`))
  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  await expect(section.getByRole('link')).toHaveCount(2)
  expect(state.listCalls).toEqual([alice.id])
})

test('rechecks consent on foreground and discards a pending recommendation after revocation', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const old = pausedResponse()
  await page.route(recommendationsUrl, async (route) => {
    await old.pending
    await route.fulfill({ json: { source: 'gorse', items: ranked } }).catch(() => undefined)
  })
  await page.goto('/#/')
  await expect(region(page).getByText('正在加载推荐通知…')).toBeVisible()
  try {
    state.enabled = false
    const settings = page.waitForResponse(preferencesUrl)
    await checkPreferencesOnVisibility(page)
    await settings
    await expect(region(page)).toHaveCount(0)
  } finally {
    old.release()
  }
  await tab(page, '我的').click()
  await expect(switchControl(page)).not.toBeChecked()
  await tab(page, '首页').click()
  await expect(region(page)).toHaveCount(0)
  expect(state.listCalls).toEqual([alice.id])
})

test('never displays a late response for the previous account', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const late = pausedResponse()
  await page.route(recommendationsUrl, async (route) => {
    if (route.request().headers()['x-notifai-account'] === alice.id) {
      await late.pending
      await route.fulfill({ json: { source: 'gorse', items: ranked } }).catch(() => undefined)
    } else {
      await route.fulfill({ json: { source: 'gorse', items: [mockNotices[2]] } })
    }
  })
  await page.goto('/#/')
  await expect(region(page).getByText('正在加载推荐通知…')).toBeVisible()
  try {
    state.user = bob
    await page.evaluate(() => window.dispatchEvent(new StorageEvent('storage', {
      key: 'notifai-account-session-change',
    })))
    await expect(region(page).getByRole('link', { name: `打开通知：${mockNotices[2]!.title}` })).toBeVisible()
  } finally {
    late.release()
  }
  await expect(region(page).getByRole('link')).toHaveCount(1)
  await expect(region(page).getByRole('link', { name: rankedLinks[0] })).toHaveCount(0)
  expect(state.listCalls).toEqual([alice.id, bob.id])
})

test('recommendation errors do not block urgent deadlines or ordinary notices', async ({ page }) => {
  await installAccount(page, alice, true)
  await page.route(recommendationsUrl, (route) => route.fulfill({ status: 503 }))
  await page.goto('/#/')
  await expect(region(page).getByText('推荐暂时无法加载。')).toBeVisible()
  await expect(page.locator('.ddl-notice-bar')).toBeVisible()
  const ordinary = page.getByRole('link', { name: /^打开通知：/ }).first()
  await expect(ordinary).toBeVisible()
  await page.unroute(recommendationsUrl)
  await page.route(recommendationsUrl, (route) => route.fulfill({ json: { source: 'fallback', items: ranked } }))
  await region(page).getByRole('button', { name: '重试' }).click()
  await expect(region(page).getByText('暂未找到相似通知，先看看近期通知。')).toBeVisible()
  await expect(ordinary).toBeVisible()
})

test('asynchronous recommendations above the virtual feed preserve detail return position', async ({ page }) => {
  const state = await installAccount(page)
  const asyncCards = pausedResponse()
  await page.route(recommendationsUrl, async (route) => {
    await asyncCards.pending
    await route.fulfill({ json: { source: 'gorse', items: ranked } })
  })
  await page.goto('/#/')
  const grid = page.locator('.notice-grid')
  const virtual = page.getByRole('list', { name: '通知列表' })
  for (const count of [15, 30]) {
    await expect(page.getByText(`当前列表已加载 ${count} 条`, { exact: true })).toBeVisible()
    await grid.evaluate((element) => { element.scrollTop = element.scrollHeight })
  }
  await expect(virtual).toBeVisible()
  try {
    state.enabled = true
    await checkPreferencesOnVisibility(page)
    await expect(region(page).getByText('正在加载推荐通知…')).toBeAttached()
  } finally {
    asyncCards.release()
  }
  await expect(region(page).getByRole('link')).toHaveCount(2)
  const label = (await virtual.getByRole('link').nth(3).getAttribute('aria-label'))!
  const regular = virtual.getByRole('link', { name: label, exact: true })
  await regular.scrollIntoViewIfNeeded()
  await expect(regular).toBeInViewport()
  const position = await grid.evaluate((element) => element.scrollTop)
  expect(position).toBeGreaterThan(0)
  await regular.press('Enter')
  await expect(page).toHaveURL(/#\/detail\//)
  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  await expect(virtual.getByRole('link', { name: label, exact: true })).toBeInViewport()
  await expect.poll(() => grid.evaluate((el, original) => Math.abs(el.scrollTop - original), position)).toBeLessThanOrEqual(16)
  expect(state.listCalls).toEqual([alice.id])
})

test('saves, changes and undoes interest and refreshes the retained recommendation section', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const target = ranked[0]
  let interest: 'interested' | 'not_interested' | null = null
  let rejectWrite = false
  await page.route(`**/api/me/recommendation-feedback/${target.id}`, async (route) => {
    expect(route.request().headers()['x-notifai-account']).toBe(alice.id)
    if (route.request().method() === 'PUT') {
      if (rejectWrite) return route.fulfill({ status: 503 })
      interest = route.request().postDataJSON().interest
    }
    await route.fulfill({ json: { enabled: state.enabled, interest } })
  })
  await page.route(recommendationsUrl, (route) => route.fulfill({
    json: { source: 'gorse', items: interest === null ? ranked : [ranked[1]] },
  }))

  await page.goto('/#/')
  const recommended = region(page).getByRole('link', { name: rankedLinks[0], exact: true })
  await recommended.press('Enter')
  const positive = page.getByRole('button', { name: '感兴趣', exact: true })
  const negative = page.getByRole('button', { name: '不感兴趣', exact: true })
  await expect(positive).toHaveAttribute('aria-pressed', 'false')
  await positive.press('Space')
  await expect(positive).toHaveAttribute('aria-pressed', 'true')
  expect(interest).toBe('interested')

  rejectWrite = true
  await negative.press('Enter')
  await expect(page.getByText('未能保存兴趣反馈，请重试。')).toBeVisible()
  await expect(positive).toHaveAttribute('aria-pressed', 'true')
  rejectWrite = false
  await negative.press('Enter')
  await expect(negative).toHaveAttribute('aria-pressed', 'true')
  expect(interest).toBe('not_interested')

  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  await expect(region(page).getByRole('link')).toHaveCount(1)
  expect(state.listCalls).toEqual([alice.id, alice.id])
  await expect(recommended).toHaveCount(0)
  await page.goto(`/#/detail/${target.id}`)
  await expect(negative).toHaveAttribute('aria-pressed', 'true')
  await negative.press('Space')
  await expect(negative).toHaveAttribute('aria-pressed', 'false')
  expect(interest).toBe(null)
})

test('does not offer feedback when personalized recommendations are off', async ({ page }) => {
  await installAccount(page)
  await page.route(feedbackUrl, (route) => route.fulfill({ json: { enabled: false, interest: null } }))
  const response = page.waitForResponse(feedbackUrl)
  await page.goto(`/#/detail/${ranked[0].id}`)
  await response
  await expect(page.getByRole('group', { name: '推荐反馈' })).toHaveCount(0)
})
