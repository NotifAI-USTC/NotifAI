import { flushPromises, shallowMount } from '@vue/test-utils'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'

const mocks = vi.hoisted(() => ({
  shareNotice: vi.fn(),
  copyNoticeLink: vi.fn(),
  copyNoticeContent: vi.fn(),
  copyText: vi.fn(),
  qrToDataURL: vi.fn(),
  createCard: vi.fn(),
}))

vi.mock('../utils/share', () => ({
  shareNotice: mocks.shareNotice,
  copyNoticeLink: mocks.copyNoticeLink,
  copyNoticeContent: mocks.copyNoticeContent,
  copyText: mocks.copyText,
  generateShareText: () => 'share text',
  generateGroupText: () => '群聊短文本',
  generateMobileText: () => 'App 深链',
  isShareSupported: () => true,
}))

vi.mock('../utils/shareCard', () => ({ createShareCard: mocks.createCard }))

vi.mock('qrcode', () => ({
  default: { toDataURL: mocks.qrToDataURL },
}))

vi.mock('../utils/appUrl', () => ({
  buildNoticeUrl: (id: string) => `https://notifai.example/#/detail/${id}`,
}))

import ShareDialog from './ShareDialog.vue'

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

function mountDialog() {
  return shallowMount(ShareDialog, {
    props: { notice },
    global: {
      stubs: {
        VDialog: { template: '<div><slot /></div>' },
        VListItem: { template: '<button><slot /></button>' },
        VBtn: { template: '<button><slot /></button>' },
        VIcon: true,
        VDivider: true,
        VCard: { template: '<div><slot /></div>' },
        VCardTitle: { template: '<div><slot /></div>' },
        VCardText: { template: '<div><slot /></div>' },
        VList: { template: '<div><slot /></div>' },
        VSnackbar: { template: '<div><slot /></div>' },
      },
    },
  })
}

describe('ShareDialog', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    vi.clearAllMocks()
  })

  afterEach(() => {
    vi.restoreAllMocks()
    vi.useRealTimers()
  })

  it('prevents concurrent native share attempts and reports a real failure', async () => {
    let resolveShare!: (result: 'failed') => void
    mocks.shareNotice.mockReturnValue(
      new Promise((resolve) => {
        resolveShare = resolve
      }),
    )
    const wrapper = mountDialog()
    const nativeShare = wrapper.find('[title="系统分享"]')

    await nativeShare.trigger('click')
    await nativeShare.trigger('click')
    expect(mocks.shareNotice).toHaveBeenCalledOnce()

    resolveShare('failed')
    await flushPromises()
    expect(wrapper.text()).toContain('系统分享失败，请改用复制链接')
  })

  it('cancels an earlier auto-close when a later copy action fails', async () => {
    mocks.copyNoticeLink.mockResolvedValue(true)
    mocks.copyNoticeContent.mockResolvedValue(false)
    const wrapper = mountDialog()

    await wrapper.find('[title="复制链接"]').trigger('click')
    await flushPromises()
    await wrapper.find('[title="复制内容"]').trigger('click')
    await flushPromises()
    await vi.advanceTimersByTimeAsync(1500)

    expect(wrapper.emitted('close')).toBeUndefined()
    expect(wrapper.text()).toContain('复制失败')
  })

  it('generates a QR code for the notice URL and reveals it', async () => {
    mocks.qrToDataURL.mockResolvedValue('data:image/png;base64,FAKE')
    const wrapper = mountDialog()

    await wrapper.find('[title="二维码分享"]').trigger('click')
    await flushPromises()

    expect(mocks.qrToDataURL).toHaveBeenCalledWith(
      'https://notifai.example/#/detail/notice-1',
      expect.objectContaining({ width: 320 }),
    )
    const img = wrapper.find('.qr-image')
    expect(img.exists()).toBe(true)
    expect(img.attributes('src')).toBe('data:image/png;base64,FAKE')
    expect(wrapper.text()).toContain('https://notifai.example/#/detail/notice-1')
  })

  it('keeps an unsuccessful download open and never auto-closes while another action is pending', async () => {
    mocks.copyNoticeLink.mockResolvedValue(true)
    mocks.createCard.mockImplementationOnce(async () => {
      vi.advanceTimersByTime(2000)
      throw new Error('canvas unavailable')
    })
    const wrapper = mountDialog()
    await wrapper.get('[title="复制链接"]').trigger('click')
    await flushPromises()
    await wrapper.get('[title="下载分享卡片"]').trigger('click')
    await flushPromises()
    expect(wrapper.emitted('close')).toBeUndefined()
    expect(wrapper.get('[role="status"]').text()).toContain('下载失败')
  })

  it('downloads just the generated PNG and offers a trusted original link', async () => {
    mocks.createCard.mockResolvedValue('data:image/png;base64,FAKE')
    const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (
      this: HTMLAnchorElement,
    ) {
      expect(this.download).toBe('notifai-card-notice-1.png')
      expect(this.href).toBe('data:image/png;base64,FAKE')
    })
    const wrapper = mountDialog()
    await wrapper.get('[title="下载分享卡片"]').trigger('click')
    await flushPromises()
    expect(click).toHaveBeenCalledOnce()
    expect(wrapper.text()).toContain('已请求下载')
    expect(wrapper.find('[title="复制原文链接"]').exists()).toBe(true)
    await wrapper.setProps({ notice: { ...notice, originUrl: 'data:text/html,test' } })
    expect(wrapper.find('[title="复制原文链接"]').exists()).toBe(false)
  })

  it('downloads the two same-day deadlines shown in the preview rather than publication', async () => {
    const point = {
      occurrenceId: 'a'.repeat(32),
      label: '初审',
      date: '2026-08-05',
      time: '09:00',
      audience: null,
    }
    const wrapper = mountDialog()
    await wrapper.setProps({
      notice: {
        ...notice,
        deadlineOccurrences: [
          { ...point, occurrenceId: 'b'.repeat(32), label: '复审', time: '17:00' },
          point,
        ],
      },
    })
    const blobs: Blob[] = []
    vi.spyOn(URL, 'createObjectURL').mockImplementation((value) => {
      blobs.push(value as Blob)
      return 'blob:https://localhost/download'
    })
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
    expect(wrapper.text()).toContain('初审 2026-08-05 09:00')
    expect(wrapper.text()).toContain('复审 2026-08-05 17:00')
    await wrapper.get('[title="下载日历事项"]').trigger('click')
    await flushPromises()
    const text = await blobs[0].text()
    expect(text.match(/^DTSTART.+$/gm)).toEqual([
      'DTSTART:20260805T010000Z',
      'DTSTART:20260805T090000Z',
    ])
  })
  it('reports a QR generation failure', async () => {
    mocks.qrToDataURL.mockRejectedValue(new Error('boom'))
    const wrapper = mountDialog()

    await wrapper.find('[title="二维码分享"]').trigger('click')
    await flushPromises()

    expect(wrapper.text()).toContain('二维码生成失败')
  })
})
