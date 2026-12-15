import { normalizeTrustedNoticeUrl } from '../utils/validation'
import {
  check,
  day,
  flag,
  integer,
  list,
  numberValue,
  record,
  request,
  sourceId,
  text,
  timestamp,
} from './boundary'

export interface SourceDetail {
  sourceId: string
  name: string
  group: string
  scope: string
  channel: string
  homepage: string
  available: boolean
  status: string
  generatedAt: string
  alerts: string[]
  delayed: boolean
  partialAnalysis: boolean
  latest: string
  success: string
  interval: string
  scheduled: boolean
  onTime: boolean
  metrics: Record<string, string | number | null>
}

const healthMessages: Record<string, string> = {
  ok: '检查成功',
  partial: '部分采集失败',
  failed: '采集失败',
  timeout: '采集超时',
  unavailable: '暂无检查记录',
  no_success: '尚未成功',
  stale: '更新可能延迟',
  consecutive_failures: '连续失败',
  discarded: '有记录被丢弃',
  retry_pending: '有待重试记录',
  no_valid_records: '没有有效记录',
}
const channels: Record<string, string> = {
  website: '官网',
  wechat: '公众号',
  submission: '主办方供稿',
}
const formatter = new Intl.DateTimeFormat('zh-CN', {
  timeZone: 'Asia/Shanghai',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
})

export function displayTime(value: string) {
  return formatter.format(new Date(value))
}

function count(value: unknown) {
  return value == null ? null : integer(value)
}

function coverage(value: unknown) {
  if (value == null) return null
  const ratio = numberValue(value)
  check(ratio >= 0 && ratio <= 1)
  return (ratio * 100).toFixed(1) + '%'
}

function cadence(seconds: number | null, partner: boolean) {
  if (!seconds) return partner ? '按供稿更新' : '周期未公布'
  if (seconds % 86400 === 0) return `约每 ${seconds / 86400} 天`
  if (seconds % 3600 === 0) return `约每 ${seconds / 3600} 小时`
  return seconds % 60 === 0 ? `约每 ${seconds / 60} 分钟` : `约每 ${seconds} 秒`
}

function parseDetail(value: unknown, generatedAt: string): SourceDetail {
  const row = record(value)
  const id = sourceId(row.sourceId)
  const status = text(row.status)
  const available = flag(row.available)
  const duration = row.durationSeconds === null ? null : numberValue(row.durationSeconds)
  check(duration === null || duration >= 0)
  const total = integer(row.noticeCount)
  const analyzed = integer(row.analyzedCount, 0, total)
  const partner = id.startsWith('partner:')
  const key = text(row.channel ?? (partner ? 'submission' : 'website'))
  const channel = channels[key]
  check(Object.hasOwn(channels, key) && channel)
  const seconds =
    row.expectedIntervalSeconds == null ? null : integer(row.expectedIntervalSeconds, 1)
  const changed = row.hasUpdates == null ? null : flag(row.hasUpdates)
  const alerts = list(row.alerts, 40, (item) => text(item))
  const delayed = alerts.includes('stale') || alerts.includes('consecutive_failures')
  const freshness = count(row.freshnessSeconds)
  const checked = integer(row.postersChecked ?? 0)
  const recognized = integer(row.postersRecognized ?? 0, 0, checked)
  const valid = count(row.validSessions)
  const independent = count(row.independentSessions)
  check(independent === null || (valid !== null && independent <= valid))
  const success = row.lastSuccessAt === null ? '' : timestamp(row.lastSuccessAt)
  const noChange =
    status === 'ok' && (changed === false || (changed === null && row.validCount === 0))
  return {
    sourceId: id,
    name: text(row.name),
    group: text(row.group),
    scope: text(row.scope ?? row.name),
    homepage: normalizeTrustedNoticeUrl(text(row.homepage ?? '', 4096, true)) ?? '',
    channel,
    available,
    status: !available
      ? '暂无检查记录'
      : noChange
        ? '暂无新发布'
        : Object.hasOwn(healthMessages, status)
          ? healthMessages[status]!
          : '采集失败',
    generatedAt,
    delayed,
    partialAnalysis: analyzed < total,
    alerts: alerts.map((v) => (Object.hasOwn(healthMessages, v) ? healthMessages[v]! : '待核对')),
    latest: row.latestArticleDate == null ? '' : day(row.latestArticleDate),
    success,
    interval: cadence(seconds, partner),
    scheduled: !!seconds,
    onTime: !!seconds && freshness !== null && freshness <= seconds && !!success,
    metrics: {
      失败类别: row.failureCategory == null ? null : text(row.failureCategory),
      待重试: count(row.retryPending),
      正文可用率: coverage(row.bodyCoverage),
      图片识别: checked ? `${recognized} / ${checked} 张已识别` : '暂无有效检测记录',
      分析覆盖率: coverage(row.analysisCoverage),
      在库通知: total,
      已分析: analyzed,
      有效场次: valid,
      独立场次: independent,
      ...(partner && { 本批新增独立场次: count(row.addedSessions) }),
      最近尝试: row.lastAttemptAt === null ? null : displayTime(timestamp(row.lastAttemptAt)),
      最近成功: success ? displayTime(success) : null,
      '距上次成功（秒）': freshness,
      有效记录: count(row.validCount),
      丢弃记录: count(row.discardedCount),
      连续失败: count(row.consecutiveFailures),
      '耗时（秒）': duration,
      退出码: row.exitCode === null ? null : integer(row.exitCode, Number.MIN_SAFE_INTEGER),
    },
  }
}

export async function fetchSourceHealth(signal: AbortSignal, id?: string): Promise<SourceDetail[]> {
  const params = id === undefined ? undefined : new URLSearchParams({ sourceId: sourceId(id) })
  const response = record(await request('/sources/status', signal, { params }))
  const generatedAt = displayTime(timestamp(response.generatedAt))
  const items = list(
    response.items,
    id === undefined ? 2000 : 1,
    (v) => parseDetail(v, generatedAt),
    (item) => item.sourceId,
  )
  check(id === undefined || items[0]?.sourceId === id)
  return items
}

export async function fetchSourceDetail(id: string, signal: AbortSignal): Promise<SourceDetail> {
  const [row] = await fetchSourceHealth(signal, id)
  check(row)
  return row
}
