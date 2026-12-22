import { mount, RouterLinkStub } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useAgenda } from '../composables/useAgenda'
import { newTask, type AgendaTask } from '../utils/agenda'
import type { DeadlineItem } from '../types/notice'
import DdlNoticeBar from './DdlNoticeBar.vue'

vi.mock('../composables/useCampusPreferences', () => ({
  useCampusPreferences: () => ({ starredSources: { value: ['gradschool'] } }),
}))

const registration = 'a'.repeat(32)
const submission = 'b'.repeat(32)
function deadline(overrides: Partial<DeadlineItem> = {}): DeadlineItem {
  return {
    id: 'exam',
    title: '普通话考试',
    occurrenceId: registration,
    sourceId: 'teach',
    sessionId: 'c'.repeat(32),
    source: '教务处',
    deadlineLabel: '报名',
    contentType: 'notice',
    publishDate: '2026-12-01',
    aiSummary: '',
    targetAudience: '学生',
    deadline: '2026-12-14',
    ...overrides,
  }
}
function bar(notices: DeadlineItem[], tasks: AgendaTask[] = [], partial = false) {
  const agenda = useAgenda()
  agenda.snapshot = { ...agenda.snapshot, tasks }
  return mount(DdlNoticeBar, {
    props: { notices, now: '2026-12-14T12:00', loading: false, error: '', partial },
    global: {
      stubs: {
        RouterLink: RouterLinkStub,
        VCard: { template: '<section><slot /></section>' },
        VIcon: true,
        VBtn: { template: '<button><slot /></button>' },
        HomeTaskButton: true,
      },
    },
  })
}
const point = {
  occurrenceId: registration,
  date: '2026-12-14',
  time: '16:00',
  label: '报名',
  audience: '学生',
  evidence: '报名截止',
  verification: 'explicit' as const,
}

beforeEach(() => {
  setActivePinia(createPinia())
})
afterEach(() => {
  vi.clearAllMocks()
})

describe('首页事项', () => {
  it('只列出未来七个北京日内可核对的动作，保留原文 24:00 和同文的独立场次', async () => {
    const wrapper = bar([
      deadline({ occurrenceId: null, title: '旧数据' }),
      deadline({ deadline: '2026-12-21', title: '超出七天' }),
      deadline({ deadlineTime: '12:00', title: '刚截止' }),
      deadline({ before: true, title: '今天前' }),
      deadline({ deadlineTime: '24:00' }),
      deadline({ occurrenceId: submission, deadlineLabel: '交表', deadline: '2026-12-20' }),
    ])
    const links = wrapper.findAllComponents(RouterLinkStub)
    expect(links.map((link) => link.text())).toEqual([
      expect.stringContaining('今天 24:00截止'),
      expect.stringContaining('2026-12-20截止，具体时刻未注明'),
    ])
    expect(links[0]!.props('to')).toEqual({
      name: 'Detail',
      params: { id: 'exam' },
      query: { session: 'c'.repeat(32), action: registration },
    })
    await wrapper.setProps({ now: '2026-12-15T00:00' })
    expect(wrapper.text()).not.toContain('24:00')
    expect(wrapper.text()).toContain('交表')
  })

  it('只去掉今天要办的同一动作，保留个人改期前后日期和其他角色', () => {
    const task = {
      ...newTask(),
      title: '我的考试',
      noticeId: 'exam',
      actionId: registration,
      deadlines: [point],
      proposed: [{ ...point, date: '2026-12-18' }],
    }
    const wrapper = bar(
      [
        deadline({ deadline: '2026-12-18' }),
        deadline({ occurrenceId: submission, deadlineLabel: '交表' }),
      ],
      [task],
    )
    expect(wrapper.text()).toContain('时间有变')
    expect(wrapper.text()).toContain('2026-12-14')
    expect(wrapper.text()).toContain('2026-12-18')
    expect(wrapper.get('.ddl-notice-bar').text()).not.toContain('报名')
    expect(wrapper.get('.ddl-notice-bar').text()).toContain('交表')
  })

  it('已保留和稍后核对的变更不再置顶，仍显示当天安排和新增材料', () => {
    const task = {
      ...newTask(),
      title: '已保留',
      deadlines: [point],
      proposed: [{ ...point, date: '2026-12-18' }],
      keptDates: true,
    }
    const wrapper = bar(
      [],
      [
        task,
        {
          ...task,
          id: 'deferred',
          title: '推迟核对',
          keptDates: false,
          reviewLater: true,
          personalDate: '2026-12-14',
        },
        { ...newTask(), title: '申请奖学金', materialProposal: ['推荐信'] },
      ],
    )
    expect(wrapper.text()).not.toMatch(/已保留|时间有变/)
    expect(wrapper.text()).toContain('推迟核对')
    expect(wrapper.text()).toContain('个人截止：今天')
    expect(wrapper.text()).toContain('材料有变')
  })
  it('个人日期不依赖公开结果；隐藏和完成的任务不占位', () => {
    const task = { ...newTask(), title: '仅本机', personalDate: '2026-12-14' }
    const wrapper = bar(
      [],
      [
        task,
        { ...task, title: '已完成', completedAt: '2026-12-01' },
        { ...task, title: '已隐藏', hidden: true },
      ],
    )
    expect(wrapper.text()).toContain('仅本机')
    expect(wrapper.text()).not.toMatch(/已完成|已隐藏|近期截止/)
    expect(bar([]).text()).not.toContain('今天要办')
  })

  it('按天再按星标来源优先，可展开全部，未完整加载时不宣称今日无截止', async () => {
    const wrapper = bar([
      deadline({ title: '普通来源', deadlineTime: '13:00' }),
      deadline({
        title: '星标来源',
        sourceId: 'gradschool',
        occurrenceId: submission,
        deadlineTime: '18:00',
      }),
      deadline({
        title: '明天',
        occurrenceId: 'f'.repeat(32),
        deadline: '2026-12-15',
        sourceId: 'gradschool',
      }),
    ])
    expect(wrapper.findAll('li').map((item) => item.text())).toEqual([
      expect.stringContaining('星标来源'),
      expect.stringContaining('普通来源'),
    ])
    await wrapper.get('[aria-expanded="false"]').trigger('click')
    expect(wrapper.text()).toContain('明天')
    await wrapper.setProps({ notices: [], partial: true })
    expect(wrapper.text()).toContain('已加载的事项中没有今日截止')
    await wrapper
      .findAll('button')
      .find((item) => item.text() === '刷新截止项')!
      .trigger('click')
    expect(wrapper.emitted('retry')).toHaveLength(1)
  })
})
