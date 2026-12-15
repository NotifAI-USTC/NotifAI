import { afterEach, describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'
import MarkdownIt from 'markdown-it'
import {
  copyNoticeContent,
  copyText,
  generateShareText,
  generateMobileText,
  generateGroupText,
  shareNotice,
} from './share'
import { favoritesMarkdown, noticeEvents } from './noticeExport'
import { buildMonthIcs } from './ics'

const notice: NoticeItem = {
  id: 'notice-1',
  title: '通知',
  source: '教务处',
  contentType: null,
  categories: [],

  publishDate: '2026-08-01',
  aiSummary: '摘要',
  deadline: null,
  targetAudience: '',
  coreAction: '',
  originUrl: 'https://www.ustc.edu.cn/notices/1',
  cleanContent: '',
  attachments: [],
}

describe('public notice formats', () => {
  const event = {
    ...notice,
    deadline: '2026-09-10',
    deadlineOccurrences: [
      {
        occurrenceId: 'a'.repeat(32),
        label: '报名',
        date: '2026-09-10',
        time: null,
        audience: null,
      },
    ],
    coreAction: '报名',
    cleanContent: '不导出正文',
    analysisDetails: { private: '隐私数据' },
    note: '私密备注',
  }

  it('keeps the source, action, deadline, original and evergreen website without dumping private data', () => {
    for (const output of [generateGroupText(event), generateShareText(event)]) {
      for (const value of [
        event.source,
        event.title,
        event.coreAction,
        event.deadline,
        event.originUrl,
        '#/detail/notice-1',
      ]) {
        expect(output).toContain(value)
      }
      expect(output).not.toMatch(/私密备注|不导出正文|隐私数据/)
    }
    const compact = generateGroupText({ ...event, coreAction: '短'.repeat(9000) })
    expect(compact.length).toBeLessThan(300)
    expect(compact).toContain(event.originUrl)
    expect(generateMobileText(event)).toContain('#/detail/notice-1')
    expect(generateMobileText(event)).toContain('notifai://detail/notice-1')
    expect(() => generateMobileText({ ...event, id: 'abc/../x' })).toThrow()
  })

  it('prevents active Markdown, images, raw HTML and untrusted source links', () => {
    const unsafe = {
      ...event,
      title: '<script>alert(1)</script>\n![a](https://evil.test)',
      aiSummary: '[open](javascript:alert(1))',
      originUrl: 'https://evil.test/notice',
    }
    const md = favoritesMarkdown('<iframe>', [unsafe, event])
    const html = new MarkdownIt({ html: true }).render(md)
    expect(html).not.toMatch(/<script|<iframe|<img|href="javascript:|私密备注|不导出正文|隐私数据/)
    expect(html).toContain(`href="${event.originUrl}"`)
    expect(generateShareText({ ...event, originUrl: 'javascript:alert(1)' })).not.toContain(
      'javascript:',
    )
    expect(
      generateGroupText({ ...event, originUrl: 'https://u:p@www.ustc.edu.cn/' }),
    ).not.toContain('u:p')
  })

  it('uses calendar-compatible UIDs, preferring a valid deadline, then publication, never today', () => {
    const entry = noticeEvents({ ...event, title: '公告\r\nEND:VEVENT' })[0]!
    const ics = buildMonthIcs([entry, entry]).replaceAll('\r\n ', '')
    expect(ics).toContain(`UID:notice-1-deadline-${'a'.repeat(32)}@notifai`)
    expect(ics).toContain('DTSTART;VALUE=DATE:20260910')
    expect(ics).toContain(event.originUrl)
    expect(ics.match(/\r\nEND:VEVENT/g)).toHaveLength(1)
    expect(ics).not.toMatch(/私密备注|不导出正文|隐私数据/)
    expect(noticeEvents(notice)[0]?.start).toBe(notice.publishDate)
    expect(noticeEvents({ ...notice, deadline: '2026-02-30', publishDate: null })).toEqual([])
  })
})

describe('copyText', () => {
  afterEach(() => {
    Reflect.deleteProperty(navigator, 'clipboard')
    Reflect.deleteProperty(document, 'execCommand')
  })

  it('reports failure when both clipboard paths fail', async () => {
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText: vi.fn().mockRejectedValue(new DOMException('denied')) },
    })
    Object.defineProperty(document, 'execCommand', {
      configurable: true,
      value: vi.fn(() => false),
    })

    await expect(copyText('notice')).resolves.toBe(false)
  })

  it('uses the checked fallback when the Clipboard API is unavailable', async () => {
    Object.defineProperty(navigator, 'clipboard', { configurable: true, value: undefined })
    const execCommand = vi.fn(() => true)
    Object.defineProperty(document, 'execCommand', {
      configurable: true,
      value: execCommand,
    })

    await expect(copyText('notice')).resolves.toBe(true)
    expect(execCommand).toHaveBeenCalledWith('copy')
    expect(document.querySelector('textarea')).toBeNull()
  })

  it('prints an unknown publication date instead of null when copying', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText },
    })

    await expect(copyNoticeContent({ ...notice, publishDate: null })).resolves.toBe(true)
    expect(writeText).toHaveBeenCalledWith(expect.stringContaining('发布时间: 未知'))
    expect(writeText).not.toHaveBeenCalledWith(expect.stringContaining('null'))
  })
})

describe('shareNotice', () => {
  afterEach(() => {
    Reflect.deleteProperty(navigator, 'share')
  })

  it('distinguishes success, user cancellation, and failure', async () => {
    const share = vi.fn().mockResolvedValueOnce(undefined)
    Object.defineProperty(navigator, 'share', { configurable: true, value: share })
    await expect(shareNotice(notice)).resolves.toBe('shared')
    expect(share).toHaveBeenCalledWith(
      expect.objectContaining({
        text: expect.stringContaining(notice.originUrl),
        url: expect.stringContaining('#/detail/notice-1'),
      }),
    )

    share.mockRejectedValueOnce(new DOMException('canceled', 'AbortError'))
    await expect(shareNotice(notice)).resolves.toBe('canceled')

    vi.spyOn(console, 'error').mockImplementation(() => undefined)
    share.mockRejectedValueOnce(new Error('share failed'))
    await expect(shareNotice(notice)).resolves.toBe('failed')
  })

  it('reports unsupported when the Web Share API is absent', async () => {
    await expect(shareNotice(notice)).resolves.toBe('unsupported')
  })
})
