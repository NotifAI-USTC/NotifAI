import { readFile } from 'node:fs/promises'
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
    [
      '/api/notices/deadlines',
      {
        status: 200,
        body: {
          ...examples.deadlines.body,
          items: examples.deadlines.body.items.map((item, index) => ({
            ...item,
            deadline: '2026-11-10',
            occurrenceId: String(index + 1).repeat(32),
            deadlineLabel: '提交',
          })),
        },
      },
    ],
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
  const midnight = Date.parse('2026-11-09T00:00:00+08:00')
  await page.clock.setFixedTime(midnight - 60_000)
  await page.goto('/#/')
  const card = page.locator('.notice-card').filter({ hasText: examples.detail.body.title })
  await expect(page.getByRole('link', { name: '打开通知：自习室开放安排' })).toBeVisible()
  const deadline = page.locator('.ddl-notice-bar').getByRole('link').first()
  await expect(deadline).toContainText('2026-11-10截止，具体时刻未注明')
  await page.clock.setFixedTime(midnight + 60_000)
  await page.evaluate(() => window.dispatchEvent(new Event('focus')))
  await expect(deadline).toContainText('明天截止，具体时刻未注明')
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
  await expect(page).toHaveURL(/#\/detail\/course$/)
  const retry = page.getByRole('button', { name: '重试', exact: true })
  await expect(retry).toBeVisible()
  offline = false
  await retry.click()
  await expect(page.getByText(/请携带学生证/).first()).toBeVisible()
  await expect(page.getByRole('link', { name: '教务处', exact: true })).toBeVisible()
  await expect(page.getByRole('main')).toContainText(/2026-11-08\s*· 最近抓取/)
  expect(errors).toEqual([])
})

test('multi-stage deadlines: DDL, calendar, ICS and agenda keep the original notice route', async ({
  page,
}) => {
  await page.clock.setFixedTime(Date.parse('2026-11-08T10:00:00Z'))
  await page.addInitScript(() => localStorage.setItem('notifai_has_onboarded', 'true'))
  const date = '2026-11-09'
  const first = {
    occurrenceId: '1'.repeat(32),
    sessionId: 'a'.repeat(32),
    label: '网上登记',
    date,
    time: '09:30',
    audience: '本科生',
  }
  const last = { ...first, occurrenceId: '2'.repeat(32), label: '提交纸质表', time: '17:00' }
  const notice = {
    ...examples.detail.body,
    canonicalId: 'not-a-route',
    publishDate: date,
    deadline: date,
    deadlineOccurrences: [last, first],
  }
  const light = { ...notice, cleanContent: '', attachments: [] }
  const ddl = notice.deadlineOccurrences.map((point) => ({
    id: notice.id,
    title: notice.title,
    source: notice.source,
    publishDate: date,
    deadline: date,
    occurrenceId: point.occurrenceId,
    deadlineTime: point.time,
    deadlineLabel: point.label,
    targetAudience: point.audience,
  }))
  function schedule(time: string, version: number) {
    const origin = {
      noticeId: notice.id,
      source: notice.source,
      sourceId: notice.sourceId,
      originUrl: notice.originUrl,
    }
    return {
      items: [
        {
          ...origin,
          id: first.sessionId,
          title: notice.title,
          publishDate: date,
          category: '',
          campus: '',
          location: '',
          mode: '',
          organizer: '',
          speaker: '',
          cover: '',
          registration: '',
          audience: '本科生',
          status: 'active',
          sources: [origin],
          updatedAt: '2026-11-08T09:00:00Z',
          actions: [first, { ...last, time }].map((point) => ({
            ...point,
            id: point.occurrenceId,
            noticeId: notice.id,
            kind: 'submission',
            startDate: '',
            startTime: '',
            endDate: date,
            endTime: point.time,
            verification: 'explicit',
            status: 'active',
            reason: '',
            evidence: `${point.label}截止${date} ${point.time}`,
            previousDate: '',
            previousTime: '',
            version,
            capacityLimited: false,
            before: false,
          })),
        },
      ],
      total: 1,
    }
  }
  const responses = new Map<string, unknown>([
    ['/api/schedule/notice/course', schedule(last.time, 1)],
    ['/api/schedule/sessions', { items: [], total: 0 }],
    ['/api/sources', examples.sources.body],
    ['/api/stats', examples.stats.body],
    ['/api/notices', { items: [light], total: 1 }],
    ['/api/notices/deadlines', { items: ddl, total: 2 }],
    ['/api/notices/calendar', { items: [light], total: 1, truncated: false }],
    ['/api/notices/course', notice],
    ['/api/notices/batch', { items: [light], missing: [] }],
    ['/api/notices/changes', { items: [], nextCursor: 0, hasMore: false }],
  ])
  await page.route('**/api/**', (route) => {
    const path = new URL(route.request().url()).pathname
    if (path === '/api/auth/session')
      return route.fulfill({ status: 401, json: examples.unauthorized.body })
    if (!responses.has(path)) return route.fulfill({ status: 404, json: examples.notFound.body })
    return route.fulfill({ json: responses.get(path) })
  })
  await page.goto('/#/')
  const urgent = page.locator('.ddl-notice-bar').getByRole('link')
  await expect(urgent).toHaveCount(2)
  await expect(urgent.first()).toHaveAccessibleName(/09:30.*网上登记/)
  await expect(urgent.last()).toHaveAccessibleName(/17:00.*提交纸质表/)
  await urgent.first().click()
  await expect(page).toHaveURL(/#\/detail\/course\?action=1{32}/)
  await expect(page.getByRole('heading', { name: /提交纸质表.*2026-11-09 17:00/ })).toBeVisible()
  await page.getByRole('button', { name: '分享通知' }).click()
  async function checkCalendar(action: () => Promise<void>) {
    const downloaded = page.waitForEvent('download')
    await action()
    const path = await (await downloaded).path()
    const data = (await readFile(path, 'utf8')).replaceAll('\r\n ', '')
    expect(data.match(/^UID:.+$/gm)).toEqual(
      [first, last].map((point) => `UID:course-deadline-${point.occurrenceId}@notifai`),
    )
    expect(data).toContain('DTSTART:20261109T013000Z\r\nDTEND:20261109T013100Z')
    expect(data).toContain('DTSTART:20261109T090000Z\r\nDTEND:20261109T090100Z')
  }
  await checkCalendar(() => page.getByText('下载日历事项', { exact: true }).click())
  await page.getByRole('button', { name: '关闭分享弹窗' }).click()
  await page.goto('/#/calendar')
  await checkCalendar(() => page.getByRole('button', { name: '导出当月日历' }).click())
  await page.locator('.event-chip').filter({ hasText: '提交纸质表' }).click()
  await expect(page).toHaveURL(/#\/detail\/course\?.*action=2{32}/)
  await page
    .locator('article')
    .filter({ has: page.getByRole('heading', { name: /提交纸质表/ }) })
    .getByRole('button', { name: '加入待办', exact: true })
    .first()
    .click()
  await expect(page.getByRole('heading', { name: '编辑事项' })).toBeVisible()
  await page.getByRole('button', { name: '保存到本机' }).click()
  responses.set('/api/schedule/notice/course', schedule('18:30', 2))
  responses.set('/api/notices/batch', {
    items: [{ ...light, deadlineOccurrences: [first, { ...last, time: '18:30' }] }],
    missing: [],
  })
  await page.goto('/#/agenda')
  await page.reload()
  await expect(page.getByText(/新日期：.*提交纸质表.*18:30/)).toBeVisible()
  await expect(page.getByText(/原日期：.*17:00/)).toBeVisible()
  await page.getByRole('button', { name: '重新安排' }).click()
  await page.getByRole('button', { name: '采用新日期' }).click()
  await page.getByRole('button', { name: '保存到本机' }).click()
  await expect(page.locator('article')).toContainText('18:30')
  await page.getByRole('link', { name: '原通知' }).click()
  await expect(page).toHaveURL(/#\/detail\/course\?.*action=2{32}/)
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
