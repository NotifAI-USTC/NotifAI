import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/notice_analysis.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:notifai_mobile/ui/deadline_notice_bar.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late LocalStore store;
  late UserSettings settings;
  late AppServices services;
  // 2026-03-01 12:15 in Beijing.
  final now = DateTime.utc(2026, 3, 1, 4, 15);
  const sessionId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const actionId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  const otherActionId = 'cccccccccccccccccccccccccccccccc';

  ScheduleAction action({
    String id = actionId,
    String date = '2026-03-01',
    String time = '13:15',
    String kind = 'registration',
    String verification = 'explicit',
    int version = 1,
  }) => ScheduleAction(
    id: id,
    sessionId: sessionId,
    noticeId: 'n',
    kind: kind,
    label: '报名',
    audience: '学生',
    date: date,
    time: time,
    startDate: '',
    startTime: '',
    endDate: '',
    endTime: '',
    verification: verification,
    status: 'active',
    evidence: '原文依据',
    reason: '',
    previousDate: '',
    previousTime: '',
    version: version,
    capacityLimited: false,
    before: false,
  );

  PersonalTask linked({
    String title = '讲座报名',
    String id = actionId,
    List<ScheduleAction>? deadlines,
    List<ScheduleAction>? proposed,
    bool cancelled = false,
    String changeReason = '',
    bool important = false,
    bool hidden = false,
    bool done = false,
    List<TaskMaterial> materials = const [],
    CampusDue? personalDate,
    DateTime? remindAt,
  }) => PersonalTask(
    noticeId: 'n',
    source: '教务处',
    title: title,
    actionId: id,
    sessionId: sessionId,
    actionKind: 'registration',
    version: 2,
    deadlines: deadlines ?? [action(id: id)],
    proposed: proposed,
    cancelled: cancelled,
    changeReason: changeReason,
    important: important,
    hidden: hidden,
    completedAt: done ? now : null,
    materials: materials,
    personalDate: personalDate,
    remindAt: remindAt,
  );

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    final repository = NoticeRepository(
      store: store,
      baseUrl: 'https://example.org/api',
    );
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repository, settings),
    );
  });

  tearDown(() async {
    services.reminders.dispose();
    settings.dispose();
    services.repository.dispose();
    await store.close();
  });

  Future<void> render(
    WidgetTester tester,
    List<PersonalTask> tasks, {
    String? error,
    VoidCallback? onRetry,
    ValueChanged<PersonalTask>? onOpenTask,
    VoidCallback? onOpenTasks,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeTodayCard(
            services: services,
            tasks: tasks,
            now: now,
            error: error,
            onRetry: onRetry,
            onOpenTask: onOpenTask,
            onOpenTasks: onOpenTasks,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('聚合今日截止、个人日期和提醒，排除完成、隐藏与改期后的日期', (tester) async {
    await render(tester, [
      linked(),
      linked(
        title: '个人安排',
        deadlines: [action(date: '2026-03-20')],
        personalDate: CampusDue('2026-03-01', '18:00'),
      ),
      linked(
        title: '自定义提醒',
        deadlines: [action(date: '2026-03-20')],
        remindAt: now.add(const Duration(hours: 1)),
      ),
      linked(title: '已完成', done: true),
      linked(title: '已隐藏', hidden: true),
      linked(
        title: '明天截止',
        deadlines: [action(date: '2026-03-02')],
      ),
      linked(
        title: '待核对',
        deadlines: [action(verification: 'inferred')],
      ),
    ]);
    expect(find.text('今天要办'), findsOneWidget);
    expect(find.text('全部 3 项'), findsOneWidget);
    await tester.tap(find.text('全部 3 项'));
    await tester.pumpAndSettle();
    expect(find.text('讲座报名'), findsOneWidget);
    expect(find.text('报名 13:15 今天截止'), findsOneWidget);
    expect(find.text('个人安排'), findsOneWidget);
    expect(find.text('个人截止：今天'), findsOneWidget);
    expect(find.text('自定义提醒'), findsOneWidget);
    expect(find.textContaining('提醒 '), findsOneWidget);
    expect(find.text('已完成'), findsNothing);
    expect(find.text('已隐藏'), findsNothing);
    expect(find.text('明天截止'), findsNothing);
    expect(find.text('待核对'), findsNothing);
  });

  testWidgets('改期和取消优先，按变更、重要、时刻排序并给出对应入口', (tester) async {
    final opened = <String>[];
    await render(tester, [
      linked(
        title: '普通事项',
        deadlines: [action(time: '09:00')],
      ),
      linked(
        title: '重要事项',
        deadlines: [action(time: '20:00')],
        important: true,
      ),
      linked(
        title: '已改期',
        deadlines: [action(date: '2026-03-01')],
        proposed: [action(date: '2026-03-09', version: 2)],
        changeReason: '主办方调整',
      ),
      linked(title: '撤回的讲座', cancelled: true, changeReason: '原文已撤回'),
      linked(title: '带材料', materials: [(text: '身份证', checked: false)]),
    ], onOpenTask: (task) => opened.add(task.title));
    // 两条以上默认只显示前两条，变更优先。
    expect(find.text('全部 5 项'), findsOneWidget);
    expect(find.text('时间有变'), findsOneWidget);
    expect(find.text('已取消'), findsOneWidget);
    expect(find.textContaining('原安排：'), findsNWidgets(2));
    expect(find.textContaining('新安排：'), findsOneWidget);
    expect(find.text('主办方调整'), findsOneWidget);
    expect(find.text('已改期'), findsOneWidget);
    expect(find.text('普通事项'), findsNothing);

    await tester.tap(find.text('全部 5 项'));
    await tester.pumpAndSettle();
    expect(find.text('收起待办'), findsOneWidget);
    expect(find.text('普通事项'), findsOneWidget);
    expect(find.text('查看变更'), findsOneWidget);
    expect(find.text('核对改期'), findsOneWidget);
    expect(find.text('查看材料'), findsOneWidget);
    expect(find.text('查看待办'), findsNWidgets(2));

    final order = tester
        .widgetList<Text>(find.byType(Text))
        .map((widget) => widget.data)
        .whereType<String>()
        .toList();
    expect(order.indexOf('已改期'), lessThan(order.indexOf('重要事项')));
    expect(order.indexOf('撤回的讲座'), lessThan(order.indexOf('重要事项')));
    expect(order.indexOf('重要事项'), lessThan(order.indexOf('普通事项')));
    expect(order.indexOf('普通事项'), lessThan(order.indexOf('带材料')));

    await tester.tap(find.text('核对改期'));
    await tester.pumpAndSettle();
    expect(opened, ['已改期']);
  });

  testWidgets('两项以内直接进入我的待办，读取失败时保留重试', (tester) async {
    var retried = false;
    var listed = false;
    await render(tester, [linked()], onOpenTasks: () => listed = true);
    expect(find.text('我的待办'), findsOneWidget);
    await tester.tap(find.text('我的待办'));
    await tester.pumpAndSettle();
    expect(listed, isTrue);

    await render(
      tester,
      const [],
      error: '读取个人待办失败',
      onRetry: () => retried = true,
    );
    expect(find.text('读取个人待办失败'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(retried, isTrue);
  });

  testWidgets('没有事项且没有错误时不占用首页', (tester) async {
    await render(tester, const []);
    expect(find.byType(Card), findsNothing);
    expect(find.text('今天要办'), findsNothing);
  });

  test('今天要办的事项从近期截止中排除，含动作和今日截止点', () {
    const later = 'dddddddddddddddddddddddddddddddd';
    final ids = todayTaskOccurrenceIds([
      linked(),
      linked(
        id: otherActionId,
        title: '已改期',
        proposed: [action(id: otherActionId, date: '2026-03-09', version: 2)],
      ),
      linked(
        id: later,
        title: '明天截止',
        deadlines: [action(id: later, date: '2026-03-02')],
      ),
    ], now);
    expect(ids, {actionId, otherActionId});
  });
}
