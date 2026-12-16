import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../services/notice_content.dart';
import 'models.dart';
import 'notice_repository.dart';

const _messages = {
  'ok': '检查成功',
  'partial': '部分采集失败',
  'failed': '采集失败',
  'timeout': '采集超时',
  'unavailable': '暂无检查记录',
  'no_success': '尚未成功',
  'stale': '更新可能延迟',
  'consecutive_failures': '连续失败',
  'discarded': '有记录被丢弃',
  'retry_pending': '有待重试记录',
  'no_valid_records': '没有有效记录',
};
const _channels = {'website': '官网', 'wechat': '公众号', 'submission': '主办方供稿'};
final _sourceId = RegExp(
  r'^(?:[a-zA-Z0-9_][a-zA-Z0-9_-]{0,79}|partner:(?:official|api):[a-z][a-z0-9_-]{0,47}:[a-z][a-z0-9_-]{0,47})$',
);
final _control = RegExp(r'\p{Cc}', unicode: true);

String _id(Object? value) {
  if (value is! String || !_sourceId.hasMatch(value)) {
    throw const DataValidationException('来源标识无效');
  }
  return value;
}

String _text(Object? value) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > 200 ||
      _control.hasMatch(value)) {
    throw const DataValidationException('来源文本无效');
  }
  return value;
}

bool _flag(Object? value) {
  if (value is! bool) throw const DataValidationException('来源标记无效');
  return value;
}

num _number(Object? value, {num? max}) {
  if (value is! num ||
      !value.isFinite ||
      value < 0 ||
      (max != null && value > max)) {
    throw const DataValidationException('来源统计值无效');
  }
  return value;
}

num _coverage(Object? value) => _number(value, max: 1);

int _exitCode(Object? value) {
  if (value is! int || value.abs() > 9007199254740991) {
    throw const DataValidationException('退出码无效');
  }
  return value;
}

DateTime _time(Object? value) {
  final stamp = validatedTimestamp(value);
  if (stamp == null) throw const DataValidationException('统计时间缺失');
  // The status endpoint reports UTC, including legacy timestamps without an offset.
  return DateTime.parse(
    RegExp(r'(?:Z|[+-]\d\d:?\d\d)$').hasMatch(stamp) ? stamp : '${stamp}Z',
  );
}

String _day(Object? value) {
  final day = _text(value);
  parseDateOnly(day);
  return day;
}

String? _homepage(Object? value) {
  if (value is! String || value.length > 4096) {
    throw const DataValidationException('官网地址无效');
  }
  final uri = safeHttpUri(value, trusted: true);
  return uri != null && isValidHttpUri(uri) ? uri.toString() : null;
}

List<String> _alerts(Object? value) {
  if (value is! List || value.length > 40) {
    throw const DataValidationException('来源告警无效');
  }
  return [for (final code in value) _messages[_text(code)] ?? '待核对'];
}

String _failure(Object? value) {
  final category = _text(value);
  const known = {'采集超时', '通知保存失败', '未能读取采集结果', '部分正文未能获取', '部分通知未能读取', '采集失败'};
  return known.contains(category) ? category : _messages[category] ?? '待核对';
}

// Nullable fields in SourceStatusItem still have to be present in the response.
extension on Map<String, dynamic> {
  T? nullable<T>(String key, T Function(Object?) parse) {
    if (!containsKey(key)) throw DataValidationException('缺少来源字段 $key');
    return this[key] == null ? null : parse(this[key]);
  }
}

class SourceStatus {
  SourceStatus._(Map<String, dynamic> row)
    : sourceId = _id(row['sourceId']),
      name = _text(row['name']),
      group = _text(row['group']),
      scope = _text(row['scope']),
      channel =
          _channels[_text(row['channel'])] ??
          (throw const DataValidationException('渠道无效')),
      homepage = _homepage(row['homepage']),
      available = _flag(row['available']),
      _status = _text(row['status']),
      alerts = _alerts(row['alerts']),
      expectedIntervalSeconds = row.nullable(
        'expectedIntervalSeconds',
        validatedCount,
      ),
      latestArticleDate = row.nullable('latestArticleDate', _day),
      lastAttemptAt = row.nullable('lastAttemptAt', _time),
      lastSuccessAt = row.nullable('lastSuccessAt', _time),
      freshnessSeconds = row.nullable('freshnessSeconds', validatedCount),
      hasUpdates = row.nullable('hasUpdates', _flag),
      failureCategory = row.nullable('failureCategory', _failure),
      bodyCoverage = row.nullable('bodyCoverage', _coverage),
      analysisCoverage = row.nullable('analysisCoverage', _coverage),
      noticeCount = validatedCount(row['noticeCount']),
      analyzedCount = validatedCount(row['analyzedCount']),
      postersChecked = validatedCount(row['postersChecked']),
      postersRecognized = validatedCount(row['postersRecognized']),
      validSessions = row.nullable('validSessions', validatedCount),
      independentSessions = row.nullable('independentSessions', validatedCount),
      addedSessions = row.nullable('addedSessions', validatedCount),
      validCount = row.nullable('validCount', validatedCount),
      discardedCount = row.nullable('discardedCount', validatedCount),
      retryPending = row.nullable('retryPending', validatedCount),
      consecutiveFailures = row.nullable('consecutiveFailures', validatedCount),
      durationSeconds = row.nullable('durationSeconds', _number),
      exitCode = row.nullable('exitCode', _exitCode) {
    if (expectedIntervalSeconds == 0 ||
        analyzedCount > noticeCount ||
        postersRecognized > postersChecked ||
        (independentSessions != null &&
            independentSessions! > (validSessions ?? -1))) {
      throw const DataValidationException('来源统计不一致');
    }
  }

  final String sourceId, name, group, scope, channel, _status;
  final String? homepage, latestArticleDate, failureCategory;
  final DateTime? lastAttemptAt, lastSuccessAt;
  final bool available;
  final bool? hasUpdates;
  final List<String> alerts;
  final num? bodyCoverage, analysisCoverage, durationSeconds;
  final int noticeCount, analyzedCount, postersChecked, postersRecognized;
  final int? expectedIntervalSeconds,
      freshnessSeconds,
      validCount,
      discardedCount,
      retryPending,
      consecutiveFailures,
      exitCode,
      validSessions,
      independentSessions,
      addedSessions;

  bool get partner => sourceId.startsWith('partner:');
  bool get onTime =>
      expectedIntervalSeconds != null &&
      lastSuccessAt != null &&
      freshnessSeconds != null &&
      freshnessSeconds! <= expectedIntervalSeconds!;
  bool get delayed =>
      alerts.contains(_messages['stale']) ||
      alerts.contains(_messages['consecutive_failures']);

  String get status {
    if (!available) return '暂无检查记录';
    if (_status == 'ok' &&
        (hasUpdates == false || (hasUpdates == null && validCount == 0))) {
      return '暂无新发布';
    }
    return _messages[_status] ?? '采集失败';
  }

  String get interval {
    final seconds = expectedIntervalSeconds;
    if (seconds == null) return partner ? '按供稿更新' : '周期未公布';
    if (seconds % 86400 == 0) return '约每 ${seconds ~/ 86400} 天';
    if (seconds % 3600 == 0) return '约每 ${seconds ~/ 3600} 小时';
    if (seconds % 60 == 0) return '约每 ${seconds ~/ 60} 分钟';
    return '约每 $seconds 秒';
  }
}

class SourceStatusResult {
  const SourceStatusResult._(this.generatedAt, this.items);
  final DateTime generatedAt;
  final List<SourceStatus> items;
}

enum IssueKind {
  invalid('原文失效'),
  incorrect('信息错误'),
  duplicate('重复收录');

  const IssueKind(this.label);
  final String label;
}

final _wechat = RegExp(r'^https://mp\.weixin\.qq\.com/s/[a-zA-Z0-9_-]{10,80}$');
final _article = RegExp(r'^https://[a-zA-Z0-9.-]+/[^\s<>"?@#\\]+$');
final _privatePath = RegExp(r'calendar-feeds/private/', caseSensitive: false);
final _noteLink = RegExp(
  r'://|www\.|(?:[a-z0-9-]+\.)+[a-z]{2,}\b',
  caseSensitive: false,
);

bool _publicLink(String value) {
  if (_wechat.hasMatch(value)) return true;
  if (!_article.hasMatch(value) || _control.hasMatch(value)) return false;
  final uri = safeHttpUri(value, trusted: true);
  if (uri == null || !isValidHttpUri(uri)) return false;
  try {
    final path = Uri.decodeComponent(value.substring(value.indexOf('/', 8)));
    return uri.path.replaceAll('/', '').isNotEmpty &&
        !_control.hasMatch(path) &&
        !path.contains(RegExp(r'[?#\\]')) &&
        !_privatePath.hasMatch(path);
  } on ArgumentError {
    return false;
  } on FormatException {
    return false;
  }
}

String _newToken() {
  final random = Random.secure();
  final token = StringBuffer();
  for (var i = 0; i < 32; i++) {
    token.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return token.toString();
}

/// Reuse the same issue only for retries of an unchanged submission.
class SourceIssue {
  SourceIssue._(this._body);
  final Map<String, Object> _body;

  static String? noteError(String? value) {
    final note = value ?? '';
    if (note.runes.length > 300) return '说明不能超过 300 字。';
    if (_noteLink.hasMatch(note) || _privatePath.hasMatch(note)) {
      return '说明中请勿填写链接。';
    }
    if (_control.hasMatch(note)) return '请移除换行或特殊控制字符。';
    return null;
  }

  static String? linkError(String? value) {
    final url = value?.trim() ?? '';
    if (url.isEmpty) return '请填写公开原文链接。';
    if (url.runes.length > 2048 || !_publicLink(url)) {
      return '请使用学校官网或公众号的公开原文链接，不要携带查询参数。';
    }
    return null;
  }

  factory SourceIssue.correction({
    required String noticeId,
    int? revision,
    required IssueKind kind,
    String note = '',
  }) {
    final error = noteError(note);
    if (error != null) throw DataValidationException(error);
    if (revision != null && validatedCount(revision) == 0) {
      throw const DataValidationException('通知版本无效');
    }
    return SourceIssue._({
      'kind': kind.name,
      'noticeId': validatedNoticeId(noticeId),
      'version': ?revision,
      'note': note.trim(),
      'token': _newToken(),
    });
  }

  factory SourceIssue.link(String url) {
    final error = linkError(url);
    if (error != null) throw DataValidationException(error);
    return SourceIssue._({
      'kind': 'link',
      'url': url.trim(),
      'token': _newToken(),
    });
  }
}

class IssueReceipt {
  const IssueReceipt._(this.id, this._token);
  final String id, _token;
}

/// Public client: no account headers, redirects, persisted receipts or request logs.
class SourcesApi {
  SourcesApi(NoticeRepository repository, {http.Client? client})
    : _base = repository.atomFeedUrl().resolve('sources/'),
      _client = client ?? repository.httpClient,
      _owned = false;
  final Uri _base;
  final http.Client _client;
  final bool _owned;

  void close() {
    if (_owned) _client.close();
  }

  Future<Map<String, dynamic>> _request(
    Uri uri, {
    Map<String, Object>? body,
    int expected = 200,
  }) async {
    final request = http.Request(body == null ? 'GET' : 'POST', uri)
      ..followRedirects = false;
    if (body != null) {
      request.headers['content-type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    const timeout = Duration(seconds: 15);
    final response = await _client.send(request).timeout(timeout);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(timeout)) {
      if (bytes.length + chunk.length > 4 * 1024 * 1024) {
        throw const DataValidationException('来源响应过大');
      }
      bytes.add(chunk);
    }
    if (response.statusCode != expected) {
      throw ApiException('服务暂不可用，请稍后重试。', statusCode: response.statusCode);
    }
    try {
      return validatedRecord(jsonDecode(utf8.decode(bytes.takeBytes())));
    } on FormatException {
      throw const DataValidationException('来源响应无效');
    }
  }

  Future<SourceStatusResult> status({String? sourceId}) async {
    final response = await _request(
      _base
          .resolve('status')
          .replace(
            queryParameters: sourceId == null
                ? null
                : {'sourceId': _id(sourceId)},
          ),
    );
    final generatedAt = _time(response['generatedAt']);
    final rows = response['items'];
    if (rows is! List ||
        rows.length > 2000 ||
        (sourceId != null && rows.length != 1)) {
      throw const DataValidationException('来源列表无效');
    }
    final ids = <String>{};
    final items = <SourceStatus>[];
    for (final row in rows) {
      final item = SourceStatus._(validatedRecord(row));
      if (!ids.add(item.sourceId) ||
          (sourceId != null && item.sourceId != sourceId)) {
        throw const DataValidationException('来源标识重复或不匹配');
      }
      items.add(item);
    }
    return SourceStatusResult._(generatedAt, items);
  }

  Future<IssueReceipt> submitIssue(SourceIssue issue) async {
    final row = await _request(
      _base.resolve('issues'),
      body: issue._body,
      expected: 201,
    );
    final id = row['id'];
    if (id is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        row['state'] != 'pending') {
      throw const DataValidationException('反馈回执无效');
    }
    return IssueReceipt._(id, issue._body['token'] as String);
  }

  Future<void> withdrawIssue(IssueReceipt receipt) async {
    final row = await _request(
      _base.resolve('issues/withdraw'),
      body: {'token': receipt._token},
    );
    if (row['state'] != 'withdrawn' || row['id'] != receipt.id) {
      throw const DataValidationException('撤回回执无效');
    }
  }
}
