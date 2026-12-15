import { readFile } from 'node:fs/promises'
import { expect, request, test } from '@playwright/test'
import examples from '../fixtures/examples.json' with { type: 'json' }

// PLAYWRIGHT_BACKEND=true pnpm exec playwright test (add PLAYWRIGHT_PREVIEW=true after building dist-e2e).
test('discovery shares the full deadline and exports it instead of the publication date', async ({
  page,
}) => {
  await page.goto('/#/discover?mode=notices')
  const card = page.locator('[data-notice-id="course"]')
  await expect(card).toContainText('2026-11-10')
  const share = card.getByRole('button', { name: '分享通知' })
  await page.route('**/api/notices/course', (route) => route.fulfill({ status: 404 }), { times: 1 })
  await share.click()
  await expect(card.getByRole('alert')).toContainText('无法加载通知详情')
  const dialog = page.getByRole('dialog', { name: '分享通知' })
  await expect(dialog).toHaveCount(0)
  await share.click()
  await expect(dialog.locator('.share-preview')).toContainText('2026-11-10')
  const download = page.waitForEvent('download')
  await dialog.getByText('下载日历事项').click()
  const ics = await readFile(await (await download).path(), 'utf8')
  expect(ics).toContain('DTSTART;VALUE=DATE:20261110')
  expect(ics).not.toContain('DTSTART;VALUE=DATE:20261108')
})
test('FastAPI: login, cloud favorites, independent read, consent, search and calendar', async ({
  page,
  baseURL,
  context,
}) => {
  const login = { username: 'reader', password: 'local-contract-only' }
  await context.route('**/*', (route) =>
    new URL(route.request().url()).origin === baseURL
      ? route.continue()
      : route.abort('blockedbyclient'),
  )
  await page.clock.setFixedTime(new Date(2026, 10, 8, 12))
  await page.addInitScript(() => localStorage.setItem('notifai_has_onboarded', 'true'))
  await page.goto('/#/user')
  await page.getByRole('button', { name: '登录', exact: true }).click()
  const dialog = page.getByRole('dialog')
  await dialog.locator('[name=username]').fill(login.username)
  await dialog.locator('[name=password]').fill(login.password)
  const initial = page.waitForResponse('**/api/me/settings')
  await dialog.getByRole('button', { name: '登录', exact: true }).click()
  expect(await (await initial).json()).toEqual(examples.empty.body)
  await expect(page.getByRole('button', { name: '退出登录', exact: true })).toBeVisible()

  await page.goto('/#/')
  const course = page.locator('.notice-card').filter({ hasText: examples.detail.body.title })
  await course.getByRole('button', { name: '收藏通知', exact: true }).click()
  const saved = page.waitForResponse(
    (res) => res.url().endsWith('/api/me/settings') && res.request().method() === 'PUT',
  )
  await page.getByText('默认收藏', { exact: true }).click()
  const write = await saved
  expect(write.status()).toBe(200)
  expect(write.headers().etag).toBe('"1"')
  const snapshot = await write.json()
  expect(snapshot.settings.starredIds).toEqual(['course'])
  expect(snapshot.settings).not.toHaveProperty('importantIds')

  // A fresh cookie jar proves persistence, not just local Pinia state.
  const peer = await request.newContext({ baseURL, extraHTTPHeaders: { Origin: baseURL! } })
  try {
    const session = await peer.post('/api/auth/login', { data: login })
    expect(session.ok()).toBe(true)
    const headers = { 'X-NotifAI-Account': (await session.json()).id }
    const read = await peer.get('/api/me/settings', { headers })
    expect(await read.json()).toEqual(snapshot)
    const conflict = await peer.put('/api/me/settings', {
      headers: { ...headers, 'If-Match': '"0"' },
      data: { schemaVersion: 1, settings: snapshot.settings },
    })
    expect(conflict.status()).toBe(412)
    expect(await conflict.json()).toEqual(examples.conflict.body)
    const first = await (await peer.get('/api/notices?light=true&pageSize=1')).json()
    expect(first.nextCursor).toBeTruthy()
    const second = await (
      await peer.get('/api/notices', {
        params: { light: true, pageSize: 1, cursor: first.nextCursor },
      })
    ).json()
    expect([first.items[0].id, second.items[0].id]).toEqual(['course', 'exam'])
  } finally {
    await peer.dispose()
  }

  await page.goto('/#/user')
  const control = page.getByRole('switch', { name: '个性化通知推荐' })
  await expect(control).toBeEnabled()
  await control.press('Space')
  await expect(control).toBeChecked()
  const recommendations = page.waitForResponse('**/api/me/recommendations')
  await page.goto('/#/')
  expect((await (await recommendations).json()).source).toBe('fallback')
  const exam = page.locator('.notice-card').filter({ hasText: '跨院考试报名通知' })
  await expect(exam).toHaveCount(1)
  const interest = page.waitForResponse('**/api/me/recommendation-feedback/exam')
  await exam.getByRole('button', { name: '感兴趣', exact: true }).click()
  expect(await (await interest).json()).toEqual(examples.feedback.body)
  await page.getByPlaceholder(/搜索通知/).fill('自习室')
  await expect(course).toHaveCount(0)
  await page.getByRole('link', { name: '打开通知：自习室开放安排' }).click()
  await expect(page.getByText(/请携带学生证/).first()).toBeVisible()
  const calendar = page.waitForResponse(
    (res) => new URL(res.url()).pathname === '/api/notices/calendar' && res.ok(),
  )
  await page.goto('/#/calendar')
  expect((await (await calendar).json()).total).toBe(2)
  await expect(page.locator('.month-grid')).toBeVisible()
  await page.goto('/#/detail/missing')
  await expect(page.getByRole('button', { name: '重试', exact: true })).toBeVisible()
})
