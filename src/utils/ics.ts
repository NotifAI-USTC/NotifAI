/** 生成 .ics 日历文件，供导入系统日历使用。 */

import { isDeadlineTime } from './deadlines'
import { shiftLocalDays } from './date'
import { isValidIsoTimestamp } from './validation'

export interface IcsEvent {
  uid: string
  start: string // YYYY-MM-DD
  beijingTime?: string | null // 通知中的 HH:MM
  localTime?: string // 个人提醒，跟随设备当地时间
  endDate?: string
  endTime?: string
  location?: string
  cancelled?: boolean
  title: string
  description?: string
  revision?: number | null
  updatedAt?: string | null
}

function escapeIcsText(text: string): string {
  return text
    .replace(/\\/g, '\\\\')
    .replace(/;/g, '\\;')
    .replace(/,/g, '\\,')
    .replace(/\r\n?|\n/g, '\\n')
}

// RFC 5545：每行最多 75 个 UTF-8 字节，续行开头的空格也占一个字节。
const encoder = new TextEncoder()
const decoder = new TextDecoder('utf-8', { ignoreBOM: true })
function foldLine(line: string): string {
  if (line.length <= 25) return line
  const bytes = encoder.encode(line)
  if (bytes.length <= 75) return line
  const parts: string[] = []
  let start = 0
  let end = 75
  while (end < bytes.length) {
    while ((bytes[end] & 0xc0) === 0x80) end--
    parts.push(decoder.decode(bytes.subarray(start, end)))
    start = end
    end += 74
  }
  parts.push(decoder.decode(bytes.subarray(start)))
  return parts.join('\r\n ')
}

export function buildMonthIcs(
  events: IcsEvent[],
  productId = '-//NotifAI//USTC Notices//CN',
  generatedAt = new Date(),
): string {
  const utc = (date: Date) => date.toISOString().slice(0, 19).replace(/[-:]/g, '') + 'Z'
  const stamp = utc(generatedAt)
  const emitted = new Set<string>()
  const lines: string[] = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    `PRODID:${escapeIcsText(productId)}`,
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
  ]
  for (const event of events) {
    if (emitted.has(event.uid)) continue
    const end = shiftLocalDays(event.start, 1)
    if (!end) throw new RangeError('导出日历的开始日期无效')
    const date = event.start.replace(/-/g, '')
    let interval: string[]
    if (event.beijingTime != null) {
      if (!isDeadlineTime(event.beijingTime)) throw new RangeError('导出日历的截止时间无效')
      // Wire times are Beijing civil times, independent of the exporting device's zone.
      const start = new Date(`${event.start}T${event.beijingTime}:00+08:00`)
      let finish = new Date(start.getTime() + 60_000)
      if (event.endTime) {
        const day = event.endDate || event.start
        if (!isDeadlineTime(event.endTime) || !shiftLocalDays(day, 0))
          throw new RangeError('活动结束时间无效')
        finish = new Date(`${day}T${event.endTime}:00+08:00`)
        if (!(finish > start)) throw new RangeError('活动结束时间必须晚于开始时间')
      }
      interval = [`DTSTART:${utc(start)}`, `DTEND:${utc(finish)}`]
    } else if (event.localTime != null) {
      if (!isDeadlineTime(event.localTime) || event.localTime === '24:00')
        throw new RangeError('导出日历的提醒时间无效')
      interval = [`DTSTART:${date}T${event.localTime.replace(':', '')}00`]
    } else {
      interval = [`DTSTART;VALUE=DATE:${date}`, `DTEND;VALUE=DATE:${end.replace(/-/g, '')}`]
    }
    emitted.add(event.uid)
    // DTSTAMP 是导出时间。SEQUENCE 与订阅端共用 2000 年 UTC 起算的变更秒数。
    const hasUpdate = isValidIsoTimestamp(event.updatedAt)
    const modified = hasUpdate ? new Date(event.updatedAt!) : generatedAt
    const seconds = Math.floor((modified.getTime() - Date.UTC(2000, 0, 1)) / 1000)
    const revision =
      !hasUpdate && event.revision != null && Number.isSafeInteger(event.revision)
        ? event.revision
        : seconds
    const sequence = Math.min(2147483647, Math.max(0, revision))
    lines.push(
      'BEGIN:VEVENT',
      `UID:${escapeIcsText(event.uid)}@notifai`,
      `DTSTAMP:${stamp}`,
      `LAST-MODIFIED:${utc(modified)}`,
      `SEQUENCE:${sequence}`,
      ...interval,
      `SUMMARY:${escapeIcsText(event.title)}`,
      ...(event.cancelled ? ['STATUS:CANCELLED'] : []),
      ...(event.location ? [`LOCATION:${escapeIcsText(event.location)}`] : []),
      ...(event.description ? [`DESCRIPTION:${escapeIcsText(event.description)}`] : []),
      'TRANSP:TRANSPARENT',
      'END:VEVENT',
    )
  }
  lines.push('END:VCALENDAR')
  return `${lines.map(foldLine).join('\r\n')}\r\n`
}

export function downloadIcs(filename: string, content: string): void {
  const blob = new Blob([content], { type: 'text/calendar;charset=utf-8' })
  const url = URL.createObjectURL(blob)
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = filename
  document.body.appendChild(anchor)
  anchor.click()
  anchor.remove()
  URL.revokeObjectURL(url)
}
