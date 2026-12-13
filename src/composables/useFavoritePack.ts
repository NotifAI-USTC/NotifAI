import { computed, onBeforeUnmount, ref, shallowReactive, watch, type Ref } from 'vue'
import type { NoticeItem } from '../types/notice'
import { useUserSettingsStore } from '../stores/userSettings'
import {
  readNoticeDetailCache,
  removeNoticeDetailCache,
  saveOfflineNoticeDetail,
} from '../utils/noticeFeedCache'
import { fetchNoticesByIds } from '../utils/request'

export const FAVORITE_PAGE_SIZE = 50
const CHUNK = 5

type CacheState = '已缓存' | '缓存待更新' | '未缓存' | '无法读取'

async function inspect(id: string, card?: NoticeItem): Promise<CacheState> {
  try {
    const cached = await readNoticeDetailCache(id)
    if (!cached?.notice.cleanContent.trim()) return '未缓存'
    const outdated =
      (card?.revision ?? 0) > (cached.notice.revision ?? 0) ||
      (card?.contentUpdatedAt && card.contentUpdatedAt !== cached.notice.contentUpdatedAt)
    return cached.stale || outdated ? '缓存待更新' : '已缓存'
  } catch {
    return '无法读取'
  }
}

export function useFavoritePack(ids: Ref<string[]>, cards: Ref<NoticeItem[]>) {
  const store = useUserSettingsStore()
  const states = shallowReactive(new Map<string, CacheState>())
  const missing = shallowReactive(new Set<string>())
  const cachedCount = computed(
    () =>
      [...states.values()].filter((state) => state === '已缓存' || state === '缓存待更新').length,
  )
  const busy = ref(false)
  const status = ref('')
  let operation: AbortController | null = null
  let inspection = 0

  async function refresh() {
    const token = ++inspection
    const byId = new Map(cards.value.map((card) => [card.id, card]))
    const page = ids.value
    for (let i = 0; i < page.length; i += CHUNK) {
      await Promise.all(
        page.slice(i, i + CHUNK).map(async (id) => {
          const state = await inspect(id, byId.get(id))
          if (token === inspection) states.set(id, state)
        }),
      )
      if (token !== inspection) return
    }
  }

  function cancel() {
    inspection++
    operation?.abort()
    operation = null
    busy.value = false
    status.value = ''
  }

  watch(
    () => [...ids.value].sort().join(','),
    () => {
      cancel()
      states.clear()
      missing.clear()
    },
  )
  watch(
    cards,
    () => {
      if (!busy.value) void refresh()
    },
    { immediate: true, flush: 'post' },
  )
  onBeforeUnmount(cancel)

  async function run(targets: string[], clear = false) {
    if (busy.value || !targets.length || targets.length > FAVORITE_PAGE_SIZE) return
    const ctrl = new AbortController()
    operation = ctrl
    busy.value = true
    inspection++
    let success = 0
    const verb = clear ? '清理' : '保存'
    try {
      for (let i = 0; i < targets.length; i += CHUNK) {
        status.value = `正在${verb}正文：${i} / ${targets.length}`
        const chunk = targets.slice(i, i + CHUNK)
        const received = new Map<string, NoticeItem>()
        if (!clear) {
          try {
            const result = await fetchNoticesByIds(chunk, ctrl.signal, { light: false })
            if (ctrl.signal.aborted) return
            for (const item of result.items) received.set(item.id, item)
            for (const id of chunk) {
              if (received.has(id)) missing.delete(id)
              else if (result.missing.includes(id)) missing.add(id)
            }
          } catch {
            if (ctrl.signal.aborted) return
            continue // A transport failure does not mean the notices were removed.
          }
        }
        for (const id of chunk) {
          const item = received.get(id)
          try {
            if (clear) await removeNoticeDetailCache(id)
            else if (!item?.cleanContent.trim() || !(await saveOfflineNoticeDetail(item))) {
              if (ctrl.signal.aborted) return
              continue
            }
            if (ctrl.signal.aborted) return
            const state = await inspect(id, item)
            if (ctrl.signal.aborted) return
            states.set(id, state)
            // Detail prefers Pinia over IndexedDB. Keep both copies coherent
            // without touching the independent lightweight favorite card store.
            if (clear && state === '未缓存') {
              const current = store.getCachedNotice(id)
              if (current) store.cacheNotice({ ...current, cleanContent: '', attachments: [] })
              success++
            } else if (item && state === '已缓存') {
              store.cacheNotice(item)
              success++
            }
          } catch {
            if (ctrl.signal.aborted) return
          }
        }
      }
      status.value = `正文${verb}：成功 ${success} 条，失败 ${targets.length - success} 条`
    } finally {
      if (operation === ctrl) {
        operation = null
        busy.value = false
        void refresh()
      }
    }
  }

  function stop() {
    cancel()
    status.value = '操作已停止，已完成的更改保留。'
    void refresh()
  }

  return { states, cachedCount, missing, busy, status, run, stop, cancel }
}
