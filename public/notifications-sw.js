// Push subscriptions keep their original, narrower ./notifai-push/ registration.
// Only the app registration imports the production release and handles requests.
const scope = new URL('./', self.location.href).href
if (self.registration.scope === scope) {
  importScripts('./offline-assets.js')
  const { version, files } = self.notifaiRelease
  const prefix = `notifai:shell:${scope}:`
  const cacheName = prefix + version
  const entry = new URL('index.html', scope).href
  const assets = new Map(
    Object.entries(files).map(([path, hash]) => [new URL(path, scope).href, hash]),
  )

  self.addEventListener('install', (event) => {
    // Atomic installation: a partial deploy or a fallback HTML response must not
    // displace the last working release. Never send account cookies to precache.
    const requests = Array.from(
      assets,
      ([url, hash]) =>
        new Request(url, {
          cache: 'no-cache',
          credentials: 'omit',
          redirect: 'error',
          integrity: `sha256-${hash}`,
        }),
    )
    event.waitUntil(caches.open(cacheName).then((cache) => cache.addAll(requests)))
  })

  self.addEventListener('activate', (event) => {
    event.waitUntil(
      (async () => {
        const names = await caches.keys()
        await Promise.all(
          names
            .filter((name) => name.startsWith(prefix) && name !== cacheName)
            .map((name) => caches.delete(name)),
        )
        await self.clients.claim()
      })(),
    )
  })

  self.addEventListener('message', (event) => {
    if (event.data?.type === 'notifai:activate') event.waitUntil(self.skipWaiting())
  })

  self.addEventListener('fetch', (event) => {
    const request = event.request
    if (request.method !== 'GET' || request.headers.has('range')) return
    const url = new URL(request.url)
    url.hash = ''
    const navigation = request.mode === 'navigate' && (url.href === scope || url.href === entry)
    const key = navigation ? entry : url.href
    if (!assets.has(key) || (!navigation && key === entry)) return
    // Keep HTML and lazy imports on one release until the user accepts the update.
    // No runtime writes: even same-origin APIs and query variants bypass the cache.
    event.respondWith(
      caches
        .match(key, { cacheName, ignoreVary: true })
        .catch(() => undefined)
        .then((hit) => hit || fetch(request)),
    )
  })
}
self.addEventListener('push', (event) => {
  let data
  try {
    data = event.data?.json()
  } catch {
    return
  }
  if (typeof data?.title !== 'string' || typeof data.body !== 'string') return
  const id =
    typeof data.id === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/.test(data.id)
      ? data.id
      : null
  event.waitUntil(
    self.registration.showNotification(data.title.slice(0, 100), {
      body: data.body.slice(0, 240),
      tag: typeof data.tag === 'string' ? data.tag.slice(0, 32) : undefined,
      data: { id },
    }),
  )
})

self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  const id = event.notification.data?.id
  const app = new URL('./', self.location.href)
  app.hash =
    typeof id === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/.test(id) ? `/detail/${id}` : '/'
  event.waitUntil(self.clients.openWindow(app.href))
})
