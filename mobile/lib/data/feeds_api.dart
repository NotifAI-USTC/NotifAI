import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'notice_repository.dart';

enum FeedKind {
  all('发布与截止'),
  deadline('仅截止日期'),
  campus('校园活动通知（发布与截止）');

  const FeedKind(this.label);
  final String label;
}

enum FeedScope {
  starred('云端收藏'),
  filtered('云端订阅与屏蔽设置');

  const FeedScope(this.label);
  final String label;
}

final _sourceId = RegExp(
  r'^(?:[a-zA-Z0-9_][a-zA-Z0-9_-]{0,79}|partner:(?:official|api):[a-z][a-z0-9_-]{0,47}:[a-z][a-z0-9_-]{0,47})$',
);
final _unsafe = RegExp(
  r'[\x00-\x1f\x7f-\x9f]|calendar-feeds/private/',
  caseSensitive: false,
);
const _invalid = DataValidationException('订阅数据无效');

bool validFeedSource(String id) => _sourceId.hasMatch(id);

String _text(Object? value, int max) {
  if (value is! String || value.length > max || _unsafe.hasMatch(value)) {
    throw _invalid;
  }
  return value.trim();
}

String _source(Object? value) {
  if (value is! String || value.isNotEmpty && !validFeedSource(value)) {
    throw _invalid;
  }
  return value;
}

String _category(Object? value) {
  if (value is! String ||
      value.isNotEmpty && !categoryNames.containsKey(value)) {
    throw _invalid;
  }
  return value;
}

int _positive(Object? value, int max) {
  if (value is! int || value < 1 || value > max) throw _invalid;
  return value;
}

class FeedOptions {
  FeedOptions({
    String source = '',
    String category = '',
    String keyword = '',
    this.kind = FeedKind.all,
    int days = 30,
  }) : source = _source(source),
       category = _category(category),
       keyword = _text(keyword, 128),
       days = _positive(days, 90);

  final String source, category, keyword;
  final FeedKind kind;
  final int days;

  Map<String, String> get _selectors => {
    if (source.isNotEmpty) 'source': source,
    if (category.isNotEmpty) 'category': category,
    if (keyword.isNotEmpty) 'keyword': keyword,
  };
  Map<String, dynamic> _body(FeedScope scope) => {
    'scope': scope.name,
    ..._selectors,
    'kind': kind.name,
    'days': days,
  };

  String preview(Map<String, String> sources) => [
    source.isEmpty ? '全部来源' : sources[source] ?? source,
    categoryNames[category] ?? '全部分类',
    keyword.isEmpty ? '不限关键词' : '关键词「$keyword」',
  ].join(' · ');
  String get calendar => '${kind.label} · 前后各 $days 天';
}

DateTime _instant(Object? raw) {
  final value = validatedTimestamp(raw);
  if (value == null || !RegExp(r'(?:Z|[+-]\d\d:\d\d)$').hasMatch(value)) {
    throw _invalid;
  }
  return DateTime.parse(value);
}

class CalendarFeed {
  CalendarFeed._(
    this.id,
    this.scope,
    this.options,
    this.createdAt,
    this.expiresAt,
  );
  final String id;
  final FeedScope scope;
  final FeedOptions options;
  final DateTime createdAt, expiresAt;

  factory CalendarFeed._parse(
    Map<String, dynamic> row, {
    bool created = false,
  }) {
    const fields = {
      'id',
      'scope',
      'kind',
      'days',
      'source',
      'category',
      'keyword',
      'createdAt',
      'expiresAt',
    };
    if (row.length != fields.length + (created ? 1 : 0) ||
        !fields.every(row.containsKey) ||
        created != row.containsKey('path')) {
      throw _invalid;
    }
    final scope = FeedScope.values
        .where((s) => s.name == row['scope'])
        .firstOrNull;
    final kind = FeedKind.values
        .where((k) => k.name == row['kind'])
        .firstOrNull;
    final start = _instant(row['createdAt']);
    final end = _instant(row['expiresAt']);
    final keyword = _text(row['keyword'] ?? '', 128);
    if (scope == null ||
        kind == null ||
        !end.isAfter(start) ||
        row['category'] == '' ||
        row['source'] == '' ||
        row['keyword'] != null && keyword.isEmpty) {
      throw _invalid;
    }
    return CalendarFeed._(
      validatedOccurrenceId(row['id']),
      scope,
      FeedOptions(
        kind: kind,
        days: _positive(row['days'], 90),
        source: _source(row['source'] ?? ''),
        category: _category(row['category'] ?? ''),
        keyword: keyword,
      ),
      start,
      end,
    );
  }
}

String _date(Object? value) {
  if (value is! String) throw _invalid;
  if (value.isNotEmpty) parseDateOnly(value);
  return value;
}

/// A saved discovery search is separate from the public link selectors.
class SearchRule {
  SearchRule({
    required String keyword,
    String sourceId = '',
    String category = '',
    String audience = '',
    this.contentType = '',
    this.dateFrom = '',
    this.dateTo = '',
    this.deadlineFrom = '',
    this.deadlineTo = '',
    this.openOnly = false,
    int limit = 20,
  }) : keyword = _text(keyword, 160),
       sourceId = _source(sourceId),
       category = _category(category),
       audience = _text(audience, 48),
       limit = _positive(limit, 50) {
    if (this.keyword.isEmpty ||
        contentType.isNotEmpty && !contentTypeNames.containsKey(contentType)) {
      throw _invalid;
    }
    for (final (from, to) in [(dateFrom, dateTo), (deadlineFrom, deadlineTo)]) {
      _date(from);
      _date(to);
      if (to.isNotEmpty && from.compareTo(to) > 0) throw _invalid;
    }
  }

  final String keyword, sourceId, category, audience, contentType;
  final String dateFrom, dateTo, deadlineFrom, deadlineTo;
  final bool openOnly;
  final int limit;

  factory SearchRule.fromJson(Object? raw) {
    final r = validatedRecord(raw);
    if (r.length != 11 || r['openOnly'] is! bool) throw _invalid;
    String field(String key) =>
        r[key] is String ? r[key] as String : throw _invalid;
    return SearchRule(
      keyword: field('q'),
      sourceId: field('sourceId'),
      category: field('category'),
      audience: field('audience'),
      contentType: field('contentType'),
      dateFrom: field('dateFrom'),
      dateTo: field('dateTo'),
      deadlineFrom: field('deadlineFrom'),
      deadlineTo: field('deadlineTo'),
      openOnly: r['openOnly'] as bool,
      limit: _positive(r['limit'], 50),
    );
  }

  Map<String, Object> toJson() => {
    'q': keyword,
    'sourceId': sourceId,
    'category': category,
    'audience': audience,
    'contentType': contentType,
    'dateFrom': dateFrom,
    'dateTo': dateTo,
    'deadlineFrom': deadlineFrom,
    'deadlineTo': deadlineTo,
    'openOnly': openOnly,
    'limit': limit,
  };

  static final _personal = RegExp(
    r'本科|研究生|硕士|博士|新生|毕业生|留学生|年级|\d{2}[级届]|[大研][一二三四]|教职工|辅导员',
  );
  String publicKeyword(Iterable<String> blocked) {
    final lower = keyword.toLowerCase();
    if (_personal.hasMatch(keyword) ||
        audience.isNotEmpty && keyword.contains(audience) ||
        blocked.any((term) => lower.contains(term.toLowerCase()))) {
      return '';
    }
    return keyword;
  }
}

typedef CalendarRequest = Future<Object?> Function(
  String owner, {
  Map<String, dynamic>? create,
  String? revokeId,
});
typedef SearchMatch = ({String id, String title, String source, String date});
typedef SearchMatches = ({List<SearchMatch> items, bool truncated});

class FeedsApi {
  FeedsApi(NoticeRepository repository, {this._calendar, this._client})
    : _base = repository.atomFeedUrl();

  final Uri _base;
  final CalendarRequest? _calendar;
  final http.Client? _client;

  ({Uri atom, Uri ics}) publicLinks(FeedOptions options) {
    final query = options._selectors;
    return (
      atom: query.isEmpty ? _base : _base.replace(queryParameters: query),
      ics: _base
          .resolve('calendar.ics')
          .replace(
            queryParameters: {
              ...query,
              'kind': options.kind.name,
              'days': '${options.days}',
            },
          ),
    );
  }

  Future<Object?> _request(
    String owner, {
    Map<String, dynamic>? create,
    String? revokeId,
  }) {
    final send = _calendar;
    if (send == null) throw _invalid;
    return send(
      validatedOccurrenceId(owner),
      create: create,
      revokeId: revokeId,
    );
  }

  Future<List<CalendarFeed>> list(String owner) async {
    final data = validatedRecord(await _request(owner));
    final items = data['items'];
    if (data.length != 1 || items is! List || items.length > 100) {
      throw _invalid;
    }
    final ids = <String>{};
    final result = <CalendarFeed>[];
    for (final raw in items) {
      final feed = CalendarFeed._parse(validatedRecord(raw));
      if (!ids.add(feed.id)) throw _invalid;
      result.add(feed);
    }
    return result;
  }

  Future<({CalendarFeed item, Uri url})> create(
    String owner,
    FeedScope scope,
    FeedOptions options,
  ) async {
    final body = options._body(scope);
    final data = validatedRecord(await _request(owner, create: body));
    final item = CalendarFeed._parse(data, created: true);
    final path = data['path'];
    if (!mapEquals(body, item.options._body(item.scope)) ||
        path is! String ||
        !RegExp(r'^/api/me/calendar-feeds/private/[A-Za-z0-9_-]{43}\.ics$')
            .hasMatch(path)) {
      throw _invalid;
    }
    return (item: item, url: _base.resolve(path));
  }

  Future<void> revoke(String owner, String id) async {
    if (await _request(owner, revokeId: validatedOccurrenceId(id)) != null) {
      throw _invalid;
    }
  }

  /// Only an explicit open triggers this request. Use a public client without
  /// credentials; never mix saved filters into the account request or feed URL.
  Future<SearchMatches> search(SearchRule rule) async {
    final uri = _base
        .resolve('discovery/search')
        .replace(
          queryParameters: {
            for (final entry in rule.toJson().entries)
              if (entry.value != '') entry.key: '${entry.value}',
          },
        );
    final client = _client ?? http.Client();
    const timeout = Duration(seconds: 15);
    try {
      final request = http.Request('GET', uri)..followRedirects = false;
      final response = await client.send(request).timeout(timeout);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        if (bytes.length + chunk.length > 4 * 1024 * 1024) throw _invalid;
        bytes.add(chunk);
      }
      if (response.statusCode != 200) throw const ApiException('检索失败，请稍后重试。');
      final data = validatedRecord(jsonDecode(utf8.decode(bytes.takeBytes())));
      final rows = data['items'];
      final truncated = data['truncated'];
      if (data['query'] != rule.keyword ||
          rows is! List ||
          rows.length > rule.limit ||
          truncated is! bool) {
        throw _invalid;
      }
      final ids = <String>{};
      final items = <SearchMatch>[];
      for (final raw in rows) {
        final r = validatedRecord(raw);
        final id = validatedNoticeId(r['id']);
        final title = _text(r['title'], 800);
        final source = _text(r['source'], 240);
        if (!ids.add(id) || title.isEmpty || source.isEmpty) throw _invalid;
        items.add((
          id: id,
          title: title,
          source: source,
          date: _date(r['publishDate'] ?? ''),
        ));
      }
      return (items: items, truncated: truncated);
    } on FormatException {
      throw _invalid;
    } finally {
      if (_client == null) client.close();
    }
  }
}
