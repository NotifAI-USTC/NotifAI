import { createPinia, disposePinia } from 'pinia'
import { flushPromises, mount } from '@vue/test-utils'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { ref } from 'vue'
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
const route = vi.hoisted(() => ({ query: {} as { task?: string } }))
vi.mock('vue-router', () => ({ useRoute: () => route }))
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
  VDivider: true,
  VExpandTransition: slot,
  VSlideGroup: slot,
  VSlideGroupItem: slot,
  VExpansionPanels: slot,
  VExpansionPanel: { ...slot, provide: () => ({ expanded: ref(false) }) },
  VExpansionPanelTitle: {
    inject: ['expanded'],
    template: '<button :aria-expanded="expanded" @click="expanded = !expanded"><slot /></button>',
  },
  VExpansionPanelText: { inject: ['expanded'], template: '<div v-if="expanded"><slot /></div>' },
  VListItem: { props: ['tag'], template: '<component :is="tag || \'a\'"><slot /></component>' },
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
  delete route.query.task
  vi.useRealTimers()
  vi.unstubAllEnvs()
})
describe('Agenda editing and filtering', () => {
  it('defers review separately from reminders and reopens it for a different change', async () => {
    const pinia = createPinia()
    const agenda = useAgenda(pinia)
    const task = newTask({ ...current, categories: [], deadline: '2026-12-31' })
    agenda.save({ ...task, remindAt: '2027-01-01T11:00', notes: '保留' }, agenda.scope)
    const wrapper = mount(Agenda, { global: { plugins: [pinia], stubs } })
    try {
      await flushPromises()
      await wrapper
        .findAll('button')
        .find((b) => b.text() === '稍后核对')!
        .trigger('click')
      agenda.reload()
      await flushPromises()
      expect(wrapper.find('[aria-label="重新安排：课程报告"]').exists()).toBe(false)
      expect(agenda.snapshot.tasks[0]).toMatchObject({
        reviewLater: true,
        snoozedUntil: '',
        remindAt: '2027-01-01T11:00',
      })
      await wrapper
        .findAll('button')
        .find((b) => b.text().startsWith('稍后核对'))!
        .trigger('click')
      await wrapper
        .findAll('button')
        .find((b) => b.text() === '保留原安排')!
        .trigger('click')
      await wrapper
        .findAll('button')
        .find((b) => b.text() === '刷新')!
        .trigger('click')
      await flushPromises()
      expect(wrapper.find('.changes').exists()).toBe(false)
      expect(agenda.snapshot.tasks[0].deadlines[0].date).toBe('2026-12-31')
      current.deadline = '2027-01-06'
      await wrapper
        .findAll('button')
        .find((b) => b.text() === '刷新')!
        .trigger('click')
      await flushPromises()
      expect(wrapper.get('.changes').text()).toContain('2027-01-06')
      await wrapper
        .findAll('button')
        .find((b) => b.text() === '采用新安排')!
        .trigger('click')
      expect(agenda.snapshot.tasks[0]).toMatchObject({
        proposed: null,
        deadlines: [{ date: '2027-01-06' }],
        notes: '保留',
      })
    } finally {
      current.deadline = '2027-01-04'
      wrapper.unmount()
      disposePinia(pinia)
    }
  })
  it('opens the requested archived task and keeps export and foreground guidance available to guests', async () => {
    const pinia = createPinia()
    const agenda = useAgenda(pinia)
    const saved = {
      ...newTask(),
      title: '选课',
      completedAt: new Date().toISOString(),
      personalDate: '2027-01-01',
      notes: '保留草稿',
    }
    agenda.save(saved, agenda.scope)
    route.query.task = saved.id
    const wrapper = mount(Agenda, { global: { plugins: [pinia], stubs } })
    try {
      await flushPromises()
      expect(wrapper.get('form').text()).toContain('导出 ICS')
      expect(wrapper.get('form').text()).toContain('没有通知权限时仍有页内提示')
      expect(wrapper.get('[aria-label="个人备注"]').element).toHaveProperty('value', saved.notes)
      expect(wrapper.get('[aria-label="时间和状态"] [aria-pressed="true"]').text()).toContain(
        '已完成',
      )
    } finally {
      wrapper.unmount()
      disposePinia(pinia)
    }
  })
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
      expect(wrapper.text()).toContain('只汇总了已加载的内容')
      expect(wrapper.text()).toContain('原日期：通知截止 2026-12-31')
      expect(wrapper.text()).toContain('新日期：通知截止 2027-01-04')
      await click('已关注')
      expect(wrapper.text()).toContain('已加载内容中暂无记录')
      expect(wrapper.text()).toContain('旧版日期，待核对')
      await click('重新安排')
      await click('采用新日期')
      await click('取消')
      expect(wrapper.find('[aria-label="重新安排：课程报告"]').exists()).toBe(true)
      expect(agenda.snapshot.tasks[0].deadlines[0].date).toBe('2026-12-31')
      await click('重新安排')
      await click('采用新日期')
      await wrapper.get('[aria-label="个人备注"]').setValue('打印两份')
      await wrapper.get('[aria-label="个人截止（可选）"]').setValue('2027-01-01')
      await wrapper.get('[aria-label="重要"]').setValue(true)
      await wrapper.get('form').trigger('submit')
      expect(wrapper.find('[aria-label="重新安排：课程报告"]').exists()).toBe(false)
      await click('明天')
      await click('筛选')
      await click('只看重要')
      await wrapper.get('[aria-label="类型"]').setValue('活动')
      expect(wrapper.find('article').exists()).toBe(false)
      await click('清除筛选')
      expect(wrapper.get('[aria-label="时间和状态"] [aria-pressed="true"]').text()).toContain(
        '明天',
      )
      expect(wrapper.get('article').text()).toContain('课程报告')
      await click('只看重要')
      await wrapper.get('[aria-label="类型"]').setValue('学业')
      expect(wrapper.get('article').text()).toContain('打印两份')
      expect(wrapper.find('article [aria-label="报告书"]').exists()).toBe(false)
      await click('材料清单')
      expect(wrapper.get('article [aria-expanded="true"]').text()).toContain('0/1')
      await wrapper.get('article [aria-label="报告书"]').setValue(true)
      expect(wrapper.get('article').text()).toContain('1/1')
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
