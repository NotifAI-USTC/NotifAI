// Narrow push-only registration; never intercept requests or cache account data.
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
