import { onBeforeUnmount, onMounted, type Ref } from 'vue'

export function useSearchShortcut(root: Ref<HTMLElement | null>) {
  function focus() {
    const input = root.value?.querySelector<HTMLInputElement>(
      'form[role="search"] input[type="search"]',
    )
    input?.focus()
    input?.select()
    return !!input
  }
  function handle(event: KeyboardEvent) {
    if (
      event.defaultPrevented ||
      event.isComposing ||
      event.repeat ||
      event.altKey ||
      event.shiftKey ||
      !(event.ctrlKey || event.metaKey) ||
      event.key.toLowerCase() !== 'k' ||
      document.querySelector('[role="dialog"][aria-modal="true"]')
    )
      return
    if (focus()) event.preventDefault()
  }
  onMounted(() => window.addEventListener('keydown', handle))
  onBeforeUnmount(() => window.removeEventListener('keydown', handle))
  return focus
}
