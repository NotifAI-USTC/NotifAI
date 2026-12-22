import { expect, test } from '@playwright/test'

test('a compact dashboard survives reload and a keyboard user can return to the full view', async ({
  page,
}) => {
  await page.goto('/#/')
  await page.getByRole('button', { name: '收起首页横幅' }).click()
  await page.getByRole('button', { name: '紧凑列表' }).click()
  await page.reload()
  await expect(page.locator('.notice-card').first()).toHaveClass(/notice-card--compact/)
  await page.getByRole('button', { name: '摘要卡片' }).click()
  await page.getByRole('button', { name: '展开首页横幅' }).click()
  await expect(page.getByRole('button', { name: '周五东区的讲座' })).toBeVisible()
  await page.getByRole('button', { name: /本周安排/ }).click()
  await expect(
    page.getByRole('group', { name: '按天查看本周安排' }).getByRole('button'),
  ).toHaveCount(7)
  await page.keyboard.press('Control+k')
  const input = page.getByPlaceholder(/搜索通知/)
  await input.press('ArrowDown')
  await expect(page.locator('.search-suggestions :focus')).toHaveCount(1)
  await page.keyboard.press('Escape')
  await expect(input).toBeFocused()
  await expect(page.getByRole('dialog', { name: '搜索建议' })).toBeHidden()
})

test('delete one search and keep other recent queries', async ({ page }) => {
  await page.goto('/#/')
  const input = page.getByPlaceholder(/搜索通知/)
  for (const query of ['选课', '补考']) {
    await input.fill(query)
    await input.press('Enter')
  }
  await input.clear()
  await input.click()
  await page.getByRole('button', { name: '删除搜索记录：补考' }).click()
  await page.reload()
  await page.getByPlaceholder(/搜索通知/).click()
  await expect(page.getByRole('button', { name: '删除搜索记录：补考' })).toHaveCount(0)
  await expect(page.getByRole('button', { name: '删除搜索记录：选课' })).toBeVisible()
})
