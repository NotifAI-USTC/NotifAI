import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../services/notice_content.dart';
import 'models.dart';
import 'notice_repository.dart';

typedef _Json = Map<String, dynamic>;

List<String> _texts(Object? value) => List<String>.from(value as List);
String? _trusted(Object? value) =>
    value is String ? safeHttpUri(value, trusted: true)?.toString() : null;

class DiscoveryHit {
  DiscoveryHit(Map<String, dynamic> r)
    : id = validatedNoticeId(r['id']),
      title = r['title'] as String,
      source = r['source'] as String,
      date = r['publishDate'] as String?,
      deadline = r['deadline'] as String?,
      url = _trusted(r['originUrl']),
      audience = r['targetAudience'] as String,
      reasons = _texts(r['reasons']),
      places = _texts(r['places']),
      field = r['matchField'] as String,
      snippet = r['matchSnippet'] as String;
  final String id, title, source, audience, field, snippet;
  final String? date, deadline, url;
  final List<String> reasons, places;
}

List<DiscoveryHit> _hits(Object? value) => [
  for (final item in value as List) DiscoveryHit(validatedRecord(item)),
];

class DiscoveryGroup {
  DiscoveryGroup(this.title, this.hits, {this.url});
  final String title;
  final String? url;
  final List<DiscoveryHit> hits;
}

class DiscoveryResult {
  DiscoveryResult(this.groups, {this.notes = const [], this.truncated = false});
  final List<DiscoveryGroup> groups;
  final List<String> notes;
  final bool truncated;
}

enum DiscoveryMode {
  search('检索'),
  places('地点'),
  services('办事服务');

  const DiscoveryMode(this.label);
  final String label;
}

/// Public, unauthenticated requests only. No account client or device profile.
class DiscoveryApi {
  DiscoveryApi(NoticeRepository repository, {http.Client? client})
    : _base = repository.atomFeedUrl().resolve('discovery/'),
      _client = client ?? repository.httpClient,
      _owned = false;
  final Uri _base;
  final http.Client _client;
  final bool _owned;
  void close() {
    if (_owned) _client.close();
  }

  Future<_Json> _get(String path, [Map<String, String>? params]) async {
    final uri = _base.resolve(path).replace(queryParameters: params);
    final request = http.Request('GET', uri)..followRedirects = false;
    const timeout = Duration(seconds: 15);
    final response = await _client.send(request).timeout(timeout);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(timeout)) {
      if (bytes.length + chunk.length > 4 * 1024 * 1024) {
        throw const ApiException('结果过大，请缩小范围');
      }
      bytes.add(chunk);
    }
    if (response.statusCode != 200) {
      throw ApiException('搜索失败，请调整关键词或稍后重试。');
    }
    return validatedRecord(jsonDecode(utf8.decode(bytes.takeBytes())));
  }

  Future<DiscoveryResult> search(
    DiscoveryMode mode,
    String keyword, {
    String sourceId = '',
    String audience = '',
  }) async {
    final q = keyword.trim();
    if (mode == DiscoveryMode.search && q.isEmpty) {
      throw const ApiException('请输入检索词');
    }
    if (q.runes.length > (mode == DiscoveryMode.search ? 160 : 80)) {
      throw const ApiException('检索词过长');
    }
    final search = mode == DiscoveryMode.search;
    if (search && audience.trim().runes.length > 48) {
      throw const ApiException('知识检索的适用对象最多 48 个字。');
    }
    final result = await _get(mode.name, {
      'q': q,
      if (search && sourceId.isNotEmpty)
        'sourceId': validatedSourceId(sourceId)!,
      if (search && audience.trim().isNotEmpty) 'audience': audience.trim(),
    });
    if (mode == DiscoveryMode.search) {
      final hits = _hits(result['items']);
      return DiscoveryResult(
        [if (hits.isNotEmpty) DiscoveryGroup('检索结果', hits)],
        notes: _texts(result['interpretation']),
        truncated: result['truncated'] as bool,
      );
    }
    final groups = <DiscoveryGroup>[];
    for (final item in result['items'] as List) {
      final row = validatedRecord(item);
      final places = mode == DiscoveryMode.places;
      final keywords = _texts(row[places ? 'aliases' : 'keywords']);
      groups.add(
        DiscoveryGroup(
          [
            row[places ? 'campus' : 'group'] as String,
            row['name'] as String,
            ...keywords,
          ].where((s) => s.isNotEmpty).join(' · '),
          _hits(row['notices']),
          url: _trusted(row['originUrl']),
        ),
      );
    }
    return DiscoveryResult(groups);
  }

  Future<DiscoveryResult> related(String id) async {
    final result = await _get('related/${validatedNoticeId(id)}');
    final notice = DiscoveryHit(validatedRecord(result['notice']));
    if (notice.id != id) throw const ApiException('无法加载相关通知，请重试。');
    final timeline = _hits(result['timeline']);
    final history = _hits(result['history']);
    return DiscoveryResult(
      [
        DiscoveryGroup('原通知', [notice]),
        DiscoveryGroup('相关时间线', timeline),
        DiscoveryGroup('往年相似通知', history),
      ],
      notes: [
        for (final s in _texts(result['differences'])) '差异：$s',
        for (final s in _texts(result['patterns'])) '规律：$s',
      ],
      truncated: result['truncated'] as bool,
    );
  }
}
