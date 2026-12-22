import { flushPromises, mount } from '@vue/test-utils'
import { createPinia, disposePinia, setActivePinia } from 'pinia'
import { expect, it, onTestFinished, vi } from 'vitest'
import { useAccountStore } from '../stores/account'
import { useUserSettingsStore } from '../stores/userSettings'
import { recordSearchHistory, loadSearchHistory } from '../utils/searchHistory'
import AccountSettingsPanel from './AccountSettingsPanel.vue'

const slot = { template: '<div><slot /></div>' }
const stubs = {
  VCard: slot, VCardTitle: slot, VCardText: slot, VCardActions: slot, VDivider: true,
  VBtn: { template: '<button><slot /></button>' },
  VDialog: { props: ['modelValue'], template: '<div v-if="modelValue"><slot /></div>' },
  VTextField: { props: ['modelValue'], emits: ['update:modelValue'],
    template: '<input :value="modelValue" @input="$emit(\'update:modelValue\', $event.target.value)" />' },
}

function setup() {
  const pinia = createPinia()
  setActivePinia(pinia)
  const account = useAccountStore()
  account.user = { id: 'a'.repeat(32), username: 'alice', displayName: 'Alice' }
  account.cloudReady = true
  const settings = useUserSettingsStore()
  const wrapper = mount(AccountSettingsPanel, { global: { plugins: [pinia], stubs } })
  async function click(label: string) {
    const button = wrapper.findAll('button').find((btn) => btn.text() === label)
    if (!button) throw new Error(`未找到按钮 ${label}`)
    await button.trigger('click')
    await flushPromises()
  }
  onTestFinished(() => { wrapper.unmount(); disposePinia(pinia) })
  return { account, settings, wrapper, click }
}

it('keeps local histories on cancel and clears them independently of favorites and synced settings', async () => {
  const { account, settings, click } = setup()
  const save = vi.spyOn(account, 'scheduleSave')
  settings.markRead('a')
  recordSearchHistory('校历')
  await click('清空已读历史')
  await click('取消')
  expect(settings.readIds).toEqual(['a'])
  await click('清空已读历史')
  await click('确认清空已读历史')
  expect(settings.readIds).toEqual([])
  expect(loadSearchHistory()).toEqual(['校历'])
  await click('清空搜索历史')
  await click('确认清空搜索历史')
  expect(loadSearchHistory()).toEqual([])
  expect(save).not.toHaveBeenCalled()
})

it('discards another account’s session list and open confirmation on an identity change', async () => {
  const { account, wrapper, click } = setup()
  vi.spyOn(account, 'listSessions').mockResolvedValue([
    { current: false, createdAt: '2026-08-01T00:00:00Z', expiresAt: '2026-08-21T00:00:00Z' },
  ])
  await click('查看登录会话')
  expect(wrapper.get('li').text()).toContain('其他会话')
  await click('清空搜索历史')
  expect(wrapper.text()).toContain('确认清空搜索历史')
  account.user = { id: 'b'.repeat(32), username: 'bob', displayName: 'Bob' }
  await flushPromises()
  expect(wrapper.find('li').exists()).toBe(false)
  expect(wrapper.text()).not.toContain('确认清空搜索历史')
})

it('does not send deletion until the account owner types the exact confirmation', async () => {
  const { account, wrapper, click } = setup()
  vi.spyOn(account, 'beginDelete').mockResolvedValue('2030-01-01T00:00:00Z')
  const remove = vi.spyOn(account, 'deleteSelf').mockResolvedValue(undefined)
  await click('删除本人账号')
  await wrapper.get('input').setValue('delete')
  await click('确认删除本人账号')
  expect(remove).not.toHaveBeenCalled()
  await wrapper.get('input').setValue('DELETE')
  await click('确认删除本人账号')
  expect(remove).toHaveBeenCalledWith('DELETE')
})
