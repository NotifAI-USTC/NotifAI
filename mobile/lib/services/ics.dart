import 'dart:convert';

import '../data/models.dart';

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
  lines.add('END:VCALENDAR');
  return '${lines.map(_fold).join('\r\n')}\r\n';
}
