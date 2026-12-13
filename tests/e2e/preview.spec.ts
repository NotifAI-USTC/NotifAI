import { expect, test } from '@playwright/test'
import examples from '../fixtures/examples.json' with { type: 'json' }

test('contract feed works without notifications or IndexedDB and persists across tabs', async ({
  page,
  context,
  baseURL,
}) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  await context.addInitScript(() => {
    localStorage.setItem('notifai_has_onboarded', 'true')
    Object.defineProperty(window, 'indexedDB', {
      get() {
        throw new DOMException('Private browsing', 'SecurityError')
      },
    })
    Reflect.deleteProperty(window, 'Notification')
  })
  const routes = new Map<string, { status: number; body: unknown }>([
    ['/api/auth/session', examples.unauthorized],
    ['/api/sources', examples.sources],
    ['/api/stats', examples.stats],
    ['/api/notices', examples.lightList],
    ['/api/notices/deadlines', examples.deadlines],
    ['/api/notices/course', examples.detail],
    ['/api/notices/batch', examples.batch],
  ] as const)
  let offline = false
  await context.route('**/*', (route) => {
    const { origin, pathname } = new URL(route.request().url())
    if (origin !== baseURL) return route.abort('blockedbyclient')
    if (!pathname.startsWith('/api/')) return route.continue()
    if (offline && pathname === examples.detail.path) return route.abort('internetdisconnected')
    const wire = routes.get(pathname)
    return wire
      ? route.fulfill({ status: wire.status, json: wire.body })
      : route.fulfill({ status: 404, json: examples.notFound.body })
  })
  const midnight =
    test.info().project.use.timezoneId === 'Asia/Shanghai'
      ? Date.parse('2026-11-09T00:00:00+08:00')
      : Date.parse('2026-11-09T00:00:00-08:00')
  await page.clock.setFixedTime(midnight - 60_000)
  await page.goto('/#/')
  const card = page.locator('.notice-card').filter({ hasText: examples.detail.body.title })
  await expect(page.getByRole('link', { name: '打开通知：自习室开放安排' })).toBeVisible()
  await expect(page.getByLabel(/查看紧急通知：.*剩 2 天/).first()).toBeVisible()
  await page.clock.setFixedTime(midnight + 60_000)
  await page.evaluate(() => window.dispatchEvent(new Event('focus')))
  await expect(page.getByLabel(/查看紧急通知：.*剩 1 天/).first()).toBeVisible()
  await card.getByRole('button', { name: '收藏通知', exact: true }).click()
  await page.getByText('默认收藏', { exact: true }).click()
  await expect(card.getByRole('button', { name: '管理通知收藏' })).toBeVisible()
  const second = await context.newPage()
  await second.goto('/#/')
  await expect(
    second
      .locator('.notice-card')
      .filter({ hasText: examples.detail.body.title })
      .getByRole('button', { name: '管理通知收藏' }),
  ).toBeVisible()
  await second.close()
  offline = true
  await card.getByRole('link', { name: /^打开通知/ }).click()
  const retry = page.getByRole('button', { name: '重试', exact: true })
  await expect(retry).toBeVisible()
  offline = false
  await retry.click()
  await expect(page.getByText(/请携带学生证/).first()).toBeVisible()
  await expect(page.getByText(/教务处 · 2026-11-08/).first()).toBeVisible()
  expect(errors).toEqual([])
})

test('production account client restores synced favorites after login reload', async ({
  page,
  baseURL,
}) => {
  let authenticated = false
  await page.addInitScript(() => localStorage.setItem('notifai_has_onboarded', 'true'))
  await page.route('**/*', (route) => {
    const { origin, pathname } = new URL(route.request().url())
    if (origin !== baseURL) return route.abort('blockedbyclient')
    if (!pathname.startsWith('/api/')) return route.continue()
    if (pathname === '/api/auth/login') {
      expect(route.request().method()).toBe('POST')
      expect(route.request().postDataJSON().username).toBe(examples.session.body.username)
      authenticated = true
      return route.fulfill({ json: examples.session.body })
    }
    const responses = [
      examples.capabilities,
      examples.sources,
      examples.stats,
      examples.lightList,
      examples.deadlines,
      examples.batch,
      examples.consent,
      examples.session,
      examples.restored,
    ]
    const wire =
      !authenticated && pathname === examples.session.path
        ? examples.unauthorized
        : responses.find(
            (item) => item.path === pathname && item.method === route.request().method(),
          )
    return wire
      ? route.fulfill({ status: wire.status, headers: wire.headers, json: wire.body })
      : route.fulfill({ status: 404, json: examples.notFound.body })
  })
  await page.goto('/#/user')
  await page.getByRole('button', { name: '登录', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: '登录 NotifAI' })
  await dialog.locator('[name=username]').fill(examples.session.body.username)
  await dialog.locator('[name=password]').fill('local-contract-only')
  const settings = page.waitForRequest('**/api/me/settings')
  await dialog.getByRole('button', { name: '登录', exact: true }).click()
  expect((await settings).headers()['x-notifai-account']).toBe(examples.session.body.id)
  await expect(page.getByRole('button', { name: '退出登录', exact: true })).toBeVisible()
  await page.goto('/#/')
  await expect(
    page
      .locator('.notice-card')
      .filter({ hasText: examples.detail.body.title })
      .getByRole('button', { name: '管理通知收藏' }),
  ).toBeVisible()
})
