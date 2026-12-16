import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/notice_analysis.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/services/reminder_rules.dart';

import 'personal_workspace_test.dart' show taskSessionJson;

void main() {
  PersonalTask linked({
    String kind = 'event',
    String time = '13:15',
    String verification = 'verified',
    bool before = false,
  }) {
    final session = ScheduleSession.fromJson(
      taskSessionJson(
        kind: kind,
        time: time,
        verification: verification,
        before: before,
      ),
    );
    final action = session.actions.single;
    return PersonalTask(
      title: session.title,
      noticeId: session.noticeId,
      sessionId: session.id,
      actionId: action.id,
      actionKind: kind,
      deadlines: [action],
      version: action.version,
      autoRemind: true,
    );
  }

  test('北京时间开场前一小时、精确提前一天、无时刻前一天九点', () {
    expect(automaticReminder(linked()), DateTime.utc(2026, 3, 1, 4, 15));
    expect(
      automaticReminder(linked(kind: 'submission')),
      DateTime.utc(2026, 2, 28, 5, 15),
    );
    expect(automaticReminder(linked(time: '')), DateTime.utc(2026, 2, 28, 1));
    expect(
      automaticReminder(linked(kind: 'registration', time: '')),
      DateTime.utc(2026, 2, 28, 1),
    );
    expect(
      automaticReminder(linked(kind: 'registration', time: '24:00')),
      DateTime.utc(2026, 2, 28, 16),
    );
    for (final verification in ['inferred', 'conflict', 'unknown', 'legacy']) {
      final task = linked(verification: verification)
          .copyWith(personalConfirm: true);
      expect(automaticReminder(task), isNull);
      expect(
        task.copyWith(remindAt: () => DateTime.utc(2026, 2, 28)).confirmed,
        verification == 'inferred',
      );
    }
  });

  test('自定义覆盖自动，边界时刻、日前和个人截止触发警告，不阻止自定义提醒', () {
    final at = DateTime.utc(2026, 3, 1, 5, 15);
    final custom = linked().copyWith(remindAt: () => at);
    expect(taskReminderTime(custom), at);
    expect(lateReminder(custom), isTrue);
    expect(taskReminderDue(custom, at), isTrue);
    expect(taskReminderDue(linked(), at), isFalse);
    expect(
      lateReminder(
        custom.copyWith(
          remindAt: () => at.subtract(const Duration(minutes: 1)),
        ),
      ),
      isFalse,
    );
    expect(
      lateReminder(
        linked(
          time: '',
          before: true,
        ).copyWith(remindAt: () => DateTime.utc(2026, 2, 28, 16)),
      ),
      isTrue,
    );
    expect(
      lateReminder(linked(time: '').copyWith(remindAt: () => at)),
      isFalse,
    );
    expect(
      lateReminder(
        PersonalTask(
          title: '提交',
          personalDate: CampusDue('2026-02-28'),
          remindAt: at,
        ),
      ),
      isTrue,
    );
  });

  test('稍后优先，提前唤醒不会丢失较晚提醒，推迟不会导致连续两次提醒', () {
    final early = DateTime.utc(2026, 2, 28);
    final task = linked().copyWith(snoozedUntil: () => early);
    expect(taskReminderTime(task), early);
    final delivered = markTaskNotified(task, early);
    expect(taskReminderTime(delivered), automaticReminder(task));
    expect(taskReminderDue(delivered, early), isFalse);
    final later = DateTime.utc(2026, 3, 1, 5);
    final postponed = task.copyWith(snoozedUntil: () => later);
    expect(taskReminderDue(postponed, automaticReminder(task)!), isFalse);
    expect(
      taskReminderDue(
        markTaskNotified(postponed, later),
        later.add(const Duration(minutes: 5)),
      ),
      isFalse,
    );
  });

  final now = DateTime(2026, 10, 30, 9);
  ReminderPlan plan({String deadline = '2026-10-31', DateTime? when}) =>
      ReminderPlan(
        id: 'notice_1',
        title: '报名截止',
        deadline: deadline,
        when: when ?? DateTime(2026, 10, 31, 18),
        notificationId: 100,
      );

  test('known deadline, future time and finite horizon are all required', () {
    String? rejection(String? deadline, DateTime when) =>
        reminderTimeRejection(deadline: deadline, when: when, now: now);
    expect(rejection(null, now.add(const Duration(hours: 1))), isNotNull);
    expect(
      rejection('2026-02-30', now.add(const Duration(hours: 1))),
      isNotNull,
    );
    expect(rejection('2026-10-31', now), isNotNull);
    expect(
      rejection('2026-10-31', now.subtract(const Duration(seconds: 1))),
      isNotNull,
    );
    expect(rejection('2026-12-31', now.add(reminderHorizon)), isNull);
    expect(
      rejection(
        '2026-12-31',
        now.add(reminderHorizon).add(const Duration(microseconds: 1)),
      ),
      isNotNull,
    );
    expect(maxReminderPlans, 60);
  });

  test(
    'deadline includes the whole local civil day, but not following midnight',
    () {
      expect(
        reminderTimeRejection(
          deadline: '2026-10-31',
          now: now,
          when: DateTime(2026, 10, 31, 23, 59, 59, 999),
        ),
        isNull,
      );
      expect(
        reminderTimeRejection(
          deadline: '2026-10-31',
          now: now,
          when: DateTime(2026, 11, 1),
        ),
        isNotNull,
      );
      expect(
        reminderTimeRejection(
          deadline: '2026-10-29',
          now: now,
          when: now.add(const Duration(hours: 1)),
        ),
        isNotNull,
      );
    },
  );

  test('disable, remove important, remove or change deadline and elapsed time invalidate plans', () {
    final original = plan();
    bool keep({
      bool enabled = true,
      Set<String> important = const {'notice_1'},
      String? currentDeadline = '2026-10-31',
      DateTime? clock,
    }) => shouldKeepReminder(
      original,
      notificationEnabled: enabled,
      importantIds: important,
      currentDeadline: currentDeadline,
      now: clock ?? now,
    );
    expect(keep(), isTrue);
    expect(keep(enabled: false), isFalse);
    expect(keep(important: {}), isFalse);
    expect(keep(currentDeadline: null), isFalse);
    expect(keep(currentDeadline: '2026-11-01'), isFalse);
    expect(keep(clock: original.when), isFalse);
  });

  test('local opt-out, revoked permission and removed importance need no usable date data', () {
    final corrupt = plan(deadline: 'damaged-date');
    bool keep(
      ReminderPlan candidate, {
      bool enabled = true,
      bool permission = true,
      Set<String> important = const {'notice_1'},
      DateTime? clock,
    }) => shouldKeepLocalReminder(
      candidate,
      notificationEnabled: enabled,
      permissionGranted: permission,
      importantIds: important,
      now: clock ?? now,
    );
    expect(keep(plan()), isTrue);
    expect(keep(plan(), permission: false), isFalse);
    expect(keep(corrupt, enabled: false), isFalse);
    expect(keep(corrupt, permission: false), isFalse);
    expect(keep(corrupt, important: {}), isFalse);
    expect(keep(corrupt), isFalse);
    final expired = plan(when: now);
    expect(keep(expired), isFalse);
  });

  test(
    'persisted plans round-trip their instant, deadline and stable native ID',
    () {
      final original = plan(when: DateTime.parse('2026-10-31T18:30:00+08:00'));
      final json = original.toJson();
      expect(json['when'], '2026-10-31T10:30:00.000Z');
      final restored = ReminderPlan.fromJson(json);
      expect(restored.when.isAtSameMomentAs(original.when), isTrue);
      expect(restored.id, original.id);
      expect(restored.deadline, original.deadline);
      expect(restored.notificationId, original.notificationId);
      expect(restored.toJson(), json);
    },
  );

  test('corrupt persisted times, identifiers and test-notification ID are rejected', () {
    final valid = plan().toJson();
    for (final change in <String, Object>{
      'id': '../detail',
      'when': '2026-10-31T18:00:00',
      'notificationId': 1,
      'deadline': '2026-02-30',
    }.entries) {
      expect(
        () => ReminderPlan.fromJson({...valid, change.key: change.value}),
        throwsException,
      );
    }
    expect(
      () =>
          ReminderPlan.fromJson({...valid, 'when': '2026-02-30T18:00:00.000Z'}),
      throwsFormatException,
    );
  });
}
