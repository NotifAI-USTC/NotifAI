import { mount } from '@vue/test-utils'
import { defineComponent, h, type PropType } from 'vue'
import { describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'
import NoticeCard from './NoticeCard.vue'

vi.mock('../stores/userSettings', () => ({
  useUserSettingsStore: () => ({
    isPinned: () => false,
    isStarred: () => false,
    customTags: {},
  }),
}))

const notice: NoticeItem = {
  id: 'notice-1',
  title: '测试通知',
  source: '教务处',
  contentType: null,
  categories: ['other'],
  publishDate: '2026-08-01',
  aiSummary: '',
  deadline: null,
  targetAudience: '',
  coreAction: '',
  originUrl: 'https://www.ustc.edu.cn/notice/1',
  cleanContent: '',
  attachments: [],
}

const slot = { template: '<div><slot /></div>' }
const CardHost = defineComponent({
  props: {
    notice: { type: Object as PropType<NoticeItem>, required: true },
    now: { type: String, default: undefined },
  },
  setup: (props) => () => h(NoticeCard, props),
})
const stubs = {
  VCard: slot,
  VCardText: slot,
  VCardActions: slot,
  VChip: slot,
  RouterLink: slot,
  VBtn: { template: '<button><slot /></button>' },
  VIcon: true,
  VTooltip: true,
  VDivider: true,
  VSpacer: true,
  HomeTaskButton: true,
}

describe('NoticeCard content type', () => {
  it('exposes actionable dates, trusted originals and source stars separately from favorites', async () => {
    const wrapper = mount(CardHost, {
      props: {
        now: '2026-12-14T12:00',
        notice: {
          ...notice,
          sourceId: 'teach',
          revision: 2,
          coreAction: '提交表格',
          targetAudience: '研究生',
          deadlineOccurrences: [
            {
              occurrenceId: 'a'.repeat(32),
              date: '2026-12-14',
              time: '24:00',
              label: '报名',
              audience: '研究生',
            },
          ],
        },
      },
      global: { stubs },
    })
    expect(wrapper.text()).toContain('已更新')
    expect(wrapper.text()).toContain('研究生 · 提交表格')
    expect(wrapper.text()).toContain('今天 24:00截止')
    await wrapper.get('[aria-label="星标来源：教务处"]').trigger('click')
    const card = wrapper.getComponent({ name: 'NoticeCard' })
    expect(card.emitted('sourceStar')).toEqual([['teach']])
    expect(card.emitted('star')).toBeUndefined()
    expect(wrapper.find('[aria-label^="看原文"]').exists()).toBe(false)
    await wrapper.setProps({ now: undefined })
    expect(wrapper.get('[aria-label^="看原文"]').attributes('href')).toBe(notice.originUrl)
    await wrapper.setProps({
      notice: { ...notice, originUrl: 'https://example.org/', deadline: '2027-09-10' },
    })
    expect(wrapper.find('[aria-label^="看原文"]').exists()).toBe(false)
    expect(wrapper.text()).toContain('时间待核对')
    expect(wrapper.text()).not.toContain('2027-09-10')
    wrapper.unmount()
  })
  it('先显示下一项未截止动作，展开后按日期展示全部阶段', async () => {
    const wrapper = mount(CardHost, {
      props: {
        now: '2026-12-14T12:00',
        notice: {
          ...notice,
          deadlineOccurrences: [
            {
              occurrenceId: 'a'.repeat(32),
              date: '2026-12-14',
              time: '10:00',
              label: '网上报名',
              audience: null,
            },
            {
              occurrenceId: 'b'.repeat(32),
              date: '2026-12-15',
              time: null,
              before: true,
              label: '提交原件',
              audience: null,
            },
            {
              occurrenceId: 'c'.repeat(32),
              date: '2026-12-18',
              time: '16:00',
              label: '结果确认',
              audience: null,
            },
          ],
        },
      },
      global: { stubs },
    })
    expect(wrapper.get('.notice-action').text()).toContain('提交原件')
    expect(wrapper.text()).not.toContain('网上报名')
    await wrapper.get('[aria-expanded="false"]').trigger('click')
    expect(wrapper.findAll('.notice-action').map((row) => row.text())).toEqual([
      expect.stringMatching(/网上报名.*已截止/),
      expect.stringMatching(/提交原件.*2026-12-15前/),
      expect.stringMatching(/结果确认.*16:00/),
    ])
    await wrapper.get('[aria-expanded="true"]').trigger('click')
    await wrapper.setProps({ now: '2026-12-15T00:00' })
    expect(wrapper.get('.notice-action').text()).toContain('结果确认')
    wrapper.unmount()
  })
  it('distinguishes unknown from other and keeps the independent category label', async () => {
    const wrapper = mount(CardHost, {
      props: { notice },
      global: { stubs },
    })
    expect(wrapper.find('[aria-label^="内容类型："]').exists()).toBe(false)
    expect(wrapper.text()).toContain('其他通知')
    await wrapper.setProps({ notice: { ...notice, contentType: 'other' } })
    expect(wrapper.find('[aria-label="内容类型：其他"]').text()).toBe('其他')
    expect(wrapper.text()).toContain('其他通知')
    wrapper.unmount()
  })
})
