import { ref, watch } from 'vue'

/** Display-only preferences shared by all sessions on this device. */
export function useHomeOption(option: 'compact' | 'folded') {
  const key = `notifai-home:v1:${option}`
  const enabled = ref(false)
  try {
    enabled.value = localStorage.getItem(key) === '1'
  } catch {
    // Browsers can disable storage independently of URL and API access.
    return enabled
  }
  watch(enabled, (value) => {
    try {
      if (value) localStorage.setItem(key, '1')
      else localStorage.removeItem(key)
    } catch {
      // A storage quota should not prevent a layout change in this session.
    }
  })
  return enabled
}
