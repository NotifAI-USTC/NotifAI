import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/services/ics.dart';

String unfold(String value) => value.replaceAll('\r\n ', '');

void main() {
  test(
    'exports only inclusive visible dates and uses exclusive all-day DTEND',
    () {
      final result = unfold(
        buildCalendarIcs(
          const [
            CalendarEntry(
              id: 'before',
              title: '跨月',
              source: '教务处',
              publishDate: '2026-09-30',
              deadline: '2026-10-01',
            ),
            CalendarEntry(
              id: 'last',
              title: '月底',
              source: '教务处',
              publishDate: '2026-10-31',
              deadline: '2026-11-01',
            ),
            CalendarEntry(
              id: 'outside',
              title: '范围外',
              source: '教务处',
              publishDate: '2026-11-02',
            ),
          ],
          rangeStart: '2026-10-01',
          rangeEnd: '2026-10-31',
          generatedAt: DateTime.utc(2026, 9, 30, 23, 59, 1),
        ),
      );
      expect(RegExp('BEGIN:VEVENT').allMatches(result), hasLength(2));
      expect(
        result,
        contains('DTSTART;VALUE=DATE:20261001\r\nDTEND;VALUE=DATE:20261002'),
      );
      expect(
        result,
        contains('DTSTART;VALUE=DATE:20261031\r\nDTEND;VALUE=DATE:20261101'),
      );
      expect(result, contains('DTSTAMP:20260930T235901Z'));
      expect(result, isNot(contains('20260930\r\n')));
      expect(result, isNot(contains('UID:outside')));
    },
  );

  test('null publication date exports only the deadline event', () {
    final result = unfold(
      buildCalendarIcs(
        const [
          CalendarEntry(
            id: 'unknown-publish',
            title: '发布日期未知',
            source: '学院',
            publishDate: null,
            deadline: '2026-10-30',
          ),
        ],
        rangeStart: '2026-10-01',
        rangeEnd: '2026-10-31',
      ),
    );
    expect(RegExp('BEGIN:VEVENT').allMatches(result), hasLength(1));
    expect(result, contains('SUMMARY:截止 · 发布日期未知'));
    expect(result, contains('UID:unknown-publish-deadline@notifai'));
    expect(result, contains('DTSTART;VALUE=DATE:20261030'));
    expect(result, isNot(contains('SUMMARY:发布')));
  });

  test('same-day publication and deadline export one all-day event', () {
    const entry = CalendarEntry(
      id: 'same',
      title: '当日截止',
      revision: 12,
      updatedAt: '2026-10-29T08:00:00+08:00',
      source: '学院',
      publishDate: '2026-10-30',
      deadline: '2026-10-30',
    );
    final result = unfold(
      buildCalendarIcs(
        const [entry, entry],
        rangeStart: '2026-10-30',
        rangeEnd: '2026-10-30',
        generatedAt: DateTime.utc(2026, 10, 29),
      ),
    );
    expect(RegExp('BEGIN:VEVENT').allMatches(result), hasLength(1));
    expect(
      result,
      contains('DTSTART;VALUE=DATE:20261030\r\nDTEND;VALUE=DATE:20261031'),
    );
    expect(result, contains('SUMMARY:截止 · 当日截止'));
    expect(result, contains('UID:same-deadline@notifai'));
    expect(result, contains('LAST-MODIFIED:20261029T000000Z'));
    final postponed = unfold(
      buildCalendarIcs(
        const [
          CalendarEntry(
            id: 'same',
            title: '延期',
            revision: 13,
            updatedAt: '2026-10-29T18:00:00Z',
            source: '学院',
            publishDate: '2026-10-30',
            deadline: '2026-10-31',
          ),
        ],
        rangeStart: '2026-10-30',
        rangeEnd: '2026-10-31',
        generatedAt: DateTime.utc(2026, 10, 30),
      ),
    );
    expect(postponed, contains('UID:same-deadline@notifai'));
    expect(postponed, contains('UID:same-publish@notifai'));
    int revision(String ics) =>
        int.parse(RegExp(r'SEQUENCE:(\d+)').firstMatch(ics)![1]!);
    final initial = DateTime.utc(
      2026,
      10,
      29,
    ).difference(DateTime.utc(2000)).inSeconds;
    expect(revision(result), initial);
    expect(revision(postponed), initial + 18 * 3600);
    expect(postponed, contains('LAST-MODIFIED:20261029T180000Z'));
    final repeated = buildCalendarIcs(
      const [entry],
      rangeStart: '2026-10-30',
      rangeEnd: '2026-10-30',
      generatedAt: DateTime.utc(2026, 11),
    );
    expect(revision(repeated), initial);
    final noTimestamp = CalendarEntry.fromJson({
      ...entry.toJson(),
      'updatedAt': null,
    });
    expect(
      revision(
        buildCalendarIcs(
          [noTimestamp],
          rangeStart: '2026-10-30',
          rangeEnd: '2026-10-30',
        ),
      ),
      12,
    );
    expect(repeated, contains('LAST-MODIFIED:20261029T000000Z'));
  });

  test('同日多阶段保留独立 UID，按北京时间筛选，明确时刻转 UTC 跨年', () {
    final a = 'a' * 32, b = 'b' * 32;
    String export(String day) {
      final entry = CalendarEntry(
        id: 'n',
        title: '入学',
        source: '学院',
        publishDate: day,
        deadline: day,
        deadlineOccurrences: [
          DeadlineOccurrence(occurrenceId: a, label: '登记', date: day),
          DeadlineOccurrence(
            occurrenceId: b,
            label: '复试',
            date: day,
            time: '07:59',
            audience: '研究生',
          ),
          DeadlineOccurrence(
            occurrenceId: 'c' * 32,
            label: '范围外',
            date: '2029-07-01',
          ),
        ],
      );
      return unfold(
        buildCalendarIcs([entry, entry], rangeStart: day, rangeEnd: day),
      );
    }

    final result = export('2028-01-01');
    expect('BEGIN:VEVENT'.allMatches(result), hasLength(2));
    expect(result, contains('UID:n-deadline-$a@notifai'));
    expect(result, contains('UID:n-deadline-$b@notifai'));
    expect(
      result,
      contains('DTSTART;VALUE=DATE:20280101\r\nDTEND;VALUE=DATE:20280102'),
    );
    expect(
      result,
      contains('DTSTART:20271231T235900Z\r\nDTEND:20280101T000000Z'),
    );
    expect(result, contains('复试 · 研究生 · 2028-01-01 · 07:59 北京时间'));
    expect(result, isNot(contains('范围外')));
    expect(export('2028-03-01'), contains('UID:n-deadline-$b@notifai'));
  });

  test('escapes injection, folds UTF-8 octets and emits CRLF only', () {
    final title = '${List.filled(80, '文𠮷').join()}\\,;\r\nBEGIN:VEVENT\r结束';
    final result = buildCalendarIcs(
      [
        CalendarEntry(
          id: 'escaped',
          title: title,
          source: '教务处',
          publishDate: '2026-10-30',
        ),
      ],
      rangeStart: '2026-10-01',
      rangeEnd: '2026-10-31',
    );
    final unfolded = unfold(result);
    expect(unfolded, contains(r'\\\,\;\nBEGIN:VEVENT\n结束'));
    expect(unfolded, contains(List.filled(80, '文𠮷').join()));
    expect(unfolded, contains(r'DESCRIPTION:来源: 教务处\n发布日期: 2026-10-30'));
    expect(
      unfolded.split('\r\n').where((line) => line == 'BEGIN:VEVENT'),
      hasLength(1),
    );
    for (final line in result.split('\r\n')) {
      expect(utf8.encode(line).length, lessThanOrEqualTo(75));
    }
    expect(result.replaceAll('\r\n', ''), isNot(contains('\n')));
    expect(result.endsWith('END:VCALENDAR\r\n'), isTrue);
  });

  test('rejects reversed ranges and preserves leap-day date boundaries', () {
    expect(
      () => buildCalendarIcs(
        const [],
        rangeStart: '2026-11-01',
        rangeEnd: '2026-10-01',
      ),
      throwsFormatException,
    );
    final result = unfold(
      buildCalendarIcs(
        const [
          CalendarEntry(
            id: 'leap',
            title: '闰日',
            source: '学院',
            publishDate: '2028-02-29',
          ),
        ],
        rangeStart: '2028-02-29',
        rangeEnd: '2028-02-29',
      ),
    );
    expect(
      result,
      contains('DTSTART;VALUE=DATE:20280229\r\nDTEND;VALUE=DATE:20280301'),
    );
  });
}
