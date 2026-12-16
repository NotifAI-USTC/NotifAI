import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'local_store.dart';
import 'models.dart';

class ApiException implements Exception {
  const ApiException(
    this.message, {
    this.statusCode,
    this.cause,
    this.responseBody,
  });
  final String message;
  final int? statusCode;
  final Object? cause;
  final String? responseBody;
  @override
  String toString() => message;
}

class CachedValue<T> {
  const CachedValue(this.value, this.savedAt);
  final T value;
  final DateTime savedAt;
  bool get stale =>
      DateTime.now().difference(savedAt) > const Duration(days: 30);
}

/// Only [missing] is evidence of removal. Invalid and omitted rows are unknown.
class NoticeBatchResult extends Iterable<Notice> {
  NoticeBatchResult({
    required Iterable<Notice> found,
    required Set<String> missing,
    required Set<String> unknown,
  }) : found = List.unmodifiable(found),
       missing = Set.unmodifiable(missing),
       unknown = Set.unmodifiable(unknown);

  final List<Notice> found;
  final Set<String> missing, unknown;

  /// Apply light rows without replacing newer metadata or dropping a body.
  int updateSummaries(Map<String, Notice> window) {
    var updated = 0;
    for (final notice in found) {
      final current = window[notice.id];
      if (current != null && compareNoticeFreshness(notice, current) < 0) {
        continue;
      }
      window[notice.id] = mergeNoticeBody(notice, current);
      updated++;
    }
    return updated;
  }

  @override
  Iterator<Notice> get iterator => found.iterator;
}

/// Compare server revisions first. With no comparable revisions, use the
/// cache timestamps, not the order in which the two stores were read.
int compareNoticeFreshness(Notice a, Notice b) {
  if (a.revision != null && b.revision != null) {
    final order = a.revision!.compareTo(b.revision!);
    if (order != 0) return order;
  }
  DateTime? updated(Notice n) {
    DateTime? latest;
    for (final value in [
      n.contentUpdatedAt,
      n.metadataUpdatedAt,
      n.analysisUpdatedAt,
    ]) {
      if (value == null) continue;
      final time = DateTime.parse(value);
      if (latest == null || time.isAfter(latest)) latest = time;
    }
    return latest;
  }

  final first = updated(a), second = updated(b);
  if (first != null && second != null) return first.compareTo(second);
  final left = a.lastCrawl, right = b.lastCrawl;
  if (left == null || right == null) return 0;
  return DateTime.parse(left).compareTo(DateTime.parse(right));
}

CachedValue<Notice> _fresher(CachedValue<Notice> a, CachedValue<Notice> b) {
  final order = compareNoticeFreshness(a.value, b.value);
  return order > 0 || order == 0 && a.savedAt.isAfter(b.savedAt) ? a : b;
}

/// Summary responses omit body data. Never re-date the body or write the
/// merged view back as a complete detail.
Notice mergeNoticeBody(Notice metadata, Notice? detail) {
  if (detail == null ||
      identical(metadata, detail) ||
      metadata.id != detail.id) {
    return metadata;
  }
  return Notice(
    id: metadata.id,
    title: metadata.title,
    source: metadata.source,
    publishDate: metadata.publishDate,
    aiSummary: metadata.aiSummary,
    targetAudience: metadata.targetAudience,
    coreAction: metadata.coreAction,
    originUrl: metadata.originUrl,
    cleanContent: detail.cleanContent,
    deadline: metadata.deadline,
    deadlineOccurrences: metadata.hasDeadlineProjection
        ? metadata.deadlineOccurrences
        : detail.hasDeadlineProjection &&
              metadata.revision != null &&
              metadata.revision == detail.revision &&
              metadata.deadline == detail.deadline
        ? detail.deadlineOccurrences
        : null,
    contentType: metadata.contentType,
    firstSeen: metadata.firstSeen,
    lastCrawl: metadata.lastCrawl,
    sourceId: metadata.sourceId,
    canonicalId: metadata.canonicalId,
    analysisStatus: metadata.analysisStatus,
    analysisDetails:
        metadata.analysisDetails ??
        (metadata.analysisUpdatedAt == detail.analysisUpdatedAt
            ? detail.analysisDetails
            : null),
    revision: metadata.revision,
    metadataUpdatedAt: metadata.metadataUpdatedAt,
    contentUpdatedAt: metadata.contentUpdatedAt,
    analysisUpdatedAt: metadata.analysisUpdatedAt,
    matchField: metadata.matchField,
    matchSnippet: metadata.matchSnippet,
    categories: metadata.categories,
    attachments: detail.attachments,
  );
}

class CachedNotice {
  const CachedNotice(this.metadata, this.detail);
  final CachedValue<Notice> metadata;
  final CachedValue<Notice>? detail;
  Notice get value => mergeNoticeBody(metadata.value, detail?.value);
}

class NoticeRepository {
  NoticeRepository({
    required this.store,
    required String baseUrl,
    http.Client? client,
  }) : _base = _validateBase(baseUrl),
       _client = client ?? http.Client(),
       _ownsClient = client == null;
  final LocalStore store;
  final Uri _base;
  final http.Client _client;
  final bool _ownsClient;
  Future<void> _cacheTail = Future.value();
  final _cacheRequests = <String, Object>{};
  bool _disposed = false;
  String? _cacheWarning;
  String? get cacheWarning => _cacheWarning;
  Future<List<SourceItem>>? _sourceRequest;
  Set<String>? _liveSourceNames;
  Set<String>? get liveSourceNames => _liveSourceNames;
  Map<String, String> _sourceIds = const {};
  Map<String, String> get liveSourceIds => _sourceIds;
  static const _listLimit = 16 * 1024 * 1024;
  static const _detailLimit = 8 * 1024 * 1024;
  static const _calendarCacheLimit = 12;
  static final _monthPattern = RegExp(r'^\d{4}-\d{2}$');
  static final _weekPattern = RegExp(r'^(\d{4})-W(\d{2})$');
  String get _prefix => 'notice-cache.v1:${_base.toString()}:';

  static Uri _validateBase(String value) {
    final uri = hasRawUrlCredentials(value) ? null : Uri.tryParse(value.trim());
    final local =
        uri != null &&
        const {
          'localhost',
          '127.0.0.1',
          '::1',
          '[::1]',
          '10.0.2.2',
        }.contains(uri.host.toLowerCase());
    if (uri == null ||
        !uri.isAbsolute ||
        !isValidHttpUri(uri) ||
        uri.hasQuery ||
        uri.hasFragment ||
        !(uri.scheme == 'https' ||
            (kDebugMode && local && uri.scheme == 'http'))) {
      throw const ApiException(
        '通知 API 地址必须是无凭据、查询参数和片段的绝对 HTTPS 地址；调试时仅允许本机 HTTP',
      );
    }
    return uri.replace(
      path: uri.path.endsWith('/') ? uri.path : '${uri.path}/',
    );
  }

  Future<Object?> _request(
    String path, {
    Map<String, dynamic>? query,
    Object? body,
    int maxBytes = _listLimit,
  }) async {
    if (_disposed) throw const ApiException('通知服务连接已关闭');
    final uri = _base
        .resolve(path)
        .replace(queryParameters: query?.isEmpty == true ? null : query);
    final abort = Completer<void>();
    void cancel() {
      if (!abort.isCompleted) abort.complete();
    }

    Future<http.StreamedResponse> send() {
      final request =
          http.AbortableRequest(
              body == null ? 'GET' : 'POST',
              uri,
              abortTrigger: abort.future,
            )
            ..followRedirects = false
            ..headers['Accept'] = 'application/json';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json; charset=utf-8';
        request.body = jsonEncode(body);
      }
      return _client.send(request);
    }

    Future<Object?> receive() async {
      var response = await send();
      // Retry a transient gateway/service failure once, within the original
      // deadline. Never replay POSTs or ignore a server's Retry-After.
      if (body == null &&
          const {502, 503, 504}.contains(response.statusCode) &&
          !response.headers.containsKey('retry-after')) {
        await response.stream.listen((_) {}).cancel();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (_disposed || abort.isCompleted) {
          throw const ApiException('通知服务连接已关闭');
        }
        response = await send();
      }
      if (response.contentLength != null &&
          response.contentLength! > maxBytes) {
        cancel();
        // Listening then cancelling also releases clients that do not support abortion.
        await response.stream.listen((_) {}).cancel();
        throw const ApiException('通知服务响应过大，已停止下载');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > maxBytes) {
          cancel();
          throw const ApiException('通知服务响应过大，已停止下载');
        }
        bytes.add(chunk);
      }
      final failed = response.statusCode < 200 || response.statusCode >= 300;
      final text = utf8.decode(bytes.takeBytes(), allowMalformed: failed);
      if (failed) {
        throw ApiException(
          response.statusCode == 404 ? '通知不存在或已移除。' : '通知加载失败，请稍后重试。',
          statusCode: response.statusCode,
          responseBody: text,
        );
      }
      return jsonDecode(text);
    }

    try {
      return await receive().timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          cancel();
          throw const ApiException('请求超时，请稍后重试');
        },
      );
    } on ApiException {
      rethrow;
    } on FormatException catch (error) {
      throw ApiException('无法读取通知，请稍后重试。', cause: error);
    } catch (error) {
      throw ApiException('无法连接通知服务，请检查网络', cause: error);
    } finally {
      cancel();
    }
  }

  T _parse<T>(T Function() action) {
    try {
      return action();
    } on DataValidationException catch (error) {
      throw ApiException('无法读取通知，请稍后重试。', cause: error);
    }
  }

  Future<NoticePage> list(NoticeQuery query) async {
    final params = query.toParameters();
    final long =
        _base
            .resolve('notices')
            .replace(queryParameters: params)
            .toString()
            .length >
        1800;
    final json = long
        ? await _request(
            'notices/search',
            body: {
              for (final entry in params.entries)
                entry.key.replaceFirst('[]', ''): switch (entry.key) {
                  'page' || 'pageSize' => int.parse(entry.value as String),
                  'includeTotal' ||
                  'includeUnanalyzed' ||
                  'includeSnippet' ||
                  'hasDeadline' ||
                  'synonyms' ||
                  'light' => entry.value == 'true',
                  _ => entry.value,
                },
            },
          )
        : await _request('notices', query: params);
    return _parse(() => NoticePage.fromJson(json));
  }

  Future<Notice> detail(String id) async {
    validatedNoticeId(id);
    return _cacheLatest<Notice>('detail.$id', () async {
      final json = await _request(
        'notices/${Uri.encodeComponent(id)}',
        maxBytes: _detailLimit,
      );
      return _parse(() {
        final notice = Notice.fromJson(json);
        if (notice.id != id) {
          throw const DataValidationException('返回的详情与所选通知不符。');
        }
        return notice;
      });
    }, (notice) => _saveDetails([notice]));
  }

  static const batchLimit = 500;

  Future<NoticeBatchResult> batch(
    List<String> ids, {
    bool light = false,
  }) async {
    if (ids.isEmpty || ids.length > batchLimit) {
      throw const DataValidationException('批量通知 ID 必须是 1 到 500 项');
    }
    final requested = ids.map(validatedNoticeId).toSet();
    final json = await _request(
      'notices/batch',
      body: {'ids': requested.toList(), if (light) 'light': true},
    );
    final items = _parse(() {
      final r = validatedRecord(json);
      final invalid = <String>{};
      final rows = validatedRows(r['items'], (raw) {
        final row = validatedRecord(raw);
        final id = validatedNoticeId(row['id']);
        try {
          // Absence is not an explicit null (deadline removed).
          if (!row.containsKey('deadline')) {
            throw const DataValidationException('缺少截止日期字段');
          }
          return Notice.fromJson(row);
        } on DataValidationException {
          invalid.add(id);
          rethrow;
        }
      }, (Notice n) => n.id);
      final missing = r['missing'] ?? const [];
      if (missing is! List || missing.length > 1000) {
        throw const DataValidationException('missing 必须是有效 ID 数组');
      }
      final seen = <String>{};
      final returned = rows.items.map((n) => n.id).toSet();
      for (final raw in missing) {
        final id = validatedNoticeId(raw);
        if (!seen.add(id) || !requested.contains(id) || returned.contains(id)) {
          throw const DataValidationException('missing 包含重复、未请求或已返回的 ID');
        }
      }
      if (returned.any((id) => !requested.contains(id))) {
        throw const DataValidationException('批量详情包含未请求的 ID');
      }
      // A malformed duplicate cannot confirm either presence or absence.
      seen.removeAll(invalid);
      returned.removeAll(invalid);
      return NoticeBatchResult(
        found: rows.items.where((notice) => returned.contains(notice.id)),
        missing: seen,
        unknown: requested.difference(returned)..removeAll(seen),
      );
    });
    await _tryCache(
      () => _serial(
        () => light ? _saveSummaries(items.found) : _saveDetails(items.found),
      ),
    );
    return items;
  }

  Uri atomFeedUrl({String? sourceId}) => _base
      .resolve('atom.xml')
      .replace(queryParameters: sourceId == null ? null : {'source': sourceId});

  /// The repository owns this client; other public API clients borrow it so
  /// that one place decides timeouts, proxies and test doubles.
  http.Client get httpClient => _client;

  Future<List<SourceItem>> sources() => _sourceRequest ??= _fetchSources()
      .whenComplete(() => _sourceRequest = null);

  Future<List<SourceItem>> _fetchSources() async {
    final json = await _request('sources');
    final items = _parse(() => _sourceItems(json));
    if (items.isNotEmpty) {
      _liveSourceNames = Set.unmodifiable(items.map((item) => item.name));
      _sourceIds = Map.unmodifiable({
        for (final item in items)
          if (item.id != null) item.name: item.id!,
      });
    }
    await _tryCache(
      () => _serial(
        () => _saveCatalog('sources', items.map((s) => s.toJson()).toList()),
      ),
    );
    return items;
  }

  Future<List<CategoryItem>> categories() async {
    final json = await _request('categories');
    final items = _parse(() => _categoryItems(json));
    await _tryCache(
      () => _serial(
        () => _saveCatalog('categories', items.map((c) => c.toJson()).toList()),
      ),
    );
    return items;
  }

  Future<Stats> stats() async {
    final json = await _request('stats');
    return _parse(() => Stats.fromJson(json));
  }

  static MapEntry<String, String> _calendarRange(String? month, String? week) {
    if ((month == null) == (week == null)) {
      throw const DataValidationException('month 与 week 必须二选一');
    }
    if (month != null) {
      if (!_monthPattern.hasMatch(month)) {
        throw const DataValidationException('month 必须使用 YYYY-MM 格式');
      }
      parseDateOnly('$month-01');
      return MapEntry('month', month);
    }
    final isoWeek = week!;
    final match = _weekPattern.firstMatch(isoWeek);
    if (match == null) {
      throw const DataValidationException('week 必须使用 YYYY-Www 格式');
    }
    final year = int.parse(match[1]!);
    final number = int.parse(match[2]!);
    final jan1 = DateTime.utc(year, 1, 1).weekday;
    final leap = DateTime.utc(year, 3, 0).day == 29;
    final max =
        jan1 == DateTime.thursday || (jan1 == DateTime.wednesday && leap)
        ? 53
        : 52;
    if (year < 2000 || year > 2100 || number < 1 || number > max) {
      throw const DataValidationException('ISO 周日期无效');
    }
    return MapEntry('week', isoWeek);
  }

  static String _calendarKey(MapEntry<String, String> range) =>
      '${range.key}:${range.value}';

  static bool _validCalendarKey(String key) {
    try {
      final parts = key.split(':');
      return parts.length == 2 &&
          _calendarKey(
                _calendarRange(
                  parts.first == 'month' ? parts.last : null,
                  parts.first == 'week' ? parts.last : null,
                ),
              ) ==
              key;
    } on DataValidationException {
      return false;
    }
  }

  Future<CalendarResult> calendarPage({
    String? month,
    String? week,
    String? day,
    String? source,
    List<String> sources = const [],
    List<String> sourceIds = const [],
    bool deadlineOnly = false,
    int page = 1,
    int pageSize = 500,
    String? cursor,
  }) async {
    if (day != null && (month != null || week != null) || pageSize > 500) {
      throw const DataValidationException('日历范围或分页无效');
    }
    final range = day == null
        ? _calendarRange(month, week)
        : MapEntry('day', dateOnly(parseDateOnly(day)));
    final params =
        NoticeQuery(
            source: source,
            sources: sources,
            sourceIds: sourceIds,
            page: page,
            pageSize: pageSize,
            cursor: cursor,
          ).toParameters()
          ..remove('light')
          ..[range.key] = range.value;
    if (deadlineOnly) params['deadlineOnly'] = 'true';
    final json = await _request('notices/calendar', query: params);
    return _parse(() => CalendarResult.fromJson(json));
  }

  // Keep a single, unfiltered offline snapshot per range. Apply the same local
  // projection for viewing and export, including on pre-pagination servers.
  Future<CalendarResult> calendar({String? month, String? week}) async {
    final range = _calendarRange(month, week);
    final key = _calendarKey(range);
    return _cacheLatest<CalendarResult>('calendar.$key', () async {
      final entries = <CalendarEntry>[];
      final ids = <String>{}, cursors = <String>{};
      String? cursor;
      int? total;
      while (true) {
        final page = await calendarPage(
          month: month,
          week: week,
          cursor: cursor,
        );
        total ??= page.total;
        if (total != page.total ||
            page.entries.any((entry) => !ids.add(entry.id))) {
          throw const ApiException('日历有更新，请刷新。');
        }
        entries.addAll(page.entries);
        cursor = page.nextCursor;
        if (cursor == null) {
          // The last page alone may be shorter than the overall total.
          return CalendarResult(
            entries: List.unmodifiable(entries),
            total: total,
            truncated: entries.length != total || page.truncated,
          );
        }
        if (!cursors.add(cursor) ||
            page.entries.isEmpty ||
            entries.length >= total) {
          throw const ApiException('无法继续加载日历，请重试。');
        }
      }
    }, (result) => _saveCalendar(key, result));
  }

  Future<CachedValue<CalendarResult>?> cachedCalendar({
    String? month,
    String? week,
  }) => _serial(() async {
    final key = _calendarKey(_calendarRange(month, week));
    final raw = await store.read('${_prefix}calendar.$key');
    if (raw == null) return null;
    final r = _envelope(raw);
    final value = validatedRecord(r['value']);
    final result = CalendarResult.fromJson(value, max: 10000000);
    if (r['range'] != key ||
        value['total'] == null ||
        value['truncated'] == null ||
        (!result.truncated && result.total != result.entries.length) ||
        result.entries.length != (value['items'] as List).length) {
      throw const DataValidationException('离线日历范围、条目或计数无效');
    }
    return _cached(r, result);
  });

  Future<void> _saveCalendar(String key, CalendarResult result) async {
    final index = await _index('calendar', _calendarCacheLimit);
    index.remove(key);
    index.add(key);
    final envelope = _wrap({
      'items': result.entries.map((entry) => entry.toJson()).toList(),
      'total': result.total,
      'truncated': result.truncated,
    })..['range'] = key;
    if (utf8.encode(jsonEncode(envelope)).length > _listLimit) {
      throw const DataValidationException('日历离线缓存超过 16 MiB');
    }
    final changes = <String, Object?>{'${_prefix}calendar.$key': envelope};
    if (index.length > _calendarCacheLimit) {
      changes['${_prefix}calendar.${index.removeAt(0)}'] = null;
    }
    changes['${_prefix}calendar.index'] = index;
    await store.writeAll(changes);
  }

  Future<({List<DeadlineEntry> items, int total, bool incomplete})> deadlines({
    int days = 7,
    List<String> sources = const [],
    List<String> sourceIds = const [],
    int page = 1,
    int pageSize = 50,
  }) async {
    if (days < 1 ||
        days > 365 ||
        page < 1 ||
        page > 9007199254740991 ||
        pageSize < 1 ||
        pageSize > 500) {
      throw const DataValidationException('截止通知查询范围或分页无效');
    }
    final query =
        NoticeQuery(
            sources: sources,
            sourceIds: sourceIds,
            page: page,
            pageSize: pageSize,
          ).toParameters()
          ..remove('light')
          ..['days'] = '$days';
    Future<({List<DeadlineEntry> items, int total, bool incomplete})> fetch(
      Map<String, dynamic> params,
      int number,
      int size,
    ) async {
      final json = await _request(
        'notices/deadlines',
        query: {...params, 'page': '$number', 'pageSize': '$size'},
      );
      return _parse(() {
        final r = validatedRecord(json);
        final rows = validatedRows(
          r['items'],
          DeadlineEntry.fromJson,
          (n) => n.key,
          max: size,
        );
        final total = validatedCount(r['total'], max: 10000000);
        if (total < rows.rawItemCount) {
          throw const DataValidationException('总数小于实际通知数量');
        }
        final expected = (total - (number - 1) * size).clamp(0, size);
        return (
          items: rows.items,
          total: total,
          incomplete: rows.items.length != expected,
        );
      });
    }

    // GET only. For a split request the global nth page can contain entries
    // from any earlier page of a partition. Merge prefixes before slicing.
    bool needsSplit(Map<String, dynamic> params) =>
        _base
            .resolve('notices/deadlines')
            .replace(queryParameters: params)
            .toString()
            .length >
        6000;
    if (!needsSplit(query)) return fetch(query, page, pageSize);
    final names =
        query.remove('sources[]') as List<String>? ?? const <String>[];
    final ids =
        query.remove('sourceIds[]') as List<String>? ?? const <String>[];
    final end = page * pageSize;
    final size = end.clamp(1, 500);
    final unique = <String, DeadlineEntry>{};
    var total = 0;
    var incomplete = false;
    Future<void> collect(List<String> names, List<String> ids) async {
      final params = {
        ...query,
        if (names.isNotEmpty) 'sources[]': names,
        if (ids.isNotEmpty) 'sourceIds[]': ids,
      };
      if (names.length + ids.length > 1 && needsSplit(params)) {
        final split = (names.length + ids.length) ~/ 2;
        final nameSplit = split.clamp(0, names.length);
        final idSplit = split - nameSplit;
        await collect(names.sublist(0, nameSplit), ids.sublist(0, idSplit));
        await collect(names.sublist(nameSplit), ids.sublist(idSplit));
        return;
      }
      for (var number = 1; ; number++) {
        final result = await fetch(params, number, size);
        if (number == 1) total += result.total;
        incomplete |= result.incomplete;
        for (final item in result.items) {
          if (unique.containsKey(item.key)) total--;
          unique[item.key] = item;
        }
        if (number * size >= result.total ||
            number * size >= end ||
            result.items.isEmpty) {
          break;
        }
      }
    }

    await collect(names, ids);
    final sorted = unique.values.toList()..sort(DeadlineEntry.compare);
    return (
      items: sorted.skip(end - pageSize).take(pageSize).toList(growable: false),
      total: total,
      incomplete: incomplete,
    );
  }

  List<SourceItem> _sourceItems(Object? json) {
    if (json is! List || json.length > 2000) {
      throw const DataValidationException('来源目录必须是至多 2000 项的数组');
    }
    final rawNames = <String>{};
    final items = <String, SourceItem>{};
    for (final raw in json) {
      final item = SourceItem.fromJson(raw);
      final rawName = (raw as Map)['name'] as String;
      if (!rawNames.add(rawName)) {
        throw const DataValidationException('来源目录存在重复名称');
      }
      final previous = items[item.name];
      items[item.name] = previous == null
          ? item
          : SourceItem(
              name: item.name,
              group: previous.group,
              noticeCount: validatedCount(
                previous.noticeCount + item.noticeCount,
              ),
              id: rawName == item.name
                  ? item.id ?? previous.id
                  : previous.id ?? item.id,
            );
    }
    return List.unmodifiable(items.values);
  }

  List<CategoryItem> _categoryItems(Object? json) {
    if (json is! List || json.length != categoryNames.length) {
      throw const DataValidationException('分类目录必须包含完整的 17 项分类');
    }
    final keys = <String>{};
    final items = json.map(CategoryItem.fromJson).toList();
    for (final item in items) {
      if (!keys.add(item.key)) {
        throw const DataValidationException('分类目录存在重复分类');
      }
    }
    return List.unmodifiable(items);
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _cacheTail.then((_) => action());
    _cacheTail = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  Future<void> _tryCache(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      _cacheWarning = '无法保存离线内容，仍可在线查看。';
    }
  }

  Future<T> _cacheLatest<T>(
    String key,
    Future<T> Function() fetch,
    Future<void> Function(T) save,
  ) async {
    final token = Object();
    _cacheRequests[key] = token;
    try {
      final result = await fetch();
      if (_cacheRequests[key] == token) {
        await _tryCache(
          () => _serial(() async {
            if (_cacheRequests[key] == token) await save(result);
          }),
        );
      }
      return result;
    } finally {
      if (_cacheRequests[key] == token) _cacheRequests.remove(key);
    }
  }

  Future<List<String>> _index(String kind, int max) async {
    Object? raw;
    try {
      raw = await store.read('$_prefix$kind.index');
    } on FormatException {
      return _recoverIndex(kind);
    }
    if (raw == null) return [];
    if (raw is! List ||
        raw.length > max ||
        raw.any(
          (e) =>
              e is! String ||
              e.isEmpty ||
              (kind == 'detail' && !isValidNoticeId(e)) ||
              (kind == 'calendar' && !_validCalendarKey(e)),
        ) ||
        raw.toSet().length != raw.length) {
      return _recoverIndex(kind);
    }
    return raw.cast<String>().toList();
  }

  Future<List<String>> _recoverIndex(String kind) async {
    // The index is non-authoritative. Discard its entire cache class so orphan
    // entries cannot bypass the finite cache bounds after recovery.
    await store.removePrefix('$_prefix$kind.');
    final label = switch (kind) {
      'detail' => '详情',
      'summary' => '摘要',
      'calendar' => '日历',
      _ => '列表',
    };
    _cacheWarning = '本机保存的$label无法读取，请重新下载。';
    return [];
  }

  Map<String, dynamic> _envelope(Object? value) {
    final r = validatedRecord(value);
    if (r['version'] != 1 || validatedTimestamp(r['savedAt']) == null) {
      throw const DataValidationException('离线缓存版本或时间无效');
    }
    return r;
  }

  Map<String, dynamic> _wrap(Object? value) => {
    'version': 1,
    'savedAt': DateTime.now().toUtc().toIso8601String(),
    'value': value,
  };
  CachedValue<T> _cached<T>(Map<String, dynamic> r, T value) =>
      CachedValue(value, DateTime.parse(r['savedAt'] as String));
  Future<void> _saveCatalog(String kind, Object value) =>
      store.write('$_prefix$kind', _wrap(value));
  Future<CachedValue<List<SourceItem>>?> cachedSources() => _serial(() async {
    final raw = await store.read('${_prefix}sources');
    if (raw == null) return null;
    final r = _envelope(raw);
    return _cached(r, _sourceItems(r['value']));
  });
  Future<CachedValue<List<CategoryItem>>?> cachedCategories() =>
      _serial(() async {
        final raw = await store.read('${_prefix}categories');
        if (raw == null) return null;
        final r = _envelope(raw);
        return _cached(r, _categoryItems(r['value']));
      });

  Future<CachedValue<Notice>?> _readNotice(String kind, String id) async {
    validatedNoticeId(id);
    final raw = await store.read('$_prefix$kind.$id');
    if (raw == null) return null;
    final r = _envelope(raw);
    final notice = Notice.fromJson(r['value']);
    if (notice.id != id) {
      throw const DataValidationException('离线通知 ID 不一致');
    }
    return _cached(r, notice);
  }

  Future<CachedValue<Notice>?> cachedDetail(String id) =>
      _serial(() => _readNotice('detail', id));
  Future<CachedValue<Notice>?> cachedSummary(String id) =>
      _serial(() => _readNotice('summary', id));
  int get batchSizeLimit => batchLimit;

  Future<CachedNotice?> cachedNotice(
    String id, {
    bool includeFeed = false,
  }) async {
    CachedValue<Notice>? metadata, detail;
    Object? failure;
    for (final (read, full) in [
      (cachedDetail, true),
      (cachedSummary, false),
      if (includeFeed) (cachedFeedSummary, false),
    ]) {
      try {
        final item = await read(id);
        if (item == null || item.value.id != id) continue;
        if (full) detail = item;
        metadata = metadata == null ? item : _fresher(item, metadata);
      } catch (error) {
        // A damaged summary must not block a usable detail, or vice versa.
        failure ??= error;
      }
    }
    if (metadata != null) return CachedNotice(metadata, detail);
    if (failure != null) throw failure;
    return null;
  }

  Future<void> saveDetail(Notice notice) =>
      _serial(() => _saveDetails([notice]));
  Future<void> _saveDetails(List<Notice> notices) async {
    if (notices.isEmpty) return;
    final index = await _index('detail', 500);
    final changes = <String, Object?>{};
    for (final notice in notices) {
      final value = Notice.fromJson(notice.toJson()).toJson();
      final envelope = _wrap(value);
      if (utf8.encode(jsonEncode(envelope)).length > 2 * 1024 * 1024) {
        throw const DataValidationException('单条通知离线缓存超过 2 MiB');
      }
      index.remove(notice.id);
      index.add(notice.id);
      changes['${_prefix}detail.${notice.id}'] = envelope;
    }
    while (index.length > 500) {
      changes['${_prefix}detail.${index.removeAt(0)}'] = null;
    }
    changes['${_prefix}detail.index'] = index;
    await store.writeAll(changes);
  }

  Future<void> _saveSummaries(List<Notice> notices) async {
    if (notices.isEmpty) return;
    final index = await _index('summary', 500);
    final changes = <String, Object?>{};
    for (final notice in notices) {
      final value = Notice.fromJson(notice.toJson()).toJson();
      final envelope = _wrap(value);
      if (utf8.encode(jsonEncode(envelope)).length > 512 * 1024) {
        throw const DataValidationException('单条通知摘要缓存超过 512 KiB');
      }
      index.remove(notice.id);
      index.add(notice.id);
      changes['${_prefix}summary.${notice.id}'] = envelope;
    }
    while (index.length > 500) {
      changes['${_prefix}summary.${index.removeAt(0)}'] = null;
    }
    changes['${_prefix}summary.index'] = index;
    await store.writeAll(changes);
  }

  Future<CachedValue<NoticePage>?> _readFeed(String key) async {
    final raw = await store.read('${_prefix}feed.$key');
    if (raw == null) return null;
    final r = _envelope(raw);
    final page = NoticePage.fromJson(r['value']);
    if (page.invalidItemCount != 0) {
      throw const DataValidationException('离线列表含无效通知');
    }
    final invalid = validatedCount(r['invalidItemCount']);
    final count = validatedCount(r['rawItemCount']);
    if (count < page.items.length + invalid) {
      throw const DataValidationException('离线列表分页计数损坏');
    }
    return _cached(
      r,
      NoticePage(
        items: page.items,
        total: page.total,
        nextCursor: page.nextCursor,
        snapshot: page.snapshot,
        invalidItemCount: invalid,
        rawItemCount: count,
      ),
    );
  }

  Future<CachedValue<NoticePage>?> cachedFeed(NoticeQuery query) =>
      _serial(() => _readFeed(query.cacheKey));

  Future<CachedValue<Notice>?> cachedFeedSummary(String id) =>
      _serial(() async {
        validatedNoticeId(id);
        CachedValue<Notice>? latest;
        for (final key in (await _index('feed', 20)).reversed) {
          CachedValue<NoticePage>? page;
          try {
            page = await _readFeed(key);
          } on DataValidationException {
            continue;
          } on FormatException {
            continue;
          }
          if (page == null) continue;
          for (final notice in page.value.items) {
            if (notice.id == id) {
              final item = CachedValue(notice, page.savedAt);
              latest = latest == null ? item : _fresher(item, latest);
              break;
            }
          }
        }
        return latest;
      });

  Future<void> saveFeed(NoticeQuery query, NoticePage page) =>
      _serial(() async {
        final key = query.cacheKey;
        final validated = NoticePage.fromJson(page.toJson());
        if (validated.invalidItemCount != 0 ||
            page.invalidItemCount < 0 ||
            page.rawItemCount < page.items.length + page.invalidItemCount) {
          throw const DataValidationException('离线列表内容或分页计数无效');
        }
        final envelope = _wrap(validated.toJson())
          ..['invalidItemCount'] = page.invalidItemCount
          ..['rawItemCount'] = page.rawItemCount;
        if (utf8.encode(jsonEncode(envelope)).length > 8 * 1024 * 1024) {
          throw const DataValidationException('通知列表离线缓存超过 8 MiB');
        }
        final index = await _index('feed', 20);
        index.remove(key);
        index.add(key);
        final changes = <String, Object?>{'${_prefix}feed.$key': envelope};
        while (index.length > 20) {
          changes['${_prefix}feed.${index.removeAt(0)}'] = null;
        }
        changes['${_prefix}feed.index'] = index;
        await store.writeAll(changes);
      });

  Future<List<Notice>> cachedNotices() => _serial(() async {
    final items = <String, CachedValue<Notice>>{};
    void add(CachedValue<Notice> next, {bool detail = false}) {
      final id = next.value.id;
      final previous = items[id];
      final newest = previous == null ? next : _fresher(previous, next);
      items[id] = detail && newest != next
          ? CachedValue(
              mergeNoticeBody(newest.value, next.value),
              newest.savedAt,
            )
          : newest;
    }

    for (final key in await _index('feed', 20)) {
      final cached = await _readFeed(key);
      if (cached != null) {
        for (final item in cached.value.items) {
          add(CachedValue(item, cached.savedAt));
        }
      }
    }
    for (final id in await _index('summary', 500)) {
      final cached = await _readNotice('summary', id);
      if (cached != null) add(cached);
    }
    for (final id in await _index('detail', 500)) {
      final cached = await _readNotice('detail', id);
      if (cached != null) add(cached, detail: true);
    }
    return List.unmodifiable(items.values.map((entry) => entry.value));
  });

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_ownsClient) _client.close();
  }
}
