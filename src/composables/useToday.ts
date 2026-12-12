import { onMounted, onUnmounted, shallowReadonly, shallowRef } from 'vue'

function localMidnight(): Date {
  const date = new Date()
  date.setHours(0, 0, 0, 0)
  return date
}

const day = shallowRef(localMidnight())
const today = shallowReadonly(day)
let subscribers = 0
let timer: number | undefined

function refresh(): void {
  window.clearTimeout(timer)
  const midnight = localMidnight()
  if (day.value.getTime() !== midnight.getTime()) day.value = midnight
  // 下一个本地午夜不一定在 24 小时后（夏令时）。
  const next = new Date(midnight.getFullYear(), midnight.getMonth(), midnight.getDate() + 1)
  timer = window.setTimeout(refresh, Math.max(0, next.getTime() - Date.now()))
}

/** 全页共用一个本地日期和定时器；从休眠、后台或往返缓存恢复时重新对时。 */
export function useToday() {
  if (!subscribers) {
    const current = localMidnight()
    if (current.getTime() !== day.value.getTime()) day.value = current
  }
  onMounted(() => {
    if (++subscribers !== 1) return
    refresh()
    window.addEventListener('focus', refresh)
    window.addEventListener('pageshow', refresh)
    document.addEventListener('visibilitychange', refresh)
  })
  onUnmounted(() => {
    if (--subscribers !== 0) return
    window.clearTimeout(timer)
    window.removeEventListener('focus', refresh)
    window.removeEventListener('pageshow', refresh)
    document.removeEventListener('visibilitychange', refresh)
  })
  return today
}
