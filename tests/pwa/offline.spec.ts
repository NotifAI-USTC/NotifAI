import { readFile } from 'node:fs/promises'
import { expect, test } from '@playwright/test'
import { preview, type PreviewServer } from 'vite'
import examples from '../fixtures/examples.json' with { type: 'json' }

const notice = { ...examples.detail.body, deadline: null, deadlineOccurrences: [] }
const unread = { ...notice, id: 'unread', title: '未读课程公告', cleanContent: '' }
const list = { items: [{ ...notice, cleanContent: '' }, unread], total: 2, nextCursor: null }
const responses: Record<string, unknown> = {
  '/api/notices': list,
  '/api/notices/course': notice,
  '/api/notices/batch': { items: list.items, missing: [] },
  '/api/notices/deadlines': { items: [], total: 0 },
  '/api/notices/changes': { items: [], nextCursor: 0, hasMore: false },
  '/api/schedule/notice/course': { items: [], total: 0 },
  '/api/sources': examples.sources.body,
  '/api/stats': examples.stats.body,
  '/api/me/settings': { private: true },
}
let server: PreviewServer
let origin: string
let revision = 1
let corrupt = false

test.beforeAll(async () => {
  const assets = await readFile('dist-e2e/offline-assets.js', 'utf8')
  server = await preview({
    configFile: false,
    envFile: false,
    preview: { host: '127.0.0.1', port: 0 },
    build: { outDir: 'dist-e2e' },
    plugins: [
      {
        name: 'test:offline-preview',
        configurePreviewServer({ middlewares }) {
          // Service worker installation requests bypass page.route(). Serve the real
          // bundle, changing only its revision or one response during a broken deploy.
          middlewares.use((req, res, next) => {
            const path = req.url?.split('?')[0]
            if (path === '/offline-assets.js' && revision > 1) {
              res.setHeader('Content-Type', 'text/javascript')
              res.end(`${assets}\nself.notifaiRelease.version += '-${revision}';`)
            } else if (path === '/icons/install-512.png' && corrupt) {
              res.setHeader('Content-Type', 'text/html')
              res.end('<html>Incorrect fallback</html>')
            } else if (path?.startsWith('/api/')) {
              const guest = path === '/api/auth/session'
              const data = guest ? examples.unauthorized.body : responses[path]
              res.statusCode = guest ? 401 : data ? 200 : 404
              res.setHeader('Content-Type', 'application/json')
              res.end(JSON.stringify(data ?? examples.notFound.body))
            } else next()
          })
        },
      },
    ],
  })
  const address = server.httpServer.address()
  if (!address || typeof address === 'string') throw new Error('预览服务器未启动')
  origin = `http://127.0.0.1:${address.port}`
})

test.afterAll(async () => {
  await server?.close()
})

test.beforeEach(async ({ context }) => {
  revision = 1
  corrupt = false
  await context.addInitScript((site) => {
    if (location.origin === site) localStorage.setItem('notifai_has_onboarded', 'true')
  }, origin)
  await context.route('**/*', (route) =>
    new URL(route.request().url()).origin === origin ? route.continue() : route.abort(),
  )
})

test('offline cold starts load unvisited routes, cached notices, favorites and guest tasks', async ({
  context,
  page,
}) => {
  await page.goto(`${origin}/#/`)
  const card = page.locator('.notice-card').filter({ hasText: notice.title })
  await card.getByRole('button', { name: '收藏通知', exact: true }).click()
  await page.getByText('默认收藏', { exact: true }).click()
  await expect(card.getByRole('button', { name: '管理通知收藏' })).toBeVisible()
  await card.getByRole('button', { name: /^手动加入待办/ }).click()
  await page.getByRole('button', { name: '取消编辑' }).click()
  await page.getByRole('dialog').waitFor({ state: 'hidden' })
  const saved = page.locator('article').filter({ hasText: notice.title }).first()
  await expect(saved).toBeVisible()
  await saved.getByRole('link', { name: '原通知', exact: true }).click()
  await expect(page.getByText(/请携带学生证/).first()).toBeVisible()
  await page.waitForFunction(() => !!navigator.serviceWorker.controller)
  const session = await context.newCDPSession(page)
  const manifest = await session.send('Page.getAppManifest')
  expect(manifest.errors.filter((error) => error.critical)).toEqual([])
  expect(JSON.parse(manifest.data!)).toMatchObject({
    start_url: './#/',
    display: 'standalone',
    shortcuts: expect.arrayContaining([expect.objectContaining({ url: './#/favorites' })]),
  })
  const settings = await page.evaluate(async () => (await fetch('/api/me/settings')).json())
  expect(settings).toEqual({ private: true })
  // Closing via CDP may terminate the renderer without beforeunload/pagehide.
  // Verify the guest journal was committed before terminating the entire tab.
  await page.waitForFunction(
    (id) =>
      Object.keys(localStorage).some(
        (key) => key.startsWith('notifai-user-settings') && localStorage.getItem(key)?.includes(id),
      ),
    notice.id,
  )
  await page.close()
  const cold = await context.newPage()
  await context.setOffline(true)
  await cold.setViewportSize({ width: 360, height: 740 })
  await cold.goto(`${origin}/#/favorites`)
  // Chromium can report navigator.onLine=true in a newly navigated renderer
  // even with network transport blocked. Verify the actual cached fallback.
  await expect(cold.getByText(/1 条收藏使用缓存数据/)).toBeVisible()
  await expect(cold.getByRole('link', { name: `打开通知：${notice.title}` })).toBeVisible()
  expect(await cold.evaluate(async () => !!(await caches.match('/api/me/settings')))).toBe(false)
  expect(
    await cold.evaluate(() =>
      fetch('/api/me/settings').then(
        () => true,
        () => false,
      ),
    ),
  ).toBe(false)
  await cold.goto(`${origin}/#/agenda`)
  await cold.reload()
  await expect(cold.locator('article').filter({ hasText: notice.title }).first()).toBeVisible()
  await cold.goto(`${origin}/index.html#/detail/course`)
  await expect(cold.getByText(/请携带学生证/).first()).toBeVisible()
  await cold.goto(`${origin}/#/`)
  await cold.reload()
  await expect(cold.getByRole('link', { name: `打开通知：${unread.title}` })).toBeVisible()
  await expect(cold.getByRole('link', { name: `打开通知：${notice.title}` })).toHaveCount(0)
  for (const [path, title] of [
    ['/calendar', '通知日历'],
    ['/discover', '校园发现'],
    ['/user/subscription', '订阅与屏蔽'],
    ['/user/feeds', '智能订阅'],
    ['/user', '安装与离线使用'],
  ] as const) {
    await cold.goto(`${origin}/#${path}`)
    await expect(cold.getByRole('heading', { name: title, exact: true })).toBeVisible()
  }
  await context.setOffline(false)
  await context.setOffline(true)
  await expect(cold.getByText(/当前离线，通知和收藏/)).toBeVisible()
  await context.setOffline(false)
  await expect(cold.getByText(/当前离线，通知和收藏/)).toHaveCount(0)
})

test('a partial deployment keeps the old shell; opt-in activation preserves unrelated caches', async ({
  page,
}) => {
  await page.goto(`${origin}/#/user`)
  await expect(page.getByText('离线启动已就绪')).toBeVisible({ timeout: 15000 })
  const previous = await page.evaluate(async () => {
    await caches.open('unrelated')
    return (await caches.keys()).filter((name) => name !== 'unrelated')
  })
  expect(previous).toHaveLength(1)
  const check = page.getByRole('button', { name: '检查更新', exact: true })
  revision++
  corrupt = true
  await check.click()
  await expect(page.getByText('更新下载失败，仍使用当前版本。')).toBeVisible({ timeout: 15000 })
  await page.context().setOffline(true)
  await page.reload()
  await expect(page.getByText('离线启动已就绪')).toBeVisible()
  await page.context().setOffline(false)
  corrupt = false
  revision++
  await check.click()
  await page.getByRole('button', { name: '稍后', exact: true }).click()
  await expect(page.getByText('新版本已就绪', { exact: true })).toBeVisible()
  await page.getByRole('button', { name: '更新并刷新', exact: true }).click()
  await expect(page.getByText('离线启动已就绪')).toBeVisible({ timeout: 15000 })
  const current = await page.evaluate(() => caches.keys())
  expect(current).toContain('unrelated')
  expect(current).not.toContain(previous[0])
  expect(current).toHaveLength(2)
})
