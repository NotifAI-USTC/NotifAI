import type { NoticeItem } from '../types/notice'
import { buildNoticeUrl } from './appUrl'
import { parseLocalDate } from './date'
import { deadlinePoints, deadlineText, deadlineUid } from './deadlines'
import type { IcsEvent } from './ics'
import { assertNoticeId, isValidNoticeId, normalizeTrustedNoticeUrl } from './validation'

// Never serialize an entire NoticeItem (body, attachments, analysis) or settings.
export function singleLine(value: string, limit?: number): string {
  const line = value.replace(/[\p{Cc}\u202a-\u202e\u2066-\u2069\s]+/gu, ' ').trim()
  if (!limit || line.length <= limit) return line
  const chars = Array.from(line)
  return chars.length > limit ? chars.slice(0, limit - 1).join('') + '…' : line
}

export function originalLink(notice: NoticeItem): string {
  return normalizeTrustedNoticeUrl(notice.originUrl) ?? ''
}

export function noticeEvents(notice: NoticeItem): IcsEvent[] {
  if (!isValidNoticeId(notice.id)) return []
  const points = notice.deadlineOccurrences?.length ? deadlinePoints(notice) : []
  if (!points.length && (!notice.publishDate || !parseLocalDate(notice.publishDate))) return []
  const original = originalLink(notice)
  const common = {
    revision: notice.revision,
    updatedAt: notice.metadataUpdatedAt,
  }
  const title = singleLine(notice.title)
  const description = [
    `来源: ${singleLine(notice.source)}`,
    singleLine(notice.coreAction || notice.aiSummary, 300),
    original && `原文: ${original}`,
    buildNoticeUrl(notice.id),
  ]
    .filter(Boolean)
    .join('\n')
  if (!points.length) {
    return [
      {
        ...common,
        uid: `${notice.id}-publish`,
        start: notice.publishDate!,
        title: `发布 · ${title}`,
        description,
      },
    ]
  }
  return points.map((point) => ({
    ...common,
    uid: deadlineUid(notice.id, point.occurrenceId),
    start: point.date,
    beijingTime: point.time,
    title: ['截止', singleLine(point.label), title].filter(Boolean).join(' · '),
    description: `截止: ${singleLine(deadlineText(point))}\n${description}`,
  }))
}

function literal(text: string): string {
  // Escape HTML and Markdown delimiters, preserving ISO date separators.
  return singleLine(text).replace(/[!-,./:-@[-`{-~]/g, '\\$&')
}

function link(url: string): string {
  return url
    .replace(/[()<>\\]/g, (char) => `%${char.charCodeAt(0).toString(16)}`)
    .replaceAll('&', '&amp;')
}

export function favoritesMarkdown(name: string, notices: readonly NoticeItem[]): string {
  const lines = [`# ${literal(name)}`, '']
  for (const notice of notices) {
    const original = originalLink(notice)
    lines.push(`## ${literal(notice.title)}`, '', `- 来源：${literal(notice.source)}`)
    if (notice.publishDate) lines.push(`- 发布：${literal(notice.publishDate)}`)
    for (const point of deadlinePoints(notice))
      lines.push(`- 截止：${literal(deadlineText(point))}`)
    if (notice.coreAction) lines.push(`- 事项：${literal(notice.coreAction)}`)
    if (notice.aiSummary) lines.push(`- 摘要：${literal(notice.aiSummary)}`)
    if (original) lines.push(`- [原文](${link(original)})`)
    lines.push(`- [通知详情](${link(buildNoticeUrl(assertNoticeId(notice.id)))})`, '')
  }
  return lines.join('\n')
}

export function downloadFile(filename: string, content: Blob | string): void {
  if (typeof content === 'string' && !content.startsWith('data:image/png;base64,')) {
    throw new Error('图片格式无效')
  }
  const anchor = document.createElement('a')
  if (!('download' in anchor)) throw new Error('浏览器不支持下载')
  const url = typeof content === 'string' ? content : URL.createObjectURL(content)
  try {
    anchor.href = url
    anchor.download = filename
    document.body.appendChild(anchor)
    anchor.click()
  } finally {
    anchor.remove()
    if (typeof content !== 'string') window.setTimeout(() => URL.revokeObjectURL(url), 1000)
  }
}
