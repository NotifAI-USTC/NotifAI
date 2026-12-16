import 'dart:convert';

import '../data/models.dart';
import '../data/schedule_api.dart';

String _escape(String value) => value
    .replaceAll('\\', '\\\\')
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\n', r'\n')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,');

// RFC 5545 folds by UTF-8 octets, never in the middle of a code point.
String _fold(String line) {
  final chunks = <String>[];
  var current = StringBuffer();
  var octets = 0;
  for (final rune in line.runes) {
    final character = String.fromCharCode(rune);
    final length = utf8.encode(character).length;
    if (octets + length > 75) {
      chunks.add(current.toString());
      current = StringBuffer(' ');
      octets = 1;
    }
    current.write(character);
    octets += length;
  }
  chunks.add(current.toString());
  return chunks.join('\r\n');
}

/// Both boundaries are inclusive local calendar dates, not UTC instants.
String buildCalendarIcs(
  List<CalendarEntry> entries, {
  required String rangeStart,
  required String rangeEnd,
  DateTime? generatedAt,
  List<ScheduleOpening> sessions = const [],
  String Function(ScheduleSession session)? sessionLink,
}) {
  final start = parseDateOnly(rangeStart);
  final end = parseDateOnly(rangeEnd);
  if (end.isBefore(start)) {
    throw const FormatException('导出日历的结束日期早于开始日期');
  }
  final snapshot = (generatedAt ?? DateTime.now()).toUtc();
  String utcStamp(DateTime value) =>
      '${value.toUtc().toIso8601String().replaceAll('-', '').replaceAll(':', '').split('.').first}Z';
  final stamp = utcStamp(snapshot);
  final lines = <String>[
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//NotifAI//USTC Notices//CN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
  ];
  final emitted = <String>{};
  for (final entry in entries) {
    final modified = entry.updatedAt == null
        ? null
        : DateTime.parse(entry.updatedAt!).toUtc();
    // Match the calendar feed's epoch; legacy servers expose only the snapshot.
    final sequence =
        (modified?.difference(DateTime.utc(2000)).inSeconds ??
                entry.revision ??
                snapshot.difference(DateTime.utc(2000)).inSeconds)
            .clamp(0, 2147483647);
    for (final event in entry.events()) {
      final value = event.date;
      final date = parseDateOnly(value);
      if (date.isBefore(start) || date.isAfter(end)) continue;
      final stage = event.occurrence;
      final kind = !event.deadline
          ? 'publish'
          : stage == null
          ? 'deadline'
          : 'deadline-${stage.occurrenceId}';
      final uid = '${entry.id}-$kind@notifai';
      if (!emitted.add(uid)) continue;
      final instant = stage?.instant;
      final summary = [
        event.deadline ? '截止' : '发布',
        ?stage?.label,
        entry.title,
      ].join(' · ');
      final description = [
        '来源: ${entry.source}',
        if (stage != null)
          '截止事项: ${stage.description}'
        else
          '${event.deadline ? '截止日期' : '发布日期'}: $value',
      ].join('\n');
      lines.addAll([
        'BEGIN:VEVENT',
        'UID:${_escape(uid)}',
        'DTSTAMP:$stamp',
        'LAST-MODIFIED:${utcStamp(modified ?? snapshot)}',
        'SEQUENCE:$sequence',
        if (instant != null) ...[
          'DTSTART:${utcStamp(instant)}',
          'DTEND:${utcStamp(instant.add(const Duration(minutes: 1)))}',
        ] else ...[
          'DTSTART;VALUE=DATE:${value.replaceAll('-', '')}',
          'DTEND;VALUE=DATE:${dateOnly(DateTime(date.year, date.month, date.day + 1)).replaceAll('-', '')}',
        ],
        'SUMMARY:${_escape(summary)}',
        'DESCRIPTION:${_escape(description)}',
        'TRANSP:TRANSPARENT',
        'END:VEVENT',
      ]);
    }
  }
  for (final opening in sessions) {
    final action = opening.opening;
    final session = opening.session;
    if (action.date.isEmpty) continue;
    final date = parseDateOnly(action.date);
    if (date.isBefore(start) || date.isAfter(end)) continue;
    final uid = 'session-${session.id}-${action.id}@notifai';
    if (!emitted.add(uid)) continue;
    final modified = DateTime.tryParse(session.updatedAt)?.toUtc();
    final sequence =
        (modified?.difference(DateTime.utc(2000)).inSeconds ??
                snapshot.difference(DateTime.utc(2000)).inSeconds)
            .clamp(0, 2147483647);
    // An unknown or out-of-range clock time stays an all-day event.
    final clock = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
    final startInstant = clock.hasMatch(action.time)
        ? DateTime.parse('${action.date}T${action.time}:00+08:00')
        : null;
    var endInstant = startInstant?.add(const Duration(minutes: 1));
    final endDay = action.endDate.isEmpty ? action.date : action.endDate;
    if (startInstant != null && clock.hasMatch(action.endTime)) {
      final candidate = DateTime.parse('${endDay}T${action.endTime}:00+08:00');
      if (candidate.isAfter(startInstant)) endInstant = candidate;
    }
    final description = [
      '来源: ${session.source}',
      if (session.registration.isNotEmpty) '报名: ${session.registration}',
      if (sessionLink != null) '链接: ${sessionLink(session)}',
    ].join('\n');
    final location = [
      session.campus,
      session.location,
    ].where((part) => part.isNotEmpty).join(' ');
    final cancelled =
        session.status != 'active' || action.status == 'cancelled';
    lines.addAll([
      'BEGIN:VEVENT',
      'UID:${_escape(uid)}',
      'DTSTAMP:$stamp',
      'LAST-MODIFIED:${utcStamp(modified ?? snapshot)}',
      'SEQUENCE:$sequence',
      'SUMMARY:${_escape(cancelled ? '已取消 · ${session.title}' : session.title)}',
      if (startInstant != null) ...[
        'DTSTART:${utcStamp(startInstant)}',
        'DTEND:${utcStamp(endInstant!)}',
      ] else ...[
        'DTSTART;VALUE=DATE:${action.date.replaceAll('-', '')}',
        'DTEND;VALUE=DATE:${dateOnly(DateTime(date.year, date.month, date.day + 1)).replaceAll('-', '')}',
      ],
      if (cancelled) 'STATUS:CANCELLED',
      if (location.isNotEmpty) 'LOCATION:${_escape(location)}',
      'DESCRIPTION:${_escape(description)}',
      'TRANSP:TRANSPARENT',
      'END:VEVENT',
    ]);
  }
  lines.add('END:VCALENDAR');
  return '${lines.map(_fold).join('\r\n')}\r\n';
}

/// A calendar event that is not a notice projection: personal tasks,
/// reminders and anything else the reader exports.
class IcsEvent {
  const IcsEvent({
    required this.uid,
    required this.start,
    required this.title,
    this.beijingTime,
    this.localTime,
    this.endDate,
    this.endTime,
    this.location,
    this.cancelled = false,
    this.description,
    this.revision,
    this.updatedAt,
  });

  final String uid, start, title;
  final String? beijingTime, localTime, endDate, endTime;
  final String? location, description, updatedAt;
  final bool cancelled;
  final int? revision;
}

final _clockPattern = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');

/// A Beijing civil date and clock time as the instant they denote.
DateTime _beijingInstant(String day, String time) {
  if (!_clockPattern.hasMatch(time) && time != '24:00') {
    throw const FormatException('导出日历的时间无效');
  }
  if (time == '24:00') {
    final date = parseDateOnly(day);
    return DateTime.utc(
      date.year,
      date.month,
      date.day + 1,
    ).subtract(const Duration(hours: 8));
  }
  return DateTime.parse('${day}T$time:00+08:00');
}

String _utcStamp(DateTime value) =>
    '${value.toUtc().toIso8601String().replaceAll('-', '').replaceAll(':', '').split('.').first}Z';

/// Mirrors the web calendar export: Beijing times become instants, a local
/// reminder time stays floating, and an event without a time is all-day.
String buildEventsIcs(List<IcsEvent> events, {DateTime? generatedAt}) {
  final snapshot = (generatedAt ?? DateTime.now()).toUtc();
  final stamp = _utcStamp(snapshot);
  final emitted = <String>{};
  final lines = <String>[
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//NotifAI//USTC Notices//CN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
  ];
  for (final event in events) {
    if (!emitted.add(event.uid)) continue;
    final date = parseDateOnly(event.start);
    final compact = event.start.replaceAll('-', '');
    final List<String> interval;
    if (event.beijingTime != null) {
      final start = _beijingInstant(event.start, event.beijingTime!);
      var finish = start.add(const Duration(minutes: 1));
      if (event.endTime != null) {
        final candidate = _beijingInstant(
          event.endDate ?? event.start,
          event.endTime!,
        );
        if (!candidate.isAfter(start)) {
          throw const FormatException('活动结束时间必须晚于开始时间');
        }
        finish = candidate;
      }
      interval = ['DTSTART:${_utcStamp(start)}', 'DTEND:${_utcStamp(finish)}'];
    } else if (event.localTime != null) {
      if (!_clockPattern.hasMatch(event.localTime!)) {
        throw const FormatException('导出日历的提醒时间无效');
      }
      interval = [
        'DTSTART:${compact}T${event.localTime!.replaceAll(':', '')}00',
      ];
    } else {
      interval = [
        'DTSTART;VALUE=DATE:$compact',
        'DTEND;VALUE=DATE:${dateOnly(DateTime(date.year, date.month, date.day + 1)).replaceAll('-', '')}',
      ];
    }
    final modified = event.updatedAt == null
        ? null
        : DateTime.tryParse(event.updatedAt!)?.toUtc();
    final seconds = (modified ?? snapshot)
        .difference(DateTime.utc(2000))
        .inSeconds;
    final sequence =
        (modified == null && event.revision != null ? event.revision! : seconds)
            .clamp(0, 2147483647);
    lines.addAll([
      'BEGIN:VEVENT',
      'UID:${_escape(event.uid)}@notifai',
      'DTSTAMP:$stamp',
      'LAST-MODIFIED:${_utcStamp(modified ?? snapshot)}',
      'SEQUENCE:$sequence',
      ...interval,
      'SUMMARY:${_escape(event.title)}',
      if (event.cancelled) 'STATUS:CANCELLED',
      if (event.location != null && event.location!.isNotEmpty)
        'LOCATION:${_escape(event.location!)}',
      if (event.description != null && event.description!.isNotEmpty)
        'DESCRIPTION:${_escape(event.description!)}',
      'TRANSP:TRANSPARENT',
      'END:VEVENT',
    ]);
  }
  lines.add('END:VCALENDAR');
  return '${lines.map(_fold).join('\r\n')}\r\n';
}
