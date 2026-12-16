import 'dart:math';

import 'package:flutter/foundation.dart';

import '../services/ics.dart';
import '../state/user_settings.dart';
import 'local_store.dart';
import 'models.dart';
import 'notice_analysis.dart';
import 'notice_repository.dart';
import 'schedule_api.dart';

const taskTypes = ['报名与申请', '学业', '活动', '其他'];
typedef TaskMaterial = ({String text, bool checked});

final _random = Random.secure();
String _taskId() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

String _text(Object? value, {bool required = false}) {
  if (value is! String || (required && value.trim().isEmpty)) {
    throw const DataValidationException('待办文字无效');
  }
  return value;
}

bool _flag(Object? value) {
  if (value is! bool) throw const DataValidationException('待办标记无效');
  return value;
}

List<T> _rows<T>(Object? value, T Function(Object?) decode) {
  if (value is! List) throw const DataValidationException('待办列表无效');
  return value.map(decode).toList();
}

DateTime? _instant(Object? value) {
  final stamp = validatedTimestamp(value);
  return stamp == null ? null : DateTime.parse(stamp).toUtc();
}

Map<String, Object> _actionJson(ScheduleAction a) => {
  'id': a.id,
  'sessionId': a.sessionId,
  'noticeId': a.noticeId,
  'kind': a.kind,
  'label': a.label,
  'audience': a.audience,
  'date': a.date,
  'time': a.time,
  'before': a.before,
  'startDate': a.startDate,
  'startTime': a.startTime,
  'endDate': a.endDate,
  'endTime': a.endTime,
  'verification': a.verification,
  'status': a.status,
  'evidence': a.evidence,
  'reason': a.reason,
  'previousDate': a.previousDate,
  'previousTime': a.previousTime,
  'version': a.version,
  'capacityLimited': a.capacityLimited,
};

String _location(ScheduleSession s) => s.location.contains(s.campus)
    ? s.location
    : [s.campus, s.location].where((part) => part.isNotEmpty).join(' · ');

bool _sameArrangement(ScheduleAction a, ScheduleAction b) =>
    a.date == b.date &&
    a.time == b.time &&
    a.before == b.before &&
    a.startDate == b.startDate &&
    a.startTime == b.startTime &&
    a.endDate == b.endDate &&
    a.endTime == b.endTime &&
    a.kind == b.kind &&
    a.label == b.label &&
    a.audience == b.audience &&
    a.evidence == b.evidence &&
    a.reason == b.reason &&
    a.capacityLimited == b.capacityLimited &&
    a.verification == b.verification;

/// [deadlines] is the last accepted official arrangement. [proposed] is the
/// latest revision, never the baseline for a subsequent comparison. Legacy
/// dates were editable so they are migrated as personal, not verified dates.
class PersonalTask {
  PersonalTask({
    String? id,
    this.noticeId,
    this.source = '个人',
    required this.title,
    this.type = '其他',
    this.important = false,
    this.occurrenceId,
    this.actionId,
    this.sessionId,
    this.actionKind,
    this.version,
    this.location = '',
    this.deadlines = const [],
    this.proposed,
    this.cancelled = false,
    this.changeReason = '',
    this.personalDate,
    this.remindAt,
    this.autoRemind = false,
    this.notifiedAt,
    this.snoozedUntil,
    this.completedAt,
    this.hidden = false,
    this.materials = const [],
    this.notes = '',
    this.personalConfirm = false,
    DateTime? updatedAt,
  }) : id = id ?? _taskId(),
       updatedAt = updatedAt ?? DateTime.now().toUtc();

  final String id, source, title, type, location, changeReason, notes;
  final String? noticeId, occurrenceId, actionId, sessionId, actionKind;
  final int? version;
  final bool important, cancelled, hidden, autoRemind, personalConfirm;
  final List<ScheduleAction> deadlines;
  final List<ScheduleAction>? proposed;
  final CampusDue? personalDate;
  final DateTime? remindAt, notifiedAt, snoozedUntil, completedAt;
  final DateTime updatedAt;
  final List<TaskMaterial> materials;

  bool get done => completedAt != null;
  bool get active => !done && !hidden && !cancelled;
  bool get changed => cancelled || proposed != null;
  ScheduleAction? get latest => (proposed ?? deadlines).firstOrNull;
  bool get confirmed =>
      !cancelled &&
      (verifiedDate ||
          (personalConfirm &&
              proposed == null &&
              latest?.status == 'active' &&
              latest?.verification == 'inferred' &&
              latest!.date.isNotEmpty));
  bool get verifiedDate => latest != null && scheduleActionable(latest!);

  PersonalTask toggle() =>
      copyWith(completedAt: () => done ? null : DateTime.now().toUtc());

  /// Nullable edits distinguish clearing a field from leaving it alone.
  PersonalTask copyWith({
    String? title,
    String? type,
    bool? important,
    bool? hidden,
    String? notes,
    List<TaskMaterial>? materials,
    CampusDue? Function()? personalDate,
    DateTime? Function()? completedAt,
    DateTime? Function()? remindAt,
    DateTime? Function()? snoozedUntil,
    DateTime? Function()? notifiedAt,
    bool? autoRemind,
    bool? personalConfirm,
    List<ScheduleAction>? deadlines,
    List<ScheduleAction>? Function()? proposed,
    bool? cancelled,
    String? changeReason,
    String? location,
    int? version,
    String? actionKind,
  }) => PersonalTask(
    id: id,
    noticeId: noticeId,
    occurrenceId: occurrenceId,
    source: source,
    title: title ?? this.title,
    type: type ?? this.type,
    important: important ?? this.important,
    hidden: hidden ?? this.hidden,
    notes: notes ?? this.notes,
    materials: materials ?? this.materials,
    actionId: actionId,
    sessionId: sessionId,
    actionKind: actionKind ?? this.actionKind,
    version: version ?? this.version,
    location: location ?? this.location,
    deadlines: deadlines ?? this.deadlines,
    proposed: proposed == null ? this.proposed : proposed(),
    cancelled: cancelled ?? this.cancelled,
    changeReason: changeReason ?? this.changeReason,
    personalConfirm: personalConfirm ?? this.personalConfirm,
    personalDate: personalDate == null ? this.personalDate : personalDate(),
    remindAt: remindAt == null ? this.remindAt : remindAt(),
    autoRemind: autoRemind ?? this.autoRemind,
    snoozedUntil: snoozedUntil == null ? this.snoozedUntil : snoozedUntil(),
    notifiedAt: notifiedAt == null ? this.notifiedAt : notifiedAt(),
    completedAt: completedAt == null ? this.completedAt : completedAt(),
  );

  PersonalTask acceptDates() {
    if (cancelled ||
        proposed == null ||
        proposed!.isEmpty ||
        latest!.date.isEmpty) {
      throw StateError('没有可采用的新日期');
    }
    return copyWith(
      deadlines: proposed,
      proposed: () => null,
      personalConfirm: false,
      changeReason: '',
    );
  }

  PersonalTask reconcileAction(List<ScheduleSession> sessions) {
    if (actionId == null) return this;
    final session = sessions
        .where((s) => s.id == sessionId && s.noticeId == noticeId)
        .firstOrNull;
    final action = session?.action(actionId!);
    if (action != null && action.version < version!) return this;
    final status = session?.status == 'active'
        ? action?.status
        : session?.status;
    final reason = switch (status) {
      'cancelled' => '已取消',
      'withdrawn' => '原文已撤回',
      'superseded' => '该版本已被替代',
      null => '原文或该动作已移除',
      _ => '',
    };
    final accepted =
        action != null && _sameArrangement(deadlines.single, action);
    final replacement = accepted ? null : <ScheduleAction>[?action];
    final nextVersion = action?.version ?? version;
    final nextLocation = session == null ? location : _location(session);
    final confirmed =
        personalConfirm && accepted && version == nextVersion && reason.isEmpty;
    if (nextVersion == version &&
        location == nextLocation &&
        reason == changeReason &&
        cancelled == reason.isNotEmpty &&
        personalConfirm == confirmed &&
        (replacement == null
            ? proposed == null
            : proposed != null &&
                  (action == null
                      ? proposed!.isEmpty
                      : proposed!.isNotEmpty &&
                            _sameArrangement(proposed!.single, action)))) {
      return this;
    }
    return copyWith(
      proposed: () => replacement,
      version: nextVersion,
      actionKind: action?.kind,
      location: nextLocation,
      cancelled: reason.isNotEmpty,
      changeReason: reason,
      personalConfirm: confirmed,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'noticeId': noticeId,
    'source': source,
    'title': title,
    'type': type,
    'important': important,
    'hidden': hidden,
    'actionId': ?actionId,
    'occurrenceId': ?occurrenceId,
    'sessionId': ?sessionId,
    'actionKind': ?actionKind,
    'version': ?version,
    'location': location,
    'cancelled': cancelled,
    'changeReason': changeReason,
    'deadlines': deadlines.map(_actionJson).toList(),
    'proposed': ?proposed?.map(_actionJson).toList(),
    'personalDate': ?personalDate?.date,
    'personalTime': ?personalDate?.time,
    'remindAt': ?remindAt?.toUtc().toIso8601String(),
    'autoRemind': autoRemind,
    'notifiedAt': ?notifiedAt?.toUtc().toIso8601String(),
    'snoozedUntil': ?snoozedUntil?.toUtc().toIso8601String(),
    'completedAt': ?completedAt?.toUtc().toIso8601String(),
    'materials': [
      for (final m in materials) {'text': m.text, 'checked': m.checked},
    ],
    'notes': notes,
    'personalConfirm': personalConfirm,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  factory PersonalTask._legacy(Object? value) {
    final r = validatedRecord(value);
    return PersonalTask(
      noticeId: validatedNoticeId(r['noticeId']),
      source: '原通知',
      occurrenceId: r['occurrenceId'] == null
          ? null
          : validatedOccurrenceId(r['occurrenceId']),
      title: _text(r['title'], required: true),
      completedAt: _flag(r['done']) ? DateTime.now().toUtc() : null,
      personalDate: r['date'] == null
          ? null
          : CampusDue(_text(r['date']), validatedDeadlineTime(r['time'])),
    );
  }

  factory PersonalTask.fromJson(Object? value) {
    final r = validatedRecord(value);
    final type = _text(r['type']);
    final noticeId = r['noticeId'] == null
        ? null
        : validatedNoticeId(r['noticeId']);
    final actionId = r['actionId'] == null
        ? null
        : validatedOccurrenceId(r['actionId']);
    final sessionId = r['sessionId'] == null
        ? null
        : validatedOccurrenceId(r['sessionId']);
    final version = r['version'] == null
        ? null
        : validatedCount(r['version'], max: 1000000);
    final deadlines = _rows(r['deadlines'], ScheduleAction.fromJson);
    final proposed = r['proposed'] == null
        ? null
        : _rows(r['proposed'], ScheduleAction.fromJson);
    final updatedAt = _instant(r['updatedAt']);
    if (!taskTypes.contains(type) ||
        updatedAt == null ||
        (actionId == null
            ? sessionId != null ||
                  r['actionKind'] != null ||
                  version != null ||
                  deadlines.isNotEmpty ||
                  proposed != null
            : noticeId == null ||
                  sessionId == null ||
                  version == null ||
                  version < 1 ||
                  !scheduleActionKinds.contains(r['actionKind']) ||
                  deadlines.length != 1 ||
                  (proposed?.length ?? 0) > 1 ||
                  [...deadlines, ...?proposed].any(
                    (a) =>
                        a.id != actionId ||
                        a.sessionId != sessionId ||
                        a.noticeId != noticeId ||
                        a.version > version,
                  ))) {
      throw const DataValidationException('待办关联信息无效');
    }
    return PersonalTask(
      id: validatedOccurrenceId(r['id']),
      noticeId: noticeId,
      occurrenceId: r['occurrenceId'] == null
          ? null
          : validatedOccurrenceId(r['occurrenceId']),
      title: _text(r['title'], required: true),
      type: type,
      source: _text(r['source'], required: true),
      important: _flag(r['important']),
      hidden: _flag(r['hidden']),
      actionId: actionId,
      sessionId: sessionId,
      actionKind: r['actionKind'] as String?,
      version: version,
      location: _text(r['location']),
      deadlines: deadlines,
      proposed: proposed,
      cancelled: _flag(r['cancelled']),
      changeReason: _text(r['changeReason']),
      personalDate: r['personalDate'] == null
          ? null
          : CampusDue(
              _text(r['personalDate']),
              validatedDeadlineTime(r['personalTime']),
            ),
      remindAt: _instant(r['remindAt']),
      autoRemind: _flag(r['autoRemind']),
      notifiedAt: _instant(r['notifiedAt']),
      snoozedUntil: _instant(r['snoozedUntil']),
      completedAt: _instant(r['completedAt']),
      notes: _text(r['notes']),
      personalConfirm: _flag(r['personalConfirm']),
      updatedAt: updatedAt,
      materials: _rows(r['materials'], (item) {
        final m = validatedRecord(item);
        return (
          text: _text(m['text'], required: true),
          checked: _flag(m['checked']),
        );
      }),
    );
  }
}

bool matchesSaved(
  Notice notice,
  String keyword,
  Iterable<String> tags, {
  String note = '',
}) {
  final query = keyword.trim().toLowerCase();
  if (query.isEmpty) return true;
  return [
    notice.title,
    notice.source,
    notice.aiSummary,
    notice.targetAudience,
    notice.coreAction,
    ...notice.deadlineOccurrences.map((stage) => stage.description),
    ...tags,
    ...notice.categories.map((c) => categoryNames[c] ?? c),
    ...notice.attachments.map((a) => a.name),
    notice.cleanContent,
    note,
  ].any((text) => text.toLowerCase().contains(query));
}

/// Private notes stay on this device: never synced, shared or exported.
const favoriteNoteLimit = 500;
const _maxFavoriteRows = 10000;

String noticeNoteKey(String id) => 'notice:$id';

/// The “全部” view keeps its own note under an empty folder id.
String folderNoteKey(String? folderId) => 'folder:${folderId ?? ''}';

bool _isNoteKey(String key) {
  if (key.startsWith('notice:')) return isValidNoticeId(key.substring(7));
  if (key.startsWith('folder:')) {
    final id = key.substring(7);
    return id.isEmpty || isValidNoticeId(id);
  }
  return false;
}

/// Local-only favorite workspace: archived ids, manual order and private
/// notes. It is never part of synced preferences, backups or exports.
class FavoritesWorkspace {
  const FavoritesWorkspace({
    this.archived = const {},
    this.order = const [],
    this.notes = const {},
  });

  final Set<String> archived;
  final List<String> order;
  final Map<String, String> notes;

  /// Manual rank; unranked ids sort after every ranked id.
  Map<String, int> get rank => {
    for (var i = 0; i < order.length; i++) order[i]: i,
  };

  String note(String key) => notes[key] ?? '';

  Map<String, Object?> toJson() => {
    'archived': [...archived],
    'order': [...order],
    'notes': {...notes},
  };

  factory FavoritesWorkspace.fromJson(Object? value) {
    final r = validatedRecord(value);
    List<String> ids(String field) {
      final raw = r[field];
      if (raw is! List || raw.length > _maxFavoriteRows) {
        throw DataValidationException('收藏工作区 $field 无效');
      }
      final seen = <String>{};
      for (final item in raw) {
        seen.add(validatedNoticeId(item));
      }
      return seen.toList();
    }

    final rawNotes = r['notes'];
    if (rawNotes is! Map<String, dynamic> ||
        rawNotes.length > _maxFavoriteRows) {
      throw const DataValidationException('收藏工作区备注无效');
    }
    final notes = <String, String>{};
    for (final entry in rawNotes.entries) {
      final text = entry.value;
      if (text is! String ||
          text.length > favoriteNoteLimit ||
          !_isNoteKey(entry.key)) {
        throw const DataValidationException('收藏工作区备注无效');
      }
      notes[entry.key] = text;
    }
    return FavoritesWorkspace(
      archived: ids('archived').toSet(),
      order: ids('order'),
      notes: notes,
    );
  }
}

/// One deadline of a notice: a real occurrence, or the compatibility date.
class DeadlinePoint {
  const DeadlinePoint({
    required this.date,
    this.time,
    this.label = '',
    this.occurrenceId,
    this.audience,
    this.before = false,
  });

  final String date, label;
  final String? time, occurrenceId, audience;
  final bool before;
}

bool _isDateOnly(String value) {
  try {
    parseDateOnly(value);
    return true;
  } on DataValidationException {
    return false;
  }
}

int? _dayNumber(String value) {
  if (!_isDateOnly(value)) return null;
  final date = parseDateOnly(value);
  return DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/
      86400000;
}

/// Occurrences win; the compatibility date is a projection, not an event.
List<DeadlinePoint> deadlinePoints(Notice notice) {
  if (notice.deadlineOccurrences.isNotEmpty) {
    return [
      for (final item in notice.deadlineOccurrences)
        DeadlinePoint(
          date: item.date,
          time: item.time,
          label: item.label,
          occurrenceId: item.occurrenceId,
          audience: item.audience,
          before: item.before,
        ),
    ]..sort(compareDeadlinePoints);
  }
  final deadline = notice.deadline;
  if (deadline == null || !_isDateOnly(deadline)) return const [];
  return [DeadlinePoint(date: deadline)];
}

/// An unknown time is an all-day deadline, not midnight.
int compareDeadlinePoints(DeadlinePoint a, DeadlinePoint b) {
  final byDate = a.date.compareTo(b.date);
  if (byDate != 0) return byDate;
  final byTime = (a.time ?? '24:00').compareTo(b.time ?? '24:00');
  if (byTime != 0) return byTime;
  final byLabel = a.label.compareTo(b.label);
  if (byLabel != 0) return byLabel;
  return (a.occurrenceId ?? '').compareTo(b.occurrenceId ?? '');
}

String deadlinePointText(DeadlinePoint point) => [
  point.label,
  point.date + (point.before && point.time == null ? '前' : ''),
  if (point.time != null) '${point.time}${point.before ? '前' : ''}（北京时间）',
  ?point.audience,
].where((part) => part.isNotEmpty).join(' ');

/// The nearest deadline point of [notice] on [today] through [today] + [days],
/// both ends inclusive. Null when no point falls into the window.
DeadlinePoint? urgentDeadlinePoint(
  Notice notice, {
  required String today,
  int days = 7,
}) {
  final start = _dayNumber(today);
  if (start == null) return null;
  for (final point in deadlinePoints(notice)) {
    final value = _dayNumber(point.date);
    if (value == null) continue;
    final distance = value - start;
    if (distance >= 0 && distance <= days) return point;
  }
  return null;
}

/// Scan results keep light cards only: no body, attachments or analysis.
Notice lightFavoriteCard(Notice notice) => Notice(
  id: notice.id,
  title: notice.title,
  source: notice.source,
  publishDate: notice.publishDate,
  aiSummary: notice.aiSummary,
  targetAudience: notice.targetAudience,
  coreAction: notice.coreAction,
  originUrl: notice.originUrl,
  deadline: notice.deadline,
  deadlineOccurrences: notice.hasDeadlineProjection
      ? notice.deadlineOccurrences
      : null,
  contentType: notice.contentType,
  firstSeen: notice.firstSeen,
  lastCrawl: notice.lastCrawl,
  sourceId: notice.sourceId,
  canonicalId: notice.canonicalId,
  analysisStatus: notice.analysisStatus,
  revision: notice.revision,
  metadataUpdatedAt: notice.metadataUpdatedAt,
  contentUpdatedAt: notice.contentUpdatedAt,
  analysisUpdatedAt: notice.analysisUpdatedAt,
  matchField: notice.matchField,
  matchSnippet: notice.matchSnippet,
  categories: notice.categories,
);

/// One line without control characters, bidi overrides or line breaks.
String _singleLine(String value, [int? limit]) {
  final line = value
      .replaceAll(
        RegExp('[\u0000-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069\\s]+'),
        ' ',
      )
      .trim();
  if (limit == null || line.length <= limit) return line;
  final chars = line.runes.toList();
  if (chars.length <= limit) return line;
  return '${String.fromCharCodes(chars.take(limit - 1))}…';
}

String? trustedOriginalLink(Notice notice) {
  final value = notice.originUrl;
  if (value.isEmpty || hasRawUrlCredentials(value)) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !isValidHttpUri(uri) ||
      uri.scheme != 'https' ||
      !isTrustedNoticeHost(uri.host)) {
    return null;
  }
  return uri.toString();
}

/// Calendar events of one favorite. Empty when the notice has no usable date.
List<IcsEvent> favoriteNoticeEvents(
  Notice notice, {
  required String Function(Notice) detailUrl,
}) {
  if (!isValidNoticeId(notice.id)) return const [];
  final points = notice.deadlineOccurrences.isNotEmpty
      ? deadlinePoints(notice)
      : const <DeadlinePoint>[];
  final publishDate = notice.publishDate;
  if (points.isEmpty && (publishDate == null || !_isDateOnly(publishDate))) {
    return const [];
  }
  final original = trustedOriginalLink(notice);
  final title = _singleLine(notice.title);
  final description = [
    '来源: ${_singleLine(notice.source)}',
    _singleLine(
      notice.coreAction.isNotEmpty ? notice.coreAction : notice.aiSummary,
      300,
    ),
    if (original != null) '原文: $original',
    detailUrl(notice),
  ].where((line) => line.isNotEmpty).join('\n');
  if (points.isEmpty) {
    return [
      IcsEvent(
        uid: '${notice.id}-publish',
        start: publishDate!,
        title: '发布 · $title',
        description: description,
        revision: notice.revision,
        updatedAt: notice.metadataUpdatedAt,
      ),
    ];
  }
  return [
    for (final point in points)
      IcsEvent(
        uid: point.occurrenceId == null
            ? '${notice.id}-deadline'
            : '${notice.id}-deadline-${point.occurrenceId}',
        start: point.date,
        beijingTime: point.time,
        title: [
          '截止',
          _singleLine(point.label),
          title,
        ].where((part) => part.isNotEmpty).join(' · '),
        description:
            '截止: ${_singleLine(deadlinePointText(point))}\n$description',
        revision: notice.revision,
        updatedAt: notice.metadataUpdatedAt,
      ),
  ];
}

/// Calendar events for a favorites export; notices without any usable date
/// are counted in `skipped` instead of producing an event.
({List<IcsEvent> events, int skipped}) favoritesIcsPlan(
  List<Notice> notices, {
  required String Function(Notice) detailUrl,
}) {
  final events = <IcsEvent>[];
  var skipped = 0;
  for (final notice in notices) {
    final entries = favoriteNoticeEvents(notice, detailUrl: detailUrl);
    if (entries.isEmpty) skipped++;
    events.addAll(entries);
  }
  return (events: events, skipped: skipped);
}

// Escape HTML and Markdown delimiters, preserving ISO date separators.
String _literal(String text) {
  final line = _singleLine(text);
  final buffer = StringBuffer();
  for (final rune in line.runes) {
    final escaped =
        (rune >= 0x21 && rune <= 0x2C) ||
        rune == 0x2E ||
        rune == 0x2F ||
        (rune >= 0x3A && rune <= 0x40) ||
        (rune >= 0x5B && rune <= 0x60) ||
        (rune >= 0x7B && rune <= 0x7E);
    buffer.write(
      escaped ? '\\${String.fromCharCode(rune)}' : String.fromCharCode(rune),
    );
  }
  return buffer.toString();
}

String _markdownLink(String url) => url
    .replaceAllMapped(
      RegExp(r'[()<>\\]'),
      (match) => '%${match[0]!.codeUnitAt(0).toRadixString(16)}',
    )
    .replaceAll('&', '&amp;');

/// Markdown export of a favorites folder. Notes, tags and bodies stay out.
String favoritesMarkdown(
  String folderName,
  List<Notice> notices, {
  required String Function(Notice) detailUrl,
}) {
  final lines = ['# ${_literal(folderName)}', ''];
  for (final notice in notices) {
    final original = trustedOriginalLink(notice);
    lines.addAll([
      '## ${_literal(notice.title)}',
      '',
      '- 来源：${_literal(notice.source)}',
    ]);
    final publishDate = notice.publishDate;
    if (publishDate != null) lines.add('- 发布：${_literal(publishDate)}');
    for (final point in deadlinePoints(notice)) {
      lines.add('- 截止：${_literal(deadlinePointText(point))}');
    }
    if (notice.coreAction.isNotEmpty) {
      lines.add('- 事项：${_literal(notice.coreAction)}');
    }
    if (notice.aiSummary.isNotEmpty) {
      lines.add('- 摘要：${_literal(notice.aiSummary)}');
    }
    if (original != null) lines.add('- [原文](${_markdownLink(original)})');
    lines.addAll(['- [通知详情](${_markdownLink(detailUrl(notice))})', '']);
  }
  return lines.join('\n');
}

/// Each instance is bound to one profile generation, including across awaits.
/// Never put personal tasks or the pack index in synced preferences or the LRU.
class PersonalWorkspace {
  PersonalWorkspace(this._store, this._settings)
    : _version = _settings.profileVersion,
      _scope = _settings.accountMode
          ? 'account:${Uri.encodeComponent(_settings.accountId ?? '')}'
          : 'guest';
  final LocalStore _store;
  final UserSettings _settings;
  final int _version;
  final String _scope;
  String get _tasks => 'tasks.v2:$_scope';
  static final _changes = Expando<ValueNotifier<int>>();
  ValueNotifier<int> get _revision => _changes[_store] ??= ValueNotifier(0);
  Listenable get taskChanges => _revision;
  String get _pack => 'offline.v1:$_scope';
  bool get active =>
      _settings.profileReady && _settings.profileVersion == _version;
  void _check() {
    if (!active) throw StateError('账号已切换或尚未就绪，请重新打开');
  }

  static final _tails = Expando<Future<void>>();
  Future<T> _serial<T>(Future<T> Function() operation) {
    final next = (_tails[_store] ?? Future<void>.value()).then((_) async {
      _check();
      final result = await operation();
      _check();
      return result;
    });
    _tails[_store] = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<List<PersonalTask>> _readTasks() async {
    final rows = await _store.read(_tasks);
    if (rows != null) return _rows(rows, PersonalTask.fromJson);
    final old = await _store.read('tasks.v1:$_scope');
    if (old == null) return [];
    final migrated = _rows(old, PersonalTask._legacy);
    _check();
    await _store.write(_tasks, migrated.map((task) => task.toJson()).toList());
    return migrated;
  }

  Future<List<PersonalTask>> tasks() => _serial(_readTasks);

  /// Re-read after network requests and atomically claim reminders or apply
  /// revisions without overwriting a concurrent personal edit.
  Future<void> updateTasks(bool Function(List<PersonalTask>) update) =>
      _serial(() async {
        final all = await _readTasks();
        _check();
        if (!update(all)) return;
        if (all.length > 1000) throw StateError('最多保存 1000 条待办，请先清理已完成事项');
        await _store.write(_tasks, all.map((t) => t.toJson()).toList());
        if (active) _revision.value++;
      });

  Future<void> changeTask(
    PersonalTask task, {
    PersonalTask? original,
    bool remove = false,
    bool create = false,
  }) => updateTasks((all) {
    final index = all.indexWhere((item) => item.id == task.id);
    if (create) {
      if (index >= 0 ||
          task.actionId != null &&
              all.any((t) => t.actionId == task.actionId)) {
        throw StateError('此待办已存在');
      }
      all.add(task);
    } else if (index < 0) {
      throw StateError('待办已删除，请刷新');
    } else if (original != null && original.updatedAt != all[index].updatedAt) {
      throw StateError('待办已发生变化，请重新打开后编辑');
    } else if (remove) {
      all.removeAt(index);
    } else {
      all[index] = task;
    }
    return true;
  });

  Future<PersonalTask> addAction(
    ScheduleSession session,
    ScheduleAction action, {
    bool personalConfirm = false,
    Notice? notice,
  }) async {
    late PersonalTask result;
    await updateTasks((tasks) {
      final current = session.action(action.id);
      if (current == null ||
          current.sessionId != session.id ||
          current.noticeId != session.noticeId ||
          current.version != action.version ||
          action.sessionId != session.id ||
          action.noticeId != session.noticeId ||
          !_sameArrangement(current, action)) {
        throw StateError('安排已变化，请刷新后核对');
      }
      final index = tasks.indexWhere((t) => t.actionId == current.id);
      if (index != -1) {
        final old = tasks[index];
        if (old.sessionId != session.id || old.noticeId != session.noticeId) {
          throw StateError('待办关联信息不一致，请刷新');
        }
        result = old.reconcileAction([session]);
        tasks[index] = result;
        return result != old;
      }
      final inferred =
          personalConfirm &&
          current.verification == 'inferred' &&
          current.date.isNotEmpty;
      if (session.status != 'active' ||
          current.status != 'active' ||
          (!scheduleActionable(current) && !inferred)) {
        throw StateError('日期未核实或安排已失效，请核对原文后手动新建待办');
      }
      parseDateOnly(current.date);
      final related = tasks.indexWhere(
        (t) =>
            t.noticeId == session.noticeId &&
            t.actionId == null &&
            t.occurrenceId == current.id,
      );
      final old = related < 0 ? null : tasks[related];
      result = PersonalTask(
        id: old?.id,
        noticeId: session.noticeId,
        source: session.source,
        title: old?.title ?? session.title,
        type:
            old?.type ??
            switch (current.kind) {
              'event' => '活动',
              'registration' => '报名与申请',
              _ => '学业',
            },
        actionId: current.id,
        sessionId: session.id,
        actionKind: current.kind,
        version: current.version,
        location: _location(session),
        deadlines: [current],
        personalConfirm: inferred,
        autoRemind: old == null && !inferred,
        materials:
            old?.materials ??
            [
              if (notice != null && notice.id == session.noticeId)
                for (final text in NoticeAnalysis(notice).materials)
                  (text: text, checked: false),
            ],
        important: old?.important ?? false,
        hidden: old?.hidden ?? false,
        notes: old?.notes ?? '',
        personalDate: old?.personalDate,
        completedAt: old?.completedAt,
        remindAt: old?.remindAt,
        notifiedAt: old?.notifiedAt,
        snoozedUntil: old?.snoozedUntil,
      );
      if (related < 0) {
        tasks.add(result);
      } else {
        tasks[related] = result;
      }
      return true;
    });
    return result;
  }

  // Separate rows keep adding a notice independent of the size of existing bodies.
  Future<List<String>> _ids() async =>
      ((await _store.read(_pack)) as List? ?? const [])
          .map(validatedNoticeId)
          .toList();
  Future<List<Notice>> offline() => _serial(() async {
    final rows = <Notice>[];
    for (final id in await _ids()) {
      _check();
      final notice = Notice.fromJson(await _store.read('$_pack/$id'));
      if (notice.id != id) throw const FormatException('离线通知不匹配');
      rows.add(notice);
    }
    return rows;
  });

  Future<void> removeOffline(Set<String> ids) => _serial(() async {
    final keys = await _ids();
    keys.removeWhere(ids.contains);
    _check();
    await _store.writeAll({
      _pack: keys,
      for (final id in ids) '$_pack/${validatedNoticeId(id)}': null,
    });
  });

  Future<void> saveOffline(Iterable<Notice> notices) => _serial(() async {
    final keys = (await _ids()).toSet();
    final changes = <String, Object?>{};
    for (final notice in notices) {
      final id = validatedNoticeId(notice.id);
      if (notice.cleanContent.trim().isEmpty) throw StateError('正文为空，无法保存离线副本');
      if (!keys.add(id)) {
        final old = Notice.fromJson(await _store.read('$_pack/$id'));
        if (compareNoticeFreshness(notice, old) < 0) continue;
      }
      changes['$_pack/$id'] = notice.toJson();
    }
    if (keys.length > 100) throw StateError('离线包最多保存 100 条通知，请先移除旧副本');
    _check();
    await _store.writeAll({...changes, _pack: keys.toList()});
  });

  /// Prefer actual cached bodies, never light summaries. Missing/invalid rows
  /// don't delete an existing snapshot or prevent saving successful results.
  Future<int> download(NoticeRepository repository, Set<String> ids) async {
    final found = <Notice>[];
    final missing = <String>[];
    for (final id in ids) {
      _check();
      final cached = await repository.cachedDetail(id);
      if (cached != null &&
          cached.value.id == id &&
          cached.value.cleanContent.trim().isNotEmpty) {
        found.add(cached.value);
      } else {
        missing.add(id);
      }
    }
    if (found.isNotEmpty) await saveOffline(found);
    for (var offset = 0; offset < missing.length; offset += 10) {
      _check();
      final chunk = missing.skip(offset).take(10).toList();
      final result = await repository.batch(chunk);
      final full = result
          .where((n) => n.cleanContent.trim().isNotEmpty)
          .toList();
      if (full.isNotEmpty) await saveOffline(full);
      found.addAll(full);
    }
    return found.length;
  }

  String get _favorites => 'favorites.v1:$_scope';

  Future<FavoritesWorkspace> _readFavorites() async {
    final raw = await _store.read(_favorites);
    return raw == null
        ? const FavoritesWorkspace()
        : FavoritesWorkspace.fromJson(raw);
  }

  /// Local-only archived ids, manual order and private notes.
  Future<FavoritesWorkspace> favorites() => _serial(_readFavorites);

  Future<FavoritesWorkspace> _changeFavorites(
    FavoritesWorkspace Function(FavoritesWorkspace) change,
  ) => _serial(() async {
    final next = change(await _readFavorites());
    _check();
    await _store.write(_favorites, next.toJson());
    return next;
  });

  /// An empty or blank note deletes the entry.
  Future<FavoritesWorkspace> setFavoriteNote(String key, String text) =>
      _changeFavorites((data) {
        if (!_isNoteKey(key)) {
          throw const DataValidationException('备注标识无效');
        }
        final trimmed = text.trim();
        final value = trimmed.length > favoriteNoteLimit
            ? trimmed.substring(0, favoriteNoteLimit)
            : trimmed;
        final notes = {...data.notes};
        if (value.isEmpty) {
          notes.remove(key);
        } else {
          notes[key] = value;
        }
        return FavoritesWorkspace(
          archived: data.archived,
          order: data.order,
          notes: notes,
        );
      });

  Future<FavoritesWorkspace> archiveFavorites(
    Iterable<String> ids, {
    required bool archived,
  }) => _changeFavorites((data) {
    final next = {...data.archived};
    for (final id in ids) {
      final noticeId = validatedNoticeId(id);
      if (archived) {
        next.add(noticeId);
      } else {
        next.remove(noticeId);
      }
    }
    return FavoritesWorkspace(
      archived: next,
      order: data.order,
      notes: data.notes,
    );
  });

  /// One local ranking keeps every folder view consistent after a move.
  Future<FavoritesWorkspace> reorderFavorites(Iterable<String> ordered) =>
      _changeFavorites((data) {
        final seen = <String>{};
        for (final id in ordered) {
          seen.add(validatedNoticeId(id));
        }
        return FavoritesWorkspace(
          archived: data.archived,
          order: seen.toList(),
          notes: data.notes,
        );
      });

  /// Per-notice state of the offline pack copy, never of the summary cache.
  Future<Map<String, OfflineState>> offlineStates(
    Iterable<String> ids, {
    Map<String, Notice> cards = const {},
  }) => _serial(() async {
    final keys = (await _ids()).toSet();
    final states = <String, OfflineState>{};
    for (final id in ids) {
      final noticeId = validatedNoticeId(id);
      if (!keys.contains(noticeId)) {
        states[noticeId] = OfflineState.missing;
        continue;
      }
      final raw = await _store.read('$_pack/$noticeId');
      if (raw == null) {
        states[noticeId] = OfflineState.missing;
        continue;
      }
      try {
        final notice = Notice.fromJson(raw);
        if (notice.id != noticeId) {
          throw const FormatException('离线通知不匹配');
        }
        if (notice.cleanContent.trim().isEmpty) {
          states[noticeId] = OfflineState.missing;
          continue;
        }
        final card = cards[noticeId];
        states[noticeId] =
            card != null && compareNoticeFreshness(card, notice) > 0
            ? OfflineState.outdated
            : OfflineState.cached;
      } catch (_) {
        states[noticeId] = OfflineState.unreadable;
      }
    }
    return states;
  });

  /// Explicitly re-downloads pack copies from the network in small batches.
  /// [onProgress] reports finished items; [isStopped] ends the run early and
  /// keeps every completed change. A transport failure never means removal.
  Future<OfflineRefreshResult> refreshOffline(
    NoticeRepository repository,
    List<String> ids, {
    void Function(int done, int total)? onProgress,
    bool Function()? isStopped,
  }) async {
    _check();
    if (ids.length > offlineRunLimit) {
      throw StateError('每次最多更新 $offlineRunLimit 条离线正文');
    }
    final targets = ids.map(validatedNoticeId).toList();
    var saved = 0, failed = 0, done = 0;
    var stopped = false;
    final missing = <String>{};
    onProgress?.call(0, targets.length);
    for (
      var start = 0;
      start < targets.length && !stopped;
      start += _offlineChunk
    ) {
      if (isStopped?.call() ?? false) {
        stopped = true;
        break;
      }
      final chunk = targets.skip(start).take(_offlineChunk).toList();
      final received = <String, Notice>{};
      try {
        final result = await repository.batch(chunk);
        for (final item in result.found) {
          received[item.id] = item;
        }
        for (final id in chunk) {
          if (!received.containsKey(id) && result.missing.contains(id)) {
            missing.add(id);
          }
        }
      } catch (_) {
        failed += chunk.length;
        done += chunk.length;
        onProgress?.call(done, targets.length);
        continue;
      }
      for (final id in chunk) {
        if (isStopped?.call() ?? false) {
          stopped = true;
          break;
        }
        final item = received[id];
        try {
          if (item == null || item.cleanContent.trim().isEmpty) {
            failed++;
          } else {
            await saveOffline([item]);
            final state = (await offlineStates([id], cards: {id: item}))[id];
            if (state == OfflineState.cached) {
              saved++;
            } else {
              failed++;
            }
          }
        } catch (_) {
          failed++;
        }
        done++;
        onProgress?.call(done, targets.length);
      }
    }
    _check();
    return OfflineRefreshResult(
      saved: saved,
      failed: failed,
      stopped: stopped,
      missing: missing,
    );
  }
}

/// State of one notice inside the local offline pack.
enum OfflineState { cached, outdated, missing, unreadable }

extension OfflineStateLabel on OfflineState {
  String get label => switch (this) {
    OfflineState.cached => '已缓存',
    OfflineState.outdated => '待更新',
    OfflineState.missing => '未缓存',
    OfflineState.unreadable => '无法读取',
  };
}

/// One run covers a single favorites page; the pack capacity is separate.
const offlineRunLimit = 50;
const _offlineChunk = 5;

class OfflineRefreshResult {
  const OfflineRefreshResult({
    required this.saved,
    required this.failed,
    required this.stopped,
    required this.missing,
  });

  final int saved, failed;
  final bool stopped;
  final Set<String> missing;
}
