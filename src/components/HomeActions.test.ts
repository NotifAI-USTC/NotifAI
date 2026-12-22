/// <reference lib="es2024.promise" />
import { flushPromises, shallowMount } from '@vue/test-utils'
import { createPinia, setActivePinia } from 'pinia'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { useAgenda } from '../composables/useAgenda'
import { useSnackbar } from '../composables/useSnackbar'
import type { DeadlineItem } from '../types/notice'
import type * as Schedule from '../schedule/api'
import HomeActivityPreview from './HomeActivityPreview.vue'
import HomeTaskButton from './HomeTaskButton.vue'

const mocks = vi.hoisted(() => ({ fetchFeed: vi.fn(), fetchSchedule: vi.fn(), push: vi.fn() }))
vi.mock('../discovery/campus', () => ({ fetchFeed: mocks.fetchFeed }))
vi.mock('../schedule/api', async (original) => ({
  ...(await original<typeof Schedule>()),
  fetchSchedule: mocks.fetchSchedule,
}))
vi.mock('vue-router', () => ({ useRouter: () => ({ push: mocks.push }) }))
const stubs = {
  VTooltip: true,
  VIcon: true,
  VBtn: { name: 'VBtn', props: ['to'], template: '<button><slot /></button>' },
}

beforeEach(() => {
  setActivePinia(createPinia())
  vi.clearAllMocks()
})

describe('首页动作', () => {
  it('活动数来自同条件的确认组，收起后不加载，跨日不显示过期结果', async () => {
    const stale = Promise.withResolvers<{ total: number }>()
    mocks.fetchFeed
      .mockReturnValueOnce(stale.promise)
      .mockResolvedValue({ total: 2, pendingTotal: 7, expandedTotal: 1 })
    const wrapper = shallowMount(HomeActivityPreview, {
      props: { day: '2026-12-14', refresh: 0, blocked: ['屏蔽词'] },
      global: { stubs },
    })
    const firstSignal = mocks.fetchFeed.mock.calls[0][2]
    await wrapper.setProps({ day: '2026-12-15' })
    expect(firstSignal.aborted).toBe(true)
    stale.resolve({ total: 99 })
    await flushPromises()
    expect(wrapper.text()).toContain('今晚有 2 场活动')
    const { mode, filters } = mocks.fetchFeed.mock.calls[1][0]
    expect(filters).toEqual({ date: '2026-12-15', after: '18:00' })
    expect(wrapper.getComponent({ name: 'VBtn' }).props('to')).toEqual({
      path: '/discover',
      query: { mode, ...filters },
    })
    await wrapper.get('[aria-label="收起活动预览"]').trigger('click')
    await wrapper.setProps({ refresh: 1 })
    expect(wrapper.text()).not.toContain('场活动')
    expect(mocks.fetchFeed).toHaveBeenCalledTimes(2)
    wrapper.unmount()
  })
  it('今晚确无活动时可浏览全部活动，部分结果不扩大时段', async () => {
    mocks.fetchFeed
      .mockResolvedValueOnce({ total: 0, truncated: false })
      .mockResolvedValueOnce({ total: 0, truncated: true })
    const wrapper = shallowMount(HomeActivityPreview, {
      props: { day: '2026-12-14', refresh: 0, blocked: [] },
      global: { stubs },
    })
    await flushPromises()
    const link = wrapper.getComponent({ name: 'VBtn' })
    expect(link.props('to')).toEqual({ path: '/discover', query: { mode: 'activities' } })
    await wrapper.setProps({ refresh: 1 })
    await flushPromises()
    expect(wrapper.text()).toContain('部分结果')
    expect(link.props('to')).toEqual({
      path: '/discover',
      query: { mode: 'activities', date: '2026-12-14', after: '18:00' },
    })
    wrapper.unmount()
  })
  it('活动请求失败时提供重试，不声称无活动', async () => {
    mocks.fetchFeed.mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce({ total: 1 })
    const wrapper = shallowMount(HomeActivityPreview, {
      props: { day: '2026-12-14', refresh: 0, blocked: [] },
      global: { stubs },
    })
    await flushPromises()
    expect(wrapper.text()).toContain('暂时无法加载')
    expect(wrapper.text()).not.toContain('0 场')
    await wrapper.get('button').trigger('click')
    await flushPromises()
    expect(wrapper.text()).toContain('今晚有 1 场活动')
    wrapper.unmount()
  })
  it('日期发生变化时不直接创建，刷新后仅加入所选动作，重复点击定位已有待办', async () => {
    const notice: DeadlineItem = {
      id: 'course',
      title: '申请',
      source: '教务处',
      publishDate: null,
      contentType: 'notice',
      targetAudience: '学生',
      aiSummary: '',
      deadline: '2026-12-14',
    }
    const actionId = 'a'.repeat(32)
    const sessionId = 'b'.repeat(32)
    const action = {
      id: actionId,
      noticeId: notice.id,
      sessionId,
      date: '2026-12-15',
      time: '17:00',
      status: 'active',
      kind: 'registration',
      audience: '学生',
      evidence: '截止原句',
      label: '报名',
      verification: 'explicit',
      version: 1,
    }
    mocks.fetchSchedule.mockResolvedValue([
      {
        ...notice,
        noticeId: notice.id,
        id: sessionId,
        campus: '东校区',
        location: '东校区第一教学楼',
        status: 'active',
        actions: [{ ...action, id: 'c'.repeat(32) }, action],
      },
    ])
    const wrapper = shallowMount(HomeTaskButton, {
      props: { notice, actionId, date: notice.deadline, time: '17:00' },
      global: { stubs },
    })
    const agenda = useAgenda()
    await wrapper.get('button').trigger('click')
    await flushPromises()
    expect(agenda.snapshot.tasks).toEqual([])
    expect(useSnackbar().text.value).toContain('安排已变更')
    await wrapper.setProps({ date: '2026-12-15' })
    await wrapper.get('button').trigger('click')
    await flushPromises()
    expect(agenda.snapshot.tasks.map((item) => item.actionId)).toEqual([actionId])
    expect(agenda.snapshot.tasks[0].location).toBe('东校区第一教学楼')
    await wrapper.get('button').trigger('click')
    await flushPromises()
    expect(mocks.push).toHaveBeenCalledTimes(2)
    expect(mocks.push).toHaveBeenLastCalledWith({
      path: '/agenda',
      query: { task: agenda.snapshot.tasks[0].id },
    })
    expect(agenda.snapshot.tasks).toHaveLength(1)
    wrapper.unmount()
  })
})
