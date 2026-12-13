import {
  check,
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
  available: boolean
  status: string
  generatedAt: string
  alerts: string[]
  metrics: Record<string, string | number | null>
}

const healthMessages = new Map(
  Object.entries({
    ok: '正常',
    partial: '部分成功',
    failed: '抓取失败',
    unavailable: '暂无抓取记录',
    no_success: '尚未成功',
    stale: '更新延迟',
    consecutive_failures: '连续失败',
    discarded: '有记录被丢弃',
    retry_pending: '有待重试记录',
    no_valid_records: '没有有效记录',
  }),
)

function count(value: unknown) {
  return value === null ? null : integer(value)
}

export function displayTime(value: string) {
  return new Date(value).toLocaleString('zh-CN', { hour12: false })
}

export async function fetchSourceDetail(id: string, signal: AbortSignal): Promise<SourceDetail> {
  const params = new URLSearchParams({ sourceId: sourceId(id) })
  const response = record(await request('/sources/status', signal, { params }))
  const [row] = list(response.items, 1, record)
  check(row && row.sourceId === id)
  const status = text(row.status)
  const coverage = row.analysisCoverage === null ? null : numberValue(row.analysisCoverage)
  const duration = row.durationSeconds === null ? null : numberValue(row.durationSeconds)
  const total = integer(row.noticeCount)
  check(
    (coverage === null || (coverage >= 0 && coverage <= 1)) && (duration === null || duration >= 0),
  )
  return {
    sourceId: id,
    name: text(row.name),
    group: text(row.group),
    available: flag(row.available),
    status: healthMessages.get(status) ?? status,
    generatedAt: displayTime(timestamp(response.generatedAt)),
    alerts: list(row.alerts, 40, (v) => healthMessages.get(text(v)) ?? text(v)),
    metrics: {
      在库通知: total,
      已分析: integer(row.analyzedCount, 0, total),
      分析覆盖率: coverage === null ? null : (coverage * 100).toFixed(1) + '%',
      最近尝试: row.lastAttemptAt === null ? null : displayTime(timestamp(row.lastAttemptAt)),
      最近成功: row.lastSuccessAt === null ? null : displayTime(timestamp(row.lastSuccessAt)),
      '距上次成功（秒）': count(row.freshnessSeconds),
      有效记录: count(row.validCount),
      丢弃记录: count(row.discardedCount),
      待重试: count(row.retryPending),
      连续失败: count(row.consecutiveFailures),
      '耗时（秒）': duration,
      退出码: row.exitCode === null ? null : integer(row.exitCode, Number.MIN_SAFE_INTEGER),
    },
  }
}
