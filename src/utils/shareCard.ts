import QRCode from 'qrcode'
import type { NoticeItem } from '../types/notice'
import { buildNoticeUrl } from './appUrl'
import { deadlinePoints, deadlineText } from './deadlines'
import { singleLine } from './noticeExport'
import { assertNoticeId } from './validation'

/** Only system fonts and a local QR bitmap; no remote images, HTML, or tracking. */
export async function createShareCard(notice: NoticeItem): Promise<string> {
  const qr = await QRCode.toCanvas(buildNoticeUrl(assertNoticeId(notice.id)), {
    width: 244,
    margin: 4,
    errorCorrectionLevel: 'M',
  })
  const canvas = document.createElement('canvas')
  canvas.width = 1080
  const deadlines = deadlinePoints(notice)
  const extra = Math.max(0, deadlines.length - 1) * 64
  canvas.height = 1080 + extra
  const ctx = canvas.getContext('2d')
  if (!ctx) throw new Error('无法生成图片')
  const ink = '#142346'
  const blue = '#3454d1'
  ctx.fillStyle = '#f5f7ff'
  ctx.fillRect(0, 0, canvas.width, canvas.height)
  ctx.fillStyle = blue
  ctx.fillRect(0, 0, 1080, 20)
  ctx.font = 'bold 40px sans-serif'
  ctx.fillText('NotifAI   /   校园通知', 72, 112)

  const paragraph = (text: string, y: number, height: number, rows: number) => {
    const chars = Array.from(singleLine(text, 200))
    let cursor = 0
    for (let row = 0; row < rows && cursor < chars.length; row++) {
      let line = ''
      while (cursor < chars.length && ctx.measureText(line + chars[cursor]).width <= 884) {
        line += chars[cursor++]
      }
      if (row === rows - 1 && cursor < chars.length) line += '…'
      ctx.fillText(line, 72, y + row * height, 936)
    }
  }

  ctx.fillStyle = ink
  ctx.font = 'bold 64px sans-serif'
  paragraph(notice.title, 240, 86, 3)
  ctx.font = '38px sans-serif'
  paragraph(notice.coreAction || notice.aiSummary, 510, 56, 3)
  ctx.fillStyle = blue
  ctx.font = 'bold 46px sans-serif'
  if (!deadlines.length) ctx.fillText('请以原文为准', 72, 736, 936)
  deadlines.forEach((point, index) => {
    ctx.fillText(`截止  ${singleLine(deadlineText(point))}`, 72, 736 + index * 64, 936)
  })
  ctx.fillStyle = ink
  ctx.font = '34px sans-serif'
  ctx.fillText(singleLine(notice.source, 18), 72, 882 + extra, 650)
  ctx.font = '30px sans-serif'
  ctx.fillText(`${notice.publishDate ?? ''}   扫码查看最新通知与原文`, 72, 962 + extra, 650)
  ctx.drawImage(qr, 764, 780 + extra)
  return canvas.toDataURL('image/png')
}
