import { expect, test } from '@playwright/test'

test('chooses a role once and optionally refines subscriptions after browsing', async ({
  page,
}) => {
  await page.setViewportSize({ width: 360, height: 780 })
  await page.goto('/#/')
  await page.getByRole('button', { name: /^本科生/ }).click()
  await expect(page.getByRole('heading', { name: '欢迎使用 NotifAI-USTC' })).toHaveCount(0)
  await expect(page.getByPlaceholder(/搜索通知/)).toBeVisible()
  await page.getByRole('link', { name: '学院与屏蔽词' }).click()
  const college = page.getByRole('checkbox', { name: '订阅大数据学院通知' })
  await expect(college).not.toBeChecked()
  await college.click()
  await page.getByRole('textbox', { name: '屏蔽词' }).fill('宣讲会')
  await page.getByRole('button', { name: '添加', exact: true }).click()
  await page.reload()
  await expect(college).toBeChecked()
  await expect(page.getByText('宣讲会', { exact: true })).toBeVisible()
  await expect(page.getByRole('checkbox', { name: '关注选课通知' })).toBeChecked()
  await page.goto('/#/')
  await expect(page.getByPlaceholder(/搜索通知/)).toBeVisible()
  await expect(page.getByRole('heading', { name: '欢迎使用 NotifAI-USTC' })).toHaveCount(0)
})

test('visitors can skip all personalization and use the keyboard to browse', async ({ page }) => {
  await page.goto('/#/')
  await page.getByRole('button', { name: /暂不设置/ }).press('Enter')
  await expect(page.getByText('全校公开信息', { exact: true })).toBeVisible()
  await page.reload()
  await expect(page.getByRole('button', { name: '发现', exact: true })).toBeVisible()
  await expect(page.getByRole('heading', { name: '欢迎使用 NotifAI-USTC' })).toHaveCount(0)
})
