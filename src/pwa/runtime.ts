import { shallowReactive } from 'vue'

interface InstallPrompt extends Event {
  prompt(): Promise<void>
  userChoice: Promise<{ outcome: 'accepted' | 'dismissed' }>
}

interface PwaState {
  offline: boolean
  shell: 'unsupported' | 'preparing' | 'ready' | 'failed'
  installed: boolean
  prompt: InstallPrompt | null
  installing: boolean
  installMessage: string
  update: 'none' | 'waiting' | 'activating' | 'reload'
  checking: boolean
  checkMessage: string
}

// Shared only for this tab. Browser events and worker handles must not be proxied or persisted.
export const pwa = shallowReactive<PwaState>({
  offline: false,
  shell: 'unsupported',
  installed: false,
  prompt: null,
  installing: false,
  installMessage: '',
  update: 'none',
  checking: false,
  checkMessage: '',
})

let registration: ServiceWorkerRegistration | undefined
let activationTimer: number | undefined

export async function installApp() {
  const prompt = pwa.prompt
  if (!prompt || pwa.installing) return
  pwa.prompt = null
  pwa.installing = true
  try {
    await prompt.prompt()
    const choice = await prompt.userChoice
    pwa.installMessage = choice.outcome === 'accepted' ? '已提交安装请求。' : '已取消安装。'
  } catch {
    pwa.installMessage = '未能打开安装提示，请使用浏览器菜单。'
  } finally {
    pwa.installing = false
  }
}

function observeWorker(reg: ServiceWorkerRegistration) {
  const worker = reg.installing ?? reg.waiting ?? reg.active
  if (!worker) {
    pwa.shell = 'failed'
    return
  }
  const sync = () => {
    if (reg.active?.state === 'activated') pwa.shell = 'ready'
    if (worker.state === 'installed' && reg.active) {
      pwa.update = 'waiting'
      pwa.checkMessage = ''
    } else if (worker.state === 'redundant') {
      if (!reg.active) pwa.shell = 'failed'
      else if (!reg.waiting) pwa.checkMessage = '更新下载失败，仍使用当前版本。'
    }
    if (worker.state === 'activated' || worker.state === 'redundant') {
      worker.removeEventListener('statechange', sync)
    }
  }
  worker.addEventListener('statechange', sync)
  sync()
}

async function registerShell() {
  pwa.shell = 'preparing'
  const script = new URL(`${import.meta.env.BASE_URL}notifications-sw.js`, location.href)
  const scope = new URL('./', script).href
  try {
    const container = navigator.serviceWorker
    // Cold offline starts must not depend on refetching the worker script.
    const current = pwa.offline ? await container.getRegistration(scope) : undefined
    const reg =
      current?.scope === scope && current.active?.scriptURL === script.href
        ? current
        : await container.register(script, { scope, updateViaCache: 'none' })
    registration = reg
    reg.addEventListener('updatefound', () => observeWorker(reg))
    observeWorker(reg)
  } catch {
    pwa.shell = 'failed'
  }
}

export async function checkForUpdate() {
  if (pwa.checking || pwa.offline) return
  pwa.checking = true
  pwa.checkMessage = ''
  try {
    if (!registration || pwa.shell === 'failed') {
      await registerShell()
    } else {
      await registration.update()
      if (registration.installing) pwa.checkMessage = '正在下载更新…'
      else if (!registration.waiting) pwa.checkMessage = '已是最新版本。'
    }
  } catch {
    pwa.checkMessage = '暂时无法检查更新，请稍后重试。'
  } finally {
    pwa.checking = false
  }
}

export function applyUpdate() {
  if (pwa.update === 'reload') {
    location.reload()
    return
  }
  const waiting = registration?.waiting
  if (!waiting || pwa.update !== 'waiting') return
  pwa.update = 'activating'
  activationTimer = window.setTimeout(() => {
    pwa.update = registration?.waiting ? 'waiting' : 'reload'
    pwa.checkMessage = '更新未完成，请保存更改后重试。'
  }, 10000)
  waiting.postMessage({ type: 'notifai:activate' })
}

export function startPwa() {
  pwa.offline = !navigator.onLine
  window.addEventListener('offline', () => (pwa.offline = true))
  window.addEventListener('online', () => {
    pwa.offline = false
    if (pwa.shell === 'failed') void checkForUpdate()
  })
  if (!import.meta.env.PROD || !window.isSecureContext) return
  pwa.installed =
    window.matchMedia('(display-mode: standalone)').matches ||
    ('standalone' in navigator && navigator.standalone === true)
  window.addEventListener('beforeinstallprompt', (event) => {
    if (!('prompt' in event) || typeof event.prompt !== 'function' || !('userChoice' in event))
      return
    event.preventDefault()
    pwa.prompt = event as InstallPrompt
    pwa.installMessage = ''
  })
  window.addEventListener('appinstalled', () => {
    pwa.installed = true
    pwa.prompt = null
  })
  if (!('serviceWorker' in navigator)) return
  let container: ServiceWorkerContainer
  try {
    container = navigator.serviceWorker
  } catch {
    // Sandboxed or storage-restricted documents can throw on property access.
    return
  }
  let controlled = !!container.controller
  container.addEventListener('controllerchange', () => {
    if (!container.controller) return
    clearTimeout(activationTimer)
    // Other tabs might contain unsaved work. Only the tab that opted in reloads.
    if (pwa.update === 'activating') {
      pwa.update = 'reload'
      location.reload()
    } else if (controlled) pwa.update = 'reload'
    controlled = true
  })
  pwa.shell = 'preparing'
  if (document.readyState === 'complete') void registerShell()
  else window.addEventListener('load', registerShell, { once: true })
}
