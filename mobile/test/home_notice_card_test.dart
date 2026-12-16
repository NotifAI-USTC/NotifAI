import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:notifai_mobile/ui/home_notice_card.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'personal_workspace_test.dart' show taskSessionJson;

void main() {
  late LocalStore store;
  late UserSettings settings;
  late AppServices services;
  final notice = Notice(
    id: 'one',
    title: '选课安排',
    source: '教务处',
    sourceId: 'academic',
    publishDate: '2026-10-30',
    originUrl: 'https://ustc.edu.cn/one',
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
    WidgetTester tester, {
    VoidCallback? open,
    Notice? item,
    AppServices? withServices,
    ValueChanged<PersonalTask>? openTask,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeNoticeCard(
            notice: item ?? notice,
            services: withServices ?? services,
            onOpen: open ?? () {},
            onOpenTask: openTask,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  AppServices servicesWith(MockClient client) {
    final repository = NoticeRepository(
      store: store,
      baseUrl: 'https://example.org/api',
      client: client,
    );
    final reminders = ReminderService(store, repository, settings);
    addTearDown(() {
      reminders.dispose();
      repository.dispose();
    });
    return AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: reminders,
    );
  }

  // SQLite completes on another isolate, so reads need a real async window.
  Future<List<PersonalTask>> readTasks(WidgetTester tester) async {
    final workspace = PersonalWorkspace(store, settings);
    for (var attempt = 0; attempt < 10; attempt++) {
      final tasks = await tester.runAsync(workspace.tasks);
      if (tasks != null && tasks.isNotEmpty) return tasks;
      await tester.pumpAndSettle();
    }
    return await tester.runAsync(workspace.tasks) ?? const [];
  }

  Future<void> settleUntil(WidgetTester tester, Finder finder) async {
    for (
      var attempt = 0;
      attempt < 10 && finder.evaluate().isEmpty;
      attempt++
    ) {
      await tester.pumpAndSettle();
      await tester.runAsync(() => store.read(settingsStorageKey));
    }
    await tester.pumpAndSettle();
  }

  // Widget frames use fake time; SQLite completes on another isolate.
  Future<void> settleWrite(
    WidgetTester tester,
    bool Function() completed,
  ) async {
    for (var attempt = 0; attempt < 10 && !completed(); attempt++) {
      await tester.runAsync(() => store.read(settingsStorageKey));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('星标来源有独立按钮，不打开详情，不改变通知收藏', (tester) async {
    var opened = false;
    await render(tester, open: () => opened = true);
    final star = find.byTooltip('星标来源');
    expect(tester.getSize(star).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(star);
    await tester.pumpAndSettle();
    await settleWrite(
      tester,
      () => settings.starredSources.contains('academic'),
    );
    expect(settings.starredSources, {'academic'});
    expect(settings.value.starredIds, isEmpty);
    await tester.tap(find.byTooltip('取消星标来源'));
    await tester.pumpAndSettle();
    await settleWrite(tester, () => settings.starredSources.isEmpty);
    expect(settings.starredSources, isEmpty);
    expect(star, findsOneWidget);
    expect(opened, isFalse);
  });

  Future<void> swipe(WidgetTester tester, double x) async {
    await tester.drag(find.byType(Dismissible), Offset(x, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('左滑持久切换已读和未读，不改变收藏重要或移除卡片', (tester) async {
    await tester.runAsync(() async {
      await settings.markRead('other');
      await settings.favorite('one', 'default');
      await settings.toggleImportant('one');
    });
    var opened = false;
    await render(tester, open: () => opened = true);
    final title = find.text('选课安排');
    final restingX = tester.getCenter(title).dx;
    await swipe(tester, -600);
    await settleWrite(
      tester,
      () =>
          settings.value.readIds.contains('one') &&
          tester.getCenter(title).dx == restingX,
    );
    expect(settings.value.readIds, containsAll(['other', 'one']));
    expect(find.text('选课安排'), findsOneWidget);
    await swipe(tester, -600);
    await settleWrite(
      tester,
      () =>
          !settings.value.readIds.contains('one') &&
          tester.getCenter(title).dx == restingX,
    );
    expect(settings.value.readIds, ['other']);
    expect(settings.value.starredIds, ['one']);
    expect(settings.value.importantIds, ['one']);
    final raw =
        await tester.runAsync(() => store.read(settingsStorageKey)) as Map;
    expect(raw['readIds'], ['other']);
    expect(opened, isFalse);
    await tester.tap(find.text('选课安排'));
    expect(opened, isTrue);
  });
  testWidgets('右滑切换置顶，不改变已读或删除通知，短滑不提交', (tester) async {
    await render(tester);
    await swipe(tester, 80);
    expect(settings.value.pinnedIds, isEmpty);
    final title = find.text('选课安排');
    final restingX = tester.getCenter(title).dx;
    await swipe(tester, 600);
    await settleWrite(
      tester,
      () =>
          settings.value.pinnedIds.contains('one') &&
          tester.getCenter(title).dx < restingX + 30,
    );
    expect(settings.value.pinnedIds, ['one']);
    expect(find.byTooltip('取消置顶通知'), findsOneWidget);
    expect(settings.value.readIds, isEmpty);
    await swipe(tester, 600);
    await settleWrite(
      tester,
      () =>
          settings.value.pinnedIds.isEmpty &&
          tester.getCenter(title).dx == restingX,
    );
    expect(settings.value.pinnedIds, isEmpty);
    expect(find.text('选课安排'), findsOneWidget);
  });
  testWidgets('小按钮直接操作而不打开详情，长按仍能管理标签', (tester) async {
    var opened = false;
    await render(tester, open: () => opened = true);
    final pin = find.byTooltip('置顶通知');
    expect(tester.getSize(pin).shortestSide, greaterThanOrEqualTo(48));
    await tester.tap(pin);
    await tester.pumpAndSettle();
    await settleWrite(tester, () => settings.value.pinnedIds.contains('one'));
    expect(find.byTooltip('取消置顶通知'), findsOneWidget);
    await tester.tap(find.byTooltip('收藏通知'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('默认收藏'));
    await tester.pumpAndSettle();
    await settleWrite(tester, () => settings.value.starredIds.contains('one'));
    expect(settings.value.starredIds, ['one']);
    expect(find.byTooltip('管理收藏'), findsOneWidget);
    await tester.longPress(find.text('选课安排'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加标签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '课程');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await settleWrite(
      tester,
      () => settings.value.customTags.containsKey('one'),
    );
    expect(settings.value.customTags['one'], ['课程']);
    Navigator.of(tester.element(find.text('通知标签'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('分享通知'));
    await tester.pumpAndSettle();
    expect(find.text('复制链接'), findsOneWidget);
    expect(opened, isFalse);
  });
  testWidgets('分享二维码使用新公开域名并保留网页详情地址', (tester) async {
    await render(tester);
    await tester.longPress(find.text('选课安排'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享通知'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示二维码'));
    await tester.pumpAndSettle();
    expect(find.text('https://notifai.top/#/detail/one'), findsOneWidget);
    expect(
      find.text('https://notifai.enthusjast.cc/#/detail/one'),
      findsNothing,
    );
  });
  testWidgets('键盘可切换已读置顶并打开长按菜单', (tester) async {
    await render(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    await settleWrite(tester, () => settings.value.readIds.contains('one'));
    expect(settings.value.readIds, ['one']);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    await settleWrite(tester, () => settings.value.pinnedIds.contains('one'));
    expect(settings.value.pinnedIds, ['one']);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('收藏通知'), findsOneWidget);
    expect(find.text('分享通知'), findsOneWidget);
    expect(find.text('管理标签'), findsOneWidget);
  });
  testWidgets('数据库写入失败不提前切换卡片状态', (tester) async {
    await render(tester);
    await tester.runAsync(
      () => store.database.execute(
        "CREATE TRIGGER fail_read BEFORE INSERT ON kv BEGIN SELECT RAISE(ABORT, 'disk failure'); END",
      ),
    );
    await swipe(tester, -600);
    await settleWrite(
      tester,
      () => find.byType(SnackBar).evaluate().isNotEmpty,
    );
    expect(settings.value.readIds, isEmpty);
    expect(find.text('选课安排'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  const actionId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  final dated = Notice(
    id: 'n',
    title: '讲座',
    source: '教务处',
    publishDate: '2026-01-01',
    originUrl: 'https://ustc.edu.cn/n',
    deadlineOccurrences: [
      DeadlineOccurrence(
        occurrenceId: actionId,
        label: '参加',
        date: '2026-03-01',
        time: '13:15',
        audience: '学生',
      ),
    ],
  );

  testWidgets('按截止事项加入待办前核对最新场次，已有待办只定位不重复请求', (tester) async {
    final requests = <String>[];
    final client = MockClient((request) async {
      requests.add(request.url.path);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [taskSessionJson()],
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
    final withApi = servicesWith(client);
    final opened = <String>[];
    await render(
      tester,
      item: dated,
      withServices: withApi,
      openTask: (task) => opened.add(task.id),
    );
    expect(find.text('加入待办'), findsOneWidget);
    await tester.tap(find.text('加入待办'));
    final tasks = await readTasks(tester);
    expect(tasks.single.actionId, actionId);
    expect(tasks.single.deadlines.single.date, '2026-03-01');
    expect(requests, ['/api/schedule/notice/n']);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    while (navigator.canPop()) {
      navigator.pop();
    }
    await tester.pumpAndSettle();

    await render(
      tester,
      item: dated,
      withServices: withApi,
      openTask: (task) => opened.add(task.id),
    );
    await settleUntil(tester, find.text('查看已有待办'));
    expect(find.text('查看已有待办'), findsOneWidget);
    final before = requests.length;
    await tester.tap(find.text('查看已有待办'));
    for (var attempt = 0; attempt < 10 && opened.isEmpty; attempt++) {
      await tester.pumpAndSettle();
      await tester.runAsync(() => store.read(settingsStorageKey));
    }
    await tester.pumpAndSettle();
    expect(opened, [tasks.single.id]);
    expect(requests.length, before);
  });

  testWidgets('安排已变更或待核对时不加入待办', (tester) async {
    final client = MockClient(
      (request) async => http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [taskSessionJson(date: '2026-03-05')],
          }),
        ),
        200,
      ),
    );
    addTearDown(client.close);
    final withApi = servicesWith(client);
    await render(tester, item: dated, withServices: withApi);
    await tester.tap(find.text('加入待办'));
    await settleUntil(tester, find.text('安排已变更或待核对，请查看通知原文后再加入。'));
    expect(find.text('安排已变更或待核对，请查看通知原文后再加入。'), findsOneWidget);
    final workspace = PersonalWorkspace(store, settings);
    expect(await tester.runAsync(workspace.tasks), isEmpty);
  });

  testWidgets('没有已确认日期时手动加入待办且不带日期', (tester) async {
    final opened = <String>[];
    await render(tester, openTask: (task) => opened.add(task.title));
    // 手动入口与快捷操作同排，只留图标和提示，避免撑高卡片。
    expect(find.byTooltip('手动加入待办'), findsOneWidget);
    expect(
      tester.getSize(find.byTooltip('手动加入待办')).shortestSide,
      greaterThanOrEqualTo(44),
    );
    await tester.tap(find.byTooltip('手动加入待办'));
    final tasks = await readTasks(tester);
    expect(tasks.single.actionId, isNull);
    expect(tasks.single.deadlines, isEmpty);
    expect(tasks.single.personalDate, isNull);
    expect(opened, ['选课安排']);

    await render(tester, openTask: (task) => opened.add(task.title));
    await settleUntil(tester, find.byTooltip('查看已有待办'));
    expect(find.byTooltip('查看已有待办'), findsOneWidget);
  });
}
