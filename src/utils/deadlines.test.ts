import { describe, expect, it } from 'vitest'
import { agendaIcs, newTask } from './agenda'
import { deadlinePoints } from './deadlines'
import { buildMonthIcs } from './ics'
import { favoritesMarkdown, noticeEvents } from './noticeExport'
import { generateGroupText, generateShareText } from './share'
import {
  DataValidationError,
  parseCalendarItem,
  parseDeadlineItem,
  parseDeadlineListResponse,
  parseNoticeBatchResponse,
  parseNoticeItem,
  parseNoticeListResponse,
} from './validation'

const first = {
  occurrenceId: 'a'.repeat(32),
  label: '预登记',
  date: '2028-03-01',
  time: '00:05',
  audience: '本科生',
}
const last = {
  occurrenceId: 'b'.repeat(32),
  label: '提交材料',
  date: first.date,
  time: '23:59',
  audience: null,
}
const allDay = {
  occurrenceId: 'c'.repeat(32),
  label: '补交',
  date: '2028-03-02',
  time: null,
  audience: null,
}
const item = {
  id: 'course',
  canonicalId: 'other',
  source: '教务处',
  title: '选课',
  categories: [],
  publishDate: first.date,
  deadline: '2028-02-28',
  deadlineOccurrences: [allDay, last, first],
  analysisStatus: 'completed',
}

describe('multi-stage wire boundary', () => {
  it('preserves every stage through light, detail, batch and calendar without reordering the wire record', () => {
    for (const parsed of [
      parseNoticeItem(item),
      parseNoticeListResponse({ items: [item], total: 1 }, true).items[0],
      parseNoticeBatchResponse({ items: [item], missing: [] }, true).items[0],
      parseCalendarItem(item),
    ]) {
      expect(deadlinePoints(parsed)).toEqual([first, last, allDay])
      expect(parsed.deadlineOccurrences).toEqual(item.deadlineOccurrences)
    }
    for (const deadlineOccurrences of [undefined, []]) {
      const parsed = parseNoticeItem({ ...item, deadlineOccurrences })
      expect(noticeEvents(parsed)).toMatchObject([
        { uid: 'course-publish', start: item.publishDate },
      ])
      expect(parseCalendarItem(parsed).deadline).toBeNull()
      expect(agendaIcs([newTask(parsed)]) ?? '').not.toContain('UID:course-deadline@notifai')
    }
  })

  it.each([
    { occurrenceId: 'A'.repeat(32) },
    { occurrenceId: 'a'.repeat(31) },
    { label: ' ' },
    { time: '24:01' },
    { time: '01:60' },
    { time: '9:00' },
    { time: undefined },
    { date: '2027-02-29' },
    { date: '2028-03-01T08:00:00Z' },
    { audience: {} },
  ])('rejects invalid stage data instead of silently falling back: %j', (patch) => {
    const bad = { ...item, deadlineOccurrences: [last, { ...first, ...patch }] }
    expect(() => parseNoticeItem(bad)).toThrow(DataValidationError)
    expect(() => parseCalendarItem(bad)).toThrow(DataValidationError)
  })

  it('limits stages per notice and rejects repeated stage IDs even with conflicting times', () => {
    const entries = Array.from({ length: 21 }, (_, i) => ({
      ...first,
      occurrenceId: i.toString(16).padStart(32, '0'),
    }))
    expect(
      parseNoticeItem({ ...item, deadlineOccurrences: entries.slice(0, 20) }).deadlineOccurrences,
    ).toHaveLength(20)
    for (const deadlineOccurrences of [entries, [first, { ...first, time: '10:00' }], null, {}]) {
      expect(() => parseCalendarItem({ ...item, deadlineOccurrences })).toThrow(DataValidationError)
    }
  })

  it('only rejects repeated (notice, stage) pairs in the DDL list; legacy rows still use notice ID', () => {
    const row = {
      ...item,
      occurrenceId: first.occurrenceId,
      deadlineTime: '10:30',
      deadlineLabel: '预登记',
    }
    const items = [row, { ...row, occurrenceId: last.occurrenceId }, { ...row, id: 'other' }]
    expect(
      parseDeadlineListResponse({ items, total: 3 }).items.map((n) => [
        n.id,
        n.occurrenceId,
        n.deadlineTime,
        n.deadlineLabel,
      ]),
    ).toEqual(items.map((n) => [n.id, n.occurrenceId, '10:30', '预登记']))
    for (const pair of [
      [row, { ...row, deadlineTime: '11:30' }],
      [item, { ...item, occurrenceId: null }],
    ]) {
      expect(() => parseDeadlineListResponse({ items: pair, total: 2 })).toThrow(
        DataValidationError,
      )
    }
    for (const bad of [{ occurrenceId: 'abc' }, { deadlineTime: '23:60' }, { deadlineLabel: 5 }]) {
      expect(() => parseDeadlineItem({ ...row, ...bad })).toThrow(DataValidationError)
    }
  })
})

describe('stage exports', () => {
  it('keeps midnight wording on the display day and exports the exact inclusive boundary', () => {
    const parsed = parseNoticeItem({ ...item, deadlineOccurrences: [{ ...first, time: '24:00' }] })
    const ics = buildMonthIcs(noticeEvents(parsed)).replaceAll('\r\n ', '')
    expect(ics).toContain('2028-03-01 24:00')
    expect(ics).toContain('DTSTART:20280301T160000Z')
  })
  it('converts Beijing times to one-minute UTC events across leap day, and keeps date-only stages all day', () => {
    const notice = parseNoticeItem(item)
    const task = newTask(notice)
    expect(task.noticeId).toBe('course')
    for (const data of [buildMonthIcs(noticeEvents(notice)), agendaIcs([task])!]) {
      const ics = data.replaceAll('\r\n ', '')
      expect(ics.match(/^UID:.+$/gm)).toEqual(
        [first, last, allDay].map((p) => `UID:course-deadline-${p.occurrenceId}@notifai`),
      )
      expect(ics).toContain('DTSTART:20280229T160500Z\r\nDTEND:20280229T160600Z')
      expect(ics).toContain('DTSTART:20280301T155900Z\r\nDTEND:20280301T160000Z')
      expect(ics).toContain('DTSTART;VALUE=DATE:20280302\r\nDTEND;VALUE=DATE:20280303')
      expect(ics).toContain('预登记 2028-03-01 00:05（北京时间） 本科生')
    }
    const postponed = parseNoticeItem({
      ...item,
      deadlineOccurrences: [{ ...first, date: '2028-04-01' }],
    })
    expect(noticeEvents(postponed)[0].uid).toBe(noticeEvents(notice)[0].uid)
  })

  it('shows stages and audiences in shared text without exposing evidence, internal identifiers or compatibility dates', () => {
    const notice = parseNoticeItem({ ...item, analysisDetails: { evidence: ['private'] } })
    for (const text of [
      generateGroupText(notice),
      generateShareText(notice),
      favoritesMarkdown('收藏夹', [notice]),
    ]) {
      expect(text).toContain('本科生')
      expect(text).toContain('预登记')
      expect(text).toContain('补交')
      expect(text.indexOf('提交材料')).toBeGreaterThan(text.indexOf('预登记'))
      expect(text).toContain('#/detail/course')
      expect(text).not.toContain(first.occurrenceId)
      expect(text).not.toContain('private')
      expect(text).not.toContain(item.deadline)
    }
  })
})
