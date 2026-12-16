import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../services/notice_content.dart';
import 'models.dart';
import 'notice_repository.dart';

/// Public, unauthenticated schedule data. Sessions and actions are the
/// server's verified projection of what a notice asks readers to do and when.

const scheduleActionKinds = {
  'registration',
  'submission',
  'event',
  'window',
  'result',
  'publication',
  'other',
};
const scheduleStates = {'active', 'cancelled', 'withdrawn', 'superseded'};
const scheduleVerifications = {
  'explicit',
  'verified',
  'inferred',
  'conflict',
  'legacy',
  'unknown',
};

String _field(Object? value, int max) {
  if (value is! String) {
    throw const DataValidationException('场次字段类型无效');
  }
  if (value.length > max) {
    throw const DataValidationException('场次字段过长');
  }
  return value;
}

String _required(Object? value, int max) {
  final text = _field(value, max);
  if (text.isEmpty) {
    throw const DataValidationException('场次必填字段为空');
  }
  return text;
}

String _choice(Object? value, Set<String> choices) {
  final text = _field(value, 40);
  if (!choices.contains(text)) {
    throw const DataValidationException('不支持的场次字段值');
  }
  return text;
}

String _date(Object? value) {
  final text = _field(value, 10);
  if (text.isEmpty) return '';
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text);
  final parsed = match == null ? null : DateTime.tryParse(text);
  if (parsed == null ||
      parsed.year != int.parse(match!.group(1)!) ||
      parsed.month != int.parse(match.group(2)!) ||
      parsed.day != int.parse(match.group(3)!)) {
    throw const DataValidationException('场次日期无效');
  }
  return text;
}

String _time(Object? value) {
  final text = _field(value, 5);
  return text.isEmpty ? '' : validatedDeadlineTime(text) ?? '';
}

bool _flag(Object? value) {
  if (value is! bool) {
    throw const DataValidationException('场次布尔字段无效');
  }
  return value;
}

int _version(Object? value) {
  if (value is! int || value < 1 || value > 1000000) {
    throw const DataValidationException('场次版本无效');
  }
  return value;
}

String _trustedLink(Object? value) =>
    value is String ? safeHttpUri(value, trusted: true)?.toString() ?? '' : '';

/// An action may drive automatic reminders only when the server verified it.
bool scheduleActionable(ScheduleAction action) =>
    action.status == 'active' &&
    (action.verification == 'explicit' || action.verification == 'verified') &&
    action.date.isNotEmpty;

class ScheduleAction {
  const ScheduleAction({
    required this.id,
    required this.sessionId,
    required this.noticeId,
    required this.kind,
    required this.label,
    required this.audience,
    required this.date,
    required this.time,
    required this.startDate,
    required this.startTime,
    required this.endDate,
    required this.endTime,
    required this.verification,
    required this.status,
    required this.evidence,
    required this.reason,
    required this.previousDate,
    required this.previousTime,
    required this.version,
    required this.capacityLimited,
    required this.before,
  });

  final String id, sessionId, noticeId, kind, label, audience;
  final String date, time, startDate, startTime, endDate, endTime;
  final String verification, status, evidence, reason;
  final String previousDate, previousTime;
  final int version;
  final bool capacityLimited, before;

  factory ScheduleAction.fromJson(Object? value) {
    final r = validatedRecord(value);
    final action = ScheduleAction(
      id: validatedOccurrenceId(r['id']),
      sessionId: validatedOccurrenceId(r['sessionId']),
      noticeId: validatedNoticeId(r['noticeId']),
      kind: _choice(r['kind'], scheduleActionKinds),
      label: _required(r['label'], 500),
      audience: _field(r['audience'], 4096),
      date: _date(r['date']),
      time: _time(r['time']),
      startDate: _date(r['startDate']),
      startTime: _time(r['startTime']),
      endDate: _date(r['endDate']),
      endTime: _time(r['endTime']),
      verification: _choice(r['verification'], scheduleVerifications),
      status: _choice(r['status'], scheduleStates),
      evidence: _field(r['evidence'], 4096),
      reason: _field(r['reason'], 4096),
      previousDate: _date(r['previousDate']),
      previousTime: _time(r['previousTime']),
      version: _version(r['version']),
      capacityLimited: _flag(r['capacityLimited']),
      before: _flag(r['before']),
    );
    if (scheduleActionable(action) && action.evidence.trim().isEmpty) {
      throw const DataValidationException('可执行动作缺少原文依据');
    }
    return action;
  }
}

class ScheduleOrigin {
  const ScheduleOrigin({
    required this.noticeId,
    required this.source,
    required this.sourceId,
    required this.originUrl,
  });

  final String noticeId, source, sourceId, originUrl;

  factory ScheduleOrigin.fromJson(Object? value) {
    final r = validatedRecord(value);
    return ScheduleOrigin(
      noticeId: validatedNoticeId(r['noticeId']),
      source: _required(r['source'], 240),
      sourceId: validatedSourceId(r['sourceId']) ?? '',
      originUrl: _trustedLink(r['originUrl']),
    );
  }
}

class ScheduleSession {
  const ScheduleSession({
    required this.noticeId,
    required this.source,
    required this.sourceId,
    required this.originUrl,
    required this.id,
    required this.title,
    required this.publishDate,
    required this.category,
    required this.campus,
    required this.location,
    required this.mode,
    required this.organizer,
    required this.speaker,
    required this.cover,
    required this.registration,
    required this.audience,
    required this.status,
    required this.actions,
    required this.sources,
    required this.updatedAt,
  });

  final String noticeId, source, sourceId, originUrl;
  final String id, title, publishDate, category, campus, location, mode;
  final String organizer, speaker, cover, registration, audience, status;
  final List<ScheduleAction> actions;
  final List<ScheduleOrigin> sources;
  final String updatedAt;

  ScheduleAction? action(String id) {
    for (final action in actions) {
      if (action.id == id) return action;
    }
    return null;
  }

  factory ScheduleSession.fromJson(Object? value) {
    final origin = ScheduleOrigin.fromJson(value);
    final r = validatedRecord(value);
    final rawActions = r['actions'];
    if (rawActions is! List || rawActions.length > 128) {
      throw const DataValidationException('场次动作必须是至多 128 项的数组');
    }
    final actionIds = <String>{};
    final actions = <ScheduleAction>[];
    for (final item in rawActions) {
      final action = ScheduleAction.fromJson(item);
      if (!actionIds.add(action.id)) {
        throw const DataValidationException('场次动作 ID 重复');
      }
      actions.add(action);
    }
    final rawSources = r['sources'];
    if (rawSources is! List || rawSources.length > 500) {
      throw const DataValidationException('场次来源必须是至多 500 项的数组');
    }
    final sourceIds = <String>{};
    final sources = <ScheduleOrigin>[];
    for (final item in rawSources) {
      final source = ScheduleOrigin.fromJson(item);
      if (!sourceIds.add(source.noticeId)) {
        throw const DataValidationException('场次来源重复');
      }
      sources.add(source);
    }
    final id = validatedOccurrenceId(r['id']);
    final status = _choice(r['status'], scheduleStates);
    if (actions.any(
      (action) =>
          action.sessionId != id ||
          action.noticeId != origin.noticeId ||
          (status != 'active' && scheduleActionable(action)),
    )) {
      throw const DataValidationException('动作不属于该场次');
    }
    return ScheduleSession(
      noticeId: origin.noticeId,
      source: origin.source,
      sourceId: origin.sourceId,
      originUrl: origin.originUrl,
      id: id,
      title: _required(r['title'], 800),
      publishDate: _date(r['publishDate']),
      category: _field(r['category'], 4096),
      campus: _field(r['campus'], 4096),
      location: _field(r['location'], 4096),
      mode: _field(r['mode'], 4096),
      organizer: _field(r['organizer'], 4096),
      speaker: _field(r['speaker'], 4096),
      cover: _trustedLink(r['cover']),
      registration: _field(r['registration'], 4096),
      audience: _field(r['audience'], 4096),
      status: status,
      actions: actions,
      sources: sources,
      updatedAt: _required(r['updatedAt'], 64),
    );
  }
}

class ScheduleResult {
  const ScheduleResult(this.items, this.total);
  final List<ScheduleSession> items;
  final int total;
}

/// A verified activity opening together with the session it belongs to.
typedef ScheduleOpening = ({ScheduleSession session, ScheduleAction opening});

List<ScheduleSession> _sessions(Object? value, int max) {
  if (value is! List || value.length > max) {
    throw DataValidationException('场次必须是至多 $max 项的数组');
  }
  final ids = <String>{};
  final sessions = <ScheduleSession>[];
  for (final item in value) {
    final session = ScheduleSession.fromJson(item);
    if (!ids.add(session.id)) {
      throw const DataValidationException('场次 ID 重复');
    }
    sessions.add(session);
  }
  return sessions;
}

/// Public, unauthenticated requests only. No account client or device profile.
class ScheduleApi {
  ScheduleApi(NoticeRepository repository, {http.Client? client})
    : _base = repository.atomFeedUrl().resolve('schedule/'),
      _client = client ?? repository.httpClient,
      _owned = false;

  final Uri _base;
  final http.Client _client;
  final bool _owned;

  void close() {
    if (_owned) _client.close();
  }

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String>? query,
  ]) async {
    final uri = _base
        .resolve(path)
        .replace(queryParameters: query?.isEmpty == true ? null : query);
    final request = http.Request('GET', uri)..followRedirects = false;
    const timeout = Duration(seconds: 15);
    final response = await _client.send(request).timeout(timeout);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(timeout)) {
      if (bytes.length + chunk.length > 4 * 1024 * 1024) {
        throw const ApiException('办理时间数据过大');
      }
      bytes.add(chunk);
    }
    if (response.statusCode != 200) {
      throw const ApiException('办理时间加载失败，请稍后重试。');
    }
    return validatedRecord(jsonDecode(utf8.decode(bytes.takeBytes())));
  }

  Future<List<ScheduleSession>> forNotice(String noticeId) async {
    final result = await _get('notice/${validatedNoticeId(noticeId)}');
    return _sessions(result['items'], 128);
  }

  Future<ScheduleResult> sessions({
    String? from,
    String? to,
    String? campus,
    String? category,
    String? id,
    int limit = 100,
    int offset = 0,
  }) async {
    if (limit < 1 || limit > 500 || offset < 0) {
      throw const ApiException('活动查询范围无效');
    }
    final result = await _get('sessions', {
      'from': ?from,
      'to': ?to,
      'campus': ?campus,
      'category': ?category,
      if (id != null) 'id': validatedOccurrenceId(id),
      'limit': '$limit',
      'offset': '$offset',
    });
    final items = _sessions(result['items'], 500);
    final total = validatedCount(result['total']);
    if (total < items.length) {
      throw const DataValidationException('场次总数小于返回的场次数');
    }
    return ScheduleResult(items, total);
  }

  /// Calendar subscription for every public activity, or one session.
  Uri sessionFeedUrl([String? sessionId]) => _base
      .resolve('events.ics')
      .replace(
        queryParameters: sessionId == null
            ? null
            : {'id': validatedOccurrenceId(sessionId)},
      );
}
