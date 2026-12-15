import { describe, expect, it } from 'vitest'
import { parseRule } from '../stores/campusPreferences'
import { parseFilters } from './campus'
import { isIntentQuery } from './intent'
import { makeRule, nextWeekday, publicSearch, readQuery } from './rules'

describe('campus search routing', () => {
  it('routes people, place and time requests without swallowing bare keywords', () => {
    for (const q of [
      '周五下午三点后，东区的人工智能讲座',
      '最近的讲座，最好在西区',
      '本科生还可以申请的奖学金',
      '去年大研结题是什么时候',
    ]) {
      expect(isIntentQuery(q)).toBe(true)
    }
    expect(isIntentQuery('奖学金')).toBe(false)
  })
  it('validates dates, midnight and explicit overrides before sending a query', () => {
    expect(parseFilters({ after: '18:00', before: '24:00', campus: '' })).toEqual({
      after: '18:00',
      before: '24:00',
      campus: '',
    })
    expect(() => parseFilters({ after: '18:00', before: '18:00' })).toThrow()
    expect(() => parseFilters({ date: '2026-02-29' })).toThrow()
    expect(() => readQuery({ mode: 'search', q: ['first', 'second'] }, [])).toThrow()
    expect(() => readQuery({ rule: 'gone' }, [])).toThrow('当前账号没有')
    expect(() =>
      readQuery({ mode: 'activities', keyword: 'https://site/calendar-feeds/private/token' }, []),
    ).toThrow()
  })
  it('keeps a fixed day separate from a weekly rule across a calendar year', () => {
    const filters = { date: '2026-12-18', after: '15:00', campus: '东校区', keyword: 'AI' }
    const fixed = makeRule('activities', filters, false, false)
    const weekly = makeRule('activities', filters, false, true)
    expect(readQuery({ rule: fixed.id }, [fixed]).filters).toEqual(filters)
    expect(weekly.query.date).toBeUndefined()
    expect(weekly.weekday).toBe(5)
    expect(nextWeekday(weekly.weekday!, '2026-12-18')).toBe('2026-12-18')
    expect(nextWeekday(weekly.weekday!, '2026-12-31')).toBe('2027-01-01')
    expect(nextWeekday(7, '2027-01-03')).toBe('2027-01-03')
    expect(parseRule(weekly)).toEqual(weekly)
    expect(
      parseRule(makeRule('notices', { keyword: '奖学金'.repeat(48) }, true, false, true)),
    ).not.toBeNull()
  })
  it('shares public filters rather than raw text, private preferences or a saved id', () => {
    const filters = {
      keyword: '奖学金',
      audience: '本科生',
      followed: '1',
      unread: '1',
      starred: '1',
      stage: '申请中',
      subject: '不公开',
    }
    const shared = publicSearch('notices', filters, true, ['不公开'])
    const params = Object.fromEntries(new URLSearchParams(new URL(shared.href).hash.split('?')[1]))
    expect(params).toEqual({ mode: 'notices', stage: '申请中', keyword: '奖学金', exact: '1' })
    expect(readQuery(params, [])).toMatchObject({
      literal: false,
      exact: true,
      filters: { keyword: '奖学金', stage: '申请中' },
    })
    const privateSentence = publicSearch(
      'notices',
      { keyword: '本科生可以参加的活动' },
      false,
      [],
      true,
    )
    expect(privateSentence.query.keyword).toBeUndefined()
  })
})
