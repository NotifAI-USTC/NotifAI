import { mount } from '@vue/test-utils'
import { defineComponent, h, nextTick } from 'vue'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { formatRemaining } from '../utils/date'
import { useToday } from './useToday'

const Harness = defineComponent({
  setup() {
    const today = useToday()
    return () => h('span', formatRemaining('2028-02-29', today.value))
  },
})

describe('useToday', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    vi.setSystemTime(new Date(2028, 1, 28, 23, 59, 59))
  })
  afterEach(() => {
    vi.useRealTimers()
  })

  it('shares a midnight tick until the last consumer leaves', async () => {
    const first = mount(Harness)
    const second = mount(Harness)
    expect(first.text()).toBe('剩 1 天')
    expect(vi.getTimerCount()).toBe(1)
    await vi.advanceTimersByTimeAsync(1000)
    expect(first.text()).toBe('今天截止')
    expect(second.text()).toBe('今天截止')
    first.unmount()
    await vi.advanceTimersByTimeAsync(24 * 60 * 60 * 1000)
    expect(second.text()).toBe('已过期')
    second.unmount()
    expect(vi.getTimerCount()).toBe(0)
  })

  it.each(['visibilitychange', 'pageshow', 'focus'])(
    'rechecks on %s after resume',
    async (event) => {
      const wrapper = mount(Harness)
      const target = event === 'visibilitychange' ? document : window
      vi.setSystemTime(new Date(2028, 2, 1, 15))
      target.dispatchEvent(new Event(event))
      await nextTick()
      expect(wrapper.text()).toBe('已过期')
      wrapper.unmount()
      target.dispatchEvent(new Event(event))
      expect(vi.getTimerCount()).toBe(0)
    },
  )
})
