<script setup lang="ts">
import { computed, onScopeDispose, ref, watch } from 'vue'
import { list, problem } from '../discovery/boundary'
import {
  newToken,
  receipt,
  submitIssue,
  withdrawIssue,
  type IssueKind,
  type Receipt,
} from '../discovery/issues'

const props = defineProps<{ noticeId?: string; version?: number; link?: boolean }>()
const heading = computed(() => (props.link ? '提交公开活动链接' : '报告失效、错误或重复'))
const storageKey = computed(
  () => `notifai:issue:v1:${props.link ? 'links' : `notice:${props.noticeId}`}`,
)
const kind = ref<IssueKind>('incorrect')
const note = ref('')
const url = ref('')
const receipts = ref<Receipt[]>([])
const status = ref('')
const error = ref('')
const busy = ref(false)
let active: AbortController | undefined
let token = ''
watch([kind, note, url], () => {
  token = ''
  error.value = ''
})
watch(
  [storageKey, () => props.version],
  () => {
    active?.abort()
    busy.value = false
    error.value = status.value = token = note.value = url.value = ''
    kind.value = 'incorrect'
    try {
      receipts.value = list(
        JSON.parse(sessionStorage.getItem(storageKey.value) ?? '[]'),
        200,
        receipt,
        (item) => item.id,
      )
    } catch {
      receipts.value = []
    }
  },
  { immediate: true },
)
onScopeDispose(() => active?.abort())

async function send(item?: Receipt) {
  if (busy.value) return
  busy.value = true
  status.value = error.value = ''
  active = new AbortController()
  const { signal } = active
  try {
    if (item) {
      await withdrawIssue(item, signal)
      if (signal.aborted) return
      receipts.value = receipts.value.filter((r) => r.id !== item.id)
      status.value = '已撤回提交内容。已完成的维护操作不会自动撤销。'
    } else {
      token ||= newToken()
      const result = await submitIssue(
        {
          kind: props.link ? 'link' : kind.value,
          noticeId: props.noticeId,
          version: props.version,
          note: note.value.trim(),
          url: url.value.trim(),
        },
        token,
        signal,
      )
      if (signal.aborted) return
      receipts.value.unshift(result)
      status.value = '已提交，等待人工核对。'
      note.value = url.value = token = ''
    }
    try {
      sessionStorage.setItem(storageKey.value, JSON.stringify(receipts.value))
    } catch {
      status.value += ' 浏览器无法保存凭证，离开本页后将不能撤回。'
    }
  } catch (reason) {
    if (!signal.aborted) error.value = problem(reason)
  } finally {
    if (!signal.aborted) busy.value = false
  }
}
</script>

<template>
  <component :is="link ? 'details' : 'div'" class="report-issue">
    <summary v-if="link">{{ heading }}</summary>
    <form method="post" :aria-label="heading" @submit.prevent="send()">
      <p v-if="link">支持学校官网或公众号公开短链接，提交后由人工审核。</p>
      <v-text-field
        v-if="link"
        v-model="url"
        label="公开原文链接（必填）"
        type="url"
        name="url"
        required
        :disabled="busy"
        maxlength="2048"
        autocorrect="off"
        autocapitalize="none"
        :spellcheck="false"
        hint="使用 https:// 开头的文章地址，去掉 ? 参数和 # 片段。"
        persistent-hint
      />
      <v-radio-group
        v-else
        v-model="kind"
        label="问题类型"
        name="kind"
        :disabled="busy"
        hide-details
        inline
      >
        <v-radio label="原文失效" value="invalid" />
        <v-radio label="信息错误" value="incorrect" />
        <v-radio label="重复收录" value="duplicate" />
      </v-radio-group>
      <v-text-field
        v-model="note"
        name="note"
        label="补充说明（选填）"
        maxlength="300"
        counter="300"
        :disabled="busy"
        hint="请勿填写个人信息、私密内容或链接。"
        persistent-hint
      />
      <p class="text-body-medium">匿名提交，只供维护人员核对。撤回凭证仅保留在当前标签页。</p>
      <v-btn type="submit" variant="tonal" color="primary" min-height="44" :disabled="busy">
        {{ link ? '提交链接' : '提交纠错' }}
      </v-btn>
    </form>
    <p v-if="error" role="alert">{{ error }}</p>
    <p role="status">{{ busy ? '正在处理…' : status }}</p>
    <div v-for="item in receipts" :key="item.id" class="receipt">
      <span>回执 {{ item.id.slice(0, 8) }}</span>
      <v-btn
        variant="text"
        type="button"
        min-height="44"
        :disabled="busy"
        :aria-label="`撤回提交 ${item.id.slice(0, 8)}`"
        @click="send(item)"
        >撤回提交</v-btn
      >
    </div>
  </component>
</template>

<style scoped>
.report-issue {
  overflow-wrap: anywhere;
}
summary {
  cursor: pointer;
  padding-block: 0.75rem;
  font-weight: 600;
}
form {
  display: grid;
  grid-template-columns: minmax(0, 1fr);
  gap: 0.85rem;
  padding-block: 0.5rem;
}
form > .v-btn {
  justify-self: end;
}
details form > .v-btn {
  justify-self: start;
}
.receipt {
  display: flex;
  align-items: center;
  gap: 0.75rem;
  flex-wrap: wrap;
}
</style>
