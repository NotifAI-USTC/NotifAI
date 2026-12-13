/**
 * 分享功能工具
 */

import type { NoticeItem } from '../types/notice'
import { buildNoticeUrl } from './appUrl'
import { originalLink, singleLine } from './noticeExport'
import { deadlinePoints, deadlineText } from './deadlines'
import { assertNoticeId } from './validation'

function noticeUrl(id: string): string {
  return buildNoticeUrl(assertNoticeId(id))
}

function fallbackCopy(text: string): boolean {
  const textarea = document.createElement('textarea')
  textarea.value = text
  textarea.setAttribute('readonly', '')
  textarea.style.position = 'fixed'
  textarea.style.opacity = '0'
  const active = document.activeElement
  try {
    // Keep the legacy fallback inside the active dialog's focus trap.
    const parent = active?.closest('[role="dialog"]') ?? document.body
    parent.appendChild(textarea)
    textarea.select()
    return document.execCommand('copy')
  } catch {
    return false
  } finally {
    textarea.remove()
    if (active instanceof HTMLElement) active.focus({ preventScroll: true })
  }
}

export async function copyText(text: string): Promise<boolean> {
  try {
    if (!navigator.clipboard?.writeText) {
      return fallbackCopy(text)
    }
    await navigator.clipboard.writeText(text)
    return true
  } catch {
    return fallbackCopy(text)
  }
}

// 检查是否支持 Web Share API
export function isShareSupported(): boolean {
  return typeof navigator.share === 'function'
}

export type ShareResult = 'shared' | 'canceled' | 'failed' | 'unsupported'

// 原生分享
export async function shareNotice(notice: NoticeItem): Promise<ShareResult> {
  if (!isShareSupported()) {
    return 'unsupported'
  }

  try {
    await navigator.share({
      title: singleLine(notice.title),
      text: groupMessage(notice),
      url: noticeUrl(notice.id),
    })
    return 'shared'
  } catch (error) {
    if (
      typeof error === 'object' &&
      error !== null &&
      'name' in error &&
      error.name === 'AbortError'
    ) {
      return 'canceled'
    }
    return 'failed'
  }
}

// 复制链接
export async function copyNoticeLink(notice: NoticeItem): Promise<boolean> {
  return copyText(noticeUrl(notice.id))
}

// 复制通知内容
export async function copyNoticeContent(notice: NoticeItem): Promise<boolean> {
  const original = originalLink(notice)
  return copyText(
    [
      singleLine(notice.title),
      singleLine(notice.aiSummary),
      ...deadlinePoints(notice).map((point) => `截止: ${singleLine(deadlineText(point))}`),
      `来源: ${singleLine(notice.source)}`,
      `发布时间: ${notice.publishDate ?? '未知'}`,
      original && `原文: ${original}`,
    ]
      .filter(Boolean)
      .join('\n'),
  )
}

function groupMessage(notice: NoticeItem): string {
  const original = originalLink(notice)
  return [
    `【${singleLine(notice.source, 24)}】${singleLine(notice.title, 56)}`,
    ...deadlinePoints(notice).map((point) => `截止：${singleLine(deadlineText(point))}`),
    singleLine(notice.coreAction.trim() || notice.aiSummary, 72),
    original && `原文：${original}`,
  ]
    .filter(Boolean)
    .join('\n')
}

export function generateGroupText(notice: NoticeItem): string {
  return `${groupMessage(notice)}\n详情：${noticeUrl(notice.id)}`
}

export function generateShareText(notice: NoticeItem): string {
  const original = originalLink(notice)
  return [
    `【通知】${singleLine(notice.title)}`,
    ...deadlinePoints(notice).map((point) => `【截止】${singleLine(deadlineText(point))}`),
    notice.coreAction && `【事项】${singleLine(notice.coreAction)}`,
    notice.aiSummary && `【摘要】${singleLine(notice.aiSummary)}`,
    `【来源】${singleLine(notice.source)}`,
    original && `【原文】${original}`,
    `【链接】${noticeUrl(notice.id)}`,
  ]
    .filter(Boolean)
    .join('\n')
}

export function generateMobileText(notice: NoticeItem): string {
  return `App：notifai://detail/${assertNoticeId(notice.id)}\n网页：${noticeUrl(notice.id)}`
}
