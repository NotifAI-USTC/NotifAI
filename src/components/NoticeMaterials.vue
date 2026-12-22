<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useAgenda } from '../composables/useAgenda'
import { actionable, type Action, type Session } from '../schedule/api'
import type { NoticeItem } from '../types/notice'
import { materialKey, missingMaterials, noticeMaterials, type AgendaTask } from '../utils/agenda'
import { actionTime } from './detailSchedule'

const props = defineProps<{
  notice: NoticeItem
  articleText: string
  sessions: Session[]
  selectedAction: string
  fresh: boolean
}>()
const emit = defineEmits<{ locate: [quote: string] }>()
const agenda = useAgenda()
const selected = ref<string[]>([])
const destination = ref('')
const feedback = ref('')
const savedId = ref('')
const source = computed(() => noticeMaterials(props.notice))
const expanded = ref(false)
const linked = computed(() =>
  agenda.snapshot.tasks.filter((task) => task.noticeId === props.notice.id),
)
interface Choice {
  key: string
  label: string
  task?: AgendaTask
  join?: { action: Action; session: Session }
}
const choices = computed(() => {
  const items: Choice[] = []
  const used = new Set<string>()
  for (const task of linked.value) {
    if (task.actionId) used.add(task.actionId)
    const session = props.sessions.find((entry) => entry.id === task.sessionId)
    const action = session?.actions.find((entry) => entry.id === task.actionId)
    if (task.cancelled || (session && (session.status !== 'active' || action?.status !== 'active')))
      continue
    const label = [
      task.title,
      task.actionId ? task.deadlines[0]?.label : '个人事项',
      task.hidden ? '已隐藏' : task.completedAt ? '已完成' : '',
    ]
      .filter(Boolean)
      .join(' · ')
    items.push({ key: task.id, label, task })
  }
  if (!linked.value.some((task) => !task.actionId))
    items.push({ key: '', label: '新建个人待办（不带日期）' })
  for (const session of props.sessions) {
    if (session.status !== 'active' || session.noticeId !== props.notice.id) continue
    for (const action of session.actions) {
      if (!actionable(action) || used.has(action.id)) continue
      items.push({
        key: `action:${action.id}`,
        label: `加入${action.label} · ${actionTime(action)} ${action.audience}`,
        join: { action, session },
      })
    }
  }
  return items
})
const target = computed(() => choices.value.find((entry) => entry.key === destination.value))
watch(choices, (options) => {
  if (!target.value) {
    selected.value = []
    feedback.value = savedId.value = ''
    destination.value = options[0]?.key ?? ''
  }
})
const existing = computed(
  () => new Set(target.value?.task?.materials.map((item) => materialKey(item.text))),
)
const differences = computed(() => {
  const task = target.value?.task
  if (!task?.materialProposal || !task.materialBase) return null
  return {
    added: missingMaterials(task.materialProposal, task.materialBase),
    removed: missingMaterials(task.materialBase, task.materialProposal),
  }
})
watch(
  [() => agenda.scope, () => props.notice, () => props.selectedAction],
  () => {
    selected.value = []
    feedback.value = savedId.value = ''
    const linkedAction = choices.value.find(
      (entry) => entry.task?.actionId === props.selectedAction,
    )
    destination.value = linkedAction?.key ?? choices.value[0]?.key ?? ''
  },
  { immediate: true },
)
watch(
  [() => props.notice, () => props.fresh, () => agenda.ready],
  ([notice, fresh, ready]) => {
    if (fresh && ready && source.value.complete) agenda.checkMaterials(notice)
  },
  { immediate: true },
)

// Only explicit, unambiguous wording in a matching clause supports a label.
// Never promote an AI-only description or an attachment name to a requirement.
function evidence(name: string) {
  const body = props.articleText
  const key = name
    .replace(/^(?:必交|必需|选交|可选)[：:]\s*/, '')
    .replace(/[（(](?:必交|必需|选交|可选)[)）]$/, '')
    .trim()
  const index = key ? body.indexOf(key) : -1
  if (index < 0) return { label: '待核对', quote: '' }
  const left =
    body
      .slice(Math.max(0, index - 96), index)
      .split(/[。；;，,、！？\n]/)
      .at(-1) ?? ''
  const right =
    body.slice(index + key.length, index + key.length + 96).split(/[。；;，,、！？\n]/)[0] ?? ''
  const quote = (left + key + right).trim()
  const optional = /可选|选交|自愿提交|非必交|非必需|可不提交|选填/.test(quote)
  const required =
    /必交|必需|必须(?:提交|提供|上传)|须(?:提交|提供|上传)|需(?:提交|提供|上传)/.test(
      quote.replace(/非必交|非必需/g, ''),
    )
  const uncertain =
    /无需|不需|不必|不须|免交|如有|若|符合|仅限|不再|或|任选|除外|不得|不要求|并非|不是/.test(
      quote,
    ) || body.includes(key, index + key.length)
  return {
    label: uncertain || required === optional ? '待核对' : required ? '必交' : '可选',
    quote,
  }
}
const rows = computed(() =>
  source.value.names.map((name) => ({ name, key: materialKey(name), ...evidence(name) })),
)

function importSelected() {
  const choice = target.value
  if (!agenda.ready || !choice || !selected.value.length) return
  const result = choice.join
    ? {
        id: agenda.addAction(
          choice.join.session,
          choice.join.action,
          false,
          props.notice,
          selected.value,
        ),
      }
    : agenda.importMaterials(props.notice, selected.value, choice.task)
  if (!result?.id) {
    feedback.value = agenda.error || '导入失败，请核对待办后重试。'
    return
  }
  destination.value = savedId.value = result.id
  feedback.value =
    'count' in result && result.count === 0 ? '所选材料已在清单中。' : '已导入本机清单。'
  selected.value = []
}
</script>

<template>
  <details
    v-if="source.names.length || linked.some((task) => task.materialProposal)"
    class="materials"
    @toggle="expanded = ($event.currentTarget as HTMLDetailsElement).open"
  >
    <summary>
      材料清单（{{ source.names.length }}）<span
        v-if="linked.some((task) => task.materialProposal)"
      >
        · 材料有变</span
      >
    </summary>
    <form v-if="expanded" aria-label="导入本机材料清单" @submit.prevent="importSelected">
      <p>勾选要导入的材料。必交与可选按原文措辞标注，请核对适用条件和附件。</p>
      <label v-if="choices.length > 1 || !target" class="destination"
        >导入到
        <select v-model="destination" name="destination" @change="feedback = savedId = ''">
          <option v-for="choice in choices" :key="choice.key" :value="choice.key">
            {{ choice.label }}
          </option>
        </select>
      </label>
      <p v-if="target">{{ target.label }}{{ target.join ? ' · 同时开启自动提醒' : '' }}</p>
      <p v-else role="status">目标事项已变更，请重新选择。</p>
      <div v-if="differences" class="revision">
        <strong>材料有变</strong>
        <p v-if="differences.added.length">新版新增 · {{ differences.added.join('、') }}</p>
        <p v-if="differences.removed.length">
          新版未列出 · {{ differences.removed.join('、') }}。本机清单仍保留。
        </p>
      </div>
      <fieldset v-if="rows.length">
        <legend class="sr-only">勾选要导入的材料</legend>
        <div v-for="row in rows" :key="row.key" class="material">
          <label>
            <input v-model="selected" type="checkbox" name="materials" :value="row.name" />
            <span
              >{{ row.name }} · <strong>{{ row.label }}</strong
              >{{ existing.has(row.key) ? ' · 已在清单' : '' }}</span
            >
          </label>
          <blockquote v-if="row.quote">{{ row.quote }}</blockquote>
          <p v-else class="hint">未匹配到原句，请核对原文或附件。</p>
          <v-btn
            v-if="row.quote"
            type="button"
            variant="text"
            color="primary"
            min-height="44"
            :aria-label="`核对材料原句：${row.name}`"
            @click="emit('locate', row.quote)"
            >核对材料原句</v-btn
          >
        </div>
      </fieldset>
      <div class="d-flex flex-wrap ga-2">
        <v-btn
          v-if="rows.length"
          type="submit"
          color="primary"
          variant="tonal"
          min-height="44"
          :disabled="!agenda.ready || !target || !selected.length"
          >导入本机清单（{{ selected.length }}）</v-btn
        >
        <v-btn
          v-if="savedId || target?.task"
          :to="{ path: '/agenda', query: { task: savedId || target?.task?.id } }"
          color="primary"
          variant="text"
          min-height="44"
          >查看本机清单</v-btn
        >
      </div>
      <p role="status">
        {{ agenda.ready ? feedback : agenda.error || '身份尚未确认，暂不能保存本机清单。' }}
      </p>
    </form>
  </details>
</template>

<style scoped>
@layer notifai-components {
  .materials {
    border-block-start: var(--panel-line);
    margin-block-start: 8px;
  }
  summary {
    font-weight: 650;
    min-height: 44px;
    cursor: pointer;
    padding-block: 10px;
  }
  summary span,
  .revision {
    color: rgb(var(--v-theme-warning));
  }
  form {
    display: grid;
    gap: 8px;
    grid-template-columns: minmax(0, 1fr);
  }
  .destination {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    gap: 4px;
  }
  select {
    appearance: auto;
    color: inherit;
    background: rgb(var(--v-theme-surface));
    border: 1px solid var(--muted-ink);
    border-radius: 8px;
    min-width: 0;
    padding: 8px;
    font-size: 1rem;
    min-height: 44px;
  }
  fieldset {
    min-width: 0;
    border: 0;
  }
  .material {
    padding-block: 4px;
    border-block-start: var(--panel-line);
  }
  .material label {
    display: flex;
    align-items: center;
    gap: 10px;
    cursor: pointer;
    min-height: 48px;
  }
  input {
    flex: none;
    width: 1.2rem;
    height: 1.2rem;
    accent-color: rgb(var(--v-theme-primary));
  }
  blockquote,
  .hint {
    padding-inline-start: 12px;
    border-inline-start: 3px solid rgb(var(--v-theme-primary));
    color: var(--muted-ink);
    font-size: 0.875rem;
  }
  .materials :deep(.v-btn) {
    max-width: 100%;
    height: auto;
    white-space: normal;
  }
  .materials :deep(.v-btn__content) {
    min-width: 0;
    white-space: normal;
  }
}
</style>
