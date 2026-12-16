import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/notice_analysis.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/features/personal_tasks.dart';
import 'package:notifai_mobile/services/ics.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';

import 'personal_workspace_test.dart' show taskSessionJson;

class _Store implements LocalStore {
  final values = <String, Object?>{};
  @override
  Future<Object?> read(String key) async => values[key];
  @override
  Future<void> write(String key, Object? value) async {
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Actions extends PlatformActions {
  _Actions() : super(webBaseUrl: defaultWebBase);
  List<IcsEvent>? exported;
  @override
  Future<void> exportEvents(
    List<IcsEvent> events, {
    required String fileName,
  }) async {
    exported = events;
  }
}

void main() {
  late AppServices services;
  late PersonalWorkspace workspace;
  late _Actions actions;
  setUp(() async {
    final store = _Store();
    final settings = UserSettings(store);
    await settings.initialize();
    final repository = NoticeRepository(store: store, baseUrl: defaultApiBase);
    final reminders = ReminderService(store, repository, settings);
    actions = _Actions();
    services = AppServices(
      store: store,
      settings: settings,
      repository: repository,
      actions: actions,
      reminders: reminders,
    );
    workspace = PersonalWorkspace(store, settings);
  });
  tearDown(() {
    services.reminders.dispose();
    services.repository.dispose();
    services.settings.dispose();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(home: PersonalTasksScreen(services: services)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('独立事项新建后编辑标题、重要和材料，再完成与恢复', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    await tester.tap(find.text('新建待办'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存待办'));
    await tester.pumpAndSettle();
    expect(find.text('请填写待办内容'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '参加答辩');
    await tester.tap(find.text('重要'));
    await tester.enterText(find.byType(TextFormField).at(1), '学生证');
    await tester.tap(find.text('保存待办'));
    await tester.pumpAndSettle();
    final before = (await workspace.tasks()).single;
    expect(before.noticeId, isNull);
    expect(before.materials.single.text, '学生证');
    expect(before.important, isTrue);
    await tester.tap(find.text('参加答辩'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '准备答辩');
    await tester.enterText(find.byType(TextFormField).last, '打印两份');
    await tester.tap(find.text('保存待办'));
    await tester.pumpAndSettle();
    final edited = (await workspace.tasks()).single;
    expect(edited.id, before.id);
    expect(edited.title, '准备答辩');
    expect(edited.notes, '打印两份');
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(find.text('准备答辩'), findsNothing);
    await tester.tap(find.text('已完成 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect((await workspace.tasks()).single.done, isFalse);
  });

  testWidgets('重要筛选后的 ICS 不夹带其他事项或个人备注', (tester) async {
    for (final important in [true, false]) {
      await workspace.changeTask(
        PersonalTask(
          title: important ? '应导出' : '应排除',
          important: important,
          personalDate: CampusDue('2026-04-01'),
          notes: '私人记录',
        ),
        create: true,
      );
    }
    await open(tester);
    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('只看重要'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出所选范围 ICS'));
    await tester.pumpAndSettle();
    expect(actions.exported!.single.title, '应导出 · 个人截止');
    expect(buildEventsIcs(actions.exported!), isNot(contains('私人记录')));
  });

  test('北京时间跨月、未来七天边界，官方与个人日期及提醒均参与筛选', () async {
    final session = ScheduleSession.fromJson(taskSessionJson());
    final original = await workspace.addAction(session, session.actions.single);
    final now = DateTime.utc(2026, 2, 28, 16);
    final task = original.copyWith(
      personalDate: () => CampusDue('2026-03-02'),
      remindAt: () => now.add(const Duration(hours: 1)),
    );
    expect(
      taskViews(task, now),
      containsAll([
        TaskView.today,
        TaskView.tomorrow,
        TaskView.month,
        TaskView.week,
      ]),
    );
    expect(taskViews(task.copyWith(hidden: true), now), {TaskView.hidden});
    expect(taskViews(task.toggle(), now), {TaskView.done});
    expect(taskViews(task.copyWith(cancelled: true), now), {TaskView.all});
    expect(
      taskViews(
        PersonalTask(title: '七天', personalDate: CampusDue('2026-03-07')),
        now,
      ),
      contains(TaskView.week),
    );
    expect(
      taskViews(
        PersonalTask(title: '八天', personalDate: CampusDue('2026-03-08')),
        now,
      ),
      isNot(contains(TaskView.week)),
    );
    final snoozed = task.copyWith(
      snoozedUntil: () => now.add(const Duration(days: 1)),
    );
    expect(
      taskViews(snoozed, DateTime.utc(2026, 3, 1, 5, 15)),
      containsAll([TaskView.overdue, TaskView.later, TaskView.today]),
    );
    final events = taskCalendarEvents([task]);
    expect(events.map((e) => e.start), [
      '2026-03-01',
      '2026-03-02',
      dateOnlyLocal(now.add(const Duration(hours: 1))),
    ]);
    expect(events.first.location, '东区 · 图书馆');
    expect(events.first.endTime, '15:00');
    expect(events.last.localTime, isNotNull);
    final cancelled = taskCalendarEvents([task.copyWith(cancelled: true)]);
    expect(cancelled.single.cancelled, isTrue);
    expect(cancelled.single.uid, events.first.uid);
  });
}

String dateOnlyLocal(DateTime now) =>
    now.toLocal().toIso8601String().substring(0, 10);
