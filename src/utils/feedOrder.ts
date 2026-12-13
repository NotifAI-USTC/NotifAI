import type { NoticeItem } from '../types/notice'

/** Every visible ID belongs to exactly one section, including pins not on the current page. */
export function orderFeed(
  ordinary: NoticeItem[],
  recommended: NoticeItem[],
  restored: NoticeItem[],
  pins: readonly string[],
) {
  if (!recommended.length && !pins.length) return ordinary
  const byId = new Map<string, NoticeItem>()
  for (const collection of [ordinary, recommended, restored]) {
    for (const item of collection) {
      const existing = byId.get(item.id)
      if (!existing || (item.revision ?? 0) > (existing.revision ?? 0)) byId.set(item.id, item)
    }
  }
  const result: NoticeItem[] = []
  function take(id: string) {
    const item = byId.get(id)
    if (item) {
      result.push(item)
      byId.delete(id)
    }
  }
  for (let i = pins.length - 1; i >= 0; i--) take(pins[i]!)
  for (const item of recommended) take(item.id)
  for (const item of ordinary) take(item.id)
  return result
}
