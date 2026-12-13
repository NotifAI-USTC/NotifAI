import { expect, it } from 'vitest'
import type { NoticeItem } from '../types/notice'
import { orderFeed } from './feedOrder'

it('keeps a recommendation-only pin, choosing the newest revision once', () => {
  const notice = (id: string, revision = 1) => ({ id, revision } as NoticeItem)
  const result = orderFeed([notice('ordinary'),notice('duplicate')], [notice('pin'),notice('duplicate',3)], [notice('first'),notice('duplicate')], ['pin','first'])
  expect(result).toEqual([notice('first'),notice('pin'),notice('duplicate',3),notice('ordinary')])
})
