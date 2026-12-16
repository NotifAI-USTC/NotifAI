import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'discovery_api.dart';
import 'models.dart';
import 'notice_repository.dart';
import 'schedule_api.dart';

const campusModes = {'all': '全部', 'activities': '活动', 'notices': '通知'};
const activityCategories = ['讲座', '文体', '社团', '学习', '就业', '交流'];
const noticeCategories = ['学业', '科研', '奖助', '院系', '生活', '服务'];
const campusFilterLabels = {
  'keyword': '关键词',
  'category': '分类',
  'date': '日期',
  'from': '起始日期',
  'to': '结束日期',
  'after': '不早于',
  'before': '早于',
  'campus': '校区',
  'preferCampus': '优先校区',
  'subject': '学科',
  'format': '参与方式',
  'registration': '报名状态',
  'audience': '适用对象',
  'stage': '申请或公示',
  'channel': '渠道',
  'sourceId': '来源',
  'unread': '仅未读',
  'starred': '仅星标来源',
  'followed': '仅关注来源',
  'deadlineFrom': '截止起始日',
  'deadlineTo': '截止结束日',
  'year': '历史年份',
};
const campusDates = ['date', 'from', 'to', 'deadlineFrom', 'deadlineTo'];
const campusToggles = ['followed', 'starred', 'unread'];
const campusOptions = {
  'category': [...activityCategories, ...noticeCategories],
  'format': ['线上', '线下', '混合'],
  'stage': ['申请中', '公示'],
  'channel': ['官网', '公众号', '主办方供稿'],
};
const campusPageSize = 12;

enum CampusGroup {
  items('符合条件', 'total', 'offset'),
  pending('待核对', 'pendingTotal', 'pendingOffset'),
  expanded('同义词扩展', 'expandedTotal', 'expandedOffset');

  const CampusGroup(this.label, this.countKey, this.offsetKey);
  final String label, countKey, offsetKey;
}

Never _invalid() => throw const DataValidationException('校园发现数据无效');
String _text(Object? value, int max, {bool empty = false}) {
  if (value is! String ||
      (!empty && value.trim().isEmpty) ||
      value.runes.length > max ||
      value.contains('\u0000')) {
    _invalid();
  }
  return value;
}

bool _flag(Object? field) => field is bool ? field : _invalid();
List _list(Object? field, int max) =>
    field is List && field.length <= max ? field : _invalid();
void _date(Object? raw, {bool empty = false}) {
  if (raw != null && !(empty && raw == '')) parseDateOnly(_text(raw, 10));
}

/// Empty overrides are intentional: they stop the parser restoring a removed condition.
Map<String, String> campusFilters(Object? raw) {
  final fields = <String, String>{};
  for (final entry in validatedRecord(raw).entries) {
    final key = entry.key;
    if (!campusFilterLabels.containsKey(key)) _invalid();
    final value = fields[key] = _text(entry.value, 160, empty: true).trim();
    if (value.isEmpty) continue;
    if (key == 'sourceId') validatedSourceId(value);
    if (campusDates.contains(key)) parseDateOnly(value);
    if (key == 'year' && !RegExp(r'^[12]\d{3}$').hasMatch(value)) {
      throw const DataValidationException('请填写四位年份。');
    }
    if (key == 'after' || key == 'before') validatedDeadlineTime(value);
    if (campusToggles.contains(key) && value != '1') _invalid();
    if (campusOptions[key]?.contains(value) == false) _invalid();
  }
  for (final (start, end) in const [
    ('from', 'to'),
    ('deadlineFrom', 'deadlineTo'),
  ]) {
    if ((fields[end] ?? '').isNotEmpty &&
        (fields[start] ?? '').compareTo(fields[end]!) > 0) {
      throw DataValidationException(
        '${campusFilterLabels[start]}不能晚于${campusFilterLabels[end]}。',
      );
    }
  }
  final before = fields['before'] ?? '';
  if ((fields['after'] ?? '').compareTo(before.isEmpty ? '24:00' : before) >=
      0) {
    throw const DataValidationException('开始时刻必须早于结束时刻。');
  }
  return Map.unmodifiable(fields);
}

class CampusHit extends DiscoveryHit {
  CampusHit._(super.row, this.session, this.action)
    : kind = row['kind'],
      sourceId = row['sourceId'],
      category = _text(row['category'], 80, empty: true),
      channel = _text(row['channel'], 80, empty: true),
      stage = _text(row['stage'], 80, empty: true),
      summary = _text(row['summary'], 8192, empty: true),
      updated = _flag(row['updated']),
      score = row['score'],
      categories = List<String>.unmodifiable(row['categories']),
      contentType = row['contentType'],
      missing = [
        for (final item in _list(row['missing'], 40)) _text(item, 512),
      ];

  final String kind, sourceId, category, stage, channel, summary;
  final num score;
  final String? contentType;
  final List<String> missing, categories;
  final bool updated;
  final ScheduleSession? session;
  final ScheduleAction? action;
  bool get activity => kind == 'activity';
  String get key => activity ? 'activity-${session!.id}' : 'notice-$id';

  factory CampusHit.fromJson(Object? value) {
    final row = validatedRecord(value);
    final kind = row['kind'];
    final id = validatedNoticeId(row['id']);
    if (validatedSourceId(row['sourceId']) == null ||
        !const [
          'publishDate',
          'deadline',
          'contentType',
          'session',
        ].every(row.containsKey)) {
      _invalid();
    }
    _text(row['title'], 800);
    _text(row['source'], 240);
    _text(row['originUrl'], 4096, empty: true);
    _text(row['targetAudience'], 512, empty: true);
    _text(row['matchField'], 80, empty: true);
    _text(row['matchSnippet'], 2048, empty: true);
    _date(row['publishDate'], empty: true);
    _date(row['deadline']);
    for (final key in const ['reasons', 'places']) {
      for (final text in _list(row[key], 100)) {
        _text(text, 2048);
      }
    }
    for (final category in _list(row['categories'], 20)) {
      if (!categoryNames.containsKey(category)) _invalid();
    }
    final score = row['score'];
    if (score is! num ||
        !score.isFinite ||
        (row['contentType'] != null &&
            !contentTypeNames.containsKey(row['contentType']))) {
      _invalid();
    }
    final session = row['session'] == null
        ? null
        : ScheduleSession.fromJson(row['session']);
    if (kind != 'notice' && !(kind == 'activity' && session != null)) {
      _invalid();
    }
    if (session != null && session.noticeId != id) _invalid();
    final actionId = _text(row['actionId'], 32, empty: true);
    final action = actionId.isEmpty ? null : session?.action(actionId);
    if (actionId.isNotEmpty &&
        (action == null ||
            (kind == 'activity'
                ? action.kind != 'event'
                : !const {
                    'registration',
                    'submission',
                    'window',
                  }.contains(action.kind)))) {
      _invalid();
    }
    return CampusHit._(row, session, action);
  }
}

typedef CampusPage = ({List<CampusHit> hits, int total, int offset});

class CampusResult {
  CampusResult._(
    this.query,
    this.mode,
    this.filters,
    this.literal,
    this.truncated,
    this.suggestions,
    this.groups,
  );
  final String query, mode;
  final Map<String, String> filters;
  final bool literal, truncated;
  final List<String> suggestions;
  final Map<CampusGroup, CampusPage> groups;

  factory CampusResult.fromJson(
    Object? value, {
    required String q,
    int limit = campusPageSize,
    Map<String, int> offsets = const {},
  }) {
    final row = validatedRecord(value);
    if (row['query'] != q || !campusModes.containsKey(row['mode'])) _invalid();
    final seen = <String>{};
    final groups = <CampusGroup, CampusPage>{};
    for (final group in CampusGroup.values) {
      final total = validatedCount(row[group.countKey]);
      final offset = offsets[group.offsetKey] ?? 0;
      final items = _list(row[group.name], limit);
      if (items.isNotEmpty && offset + items.length > total) _invalid();
      final hits = <CampusHit>[];
      for (final item in items) {
        final hit = CampusHit.fromJson(item);
        if (!seen.add(hit.key)) _invalid();
        hits.add(hit);
      }
      groups[group] = (hits: hits, total: total, offset: offset);
    }
    final suggestions = <String>[];
    for (final key in _list(row['suggestions'], campusFilterLabels.length)) {
      if (key is! String || !campusFilterLabels.containsKey(key)) _invalid();
      suggestions.add(key);
    }
    return CampusResult._(
      q,
      row['mode'],
      campusFilters(row['filters']),
      _flag(row['literal']),
      _flag(row['truncated']),
      suggestions,
      groups,
    );
  }
}

/// The personal scope is sent only to the public feed endpoint, never in a URL.
class CampusFeedApi {
  CampusFeedApi(NoticeRepository repository, {http.Client? client})
    : _uri = repository.atomFeedUrl().resolve('discovery/feed'),
      _client = client ?? http.Client(),
      _owned = client == null;
  final Uri _uri;
  final http.Client _client;
  final bool _owned;

  void close() {
    if (_owned) _client.close();
  }

  Future<CampusResult> feed({
    String mode = 'all',
    String q = '',
    Map<String, String> filters = const {},
    bool literal = false,
    bool exact = false,
    List<String> followed = const [],
    List<String> starred = const [],
    List<String> blocked = const [],
    List<String> read = const [],
    int limit = campusPageSize,
    Map<String, int> offsets = const {},
  }) async {
    q = _text(q.trim(), 160, empty: true);
    if ((!campusModes.containsKey(mode) && mode != 'search') ||
        limit < 1 ||
        limit > 50) {
      _invalid();
    }
    for (final sources in [followed, starred]) {
      if (sources.length > 500 ||
          sources.any((v) => v.length > 128 || !isValidSourceId(v))) {
        _invalid();
      }
    }
    if (blocked.length > 100 || blocked.any((v) => v.runes.length > 200)) {
      _invalid();
    }
    final resolved = campusFilters(filters);
    final readIds = resolved['unread'] == '1' ? read : const <String>[];
    if (readIds.length > 10000 || !readIds.every(isValidNoticeId)) _invalid();
    final starts = {
      for (final g in CampusGroup.values)
        g.offsetKey: validatedCount(offsets[g.offsetKey] ?? 0),
    };
    if (!offsets.keys.every(starts.containsKey)) _invalid();
    final request = http.Request('POST', _uri)
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json; charset=utf-8'
      ..bodyBytes = utf8.encode(
        jsonEncode({
          'q': q,
          'mode': mode,
          'filters': resolved,
          'literal': literal,
          'exact': exact,
          'followed': followed,
          'starred': starred,
          'blocked': blocked,
          'read': readIds,
          'limit': limit,
          ...starts,
        }),
      );
    const timeout = Duration(seconds: 15);
    final response = await _client.send(request).timeout(timeout);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(timeout)) {
      if (bytes.length + chunk.length > 8 * 1024 * 1024) {
        throw const ApiException('结果过大，请缩小范围。');
      }
      bytes.add(chunk);
    }
    if (response.statusCode != 200) throw const ApiException('无法加载校园发现，请稍后重试。');
    try {
      return CampusResult.fromJson(
        jsonDecode(utf8.decode(bytes.takeBytes())),
        q: q,
        limit: limit,
        offsets: starts,
      );
    } on FormatException {
      _invalid();
    }
  }
}
