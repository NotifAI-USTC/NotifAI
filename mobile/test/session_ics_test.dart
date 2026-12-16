import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/services/ics.dart';

const sessionId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const noticeId = 'notice-1';

Map<String, Object?> actionJson({
  String id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  String kind = 'event',
  String label = '开场',
  String date = '2026-12-21',
  String time = '19:00',
  String endDate = '',
  String endTime = '20:30',
  String status = 'active',
}) => {
  'id': id,
  'sessionId': sessionId,
  'noticeId': noticeId,
  'kind': kind,
  'label': label,
  'audience': '',
  'date': date,
  'time': time,
  'startDate': '',
  'startTime': '',
  'endDate': endDate,
  'endTime': endTime,
  'verification': 'explicit',
  'status': status,
  'evidence': '12 月 21 日 19:00 举行',
  'reason': '',
  'previousDate': '',
  'previousTime': '',
  'version': 1,
  'capacityLimited': false,
  'before': false,
};

Map<String, Object?> sessionJson({
  String status = 'active',
  Map<String, Object?> action = const {},
}) => {
  'noticeId': noticeId,
  'source': '教务处',
  'sourceId': 'teach',
  'originUrl': 'https://www.ustc.edu.cn/notice/1',
  'id': sessionId,
  'title': '前沿讲座',
  'publishDate': '2026-12-14',
  'category': '学术讲座',
  'campus': '东校区',
  'location': '水上报告厅',
  'mode': '线下',
  'organizer': '教务处',
  'speaker': '张三',
  'cover': '',
  'registration': '无需报名',
  'audience': '全校师生',
  'status': status,
  'actions': [action.isEmpty ? actionJson() : action],
  'sources': const [],
  'updatedAt': '2026-12-15T00:00:00Z',
};

ScheduleOpening opening({
  String status = 'active',
  Map<String, Object?> action = const {},
}) {
  final session = ScheduleSession.fromJson(
    sessionJson(status: status, action: action),
  );
  return (session: session, opening: session.actions.single);
}

void main() {
  test('exports a timed opening with its end, location and link', () {
    final ics = buildCalendarIcs(
      const [],
      rangeStart: '2026-12-01',
      rangeEnd: '2026-12-31',
      generatedAt: DateTime.utc(2026, 12, 16, 8),
      sessions: [opening()],
      sessionLink: (session) =>
          'https://notifai.top/#/detail/${session.noticeId}',
    );
    // RFC 5545 folds long lines; compare against the unfolded text.
    final unfolded = ics.replaceAll('\r\n ', '');
    expect(ics, startsWith('BEGIN:VCALENDAR\r\n'));
    expect(ics, endsWith('END:VCALENDAR\r\n'));
    expect(
      unfolded,
      contains(
        'UID:session-$sessionId-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@notifai',
      ),
    );
    // 19:00 Beijing is 11:00 UTC; the end time keeps its own day.
    expect(ics, contains('DTSTART:20261221T110000Z'));
    expect(ics, contains('DTEND:20261221T123000Z'));
    expect(ics, contains('SUMMARY:前沿讲座'));
    expect(ics, contains('LOCATION:东校区 水上报告厅'));
    expect(unfolded, contains(r'链接: https://notifai.top/#/detail/notice-1'));
    expect(ics, isNot(contains('STATUS:CANCELLED')));
  });

  test('keeps an opening without a clock time as an all-day event', () {
    final ics = buildCalendarIcs(
      const [],
      rangeStart: '2026-12-21',
      rangeEnd: '2026-12-21',
      sessions: [
        opening(
          action: actionJson(time: '', endTime: ''),
        ),
      ],
    );
    expect(ics, contains('DTSTART;VALUE=DATE:20261221'));
    expect(ics, contains('DTEND;VALUE=DATE:20261222'));
  });

  test('marks a cancelled session or opening and skips outside the range', () {
    final cancelled = buildCalendarIcs(
      const [],
      rangeStart: '2026-12-01',
      rangeEnd: '2026-12-31',
      sessions: [
        opening(
          status: 'cancelled',
          action: actionJson(status: 'cancelled'),
        ),
        opening(
          action: actionJson(
            id: 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
            status: 'cancelled',
          ),
        ),
      ],
    );
    expect(cancelled, contains('STATUS:CANCELLED'));
    expect(cancelled, contains('SUMMARY:已取消 · 前沿讲座'));
    // Both the cancelled session and its cancelled opening are marked.
    expect('STATUS:CANCELLED'.allMatches(cancelled).length, 2);
    final outside = buildCalendarIcs(
      const [],
      rangeStart: '2026-11-01',
      rangeEnd: '2026-11-30',
      sessions: [opening()],
    );
    expect(outside, isNot(contains('BEGIN:VEVENT')));
  });

  test('rejects an inverted range', () {
    expect(
      () => buildCalendarIcs(
        const [],
        rangeStart: '2026-12-31',
        rangeEnd: '2026-12-01',
      ),
      throwsA(isA<FormatException>()),
    );
  });
}
