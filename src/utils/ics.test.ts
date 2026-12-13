import { describe, expect, it } from 'vitest'
import { buildMonthIcs } from './ics'

describe('buildMonthIcs', () => {
  it('emits date-only VEVENTs with escaped summaries', () => {
    const ics = buildMonthIcs([
      {
        uid: 'a-publish',
        start: '2026-08-07',
        title: '选课通知,注意;分隔',
        description: '来源: 教务处\n截止: 2026-08-10',
      },
    ])
    expect(ics).toContain('BEGIN:VCALENDAR')
    expect(ics).toContain('DTSTART;VALUE=DATE:20260807')
    expect(ics).toContain('SUMMARY:选课通知\\,注意\\;分隔')
    expect(ics).toContain('DESCRIPTION:来源: 教务处\\n截止: 2026-08-10')
    expect(ics).toContain('UID:a-publish@notifai')
    expect(ics.endsWith('END:VCALENDAR\r\n')).toBe(true)
  })

  it('uses UTC snapshot revisions and exclusive civil end dates for postponed events', () => {
    const event = { uid: 'same-deadline', start: '2028-02-29', title: '截止 · 延期' }
    const first = buildMonthIcs([event, event], undefined, new Date('2028-02-29T05:01:02+08:00'))
    const next = buildMonthIcs(
      [{ ...event, start: '2028-12-31' }],
      undefined,
      new Date('2028-03-01T00:00:00Z'),
    )
    for (const snapshot of [first, next]) {
      expect(snapshot.match(/^UID:.+$/gm)).toEqual(['UID:same-deadline@notifai'])
    }
    expect(first).toContain('DTSTAMP:20280228T210102Z\r\nLAST-MODIFIED:20280228T210102Z')
    expect(first).toContain('DTSTART;VALUE=DATE:20280229\r\nDTEND;VALUE=DATE:20280301')
    expect(next).toContain('DTEND;VALUE=DATE:20290101')
    const revision = (text: string) => Number(text.match(/SEQUENCE:(\d+)/)?.[1])
    expect(revision(next)).toBeGreaterThan(revision(first))
  })

  it('keeps the UTC modification time and sequence stable across repeated exports', () => {
    const item = { uid: 'n-deadline', start: '2026-08-01', title: '报名', revision: 7, updatedAt: '2026-07-01T10:00:00+08:00' }
    const seconds = (Date.UTC(2026, 6, 1, 2) - Date.UTC(2000, 0, 1)) / 1000
    for (const generated of ['2026-07-01T09:00:00Z', '2026-08-01T11:00:00Z']) {
      const output = buildMonthIcs([item], undefined, new Date(generated))
      expect(output).toContain(`LAST-MODIFIED:20260701T020000Z\r\nSEQUENCE:${seconds}\r\n`)
      expect(output).toContain('UID:n-deadline@notifai')
    }
    expect(buildMonthIcs([{ ...item, updatedAt: null }])).toContain('SEQUENCE:7\r\n')
  })

  it('folds by octets including the continuation space without splitting Unicode or injecting fields', () => {
    const title = `${'文𠮷'.repeat(80)}\\,;\r\nBEGIN:VEVENT\r结束`
    const result = buildMonthIcs([
      { uid: 'safe\rUID:injected', start: '2026-08-07', title, description: '甲\r乙\n丙\r\n丁' },
    ])
    const unfolded = result.replaceAll('\r\n ', '')
    expect(unfolded).toContain(`SUMMARY:${'文𠮷'.repeat(80)}\\\\\\,\\;\\nBEGIN:VEVENT\\n结束`)
    expect(unfolded).toContain('DESCRIPTION:甲\\n乙\\n丙\\n丁')
    expect(unfolded).toContain('UID:safe\\nUID:injected@notifai')
    expect(result.replaceAll('\r\n', '')).not.toMatch(/[\r\n]/)
    for (const line of result.split('\r\n')) {
      expect(new TextEncoder().encode(line).length).toBeLessThanOrEqual(75)
    }
  })
})
