import type { NoticeItem } from '../types/notice'
import { activeDates, type AgendaTask } from '../utils/agenda'
import { shiftLocalDays } from '../utils/date'
import { beijingDay } from '../schedule/api'
import { weekRange } from './rules'

const statusWords = {
  none: /(?:还|尚)?(?:未|没有?|无)(?:添加|加入|设置|建|关联)?待办/u,
  open: /(?:还|尚)?(?:未|没有?|待)(?:办理|完成|办完|处理)|未办/u,
  done: /已(?:经)?(?:办理|完成|办完|处理)|已办/u,
}
const favoriteWords = /(?:我的?|已)?收藏(?:夹里?|过|了)?/u
const taskWords = /(?:我的?)?待办(?:事项)?/u
const periods =
  /(?:本周周末|下周周末|(?:本|这|下)?周末|本周|这周|下周|今天|明天|未来[七7]天)\s*(?:内)?(?:截止|到期|ddl)/iu

function range(word: string, today: string) {
  if (word.startsWith('今天')) return [today, today] as const
  if (word.startsWith('明天')) {
    const day = shiftLocalDays(today, 1)!
    return [day, day] as const
  }
  if (word.startsWith('未来')) return [today, shiftLocalDays(today, 6)!] as const
  return weekRange(word, today)
}

export interface PersonalIntent {
  favorite: boolean
  task: boolean
  status: keyof typeof statusWords | ''
  terms: string[]
  conditions: string[]
  dates: readonly [string, string] | null
}

export function personalIntent(q: string, today = beijingDay()): PersonalIntent {
  const conditions: string[] = []
  let text = q.trim().replace(/[，,、。]/gu, ' ')
  function take(pattern: RegExp, label?: string) {
    const word = text.match(pattern)?.[0]
    if (!word) return ''
    text = text.replace(word, ' ')
    conditions.push(label || word)
    return word
  }
  const favorite = !!take(favoriteWords, '已收藏')
  const status = take(statusWords.none, '未添加待办')
    ? 'none'
    : take(statusWords.open, '未办理')
      ? 'open'
      : take(statusWords.done, '已完成')
        ? 'done'
        : ''
  const task = !!take(taskWords, '待办')
  const period = take(periods)
  if (conditions.length) {
    text = text
      .trim()
      .replace(/^(?:帮我|查找|搜索|找出|查看|我的?|请问|有哪些)+/u, '')
      .replace(/(?:的)?(?:通知|事项)?(?:有哪些|是什么|吗)?[？?]?$/u, '')
      .replace(/(?:^|\s)(?:但是|但|且|并且|的|里|中)(?=\s|$)/gu, ' ')
      .replace(/(?:^|\s)的/gu, ' ')
  }
  const terms = [...new Set(text.trim().split(/\s+/u).filter(Boolean))]
  return { favorite, status, task, terms, conditions, dates: period ? range(period, today) : null }
}

export interface PersonalEntry {
  id: string
  noticeId: string | null
  favorite: boolean
  tasks: AgendaTask[]
  card?: NoticeItem
  note: string
  tags: string[]
}

export function personalEntries(
  ids: readonly string[],
  cards: ReadonlyMap<string, NoticeItem>,
  notes: Record<string, string>,
  tags: Record<string, string[]>,
  tasks: readonly AgendaTask[],
) {
  const entries = new Map<string, PersonalEntry>()
  for (let i = ids.length - 1; i >= 0; i--) {
    const id = ids[i]!
    entries.set(id, {
      id: `notice:${id}`,
      noticeId: id,
      favorite: true,
      tasks: [],
      card: cards.get(id),
      note: notes[`notice:${id}`] || '',
      tags: Object.hasOwn(tags, id) ? tags[id]! : [],
    })
  }
  for (const task of tasks) {
    const key = task.noticeId || `task:${task.id}`
    const entry = entries.get(key)
    if (entry) entry.tasks.push(task)
    else if (!task.hidden)
      entries.set(key, {
        id: task.noticeId ? `notice:${task.noticeId}` : key,
        noticeId: task.noticeId,
        favorite: false,
        tasks: [task],
        note: '',
        tags: [],
      })
  }
  return entries
}

export function personalMatches(
  entries: ReadonlyMap<string, PersonalEntry>,
  intent: PersonalIntent,
) {
  const { favorite, task, dates, status } = intent
  const terms = intent.terms.map((word) => word.toLowerCase())
  const results: { entry: PersonalEntry; tasks: AgendaTask[]; evidence: string[] }[] = []
  const inRange = (point: { date: string }) =>
    !!dates && point.date >= dates[0] && point.date <= dates[1]
  for (const entry of entries.values()) {
    if (favorite && !entry.favorite) continue
    if (status === 'none' && (!entry.favorite || entry.tasks.length)) continue
    const { card } = entry
    const byTask = task || (status !== '' && status !== 'none') || !entry.favorite
    const cardDate =
      dates &&
      !byTask &&
      (!card?.analysisStatus || card.analysisStatus === 'completed') &&
      card?.deadlineOccurrences?.find(inRange)
    const evidence = new Set<string>()
    const remaining = terms.filter((term) => {
      const label = card?.title.toLowerCase().includes(term)
        ? '标题'
        : card?.source.toLowerCase().includes(term)
          ? '来源'
          : card?.aiSummary.toLowerCase().includes(term)
            ? '摘要'
            : card?.coreAction.toLowerCase().includes(term)
              ? '事项'
              : entry.note.toLowerCase().includes(term)
                ? '收藏备注'
                : entry.tags.some((tag) => tag.toLowerCase().includes(term))
                  ? '标签'
                  : ''
      if (label) evidence.add(label)
      return !label
    })
    const tasks = entry.tasks.filter((item) => {
      if (item.hidden) return false
      if (status === 'open' && (item.completedAt || item.cancelled)) return false
      if (status === 'done' && !item.completedAt) return false
      if (
        dates &&
        !cardDate &&
        ((item.actionKind && !['registration', 'submission', 'window'].includes(item.actionKind)) ||
          !activeDates(item).some(inRange))
      )
        return false
      if (!remaining.length) return true
      const fields = [
        item.title,
        item.source,
        item.notes,
        item.location,
        ...item.actions,
        ...item.materials.map(({ text }) => text),
        ...item.deadlines.map(({ label }) => label),
      ]
        .join('\n')
        .toLowerCase()
      return remaining.every((word) => fields.includes(word))
    })
    if (!tasks.length && (byTask || remaining.length || (dates && !cardDate))) continue
    if (remaining.length) evidence.add('待办内容')
    if (cardDate) evidence.add(`截止 ${cardDate.date}`)
    else if (dates) {
      for (const item of tasks) {
        const point = activeDates(item).find(inRange)
        if (point) evidence.add(`${point.label} · ${point.date}`)
      }
    }
    results.push({ entry, tasks, evidence: [...evidence] })
  }
  return results
}
