import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/services/ics.dart';

void main() {
  String build(List<IcsEvent> events) => buildEventsIcs(
    events,
    generatedAt: DateTime.utc(2026, 12, 16, 8),
  ).replaceAll('\r\n ', '');

  test('writes a Beijing-timed opening with its end, location and status', () {
    final ics = build([
      const IcsEvent(
        uid: 'session-1',
        start: '2026-12-21',
        beijingTime: '19:00',
        endTime: '20:30',
        title: '前沿讲座 · 开场',
        location: '东校区 水上报告厅',
        description: '教务处',
        updatedAt: '2026-12-15T00:00:00Z',
      ),
      const IcsEvent(
        uid: 'task-2',
        start: '2026-12-22',
        title: '已取消 · 报名',
        cancelled: true,
      ),
    ]);
    expect(ics, contains('UID:session-1@notifai'));
    expect(ics, contains('DTSTART:20261221T110000Z'));
    expect(ics, contains('DTEND:20261221T123000Z'));
    expect(ics, contains('LOCATION:东校区 水上报告厅'));
    expect(ics, contains('DESCRIPTION:教务处'));
    expect(ics, contains('LAST-MODIFIED:20261215T000000Z'));
    expect(ics, contains('UID:task-2@notifai'));
    expect(ics, contains('STATUS:CANCELLED'));
    // No clock time stays an all-day event.
    expect(ics, contains('DTSTART;VALUE=DATE:20261222'));
    expect(ics, contains('DTEND;VALUE=DATE:20261223'));
  });

  test('keeps a local reminder floating and treats 24:00 as the next midnight', () {
    final ics = build([
      const IcsEvent(
        uid: 'task-1-reminder',
        start: '2026-12-20',
        localTime: '09:00',
        title: '提交材料 · 个人提醒',
      ),
      const IcsEvent(
        uid: 'task-1-due',
        start: '2026-12-21',
        beijingTime: '24:00',
        title: '提交材料',
      ),
    ]);
    expect(ics, contains('DTSTART:20261220T090000'));
    expect(ics, isNot(contains('DTSTART:20261220T090000Z')));
    // 24:00 on the 21st is 00:00 on the 22nd in Beijing, 16:00 UTC on the 21st.
    expect(ics, contains('DTSTART:20261221T160000Z'));
  });

  test(
    'skips a repeated uid and uses the revision when there is no update time',
    () {
      final ics = build([
        const IcsEvent(uid: 'same', start: '2026-12-21', title: '第一次'),
        const IcsEvent(uid: 'same', start: '2026-12-21', title: '第二次'),
        const IcsEvent(
          uid: 'revised',
          start: '2026-12-21',
          title: '有版本',
          revision: 7,
        ),
      ]);
      expect(ics, contains('SUMMARY:第一次'));
      expect(ics, isNot(contains('SUMMARY:第二次')));
      expect(ics, contains('SEQUENCE:7'));
    },
  );

  test('rejects invalid times and an end before the start', () {
    expect(
      () => buildEventsIcs([
        const IcsEvent(
          uid: 'bad',
          start: '2026-12-21',
          beijingTime: '25:00',
          title: '无效',
        ),
      ]),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => buildEventsIcs([
        const IcsEvent(
          uid: 'bad',
          start: '2026-12-21',
          beijingTime: '19:00',
          endTime: '18:00',
          title: '无效',
        ),
      ]),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => buildEventsIcs([
        const IcsEvent(uid: 'bad', start: '2026-02-30', title: '无效'),
      ]),
      throwsA(isA<Exception>()),
    );
  });
}
