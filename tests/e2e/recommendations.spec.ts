/// <reference lib="es2024.promise" />

import { expect, test, type Page, type Route } from '@playwright/test'
import { mockFetchNotices, mockNotices } from '../../src/mock/notices'

const alice = { id: 'a'.repeat(32), username: 'alice', displayName: 'Alice' }
const bob = { id: 'b'.repeat(32), username: 'bob', displayName: 'Bob' }
const preferencesUrl = '**/api/me/recommendation-settings'
const recommendationsUrl = '**/api/me/recommendations'
const feedbackQueryUrl = '**/api/me/recommendation-feedback/query'
const generationHeader = 'x-notifai-recommendation-generation'
const modeHeader = 'x-notifai-recommendation-mode'
const reasonsHeader = 'x-notifai-recommendation-reasons'
const firstGeneration = 'a1'.repeat(16)
const nextGeneration = 'b2'.repeat(16)

function echo(route: Route, json: object, reasons = '') {
  const generation = route.request().headers()[generationHeader]!
  expect(generation).toMatch(/^[a-f0-9]{32}$/)
  return route.fulfill({
    headers: { [generationHeader]: generation, [reasonsHeader]: reasons },
    json,
  })
}

// Recommended notices are distinct from the ordinary feed so presence is unambiguous.
const recommended = [
  { ...mockNotices[0]!, id: 'rec-1', title: '推荐通知一' },
  { ...mockNotices[1]!, id: 'rec-2', title: '推荐通知二' },
]
const recommendedLinks = recommended.map(({ title }) => `打开通知：${title}`)
const feedbackButtons = (page: Page) => page.getByRole('button', { name: /^(不)?感兴趣$/ })
const cards = (page: Page) => page.locator('.notice-grid .notice-card')
const cardLabels = (page: Page) =>
  cards(page)
    .locator('.notice-card__open')
    .evaluateAll((links) => links.map((l) => l.getAttribute('aria-label')))

function pausedResponse() {
  const { promise: pending, resolve: release } = Promise.withResolvers<void>()
  return { pending, release }
}

const switchControl = (page: Page) => page.getByRole('switch', { name: '个性化通知推荐' })

function tab(page: Page, name: '首页' | '我的') {
  return page
    .locator('.app-nav .v-list-item')
    .filter({ hasText: name })
    .or(page.locator('.v-bottom-navigation').getByRole('link', { name, exact: true }))
}

async function installAccount(
  page: Page,
  initialUser: typeof alice | null = alice,
  enabled = false,
) {
  const state = {
    user: initialUser,
    enabled,
    available: true,
    generation: firstGeneration,
    listCalls: [] as string[],
  }
  await page.addInitScript(() => localStorage.setItem('notifai_has_onboarded', 'true'))
  await page.route('**/api/auth/session', (route) =>
    state.user
      ? route.fulfill({ json: state.user })
      : route.fulfill({ status: 401, json: { detail: 'AUTH_REQUIRED' } }),
  )
  await page.route('**/api/me/settings', (route) =>
    route.fulfill({
      headers: { etag: '"0"' },
      json: { schemaVersion: 1, revision: 0, settings: null },
    }),
  )
  await page.route(preferencesUrl, (route) => {
    if (route.request().method() === 'PUT') {
      expect(route.request().headers()[generationHeader]).toBe(state.generation)
      state.enabled = route.request().postDataJSON().enabled
      state.generation = nextGeneration
    }
    return route.fulfill({
      headers: { [generationHeader]: state.generation },
      json: { available: state.available, enabled: state.enabled },
    })
  })
  await page.route(feedbackQueryUrl, (route) =>
    echo(route, {
      enabled: state.available && state.enabled,
      items: {},
    }),
  )
  page.on('request', (request) => {
    if (new URL(request.url()).pathname === '/api/me/recommendations') {
      state.listCalls.push(request.headers()['x-notifai-account'] ?? '')
    }
  })
  await page.route(recommendationsUrl, (route) => {
    expect(route.request().headers()[generationHeader]).toBe(state.generation)
    return echo(route, { source: 'gorse', items: recommended }, 'similar,source')
  })
  return state
}

function checkPreferencesOnVisibility(page: Page) {
  return page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')))
}

test('does not request recommendations for guests or accounts that have not opted in', async ({
  page,
}) => {
  const state = await installAccount(page, null)
  const session = page.waitForResponse('**/api/auth/session')
  await page.goto('/#/')
  expect((await session).status()).toBe(401)
  await expect(cards(page).first()).toBeVisible()
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  await expect(feedbackButtons(page)).toHaveCount(0)
  expect(state.listCalls).toEqual([])

  state.user = alice
  const settings = page.waitForResponse(preferencesUrl)
  await page.reload()
  await settings
  await expect(cards(page).first()).toBeVisible()
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  await tab(page, '我的').click()
  await expect(switchControl(page)).not.toBeChecked()
  expect(state.listCalls).toEqual([])
})

test('merges recommendations into the single home list after keyboard opt-in', async ({ page }) => {
  const state = await installAccount(page)
  const write = pausedResponse()
  await page.route(preferencesUrl, async (route) => {
    if (route.request().method() !== 'PUT') return route.fallback()
    expect(route.request().headers()['x-notifai-account']).toBe(alice.id)
    expect(route.request().postDataJSON()).toEqual({ enabled: true })
    await write.pending
    return route.fallback()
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

  await expect(page.getByRole('region', { name: '为你推荐' })).toHaveCount(0)
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()
  await expect(page.getByRole('link', { name: recommendedLinks[1], exact: true })).toBeVisible()
  expect((await cardLabels(page)).slice(0, 2)).toEqual(recommendedLinks)

  const search = page.getByPlaceholder(/搜索通知/)
  await search.fill('无匹配的搜索词')
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  await search.fill('')
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()

  await page.getByRole('link', { name: recommendedLinks[0], exact: true }).press('Enter')
  await expect(page).toHaveURL(/#\/detail\/rec-1$/)
  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()
  expect(state.listCalls).toEqual([alice.id])
})

test('keeps strict subscriptions local and shows ranked cards without reasons', async ({
  page,
}) => {
  const state = await installAccount(page, alice, true)
  const modes: string[] = []
  page.on('request', (request) => {
    if (new URL(request.url()).pathname === '/api/me/recommendations')
      modes.push(request.headers()[modeHeader]!)
  })
  await page.goto('/#/user')
  const strict = page.getByRole('switch', { name: '严格按订阅推荐' })
  await expect(strict).not.toBeChecked()
  await strict.press('Space')
  await page.reload()
  await expect(strict).toBeChecked()
  await tab(page, '首页').click()
  for (const title of ['推荐通知一', '推荐通知二']) {
    const card = cards(page).filter({ hasText: title })
    await expect(card).toBeVisible()
    await expect(card).not.toContainText(/推荐理由|展开标题|手动加入待办/)
    await expect(card.getByRole('link', { name: /^看原文/ })).toHaveCount(0)
  }
  const bell = cards(page)
    .getByRole('button', { name: /^手动加入待办：/ })
    .first()
  await expect(bell.locator('svg')).toBeVisible()
  await expect(bell).toHaveText('')
  expect(modes).toEqual(['strict'])
  state.user = bob
  await page.reload()
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()
  expect(modes).toEqual(['strict', 'discover'])
})

test('can revoke without cloud settings and retry verification after a lost response', async ({
  page,
}) => {
  const state = await installAccount(page, alice, true)
  await page.route('**/api/me/settings', (route) => route.fulfill({ status: 503 }))
  let writes = 0
  let failVerification = true
  await page.route(preferencesUrl, (route) => {
    if (route.request().method() === 'PUT') {
      expect(route.request().postDataJSON()).toEqual({ enabled: false })
      expect(route.request().headers()[generationHeader]).toBe(firstGeneration)
      writes++
      state.enabled = false
      state.generation = nextGeneration
      return route.abort('timedout')
    }
    if (writes && failVerification) return route.fulfill({ status: 503 })
    return route.fallback()
  })
  await page.goto('/#/user')
  await expect(switchControl(page)).toBeChecked()
  await switchControl(page).press('Space')
  await expect(page.getByText(/无法确认推荐是否已关闭/)).toBeVisible()
  await expect(switchControl(page)).toHaveCount(0)
  failVerification = false
  await page
    .getByRole('alert')
    .filter({ hasText: '无法确认推荐' })
    .getByRole('button', { name: '重试' })
    .click()
  await expect(switchControl(page)).not.toBeChecked()
  await expect(switchControl(page)).toBeDisabled()
  expect(writes).toBe(1)
})

test('drops a stale feedback action and visible recommendations without replaying either', async ({
  page,
}) => {
  const state = await installAccount(page, alice, true)
  let writes = 0
  await page.route('**/api/me/recommendation-feedback/rec-1', (route) => {
    expect(route.request().headers()[generationHeader]).toBe(firstGeneration)
    state.generation = nextGeneration
    writes++
    return route.fulfill({ status: 412, json: { detail: 'RECOMMENDATION_GENERATION_CONFLICT' } })
  })
  await page.goto('/#/')
  const recommendedCard = cards(page).filter({ hasText: '推荐通知一' })
  const action = recommendedCard.getByRole('button', { name: '感兴趣', exact: true })
  await expect(action).toBeVisible()
  const recheck = page.waitForResponse(preferencesUrl)
  await action.press('Space')
  await recheck
  await expect(recommendedCard).toHaveCount(0)
  await expect(feedbackButtons(page)).toHaveCount(0)
  await expect(cards(page).first()).toBeVisible()
  expect(writes).toBe(1)
  expect(state.listCalls).toEqual([alice.id])
})

test('shows a notice once when it is both recommended and in the ordinary feed', async ({
  page,
}) => {
  const shared = mockNotices[2]!
  await installAccount(page, alice, true)
  await page.route(recommendationsUrl, (route) =>
    echo(
      route,
      {
        source: 'gorse',
        items: [{ ...shared }, recommended[0]!],
      },
      'topic,recent',
    ),
  )
  await page.goto('/#/')
  const label = `打开通知：${shared.title}`
  await expect(page.getByRole('link', { name: label, exact: true })).toHaveCount(1)
  expect((await cardLabels(page)).slice(0, 2)).toEqual([label, recommendedLinks[0]])
})

test('refresh hides read and dismissed notices but search and filters can find them', async ({
  page,
}) => {
  const [read, dismissed, unread] = mockFetchNotices({}).items
  await installAccount(page, alice, true)
  const open = (title: string) =>
    page.getByRole('link', { name: `打开通知：${title}`, exact: true })
  let interest: 'not_interested' | null = null
  await page.route(recommendationsUrl, (route) =>
    echo(
      route,
      {
        source: 'gorse',
        items: [read, dismissed, unread],
      },
      'recent,source,topic',
    ),
  )
  await page.route(feedbackQueryUrl, (route) => {
    const { ids } = route.request().postDataJSON() as { ids: string[] }
    return echo(route, {
      enabled: true,
      items: interest && ids.includes(dismissed!.id) ? { [dismissed!.id]: interest } : {},
    })
  })
  await page.route(`**/api/me/recommendation-feedback/${dismissed!.id}`, (route) => {
    interest = route.request().postDataJSON().interest
    return echo(route, { enabled: true, interest })
  })

  await page.goto('/#/')
  const dismissedCard = cards(page).filter({ has: open(dismissed!.title) })
  await dismissedCard.getByRole('button', { name: '不感兴趣', exact: true }).press('Enter')
  await page
    .getByRole('dialog', { name: '为什么不感兴趣？' })
    .getByRole('button', { name: '跳过原因' })
    .click()
  await expect(
    dismissedCard.getByRole('button', { name: '不感兴趣', exact: true }),
  ).toHaveAttribute('aria-pressed', 'true')
  await open(read!.title).press('Enter')
  await expect(page.locator('.detail-title')).toHaveText(read!.title)
  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  await expect(open(read!.title)).toBeVisible()

  await page.locator('.notice-grid').evaluate((grid) => {
    grid.scrollTop = 0
    for (const [type, clientY] of [
      ['touchstart', 0],
      ['touchmove', 100],
      ['touchend', 100],
    ] as const) {
      const touch = new Touch({ identifier: 1, target: grid, clientY })
      grid.dispatchEvent(new TouchEvent(type, { touches: type === 'touchend' ? [] : [touch] }))
    }
  })
  await expect(open(read!.title)).toHaveCount(0)
  await expect(open(dismissed!.title)).toHaveCount(0)
  await expect(open(unread!.title)).toBeVisible()

  await page.reload()
  await expect(page.getByRole('button', { name: '不感兴趣', exact: true }).first()).toBeVisible()
  await expect(open(read!.title)).toHaveCount(0)
  await expect(open(dismissed!.title)).toHaveCount(0)
  await expect(open(unread!.title)).toBeVisible()

  const search = page.getByPlaceholder(/搜索通知/)
  await search.fill(dismissed!.title)
  await expect(open(dismissed!.title)).toBeVisible()
  await search.fill(read!.title)
  await expect(open(read!.title)).toBeVisible()
  await expect(open(dismissed!.title)).toHaveCount(0)
  await search.fill('')

  await page.getByRole('button', { name: '打开高级搜索' }).click()
  await page.getByRole('button', { name: '已读', exact: true }).click()
  await page.getByRole('button', { name: '搜索', exact: true }).click()
  await expect(open(read!.title)).toBeVisible()
  await expect(open(unread!.title)).toHaveCount(0)
})

test('keeps a pinned notice above the recommendations', async ({ page }) => {
  await installAccount(page, alice, true)
  const target = mockFetchNotices({}).items.find(
    ({ id }) => !recommended.some((item) => item.id === id),
  )!
  const title = `打开通知：${target.title}`
  await page.goto('/#/')
  const card = cards(page).filter({ has: page.getByRole('link', { name: title, exact: true }) })
  await expect(card.getByRole('button', { name: '置顶通知' })).toBeVisible()
  await card.getByRole('button', { name: '置顶通知' }).press('Enter')
  await expect.poll(async () => (await cardLabels(page))[0]).toBe(title)
  expect((await cardLabels(page)).slice(0, 3)).toEqual([title, ...recommendedLinks])
})

test('drops a pending recommendation after the account revokes consent', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const pending = pausedResponse()
  await page.route(recommendationsUrl, async (route) => {
    await pending.pending
    await echo(route, { source: 'gorse', items: recommended }, 'similar,source').catch(
      () => undefined,
    )
  })
  await page.goto('/#/')
  await expect(cards(page).first()).toBeVisible()
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  try {
    state.enabled = false
    const settings = page.waitForResponse(preferencesUrl)
    await checkPreferencesOnVisibility(page)
    await settings
    await expect(feedbackButtons(page)).toHaveCount(0)
  } finally {
    pending.release()
  }
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  await tab(page, '我的').click()
  await expect(switchControl(page)).not.toBeChecked()
  expect(state.listCalls).toEqual([alice.id])
})

test('never shows a late recommendation response for the previous account', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const late = pausedResponse()
  await page.route(recommendationsUrl, async (route) => {
    if (route.request().headers()['x-notifai-account'] === alice.id) {
      await late.pending
      await echo(route, { source: 'gorse', items: recommended }, 'similar,source').catch(
        () => undefined,
      )
    } else {
      await echo(
        route,
        { source: 'gorse', items: [{ ...mockNotices[2]!, id: 'rec-bob', title: 'Bob 的推荐' }] },
        'topic',
      )
    }
  })
  await page.goto('/#/')
  await expect(cards(page).first()).toBeVisible()
  try {
    state.user = bob
    await page.evaluate(() =>
      window.dispatchEvent(
        new StorageEvent('storage', {
          key: 'notifai-account-session-change',
        }),
      ),
    )
    await expect(
      page.getByRole('link', { name: '打开通知：Bob 的推荐', exact: true }),
    ).toBeVisible()
  } finally {
    late.release()
  }
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  expect(state.listCalls).toEqual([alice.id, bob.id])
})

test('recommendation failures leave the ordinary list and urgent deadlines untouched', async ({
  page,
}) => {
  await installAccount(page, alice, true)
  await page.route(recommendationsUrl, (route) => route.fulfill({ status: 503 }))
  await page.goto('/#/')
  await expect(
    page.locator('.ddl-notice-bar').getByRole('link', { name: /第一轮选课/ }),
  ).toBeVisible()
  await expect(cards(page).first()).toBeVisible()
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toHaveCount(0)
  await expect(page.getByText('推荐暂时无法加载。')).toHaveCount(0)
  expect(await cards(page).count()).toBeGreaterThan(1)
})

test('keeps the scroll position when recommendations arrive above the virtual feed', async ({
  page,
}) => {
  const state = await installAccount(page)
  const asyncCards = pausedResponse()
  await page.route(recommendationsUrl, async (route) => {
    await asyncCards.pending
    await echo(route, { source: 'gorse', items: recommended }, 'similar,source')
  })
  await page.goto('/#/')
  const grid = page.locator('.notice-grid')
  const virtual = page.getByRole('list', { name: '通知列表' })
  await expect
    .poll(
      async () => {
        if (await virtual.isVisible()) return true
        await grid.evaluate((element) => {
          element.scrollTop = element.scrollHeight
        })
        return false
      },
      { timeout: 15000, intervals: [100, 250, 500] },
    )
    .toBe(true)
  const label = (await virtual
    .getByRole('link', { name: /^打开通知：/ })
    .nth(3)
    .getAttribute('aria-label'))!
  const regular = virtual.getByRole('link', { name: label, exact: true })
  await regular.scrollIntoViewIfNeeded()
  await expect(regular).toBeInViewport()
  const position = await grid.evaluate((element) => element.scrollTop)
  expect(position).toBeGreaterThan(0)
  try {
    state.enabled = true
    await checkPreferencesOnVisibility(page)
  } finally {
    asyncCards.release()
  }
  // 顶部新增推荐后，正在阅读的卡片必须留在原位。
  await expect(virtual.getByRole('link', { name: label, exact: true })).toBeInViewport()
  const anchored = virtual.getByRole('link', { name: label, exact: true })
  await anchored.press('Enter')
  await expect(page).toHaveURL(/#\/detail\//)
  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  // 返回后仍在原处阅读，而不是被重置回列表顶部。
  await expect(virtual.getByRole('link', { name: label, exact: true })).toBeInViewport()

  await grid.evaluate((element) => {
    element.scrollTop = 0
  })
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()
  expect(state.listCalls).toEqual([alice.id])
})

test('saves, changes and undoes feedback from an ordinary home card', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const target = mockFetchNotices({}).items.find(
    ({ id }) => !recommended.some((item) => item.id === id),
  )!
  const title = `打开通知：${target.title}`
  type Interest = 'interested' | 'not_interested' | null
  let interest: Interest = null
  const writes: Array<{ interest: Interest }> = []
  let rejectWrite = false
  await page.route(feedbackQueryUrl, (route) => {
    expect(route.request().method()).toBe('POST')
    expect(route.request().headers()['x-notifai-account']).toBe(alice.id)
    const { ids } = route.request().postDataJSON() as { ids: string[] }
    expect(ids.length).toBeGreaterThan(1)
    return echo(route, {
      enabled: true,
      items: interest !== null && ids.includes(target.id) ? { [target.id]: interest } : {},
    })
  })
  const writeUrl = `**/api/me/recommendation-feedback/${target.id}`
  await page.route(writeUrl, async (route) => {
    expect(route.request().method()).toBe('PUT')
    expect(route.request().headers()['x-notifai-account']).toBe(alice.id)
    const body = route.request().postDataJSON() as { interest: Interest }
    writes.push(body)
    if (rejectWrite) return route.fulfill({ status: 503 })
    interest = body.interest
    await echo(route, { enabled: true, interest })
  })

  await page.goto('/#/')
  const open = page.getByRole('link', { name: title, exact: true })
  const card = cards(page).filter({ has: open })
  const actions = card.locator('.card-actions')
  const positive = actions.getByRole('button', { name: '感兴趣', exact: true })
  const negative = actions.getByRole('button', { name: '不感兴趣', exact: true })
  await expect(positive).toHaveAttribute('aria-pressed', 'false')
  await expect(negative).toHaveAttribute('aria-pressed', 'false')
  const [up, down, pin, star] = await actions.evaluate((row) =>
    ['感兴趣', '不感兴趣', '置顶通知', '收藏通知'].map((label) => {
      const { x, y, height } = row
        .querySelector(`button[aria-label="${label}"]`)!
        .getBoundingClientRect()
      return { x, y, height }
    }),
  )
  for (const feedback of [up!, down!]) {
    for (const other of [pin!, star!]) {
      expect(feedback.x).toBeLessThan(other.x)
      expect(feedback.y + feedback.height / 2).toBeCloseTo(other.y + other.height / 2, 0)
    }
  }
  await expect(page.getByRole('button', { name: '标记通知为已读' })).toHaveCount(0)

  await positive.press('Space')
  await expect(positive).toHaveAttribute('aria-pressed', 'true')
  await expect(negative).toHaveAttribute('aria-pressed', 'false')
  await expect(open).toBeVisible()
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()
  expect(state.listCalls).toEqual([alice.id])
  expect(writes).toEqual([{ interest: 'interested' }])

  await negative.press('Enter')
  const reasonDialog = page.getByRole('dialog', { name: '为什么不感兴趣？' })
  await expect(reasonDialog).toBeVisible()
  await expect(reasonDialog).toBeInViewport()
  await page.keyboard.press('Escape')
  await expect(reasonDialog).toBeHidden()
  await expect(negative).toBeFocused()
  expect(writes).toEqual([{ interest: 'interested' }])

  await negative.press('Enter')
  const source = reasonDialog.getByRole('checkbox', { name: `来源：${target.source}` })
  await source.check()
  const category = reasonDialog.getByRole('checkbox', { name: /^分类：/ }).first()
  await category.check()
  await reasonDialog.getByRole('checkbox', { name: '其他' }).check()
  await reasonDialog.getByRole('checkbox', { name: '某个关键词' }).check()
  const keyword = reasonDialog.getByRole('textbox', { name: '关键词（匹配标题或摘要）' })
  const submit = reasonDialog.getByRole('button', { name: '提交', exact: true })
  await keyword.fill('   ')
  await expect(submit).toBeDisabled()
  await keyword.fill('  科研  ')
  const reasons = {
    source: true,
    categories: target.categories.slice(0, 1),
    keyword: '科研',
    other: true,
  }

  rejectWrite = true
  const failed = page.waitForResponse(writeUrl)
  await submit.click()
  const response = await failed
  expect(response.status()).toBe(503)
  await response.finished()
  await expect(reasonDialog.getByRole('alert')).toHaveText('未能保存反馈，请重试。')
  await expect(source).toBeChecked()
  await expect(keyword).toHaveValue('  科研  ')
  await expect(positive).toHaveAttribute('aria-pressed', 'true')
  await expect(negative).toHaveAttribute('aria-pressed', 'false')

  rejectWrite = false
  await submit.click()
  await expect(reasonDialog).toBeHidden()
  await expect(negative).toHaveAttribute('aria-pressed', 'true')
  await expect(positive).toHaveAttribute('aria-pressed', 'false')
  await expect(open).toBeVisible()
  await negative.press('Space')
  await reasonDialog.getByRole('button', { name: '撤销反馈' }).click()
  await expect(negative).toHaveAttribute('aria-pressed', 'false')
  await expect(positive).toHaveAttribute('aria-pressed', 'false')
  await expect(open).toBeVisible()
  expect(writes).toEqual([
    { interest: 'interested' },
    { interest: 'not_interested', reasons },
    { interest: 'not_interested', reasons },
    { interest: null },
  ])
  expect(state.listCalls).toEqual([alice.id])

  await open.press('Enter')
  await expect(page).toHaveURL(new RegExp(`#/detail/${target.id}$`))
  await expect(page.locator('.detail-title')).toHaveText(target.title)
  // 详情页的操作区同样提供反馈按钮，并保持已确认的状态。
  await expect(page.getByRole('button', { name: '感兴趣', exact: true })).toHaveAttribute(
    'aria-pressed',
    'false',
  )
  await expect(page.getByRole('button', { name: '不感兴趣', exact: true })).toHaveAttribute(
    'aria-pressed',
    'false',
  )
})

test('replaces the page navigation with notice actions on the detail page', async ({ page }) => {
  const notice = mockNotices[0]!
  await installAccount(page, alice, true)
  await page.route(`**/api/me/recommendation-feedback/${notice.id}`, async (route) => {
    expect(route.request().method()).toBe('PUT')
    expect(route.request().headers()['x-notifai-account']).toBe(alice.id)
    const { interest } = route.request().postDataJSON()
    await echo(route, { enabled: true, interest })
  })
  await page.goto(`/#/detail/${notice.id}`)
  await expect(page.locator('.detail-title')).toHaveText(notice.title)

  const actions = page.locator('.detail-actions')
  const positive = actions.getByRole('button', { name: '感兴趣', exact: true })
  const negative = actions.getByRole('button', { name: '不感兴趣', exact: true })
  const pin = actions.getByRole('button', { name: '置顶通知', exact: true })
  const favorite = actions.getByRole('button', { name: '收藏通知', exact: true })
  const share = actions.getByRole('button', { name: '分享通知', exact: true })
  await expect(positive).toBeVisible()
  await expect(actions.getByRole('button')).toHaveCount(7)
  await expect(page.locator('.app-nav .v-list-item, .v-bottom-navigation a')).toHaveCount(0)
  await expect(page.getByRole('button', { name: '分享通知', exact: true })).toHaveCount(1)

  const [up, down, pinned, starred, shared] = await Promise.all(
    [positive, negative, pin, favorite, share].map((button) => button.boundingBox()),
  )
  const desktop = page.viewportSize()!.width >= 960
  for (const [first, second] of [
    [up!, down!],
    [down!, pinned!],
    [pinned!, starred!],
    [starred!, shared!],
  ] as const) {
    if (desktop) {
      expect(first.y + first.height).toBeLessThanOrEqual(second.y)
      expect(first.x).toBeCloseTo(second.x, 0)
    } else {
      expect(first.x + first.width).toBeLessThanOrEqual(second.x)
      expect(first.y).toBeCloseTo(second.y, 0)
    }
  }

  await positive.press('Space')
  await expect(positive).toHaveAttribute('aria-pressed', 'true')
  await page.setViewportSize(desktop ? { width: 390, height: 780 } : { width: 1280, height: 800 })
  const resizedBar = page.locator(desktop ? '.v-bottom-navigation' : '.app-nav')
  await expect(resizedBar.getByRole('button', { name: '分享通知' })).toBeInViewport()
  await expect(resizedBar.getByRole('button', { name: '感兴趣', exact: true })).toHaveAttribute(
    'aria-pressed',
    'true',
  )
  await negative.press('Enter')
  const dismissal = page.getByRole('dialog', { name: '为什么不感兴趣？' })
  await dismissal.getByRole('checkbox', { name: '其他' }).check()
  await dismissal.getByRole('button', { name: '提交', exact: true }).click()
  await expect(dismissal).toBeHidden()
  await expect(negative).toHaveAttribute('aria-pressed', 'true')
  await expect(positive).toHaveAttribute('aria-pressed', 'false')
  await pin.press('Enter')
  await expect(actions.getByRole('button', { name: '取消置顶通知' })).toBeVisible()

  await favorite.press('Enter')
  const dialog = page.getByRole('dialog')
  await expect(dialog.getByText('选择收藏夹', { exact: true })).toBeVisible()
  await dialog.getByText('默认收藏', { exact: true }).click()
  await expect(actions.getByRole('button', { name: '管理通知收藏' })).toBeVisible()
  await share.press('Enter')
  await expect(dialog.getByText(notice.title, { exact: true })).toBeVisible()
  await dialog.getByRole('button', { name: '关闭分享弹窗' }).click()
  await expect(dialog).toHaveCount(0)

  await page.getByRole('button', { name: '返回上一页' }).press('Enter')
  await expect(resizedBar.getByText('首页', { exact: true })).toBeAttached()
  await expect(actions).toHaveCount(0)
})

test('offers icon-only task and issue actions in the guest detail bar', async ({ page }) => {
  await installAccount(page, null)
  const session = page.waitForResponse('**/api/auth/session')
  await page.goto(`/#/detail/${mockNotices[0]!.id}`)
  expect((await session).status()).toBe(401)
  const actions = page.locator('.detail-actions')
  await expect(actions.getByRole('button')).toHaveCount(5)
  await expect(page.getByRole('button', { name: '原文', exact: true })).toHaveCount(0)
  const report = actions.getByRole('button', { name: '反馈问题' })
  await expect(report).toHaveText('')
  await report.click()
  const dialog = page.getByRole('dialog', { name: '反馈问题' })
  await expect(dialog.getByText('信息错误')).toBeVisible()
  await dialog.getByRole('button', { name: '关闭反馈' }).click()
  const task = actions.getByRole('button', { name: '手动加入待办' })
  await expect(task).toHaveText('')
  await task.click()
  await actions.getByRole('button', { name: '管理待办' }).click()
  await expect(page.getByText('编辑个人事项', { exact: true })).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(actions.getByRole('button', { name: '置顶通知' })).toBeVisible()
  await expect(actions.getByRole('button', { name: '收藏通知' })).toBeVisible()
  await expect(actions.getByRole('button', { name: '分享通知' })).toBeVisible()
})

test('keeps a recommended card visible after either feedback button', async ({ page }) => {
  const state = await installAccount(page, alice, true)
  const writes: Array<string | null> = []
  await page.route('**/api/me/recommendation-feedback/*', async (route) => {
    if (route.request().method() !== 'PUT') return route.fallback()
    const { interest } = route.request().postDataJSON() as { interest: string | null }
    writes.push(interest)
    await echo(route, { enabled: true, interest })
  })
  await page.goto('/#/')
  const card = cards(page).filter({
    has: page.getByRole('link', { name: recommendedLinks[0], exact: true }),
  })
  const positive = card.getByRole('button', { name: '感兴趣', exact: true })
  const negative = card.getByRole('button', { name: '不感兴趣', exact: true })

  await positive.press('Enter')
  await expect(positive).toHaveAttribute('aria-pressed', 'true')
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()
  await negative.press('Enter')
  await page
    .getByRole('dialog', { name: '为什么不感兴趣？' })
    .getByRole('button', { name: '跳过原因' })
    .click()
  await expect(negative).toHaveAttribute('aria-pressed', 'true')
  await expect(page.getByRole('link', { name: recommendedLinks[0], exact: true })).toBeVisible()

  expect(writes).toEqual(['interested', 'not_interested'])
  expect(state.listCalls).toEqual([alice.id])
})

test('does not offer a mark-as-read action on home cards', async ({ page }) => {
  await installAccount(page, alice, true)
  await page.goto('/#/')
  await expect(cards(page).first()).toBeVisible()
  await expect(page.getByRole('button', { name: '标记通知为已读' })).toHaveCount(0)
})

test('does not offer home feedback to guests or accounts that have not opted in', async ({
  page,
}) => {
  const state = await installAccount(page, null)
  const session = page.waitForResponse('**/api/auth/session')
  let queries = 0
  await page.route(feedbackQueryUrl, (route) => {
    queries++
    return route.fallback()
  })

  await page.goto('/#/')
  expect((await session).status()).toBe(401)
  await expect(cards(page).first()).toBeVisible()
  await expect(feedbackButtons(page)).toHaveCount(0)
  expect(queries).toBe(0)

  state.user = alice
  const settings = page.waitForResponse(preferencesUrl)
  await page.reload()
  expect(await (await settings).json()).toEqual({ available: true, enabled: false })
  await expect(cards(page).first()).toBeVisible()
  await expect(feedbackButtons(page)).toHaveCount(0)
  expect(queries).toBe(0)
})
