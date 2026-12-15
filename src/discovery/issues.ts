import { assertNoticeId, normalizeTrustedNoticeUrl } from '../utils/validation'
import { check, filterText, integer, record, request, text } from './boundary'

export type IssueKind = 'invalid' | 'incorrect' | 'duplicate' | 'link'
export interface Receipt {
  token: string
  id: string
}

export function newToken() {
  return Array.from(crypto.getRandomValues(new Uint8Array(32)), (n) =>
    n.toString(16).padStart(2, '0'),
  ).join('')
}

export function publicLink(value: string) {
  if (/^https:\/\/mp\.weixin\.qq\.com\/s\/[\w-]{10,80}$/.test(value)) return true
  if (!/^https:\/\/[a-zA-Z0-9.-]+\/[^\s<>"?@#\\]+$/.test(value)) return false
  const href = normalizeTrustedNoticeUrl(value)
  if (!href) return false
  try {
    const path = decodeURIComponent(new URL(href).pathname)
    return !!path.replaceAll('/', '') && !/\p{Cc}|[?#\\]|calendar-feeds\/private\//iu.test(path)
  } catch {
    return false
  }
}

export function receipt(value: unknown): Receipt {
  const { id, token } = record(value)
  check(typeof id === 'string' && /^[a-f0-9]{32}$/.test(id))
  check(typeof token === 'string' && /^[a-f0-9]{64}$/.test(token))
  return { id, token }
}

export async function submitIssue(
  input: { kind: IssueKind; note: string; url: string; noticeId?: string; version?: number },
  token: string,
  signal: AbortSignal,
): Promise<Receipt> {
  const { kind } = input
  const note = filterText(input.note, 300)
  check(!note.includes('://'), '说明中请勿填写链接。')
  let target
  if (kind === 'link') {
    const url = text(input.url, 2048)
    check(publicLink(url), '请使用学校官网或公众号的公开原文链接，不要携带查询参数。')
    target = { url }
  } else {
    target = {
      noticeId: assertNoticeId(input.noticeId),
      version: input.version === undefined ? undefined : integer(input.version, 1),
    }
  }
  const row = record(
    await request('/sources/issues', signal, {
      status: 201,
      data: { kind, ...target, note, token },
    }),
  )
  check(row.state === 'pending', '这份反馈已处理，请刷新后查看。')
  return receipt({ id: row.id, token })
}

export async function withdrawIssue(item: Receipt, signal: AbortSignal) {
  const row = record(
    await request('/sources/issues/withdraw', signal, {
      method: 'POST',
      data: { token: item.token },
    }),
  )
  check(row.state === 'withdrawn' && row.id === item.id)
}
