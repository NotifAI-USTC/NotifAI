import { describe, expect, it } from 'vitest'
import { resolveAtomFeedUrl } from './atomFeed'

describe('resolveAtomFeedUrl', () => {
  it.each([
    ['/api', 'https://notifai.top/api/atom.xml'],
    ['/api/', 'https://notifai.top/api/atom.xml'],
    ['https://api.notifai.top/api', 'https://api.notifai.top/api/atom.xml'],
    ['https://api.notifai.top/api/', 'https://api.notifai.top/api/atom.xml'],
  ])('builds the feed URL from %s', (apiBaseUrl, expected) => {
    expect(resolveAtomFeedUrl(apiBaseUrl, 'https://notifai.top')).toBe(expected)
  })

  it('adds a source identifier without exposing it as a path segment', () => {
    expect(resolveAtomFeedUrl('/api', 'https://notifai.top', 'teach')).toBe(
      'https://notifai.top/api/atom.xml?source=teach',
    )
  })

  it.each(['', 'teach/../all', '教务处', 'teach?all'])(
    'rejects source identifier %s',
    (sourceId) => {
      expect(resolveAtomFeedUrl('/api', 'https://notifai.top', sourceId)).toBeNull()
    },
  )

  it.each([undefined, '', '/api?token=1', '/api#feed', '//api.notifai.top/api'])(
    'rejects API base %s',
    (apiBaseUrl) => {
      expect(resolveAtomFeedUrl(apiBaseUrl, 'https://notifai.top')).toBeNull()
    },
  )
})
