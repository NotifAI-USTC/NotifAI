import { getNoticeCategoryName, type NoticeCategoryKey } from '../types/notice'
import { mergeStringSet } from '../stores/settingsPersistence'
import { parseCloudSettings, type CloudSettings } from './cloudSettings'

export type MergeSide = 'local' | 'remote'
export interface FieldDiff {
  field: string
  local: string[]
  remote: string[]
}

function delta(before: string[], after: string[], label = (value: string) => value): string[] {
  const previous = new Set(before)
  const next = new Set(after)
  return [
    ...after.filter((value) => !previous.has(value)).map((value) => `新增 ${label(value)}`),
    ...before.filter((value) => !next.has(value)).map((value) => `删除 ${label(value)}`),
  ]
}

/** Compare against the last ACK, not the draft at the time the PUT failed. No
 * normalization that can silently drop overflow or orphaned moves is allowed. */
export function planCloudMerge(
  base: CloudSettings, local: CloudSettings, remote: CloudSettings, side?: MergeSide,
) {
  const diffs: FieldDiff[] = []
  const conflicts: string[] = []
  function diff(field: string, left: string[], right: string[]) {
    if (left.length || right.length) diffs.push({ field, local: left, remote: right })
  }
  function choose<T>(label: string, left: T, right: T): T {
    conflicts.push(label)
    return side === 'remote' ? right : left
  }
  function set(field: 'blacklistKeywords' | 'pinnedIds', label: string) {
    diff(label, delta(base[field], local[field]), delta(base[field], remote[field]))
    return mergeStringSet(base[field], local[field], remote[field])
  }
  function subscription<T extends string>(
    field: 'subscriptionMode' | 'categoryMode', label: string,
    before: T[], left: T[], right: T[], display: (value: T) => string,
  ) {
    function changes(mode: string, values: T[]) {
      const changes = delta(before, values, (value) => display(value as T))
      if (mode !== base[field]) changes.unshift(mode === 'all' ? '全部' : '自定义')
      return changes
    }
    const a = changes(local[field], left)
    const b = changes(remote[field], right)
    diff(label, a, b)
    const l = { mode: local[field], items: left }
    const r = { mode: remote[field], items: right }
    if (!a.length) return r
    if (!b.length) return l
    if (l.mode === r.mode && !delta(left, right).length) return l
    // "all" also covers future sources; it is not a finite set to subtract from.
    const items = mergeStringSet(before, left, right) as T[]
    if (l.mode !== r.mode || base[field] === 'all' || !items.length) return choose(label, l, r)
    return { mode: l.mode, items }
  }
  const sources = subscription('subscriptionMode', '来源订阅', base.subscribedDepts,
    local.subscribedDepts, remote.subscribedDepts, (name) => name)
  const categories = subscription<NoticeCategoryKey>('categoryMode', '分类订阅', base.subscribedCategories,
    local.subscribedCategories, remote.subscribedCategories, getNoticeCategoryName)
  const blacklistKeywords = set('blacklistKeywords', '屏蔽词')
  const pinnedIds = set('pinnedIds', '置顶')
  const customTags: CloudSettings['customTags'] = Object.create(null)
  const tagChanges: [string[], string[]] = [[], []]
  const tags = (s: CloudSettings, id: string) => Object.hasOwn(s.customTags, id) ? s.customTags[id]! : []
  for (const id of new Set([base, local, remote].flatMap((s) => Object.keys(s.customTags)))) {
    const before = tags(base, id)
    const left = tags(local, id)
    const right = tags(remote, id)
    const label = (tag: string) => `${tag}（${id}）`
    tagChanges[0].push(...delta(before, left, label))
    tagChanges[1].push(...delta(before, right, label))
    const merged = mergeStringSet(before, left, right)
    if (merged.length) customTags[id] = merged
  }
  diff('标签', ...tagChanges)

  const index = (s: CloudSettings) => new Map(s.folders.map((folder) => [folder.id, folder]))
  const original = index(base)
  const a = index(local)
  const b = index(remote)
  const folderChanges: [string[], string[]] = [[], []]
  const folders: CloudSettings['folders'] = []
  const disputed = new Set<string>()
  const location = (s: CloudSettings, id: string) => Object.hasOwn(s.starredFolderMap, id)
    ? s.starredFolderMap[id] : undefined
  // A deletion can conflict with an incoming move even if the other device
  // didn't edit the folder itself. Resolve the deletion and its moves together.
  const destinations = (s: CloudSettings) => new Set(s.starredIds
    .filter((id) => location(base, id) !== location(s, id)).map((id) => location(s, id)))
  const incomingLeft = destinations(local)
  const incomingRight = destinations(remote)
  for (const id of new Set([...original.keys(), ...a.keys(), ...b.keys()])) {
    const before = original.get(id)
    const left = a.get(id)
    const right = b.get(id)
    const changes = (after: typeof before) => {
      if (JSON.stringify(after) === JSON.stringify(before)) return []
      if (!before) return [`新增 ${after!.name}`]
      if (!after) return [`删除 ${before.name}`]
      return [`修改 ${before.name} → ${after.name}（${id}）`]
    }
    const l = changes(left)
    const r = changes(right)
    folderChanges[0].push(...l)
    folderChanges[1].push(...r)
    const crossMove = (!left && incomingRight.has(id)) || (!right && incomingLeft.has(id))
    let merged = l.length ? left : right
    if (crossMove || (l.length && r.length && JSON.stringify(left) !== JSON.stringify(right))) {
      merged = choose(`收藏夹 ${before?.name ?? id}`, left, right)
      if (!left || !right) disputed.add(id)
    }
    if (merged) folders.push(merged)
  }
  diff('收藏夹', ...folderChanges)
  const starredIds: string[] = []
  const starredFolderMap: CloudSettings['starredFolderMap'] = Object.create(null)
  const moves: [string[], string[]] = [[], []]
  for (const id of new Set([...base.starredIds, ...local.starredIds, ...remote.starredIds])) {
    const before = location(base, id)
    const left = location(local, id)
    const right = location(remote, id)
    const change = (next: string | undefined, names: typeof original) => {
      if (next === before) return []
      if (!next) return [`删除 ${id}`]
      const to = names.get(next)!.name
      return [before ? `移动 ${id}：${original.get(before)!.name} → ${to}` : `新增 ${id} → ${to}`]
    }
    moves[0].push(...change(left, a))
    moves[1].push(...change(right, b))
    let merged = left !== before ? left : right
    if (left !== right && ((left !== before && right !== before) ||
        disputed.has(left ?? '') || disputed.has(right ?? ''))) {
      merged = choose(`收藏 ${id}`, left, right)
    }
    if (merged) {
      starredIds.push(id)
      starredFolderMap[id] = merged
    }
  }
  diff('收藏', ...moves)
  let settings: CloudSettings | null = null
  let overflow = false
  try {
    settings = parseCloudSettings({
      subscriptionMode: sources.mode, subscribedDepts: sources.items,
      categoryMode: categories.mode, subscribedCategories: categories.items,
      blacklistKeywords, pinnedIds, starredIds, starredFolderMap, folders, customTags,
    })
  } catch {
    overflow = true
  }
  return { diffs, conflicts, overflow, settings: conflicts.length && !side ? null : settings }
}
