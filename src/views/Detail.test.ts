import { flushPromises, shallowMount } from '@vue/test-utils'
import { createPinia, disposePinia, setActivePinia, type Pinia } from 'pinia'
import { createMemoryHistory, createRouter } from 'vue-router'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { NoticeItem } from '../types/notice'
import type { Action, Session } from '../schedule/api'
import type * as ScheduleApi from '../schedule/api'
import * as discovery from '../discovery/api'
import RelatedNotices from '../components/RelatedNotices.vue'
import { clearNoticeDetailCache, writeNoticeDetailCache } from '../utils/noticeFeedCache'

const mocks = vi.hoisted(() => ({
  fetchNoticeById: vi.fn(),
  fetchSchedule: vi.fn(),
  copyText: vi.fn(),
  addAction: vi.fn(),
  checkMaterials: vi.fn(),
  importMaterials: vi.fn(),
  showInfo: vi.fn(),
  getCachedNotice: vi.fn(),
  cacheNotice: vi.fn(),
  markRead: vi.fn(),
  showError: vi.fn(),
  showSuccess: vi.fn(),
}))

vi.mock('../schedule/api', async (load) => ({
  ...(await load<typeof ScheduleApi>()),
  fetchSchedule: mocks.fetchSchedule,
}))
vi.mock('../composables/useAgenda', () => ({
  useAgenda: () => ({
    ready: true,
    snapshot: { tasks: [] },
    addAction: mocks.addAction,
    checkMaterials: mocks.checkMaterials,
    importMaterials: mocks.importMaterials,
  }),
}))
vi.mock('../composables/useCampusPreferences', () => ({
  useCampusPreferences: () => ({ role: { value: '本科生' } }),
}))
vi.mock('../utils/share', () => ({ copyText: mocks.copyText }))

vi.mock('../utils/request', () => ({
  ApiConfigurationError: class ApiConfigurationError extends Error {},
  fetchNoticeById: mocks.fetchNoticeById,
}))

vi.mock('../stores/userSettings', () => ({
  useUserSettingsStore: () => ({
    getCachedNotice: mocks.getCachedNotice,
    cacheNotice: mocks.cacheNotice,
    markRead: mocks.markRead,
  }),
}))

vi.mock('../composables/useSnackbar', () => ({
  useSnackbar: () => ({
    showError: mocks.showError,
    showInfo: mocks.showInfo,
    showSuccess: mocks.showSuccess,
  }),
}))

import Detail from './Detail.vue'

interface Deferred<T> {
  promise: Promise<T>
  resolve: (value: T) => void
}

function createDeferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void
  const promise = new Promise<T>((promiseResolve) => {
    resolve = promiseResolve
  })
  return { promise, resolve }
}

function createNotice(id: string): NoticeItem {
  return {
    id,
    title: `Notice ${id}`,
    source: '教务处',
    contentType: null,
    categories: [],

    publishDate: '2026-08-01',
    aiSummary: '摘要',
    deadline: null,
    targetAudience: '全体学生',
    coreAction: '查看通知',
    originUrl: 'https://www.ustc.edu.cn/notices/1',
    cleanContent: '<p>Notice content</p>',
    attachments: [],
  }
}

function scheduleFixture(id: string, overrides: Partial<Action>[] = []): Session {
  const notice = createNotice('course')
  const source = {
    noticeId: notice.id,
    source: notice.source,
    sourceId: 'teach',
    originUrl: notice.originUrl,
  }
  return {
    ...source,
    id,
    title: '学术交流会',
    publishDate: '2026-12-01',
    category: '交流',
    campus: '东校区',
    location: '第一教学楼',
    organizer: '计算机学院',
    speaker: '',
    mode: '线下',
    audience: '',
    cover: '',
    registration: '尚未到截止日',
    status: 'active',
    sources: [source],
    updatedAt: '2026-12-12T00:00:00Z',
    actions: overrides.map((override, i): Action => ({
      id: (i + 1).toString().repeat(32),
      sessionId: id,
      noticeId: 'course',
      kind: 'registration',
      label: '报名',
      audience: '项目学生',
      date: '2026-12-14',
      time: '24:00',
      startDate: '',
      startTime: '',
      endDate: '',
      endTime: '',
      verification: 'explicit',
      status: 'active',
      evidence: '请于 2026-12-14 24:00 前报名',
      reason: '',
      previousDate: '',
      previousTime: '',
      version: 2,
      before: false,
      capacityLimited: false,
      ...override,
    })),
  }
}

function createTestRouter() {
  return createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/', component: { template: '<div />' } },
      { path: '/detail/:id', component: Detail },
      { path: '/agenda', component: { template: '<div />' } },
    ],
  })
}

const slotStub = { template: '<div><slot /></div>' }

const componentStubs = {
  VDialog: slotStub,
  VTooltip: true,
  AnalysisPanel: false,
  NoticeMaterials: false,
  SessionActions: false,
  AppBanner: {
    template: '<div v-bind="$attrs"><slot /><slot name="prepend" /><slot name="append" /></div>',
  },
  VAppBar: true,
  VAppBarTitle: true,
  VBtn: { template: '<button><slot /></button>' },
  VIcon: true,
  VSpacer: true,
  VContainer: slotStub,
  VRow: slotStub,
  VCol: slotStub,
  VCard: slotStub,
  VCardTitle: slotStub,
  VCardText: slotStub,
  VCardActions: slotStub,
  VCardSubtitle: slotStub,
  VChip: slotStub,
  VAlert: slotStub,
  VProgressLinear: true,
  VExpansionPanels: slotStub,
  VExpansionPanel: slotStub,
  VExpansionPanelText: slotStub,
  VList: slotStub,
  VListItem: slotStub,
  VListItemTitle: slotStub,
  VListItemSubtitle: slotStub,
  VDivider: true,
  ShareDialog: true,
  ImagePreview: true,
  SkeletonLoader: true,
}

describe('Detail request lifecycle', () => {
  const wrappers: Array<{ unmount: () => void }> = []
  let pinia: Pinia

  beforeEach(() => {
    pinia = createPinia()
    setActivePinia(pinia)
    vi.clearAllMocks()
    mocks.getCachedNotice.mockReturnValue(undefined)
    mocks.fetchSchedule.mockResolvedValue([])
    mocks.copyText.mockResolvedValue(true)
    mocks.addAction.mockReturnValue('saved-task')
  })

  afterEach(async () => {
    for (const wrapper of wrappers.splice(0)) wrapper.unmount()
    disposePinia(pinia)
    setActivePinia(undefined)
    vi.useRealTimers()
    vi.unstubAllEnvs()
    await clearNoticeDetailCache()
  })

  async function renderSchedule(items: Session[], query = '', notice = createNotice('course')) {
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date('2026-12-14T12:00:00+08:00'))
    const router = createTestRouter()
    mocks.fetchSchedule.mockResolvedValue(items)
    mocks.fetchNoticeById.mockResolvedValue(notice)
    await router.push('/detail/course' + query)
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
      attachTo: document.body,
    })
    wrappers.push(wrapper)
    await flushPromises()
    return { wrapper, router }
  }

  it('keeps the legacy date visibly uncertain when the schedule service fails, then retries in place', async () => {
    mocks.fetchSchedule.mockRejectedValueOnce(new Error('offline'))
    const session = scheduleFixture('a'.repeat(32), [
      { verification: 'conflict', reason: '报名晚于面试' },
    ])
    const { wrapper } = await renderSchedule([session], '', {
      ...createNotice('course'),
      deadline: '2027-09-10',
    })
    expect(wrapper.text()).toContain('旧版日期，待核对：2027-09-10')
    expect(wrapper.text()).toContain('Notice content')
    await wrapper.get('[role="alert"] button').trigger('click')
    await flushPromises()
    expect(wrapper.text()).not.toContain('2027-09-10')
    expect(wrapper.text()).toContain('日期冲突，待核对')
    expect(wrapper.text()).not.toContain('加入报名待办')
    expect(wrapper.text()).not.toContain('个人确认日期')
  })

  it('separates role-specific windows, an explicit before date and a date without a clock', async () => {
    const session = scheduleFixture('a'.repeat(32), [
      { audience: '各学院', label: '录入成绩', kind: 'submission', before: true, time: '' },
      { audience: '项目学生', label: '交材料', kind: 'submission', time: '' },
      {
        audience: '已答辩学生',
        label: '选择是否录入成绩',
        kind: 'window',
        time: '',
        date: '2026-12-31',
        startDate: '2026-12-24',
      },
    ])
    const { wrapper, router } = await renderSchedule([session], '', {
      ...createNotice('course'),
      cleanContent: '成绩一经确认后不可修改。',
    })
    const groups = wrapper.findAll('.session > details')
    expect(groups.at(-1)!.attributes('open')).toBeUndefined()
    expect(groups.at(-1)!.text()).toContain('各学院')
    expect(groups.at(-1)!.text()).toContain('2026-12-14前')
    expect(groups[0]!.text()).toContain('今日截止，具体时刻未注明')
    expect(groups[1]!.text()).toContain('2026-12-24 至 2026-12-31')
    expect(groups[1]!.text()).toContain('成绩一经确认后不可修改')
    expect(wrapper.text()).not.toContain('23:59')
    await groups[1]!.get('button').trigger('click')
    await flushPromises()
    expect(mocks.addAction).toHaveBeenCalledWith(
      session,
      session.actions[2],
      false,
      expect.objectContaining({ id: 'course' }),
    )
    expect(router.currentRoute.value.fullPath).toBe('/agenda?task=saved-task')
  })

  it('opens the linked role without leaking the action or personal query into a single session share', async () => {
    vi.stubEnv('VITE_API_BASE_URL', '/api')
    const first = scheduleFixture('a'.repeat(32), [{ date: '2026-12-12' }])
    const second = scheduleFixture('b'.repeat(32), [
      { audience: '各学院', id: 'c'.repeat(32), previousDate: '2026-12-13', capacityLimited: true },
      { kind: 'event', date: '2026-12-18', label: '开场', time: '19:00', endTime: '20:30' },
    ])
    second.sources.unshift({
      noticeId: 'other',
      source: '主办单位',
      originUrl: 'https://cs.ustc.edu.cn/n',
      sourceId: 'cs',
    })
    const { wrapper } = await renderSchedule(
      [first, second],
      `?session=${second.id}&action=${second.actions[0]!.id}&role=private`,
    )
    const sessions = wrapper.findAll('.session')
    expect(sessions[0]!.text()).toContain('今日截止')
    expect(sessions[0]!.text()).toContain('名额有限')
    expect(sessions[0]!.text()).toContain('原 2026-12-13')
    expect(sessions[1]!.text()).toContain('报名已截止')
    expect(sessions[0]!.get('button').attributes('href')).toBe('https://cs.ustc.edu.cn/n')
    expect(sessions[0]!.get('details[open] article[aria-current]').text()).toContain('报名')
    expect(sessions[0]!.text()).not.toContain('查看依据')
    const buttons = sessions[0]!.findAll('button')
    await buttons.find((button) => button.text() === '复制单场链接')!.trigger('click')
    const shared = new URL(mocks.copyText.mock.calls[0]![0])
    expect(shared.hash).toBe(`#/detail/course?session=${second.id}`)
    expect(shared.search).toBe('')
    await buttons.find((button) => button.text() === '复制订阅地址')!.trigger('click')
    expect(mocks.copyText).toHaveBeenLastCalledWith(
      `${window.location.origin}/api/schedule/events.ics?id=${second.id}`,
    )
  })

  it('requires an explicit personal decision for a missing year and offers no reminder on cancellation', async () => {
    const session = scheduleFixture('d'.repeat(32), [
      { verification: 'inferred', reason: '年份据发布日推断' },
    ])
    const cancelled = {
      ...scheduleFixture('e'.repeat(32), [{ kind: 'event', status: 'cancelled' }]),
      status: 'cancelled' as const,
    }
    const { wrapper, router } = await renderSchedule(
      [session, cancelled],
      `?session=${cancelled.id}`,
    )
    expect(wrapper.get('h1').text()).toContain('已取消')
    expect(wrapper.get('.session').text()).not.toContain('加入活动日历')
    expect(wrapper.text()).not.toContain('订阅本场活动')
    expect(wrapper.text()).toContain('推断日期，待核对')
    expect(wrapper.text()).not.toContain('加入报名待办')
    expect(mocks.addAction).not.toHaveBeenCalled()
    mocks.addAction.mockReturnValueOnce(null)
    await wrapper
      .findAll('button')
      .find((button) => button.text() === '已核对，加入个人待办')!
      .trigger('click')
    expect(mocks.addAction).toHaveBeenCalledWith(
      session,
      session.actions[0],
      true,
      expect.anything(),
    )
    expect(router.currentRoute.value.path).toBe('/detail/course')
    expect(mocks.showError).toHaveBeenCalled()
  })

  it('rechecks the 24:00 cutoff when a background tab is restored and never offers registration for ordinary news', async () => {
    const second = scheduleFixture('a'.repeat(32), [{}])
    const news = { ...scheduleFixture('b'.repeat(32), []), category: '', registration: '待核对' }
    const { wrapper } = await renderSchedule([second, news])
    expect(wrapper.findAll('.session')).toHaveLength(1)
    expect(wrapper.get('.session').text()).toContain('今日截止')
    vi.setSystemTime(new Date('2026-12-15T00:00:00+08:00'))
    document.dispatchEvent(new Event('visibilitychange'))
    await flushPromises()
    expect(wrapper.get('.session').text()).toContain('报名已截止')
    expect(wrapper.get('.session').text()).not.toContain('今日截止')
  })

  it('omits incidental dates from a weather advisory even with a cover and conflicting dates', async () => {
    const title = '低温雨雪冰冻天气安全提醒'
    const session = {
      ...scheduleFixture('a'.repeat(32), [
        { kind: 'other', label: '日期待核对', verification: 'conflict' },
        { kind: 'publication', label: '发布' },
      ]),
      title,
      category: '',
      cover: 'https://teach.ustc.edu.cn/weather.jpg',
    }
    const { wrapper } = await renderSchedule([session], '', { ...createNotice('course'), title })
    expect(wrapper.find('.session').exists()).toBe(false)
    expect(wrapper.text()).not.toContain('有时间待核对')
    expect(wrapper.get('.clean-content').text()).toContain('Notice content')
  })

  it('keeps a library trial period in the summary without presenting a task or deadline', async () => {
    const title = 'COB生物学家联盟期刊'
    const aiSummary = '数据库试用期为2026年12月15日至2027年3月15日。'
    const session = {
      ...scheduleFixture('a'.repeat(32), [
        {
          kind: 'window',
          label: '办理时段',
          startDate: '2026-12-15',
          date: '2027-03-15',
          endDate: '2027-03-15',
          time: '',
          evidence: aiSummary,
        },
      ]),
      title,
      category: '',
    }
    const { wrapper } = await renderSchedule([session], '', {
      ...createNotice('course'),
      title,
      aiSummary,
      analysisStatus: 'needs_review',
      deadline: '2027-03-15',
    })
    expect(wrapper.get('.ai-card h2').text()).toBe('AI 摘要')
    expect(wrapper.get('.summary-text').text()).toBe(aiSummary)
    expect(wrapper.find('.session').exists()).toBe(false)
    expect(wrapper.text()).not.toMatch(/部分提取结果需要核对|办理时段|旧版日期|最近时间核对/)
  })

  it.each(['pending', 'failed', 'unavailable', 'completed'] as const)(
    'keeps the AI heading when analysis is %s without a summary',
    async (analysisStatus) => {
      const { wrapper } = await renderSchedule([], '', {
        ...createNotice('course'),
        analysisStatus,
        aiSummary: '',
      })
      expect(wrapper.get('.ai-card h2').text()).toBe('AI 摘要')
    },
  )

  it('puts processing times between the summary and original, ignoring unrelated dates', async () => {
    const session = {
      ...scheduleFixture('a'.repeat(32), [
        { kind: 'window', label: '办理时段' },
        { kind: 'submission', label: '提交材料' },
      ]),
      category: '',
    }
    const { wrapper } = await renderSchedule([session], `?action=${session.actions[1]!.id}`)
    const sections = wrapper.findAll('.ai-card, .session, [aria-label="通知原文"]')
    expect(sections).toHaveLength(3)
    expect(sections[0]!.classes()).toContain('ai-card')
    expect(sections[1]!.get('h2').text()).toBe('办理时间')
    expect(sections[1]!.get('[aria-current]').text()).toContain('提交材料')
    expect(sections[1]!.text()).not.toMatch(/办理时段|依据|24:00 前报名/)
    expect(wrapper.text()).not.toMatch(
      /时间明确或已人工核验|最近时间核对|以下时间为北京时间|网页打开时检查提醒/,
    )
    expect(sections[2]!.attributes('aria-label')).toBe('通知原文')
  })

  it('matches only rendered material evidence, keeps role checks tentative and imports the selected subset', async () => {
    const notice = {
      ...createNotice('course'),
      cleanContent:
        '须提交**报名表**。照片（可选）。无需提交成绩单。<span title="推荐信必交">请核对附件</span>',
      analysisDetails: {
        materials: ['报名表', '照片', '成绩单', '推荐信', '报名表'],
        requirements: ['非本科生请另行咨询'],
      },
    }
    const { wrapper } = await renderSchedule([], '', notice)
    expect(wrapper.text()).toContain('身份偏好为本科生')
    expect(wrapper.text()).toContain('不能据此判断资格')
    const panel = wrapper.get('details.materials')
    ;(panel.element as HTMLDetailsElement).open = true
    await panel.trigger('toggle')
    expect(panel.findAll('.material strong').map((item) => item.text())).toEqual([
      '必交',
      '可选',
      '待核对',
      '待核对',
    ])
    expect(panel.find('[aria-label="核对材料原句：推荐信"]').exists()).toBe(false)
    const original = HTMLElement.prototype.scrollIntoView
    HTMLElement.prototype.scrollIntoView = vi.fn()
    try {
      await panel.get('[aria-label="核对材料原句：报名表"]').trigger('click')
      expect(window.getSelection()?.toString()).toBe('须提交报名表')
    } finally {
      HTMLElement.prototype.scrollIntoView = original
    }
    await panel.get('input[value="照片"]').setValue(true)
    mocks.importMaterials.mockReturnValueOnce({ id: 'saved', count: 1 })
    await panel.get('form').trigger('submit')
    expect(mocks.importMaterials).toHaveBeenCalledWith(
      expect.objectContaining({ id: 'course' }),
      ['照片'],
      undefined,
    )
    expect(panel.text()).toContain('已导入本机清单')
  })
  it('compares only the selected annual sample and ignores a previous late detail response', async () => {
    const entry = {
      ...createNotice('course'),
      sourceId: 'teach',
      score: 1,
      matchField: 'title' as const,
      matchSnippet: '',
      places: [],
      reasons: [],
      publishDate: '2028-02-28',
      deadline: '2028-03-01',
      analysisDetails: { materials: ['成绩单', '推荐信'] },
    }
    const prior = { ...entry, id: 'prior', title: '去年', publishDate: null }
    const earlier = { ...entry, id: 'earlier', title: '前年' }
    const lookup = vi.spyOn(discovery, 'relatedNotices').mockResolvedValue({
      notice: entry,
      timeline: [entry],
      history: [prior, earlier],
      differences: [],
      patterns: [],
      truncated: false,
    })
    const deferred = createDeferred<NoticeItem>()
    mocks.fetchNoticeById.mockReturnValueOnce(deferred.promise).mockResolvedValueOnce({
      ...earlier,
      analysisDetails: { materials: ['成绩单', '个人陈述'], requirements: ['限二年级'] },
    })
    try {
      const wrapper = shallowMount(RelatedNotices, {
        props: { noticeId: entry.id, currentNotice: entry },
        global: { stubs: { ...componentStubs, RouterLink: slotStub } },
      })
      wrappers.push(wrapper)
      await flushPromises()
      expect(wrapper.get('table').text()).toContain('2 天')
      expect(wrapper.get('table').text()).toContain('未知')
      expect(mocks.fetchNoticeById).not.toHaveBeenCalled()
      await wrapper.get('[aria-label="对照办理条件：去年"]').trigger('click')
      await wrapper.get('[aria-label="对照办理条件：前年"]').trigger('click')
      deferred.resolve({ ...prior, analysisDetails: { materials: ['错误样本'] } })
      await flushPromises()
      expect(wrapper.get('.annual').text()).toContain('仅本条列出：推荐信')
      expect(wrapper.get('.annual').text()).toContain('仅往年列出：个人陈述')
      expect(wrapper.get('.annual').text()).toContain('限二年级')
      expect(wrapper.get('.annual').text()).not.toContain('错误样本')
    } finally {
      lookup.mockRestore()
    }
  })
  it('locates an evidence quote across inline markup in the sanitized body', async () => {
    const session = scheduleFixture('a'.repeat(32), [{}])
    const notice = {
      ...createNotice('course'),
      cleanContent: '通知：请于 **2026-12-14** 24:00 前报名。',
      analysisDetails: { evidence: ['请于 **2026-12-14** 24:00 前报名'] },
    }
    const { wrapper } = await renderSchedule([session], '', notice)
    const original = HTMLElement.prototype.scrollIntoView
    HTMLElement.prototype.scrollIntoView = vi.fn()
    try {
      await wrapper
        .findAll('button')
        .find((button) => button.text() === '定位原文')!
        .trigger('click')
      expect(window.getSelection()?.toString()).toBe('请于 2026-12-14 24:00 前报名')
    } finally {
      HTMLElement.prototype.scrollIntoView = original
    }
  })

  it('shows a fresh content type without categories and omits unknown cached type', async () => {
    const cached = createNotice('notice-1')
    const pending = createDeferred<NoticeItem>()
    mocks.getCachedNotice.mockReturnValue(cached)
    mocks.fetchNoticeById.mockReturnValue(pending.promise)
    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()
    expect(wrapper.find('[aria-label^="内容类型："]').exists()).toBe(false)
    pending.resolve({ ...cached, contentType: 'notice' })
    await flushPromises()
    expect(wrapper.find('[aria-label="内容类型：通知/公告"]').text()).toBe('通知/公告')
  })

  it('shows verified phases instead of duplicate compatibility and analysis dates', async () => {
    const point = {
      occurrenceId: 'a'.repeat(32),
      label: '预登记',
      date: '2028-03-01',
      time: '09:30',
      audience: '研究生',
    }
    mocks.fetchNoticeById.mockResolvedValue({
      ...createNotice('course'),
      deadline: '2028-02-28',
      analysisDetails: { deadlines: [{ date: '2028-02-28', label: '旧记录' }] },
      deadlineOccurrences: [
        { ...point, label: '提交', occurrenceId: 'b'.repeat(32), time: '18:00' },
        point,
      ],
    })
    const router = createTestRouter()
    await router.push('/detail/course')
    const wrapper = shallowMount(Detail, { global: { plugins: [router], stubs: componentStubs } })
    wrappers.push(wrapper)
    await flushPromises()
    const text = wrapper.text()
    expect(text).toContain('预登记 2028-03-01 09:30（北京时间） 研究生')
    expect(text.indexOf('提交')).toBeGreaterThan(text.indexOf('预登记'))
    expect(text).not.toContain('2028-02-28')
  })
  it('aborts and ignores a pending detail response after unmount', async () => {
    const pending = createDeferred<NoticeItem>()
    let signal: AbortSignal | undefined
    mocks.fetchNoticeById.mockImplementation((_id: string, requestSignal?: AbortSignal) => {
      signal = requestSignal
      return pending.promise
    })
    const router = createTestRouter()
    await router.push('/detail/notice-1')

    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(signal).toBeInstanceOf(AbortSignal)
    expect(signal?.aborted).toBe(false)

    wrapper.unmount()
    wrappers.splice(wrappers.indexOf(wrapper), 1)
    expect(signal?.aborted).toBe(true)

    pending.resolve(createNotice('notice-1'))
    await flushPromises()

    expect(mocks.cacheNotice).not.toHaveBeenCalled()
    expect(mocks.markRead).not.toHaveBeenCalled()
  })

  it('aborts the previous route request and applies only the latest response', async () => {
    const first = createDeferred<NoticeItem>()
    const second = createDeferred<NoticeItem>()
    const signals = new Map<string, AbortSignal | undefined>()
    mocks.fetchNoticeById.mockImplementation((id: string, signal?: AbortSignal) => {
      signals.set(id, signal)
      return id === 'notice-1' ? first.promise : second.promise
    })
    const router = createTestRouter()
    await router.push('/detail/notice-1')

    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    await router.push('/detail/notice-2')
    await flushPromises()

    expect(signals.get('notice-1')?.aborted).toBe(true)
    expect(signals.get('notice-2')?.aborted).toBe(false)

    first.resolve(createNotice('notice-1'))
    await flushPromises()
    expect(mocks.cacheNotice).not.toHaveBeenCalled()
    expect(mocks.markRead).not.toHaveBeenCalled()

    const latestNotice = createNotice('notice-2')
    second.resolve(latestNotice)
    await flushPromises()

    expect(mocks.cacheNotice).toHaveBeenCalledOnce()
    expect(mocks.cacheNotice).toHaveBeenCalledWith(latestNotice)
    expect(mocks.markRead).toHaveBeenCalledOnce()
    expect(mocks.markRead).toHaveBeenCalledWith('notice-2')
  })

  it('renders a cached detail immediately and replaces it with the fresh response', async () => {
    const cachedNotice = createNotice('notice-1')
    const freshNotice = createNotice('notice-1')
    freshNotice.aiSummary = '新摘要'
    const pending = createDeferred<NoticeItem>()
    mocks.getCachedNotice.mockReturnValue(cachedNotice)
    mocks.fetchNoticeById.mockReturnValue(pending.promise)

    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.getCachedNotice).toHaveBeenCalledWith('notice-1')
    expect(wrapper.text()).toContain('摘要')
    expect(wrapper.text()).not.toContain('无法加载通知')

    pending.resolve(freshNotice)
    await flushPromises()

    expect(wrapper.text()).toContain('新摘要')
    expect(mocks.cacheNotice).toHaveBeenCalledWith(freshNotice)
  })

  it('keeps cached detail visible and shows a retry warning when refresh fails', async () => {
    const cachedNotice = createNotice('notice-1')
    mocks.getCachedNotice.mockReturnValue(cachedNotice)
    mocks.fetchNoticeById.mockRejectedValue(new Error('network unavailable'))

    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('摘要')
    expect(wrapper.text()).toContain('当前显示缓存数据')
    expect(wrapper.text()).not.toContain('通知数据校验失败')
  })

  it('hydrates the detail page from persistent cache after the memory cache misses', async () => {
    const cachedNotice = createNotice('notice-1')
    await writeNoticeDetailCache(cachedNotice)
    mocks.fetchNoticeById.mockRejectedValue(new Error('network unavailable'))

    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(mocks.getCachedNotice).toHaveBeenCalledWith('notice-1')
    expect(wrapper.text()).toContain('摘要')
    expect(wrapper.text()).toContain('当前显示缓存数据')
  })

  it('renders the notice title, source, date, and category names', async () => {
    const loadedNotice = createNotice('notice-1')
    loadedNotice.categories = ['exam', 'course_info']
    mocks.fetchNoticeById.mockResolvedValue(loadedNotice)

    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('Notice notice-1')
    expect(wrapper.text()).toContain('教务处 · 2026-08-01')
    expect(wrapper.text()).toContain('考试安排')
    expect(wrapper.text()).toContain('教学安排')
  })

  it('renders an unknown publication date without dropping the notice', async () => {
    const loadedNotice = createNotice('notice-1')
    loadedNotice.publishDate = null
    loadedNotice.originUrl = ''
    mocks.fetchNoticeById.mockResolvedValue(loadedNotice)

    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: { plugins: [router], stubs: componentStubs },
    })
    wrappers.push(wrapper)
    await flushPromises()

    expect(wrapper.text()).toContain('教务处 · 未知')
    expect(wrapper.text()).not.toContain('null')
    expect(mocks.cacheNotice).toHaveBeenCalledWith(loadedNotice)
  })

  it('renders a file-type icon for each attachment', async () => {
    const loadedNotice = createNotice('notice-1')
    loadedNotice.attachments = [
      { name: '成绩单.xlsx', url: 'https://www.ustc.edu.cn/files/score.xlsx' },
      { name: '通知.pdf', url: 'https://www.ustc.edu.cn/files/notice.pdf' },
      { name: '附件', url: 'https://www.ustc.edu.cn/files/archive.rar' },
      { name: '未知', url: 'https://www.ustc.edu.cn/download?id=1' },
    ]
    mocks.fetchNoticeById.mockResolvedValue(loadedNotice)

    const router = createTestRouter()
    await router.push('/detail/notice-1')
    const wrapper = shallowMount(Detail, {
      global: {
        plugins: [router],
        stubs: {
          ...componentStubs,
          VListItem: {
            props: ['prependIcon', 'title'],
            template: '<div :data-icon="prependIcon" :data-title="title"><slot /></div>',
          },
        },
      },
    })
    wrappers.push(wrapper)
    await flushPromises()

    const attachmentIcons = wrapper
      .findAll('[data-title]')
      .map((item) => item.attributes('data-icon'))
    expect(attachmentIcons).toEqual(['$fileExcel', '$filePdf', '$folderZip', '$fileDownload'])
  })
})
