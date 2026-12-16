import 'models.dart';

String _text(Object? value) => value is String ? value.trim() : '';

List<String> _items(Object? value) => value is List
    ? value.take(20).map(_text).where((v) => v.isNotEmpty).toSet().toList()
    : const [];

final _clock = RegExp(r'^(?:(?:[01]\d|2[0-3]):[0-5]\d|24:00)$');

/// The structured API uses Beijing civil dates and optional minute precision.
/// A calendar day isn't an instant (not even at the last minute of that day).
class CampusDue {
  CampusDue(this.date, [this.time]) {
    parseDateOnly(date);
    if (time != null && !_clock.hasMatch(time!)) {
      throw const FormatException('时刻应为 HH:mm');
    }
  }
  final String date;
  final String? time;

  String get label => time == null ? '$date（未注明时刻）' : '$date $time';
  static DateTime beijing(DateTime instant) =>
      instant.toUtc().add(const Duration(hours: 8));

  String stateAt(DateTime now) {
    final local = beijing(now);
    final day = date.compareTo(dateOnly(local));
    if (day < 0) return '已逾期';
    if (day > 0) return '待办';
    if (time != null &&
        local.toIso8601String().substring(11, 16).compareTo(time!) > 0) {
      return '已逾期';
    }
    return '今天到期';
  }
}

class CampusOccurrence {
  const CampusOccurrence(
    this.label,
    this.due,
    this.audience,
    this.evidence, {
    this.occurrenceId,
  });
  final String? occurrenceId;
  final String label, audience, evidence;
  final CampusDue due;
}

List<CampusOccurrence> _occurrences(Object? raw) {
  if (raw is! List) return const [];
  final result = <CampusOccurrence>[];
  for (final item in raw.take(20)) {
    if (item is! Map ||
        (item['timezone'] ?? 'Asia/Shanghai') != 'Asia/Shanghai') {
      continue;
    }
    final label = _text(item['label']);
    if (label.isEmpty) continue;
    try {
      final due = CampusDue(
        _text(item['date']),
        item['time'] == null ? null : _text(item['time']),
      );
      result.add(
        CampusOccurrence(
          label,
          due,
          _text(item['audience']),
          _text(item['evidence']),
        ),
      );
    } on DataValidationException {
      continue;
    } on FormatException {
      continue;
    }
  }
  return result;
}

class NoticeAnalysis {
  NoticeAnalysis(this.notice);
  final Notice notice;
  bool get available => switch (notice.analysisStatus) {
    'pending' || 'failed' || 'unavailable' => false,
    _ => true,
  };
  Map<String, dynamic>? get _data => available ? notice.analysisDetails : null;
  String get status => switch (notice.analysisStatus) {
    'pending' => '等待分析',
    'failed' => '分析失败',
    'unavailable' => '分析暂不可用',
    'needs_review' => '分析结果待核实',
    _ when _data?['needsReview'] == true => '分析结果待核实',
    'completed' => '已分析',
    _ => '分析状态不明',
  };
  String get summary => available ? notice.aiSummary.trim() : '';
  late final actions = _items(_data?['actions']);
  late final requirements = _items(_data?['requirements']);
  late final materials = _items(_data?['materials']);
  late final benefits = _items(_data?['benefits']);
  late final location = _text(_data?['location']);
  List<CampusOccurrence> _deadlines() {
    final details = _occurrences(_data?['deadlines']);
    if (!notice.hasDeadlineProjection) return details;
    return [
      for (final item in notice.deadlineOccurrences)
        CampusOccurrence(
          item.label,
          CampusDue(item.date, item.time),
          item.audience ?? '',
          details
                  .where(
                    (detail) =>
                        detail.label == item.label &&
                        detail.due.date == item.date &&
                        detail.due.time == item.time &&
                        detail.audience == (item.audience ?? ''),
                  )
                  .firstOrNull
                  ?.evidence ??
              '',
          occurrenceId: item.occurrenceId,
        ),
    ];
  }

  late final deadlines = _deadlines();
  late final events = _occurrences(_data?['eventTimes']);
  late final evidence = _items(_data?['evidence']);
}
