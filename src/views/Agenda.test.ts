import { createPinia, disposePinia } from 'pinia'
import { flushPromises, mount } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { useAgenda } from '../composables/useAgenda'
import { newTask } from '../utils/agenda'
import Agenda from './Agenda.vue'

const current = vi.hoisted(() => ({
  id: 'notice',
  source: '教务处',
  title: '课程报告',
  categories: ['course_info'] as const,
  analysisStatus: 'completed' as const,
  deadline: '2027-01-04',
  publishDate: '2026-12-31',
  contentType: null,
  aiSummary: '',
  targetAudience: '',
  coreAction: '',
  originUrl: '',
  cleanContent: '',
  attachments: [],
}))
vi.mock('../utils/request', () => ({
  default: { get: async () => ({ data: { items: [], nextCursor: 0, hasMore: false } }) },
  fetchNotices: async () => ({ items: [], invalidItemCount: 0 }),
  fetchNoticesByIds: async () => ({ items: [current], missing: [] }),
}))
const slot = { template: '<div><slot /></div>' }
const field = {
  props: ['modelValue', 'label'],
  emits: ['update:modelValue'],
  template:
    '<input :aria-label="label" :value="modelValue" @input="$emit(\'update:modelValue\',$event.target.value)" />',
}
const stubs = {
  VAppBar: slot,
  VAppBarTitle: slot,
  VSpacer: true,
  VIcon: true,
  VContainer: slot,
  VChip: slot,
  VCard: { props: ['tag'], template: '<component :is="tag || \'div\'"><slot /></component>' },
  VCardTitle: slot,
  VCardText: slot,
  VCardActions: slot,
  VDialog: slot,
  VAlert: slot,
  VBtn: { template: '<button><slot /></button>' },
  RouterLink: slot,
  VTextField: field,
  VTextarea: field,
  VSelect: field,
  VCheckbox: {
    props: ['label', 'modelValue'],
    emits: ['update:modelValue'],
    template:
      '<input type="checkbox" :aria-label="label" :checked="modelValue" @change="$emit(\'update:modelValue\',$event.target.checked)" />',
  },
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllEnvs()
})
describe('Agenda editing and filtering', () => {
  it('keeps old dates until confirmation, then retains manual fields and checklist state through archive and restore', async () => {
    vi.stubEnv('VITE_API_BASE_URL', '/api')
    vi.stubEnv('VITE_USE_MOCK', 'false')
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date(2026, 11, 31, 10))
    const pinia = createPinia()
    const agenda = useAgenda(pinia)
    const task = newTask({
      ...current,
      categories: ['course_info'],
      deadline: '2026-12-31',
      analysisDetails: { materials: ['报告书'] },
    })
    agenda.save(task, agenda.scope)
    const wrapper = mount(Agenda, { global: { plugins: [pinia], stubs } })
    async function click(text: string) {
      const button = wrapper.findAll('button').find((b) => b.text().startsWith(text))
      if (!button) throw new Error(`找不到按钮：${text}`)
      await button.trigger('click')
    }
    try {
      await flushPromises()
      expect(wrapper.text()).toContain('数据不完整')
      expect(wrapper.text()).toContain('原日期：通知截止 2026-12-31')
      expect(wrapper.text()).toContain('新日期：通知截止 2027-01-04')
      await click('重新安排')
      await click('采用新日期')
      await click('取消')
      expect(agenda.snapshot.tasks[0].deadlines[0].date).toBe('2026-12-31')
      await click('重新安排')
      await click('采用新日期')
      await wrapper.get('[aria-label="个人备注"]').setValue('打印两份')
      await wrapper.get('[aria-label="个人截止（可选）"]').setValue('2027-01-01')
      await wrapper.get('[aria-label="重要"]').setValue(true)
      await wrapper.get('form').trigger('submit')
      await click('明天')
      await click('只看重要')
      await wrapper.get('[aria-label="类型"]').setValue('活动')
      expect(wrapper.find('article').exists()).toBe(false)
      await wrapper.get('[aria-label="类型"]').setValue('学业')
      expect(wrapper.get('article').text()).toContain('打印两份')
      await wrapper.get('article [aria-label="报告书"]').setValue(true)
      await click('完成归档')
      expect(wrapper.find('article').exists()).toBe(false)
      await click('已完成')
      await click('恢复待办')
      agenda.reload()
      expect(agenda.snapshot.tasks[0]).toMatchObject({
        completedAt: null,
        personalDate: '2027-01-01',
        deadlines: [{ date: '2027-01-04' }],
        proposed: null,
        materials: [{ checked: true }],
        notes: '打印两份',
      })
    } finally {
      wrapper.unmount()
      disposePinia(pinia)
    }
  })
})
