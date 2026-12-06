<script setup lang="ts">
import { computed, nextTick, onDeactivated, ref, shallowRef, useId, watch } from 'vue'
import { useRecommendationFeedbackStore } from '../stores/recommendationFeedback'
import { getNoticeCategoryName, type NoticeCategoryKey, type NoticeItem } from '../types/notice'
import type { RecommendationDismissalReasons } from '../utils/accountApi'

const props = defineProps<{ userId: string | null }>()
const feedback = useRecommendationFeedbackStore()
const titleId = useId()
const helpId = useId()
const dialog = ref<HTMLDialogElement | null>(null)
const notice = shallowRef<NoticeItem | null>(null)
const source = ref(false)
const categories = ref<NoticeCategoryKey[]>([])
const useKeyword = ref(false)
const keyword = ref('')
const other = ref(false)
const saving = ref(false)
const error = ref(false)
const dismissed = computed(() => notice.value != null && feedback.interests[notice.value.id] === 'not_interested')
const canSubmit = computed(() => useKeyword.value ? !!keyword.value.trim() : source.value || categories.value.length > 0 || other.value)

async function open(target: NoticeItem): Promise<void> {
  if (saving.value || dialog.value?.open || !props.userId || !feedback.enabled) return
  notice.value = target
  source.value = useKeyword.value = other.value = error.value = false
  categories.value = []
  keyword.value = ''
  await nextTick()
  if (notice.value === target && props.userId && feedback.enabled) dialog.value?.showModal()
}

function close(): void {
  dialog.value?.close()
  notice.value = null
}

async function save(interest: 'not_interested' | null, reasons?: RecommendationDismissalReasons): Promise<void> {
  const target = notice.value
  if (!target || !props.userId || saving.value) return
  saving.value = true
  error.value = false
  const saved = await feedback.save(props.userId, target.id, interest, reasons)
  saving.value = false
  if (notice.value !== target) return
  if (saved) close()
  else error.value = true
}

function submit(): void {
  if (!canSubmit.value) return
  void save('not_interested', {
    source: source.value || undefined,
    categories: categories.value.length ? categories.value : undefined,
    keyword: useKeyword.value ? keyword.value.trim() : undefined,
    other: other.value || undefined,
  })
}

watch([() => props.userId, () => feedback.enabled], close)
onDeactivated(close)
defineExpose({ open })
</script>

<template>
  <dialog
    ref="dialog"
    class="dismissal-dialog"
    :aria-labelledby="titleId"
    :aria-describedby="helpId"
    @cancel="saving && $event.preventDefault()"
  >
    <h1 :id="titleId" class="text-title-large mb-2" tabindex="-1" autofocus>为什么不感兴趣？</h1>
    <p :id="helpId" class="text-body-medium mb-2">
      {{ dismissed ? '可多选；再次提交会替换这条通知上次选择的原因。' : '可多选。只影响个性化推荐，不影响普通通知。' }}
    </p>
    <form @submit.prevent="submit">
      <fieldset v-if="notice" :disabled="saving" class="dismissal-options">
        <legend class="sr-only">不感兴趣的原因</legend>
        <label><input v-model="source" type="checkbox" /> 来源：{{ notice.source }}</label>
        <label v-for="category in notice.categories" :key="category">
          <input v-model="categories" type="checkbox" :value="category" />
          分类：{{ getNoticeCategoryName(category) }}
        </label>
        <label><input v-model="useKeyword" type="checkbox" /> 某个关键词</label>
        <label v-if="useKeyword" class="dismissal-keyword">
          <span class="text-body-medium">关键词（匹配标题或摘要）</span>
          <input v-model="keyword" type="text" maxlength="80" required />
        </label>
        <label><input v-model="other" type="checkbox" /> 其他</label>
      </fieldset>
      <p v-if="saving" role="status" class="text-body-medium">正在保存反馈…</p>
      <p v-if="error" role="alert" class="text-error text-body-medium">未能保存反馈，请重试。</p>
      <div class="dismissal-actions">
        <v-btn type="button" variant="text" height="44" :disabled="saving" @click="close">取消</v-btn>
        <v-btn v-if="dismissed" type="button" variant="text" height="44" :disabled="saving" @click="save(null)">撤销反馈</v-btn>
        <v-btn v-else type="button" variant="text" height="44" :disabled="saving" @click="save('not_interested')">跳过原因</v-btn>
        <v-btn type="submit" color="primary" height="44" :disabled="saving || !canSubmit">提交</v-btn>
      </div>
    </form>
  </dialog>
</template>

<style scoped>
.dismissal-dialog {
  box-sizing: border-box;
  inset: 0;
  margin: auto;
  inline-size: min(400px, calc(100% - 32px));
  max-block-size: calc(100dvb - 32px);
  overflow: auto;
  overscroll-behavior: contain;
  padding: 20px;
  border: 0;
  border-radius: 16px;
  background: rgb(var(--v-theme-surface));
  color: rgb(var(--v-theme-on-surface));
}

.dismissal-dialog::backdrop {
  background: rgba(0, 0, 0, 0.48);
  overflow: hidden;
  overscroll-behavior: contain;
}

.dismissal-options {
  min-inline-size: 0;
  border: 0;
  margin-block-end: 8px;
}

.dismissal-options label {
  display: flex;
  align-items: center;
  gap: 8px;
  min-block-size: 44px;
  overflow-wrap: anywhere;
}

.dismissal-options input[type='checkbox'] {
  appearance: auto;
  flex: none;
  inline-size: 18px;
  block-size: 18px;
  accent-color: rgb(var(--v-theme-primary));
}

.dismissal-options .dismissal-keyword {
  align-items: stretch;
  flex-direction: column;
  padding-inline-start: 26px;
}

.dismissal-keyword input {
  border: 1px solid currentColor;
  border-radius: 8px;
  padding: 8px;
  min-block-size: 44px;
}

.dismissal-actions {
  display: flex;
  flex-wrap: wrap;
  justify-content: flex-end;
  gap: 8px;
  margin-block-start: 8px;
}
</style>
