import { expect, it } from 'vitest'
import { defaultCloudSettings } from './cloudSettings'
import { planCloudMerge } from './cloudMerge'

it('combines independent additions, deletions, moves and per-notice tag edits', () => {
  const base = { ...defaultCloudSettings(), subscriptionMode: 'custom' as const,
    subscribedDepts: ['旧', '共同'], starredIds: ['a'], starredFolderMap: { a: 'default' },
    customTags: { a: ['remove', 'stay'] } }
  const left = { ...base, subscribedDepts: ['共同', '左'], starredFolderMap: { a: 'course' },
    customTags: { a: ['stay', 'left'] } }
  const right = { ...base, subscribedDepts: ['旧', '共同', '右'], starredIds: ['a', 'b'],
    starredFolderMap: { a: 'default', b: 'research' }, customTags: { a: ['remove', 'stay', 'right'] } }
  const plan = planCloudMerge(base, left, right)
  expect(plan.conflicts).toEqual([])
  expect(plan.settings).toMatchObject({ subscribedDepts: ['共同', '右', '左'],
    starredFolderMap: { a: 'course', b: 'research' }, customTags: { a: ['stay', 'right', 'left'] } })
  expect(plan.diffs.find((diff) => diff.field === '来源订阅')?.local).toContain('删除 旧')
})

it('requires a choice on delete versus move, retaining additions on both sides', () => {
  const base = { ...defaultCloudSettings(), starredIds: ['a'], starredFolderMap: { a: 'course' } }
  const left = { ...defaultCloudSettings(), blacklistKeywords: ['left'] }
  const right = { ...base, starredFolderMap: { a: 'research' }, blacklistKeywords: ['right'] }
  expect(planCloudMerge(base, left, right).settings).toBeNull()
  expect(planCloudMerge(base, left, right, 'local').settings).toMatchObject({
    starredIds: [], blacklistKeywords: ['right', 'left'],
  })
  expect(planCloudMerge(base, left, right, 'remote').settings?.starredFolderMap).toEqual({ a: 'research' })
})

it('does not silently redirect a new move into a deleted folder to default', () => {
  const base = defaultCloudSettings()
  const left = { ...base, folders: base.folders.filter(({ id }) => id !== 'course') }
  const right = { ...base, starredIds: ['a'], starredFolderMap: { a: 'course' } }
  expect(planCloudMerge(base, left, right).settings).toBeNull()
  expect(planCloudMerge(base, left, right, 'remote').settings?.starredFolderMap).toEqual({ a: 'course' })
  expect(planCloudMerge(base, left, right, 'local').settings?.starredIds).toEqual([])
})

it('does not truncate over-capacity merged tags or widen empty custom subscriptions', () => {
  const base = { ...defaultCloudSettings(), categoryMode: 'custom' as const, subscribedCategories: ['exam', 'research'] as ('exam' | 'research')[] }
  const left = { ...base, subscribedCategories: ['exam' as const] }
  const right = { ...base, subscribedCategories: ['research' as const] }
  expect(planCloudMerge(base, left, right).settings).toBeNull()
  const plan = planCloudMerge(base, { ...left, customTags: { a: Array.from({ length: 50 }, (_, i) => String(i)) } },
    { ...right, customTags: { a: ['extra'] } }, 'remote')
  expect(plan.overflow).toBe(true)
  expect(plan.settings).toBeNull()
})
