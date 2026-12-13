import { expect, it, vi } from 'vitest'

it('only opens same-app hash routes and uses the notification id, never an incoming URL', async () => {
  const handlers = new Map<string, (event: unknown) => void>()
  const showNotification = vi.fn().mockResolvedValue(undefined)
  const openWindow = vi.fn().mockResolvedValue(undefined)
  const { readFileSync } = await vi.importActual<{
    readFileSync: (path: string, encoding: 'utf-8') => string
  }>('node:fs')
  const { runInNewContext } = await vi.importActual<{
    runInNewContext: (source: string, context: object) => void
  }>('node:vm')
  const source = readFileSync('public/notifications-sw.js', 'utf-8')
  runInNewContext(source, {
    URL,
    self: {
      location: { href: 'https://app.example/campus/notifications-sw.js' },
      addEventListener: (name: string, handler: (event: unknown) => void) =>
        handlers.set(name, handler),
      registration: { showNotification },
      clients: { openWindow },
    },
  })
  const waitUntil = vi.fn()
  const message = { title: '截止提醒', body: '报名', id: 'course_1', url: 'https://other.example/' }
  handlers.get('push')!({ data: { json: () => message }, waitUntil })
  expect(showNotification).toHaveBeenCalledWith(
    '截止提醒',
    expect.objectContaining({ body: '报名', data: { id: 'course_1' } }),
  )
  for (const id of ['course_1', '//other.example', '../secret']) {
    handlers.get('notificationclick')!({
      notification: { data: { ...message, id }, close: vi.fn() },
      waitUntil,
    })
    expect(openWindow).toHaveBeenLastCalledWith(
      `https://app.example/campus/#/${id === 'course_1' ? 'detail/course_1' : ''}`,
    )
  }
})
