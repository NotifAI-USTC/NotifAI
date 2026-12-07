import 'dart:async';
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
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';

class _MemoryStore implements LocalStore {
  final _values = <String, Object?>{};

  @override
  Future<Object?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, Object? value) => writeAll({key: value});

  @override
  Future<void> writeAll(Map<String, Object?> values) async {
    _values.addAll(values);
    _values.removeWhere((_, value) => value == null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _linkMethods = MethodChannel('com.llfbandit.app_links/messages');
const _linkEvents = MethodChannel('com.llfbandit.app_links/events');
const _launchLink = 'notifai://detail/launch-notice';
const _detailTitle = '直达的校园通知';
final _welcome = find.text('欢迎使用 NotifAI', skipOffstage: false);

void main() {
  late AppServices services;

  Future<void> createFixture({
    List<Map<String, Object>> sources = const [],
  }) async {
    final store = _MemoryStore();
    final settings = UserSettings(store);
    await settings.initialize();
    final notice = Notice(
      id: 'launch-notice',
      title: _detailTitle,
      source: '教务处',
      publishDate: '2026-11-30',
      originUrl: '',
    );
    final client = MockClient((request) async {
      final Object body = switch (request.url.path) {
        '/api/notices/launch-notice' => notice.toJson(),
        '/api/sources' => sources,
        '/api/categories' => [
          for (final entry in categoryNames.entries)
            {
              'key': entry.key,
              'name': entry.value,
              'description': entry.value,
              'noticeCount': 0,
            },
        ],
        '/api/notices' || '/api/notices/deadlines' || '/api/notices/calendar' =>
          {'items': <Object>[], 'total': 0, 'nextCursor': null},
        _ => throw StateError('意外的测试请求：${request.url}'),
      };
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final repository = NoticeRepository(
      store: store,
      baseUrl: defaultApiBase,
      client: client,
    );
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repository, settings),
    );
    addTearDown(() {
      services.reminders.dispose();
      settings.dispose();
      repository.dispose();
      client.close();
    });
  }

  void testApp(String description, Future<void> Function(WidgetTester) body) {
    testWidgets(description, (tester) async {
      await createFixture();
      await body(tester);
    });
  }

  Future<void> start(WidgetTester tester, {bool handleAppLinks = false}) async {
    await tester.pumpWidget(
      NotifaiApp(services: services, handleAppLinks: handleAppLinks),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('订阅管理按目录分组并筛选独立院系', (tester) async {
    await createFixture(
      sources: [
        {'name': '教务处', 'group': '校级部门', 'noticeCount': 1},
        {'name': '自动化系', 'group': '二级学院', 'noticeCount': 2},
      ],
    );
    await tester.pumpWidget(
      MaterialApp(home: SubscriptionScreen(services: services)),
    );
    await tester.pumpAndSettle();
    expect(find.text('校级部门'), findsOneWidget);
    expect(find.text('二级学院'), findsOneWidget);
    expect(find.widgetWithText(CheckboxListTile, '自动化系'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '搜索来源'), '自动化');
    await tester.pumpAndSettle();
    expect(find.text('校级部门'), findsNothing);
    expect(find.text('二级学院'), findsOneWidget);
    expect(find.widgetWithText(CheckboxListTile, '自动化系'), findsOneWidget);
  });

  testApp('首次引导仅在首页，其他标签无需先完成引导', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await start(tester);
    expect(_welcome, findsOneWidget);

    for (final (tab, content) in [
      ('日历', '月视图'),
      ('收藏', '还没有收藏'),
      ('我的', '你的校园信息工作台'),
    ]) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(find.text(content), findsOneWidget);
      expect(_welcome, findsNothing);
    }

    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(_welcome, findsOneWidget);

    final next = find.widgetWithText(FilledButton, '下一步');
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(800, 375));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 4 步 · 关注来源'), findsOneWidget);
  });

  testApp('个人中心确认重开引导后切到首页并保留已读记录', (tester) async {
    final settings = services.settings;
    await settings.completeOnboarding(
      identity: 'custom',
      sources: [],
      categories: [],
      keywords: ['旧屏蔽词'],
    );
    await settings.markRead('launch-notice');
    await start(tester);
    expect(find.text('搜索通知'), findsOneWidget);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    final restart = find.text('重新进行身份引导');
    await tester.ensureVisible(restart);
    await tester.tap(restart);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();

    expect(_welcome, findsOneWidget);
    expect(find.text('第 1 / 4 步 · 选择身份'), findsOneWidget);
    expect(settings.value.readIds, contains('launch-notice'));
    expect(settings.value.blacklistKeywords, isEmpty);
  });

  testApp('冷启动链接直接进详情且重复事件不会再推一层', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final initial = Completer<String?>();
    messenger.setMockMethodCallHandler(_linkMethods, (_) => initial.future);
    messenger.setMockMethodCallHandler(_linkEvents, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_linkMethods, null);
      messenger.setMockMethodCallHandler(_linkEvents, null);
    });
    await start(tester, handleAppLinks: true);
    expect(_welcome, findsNothing);
    initial.complete(_launchLink);
    await tester.pumpAndSettle();
    await messenger.handlePlatformMessage(
      _linkEvents.name,
      const StandardMethodCodec().encodeSuccessEnvelope(_launchLink),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsOneWidget);
    expect(_welcome, findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsNothing);
    expect(_welcome, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testApp('启动提醒直达详情，云端偏好载入后仍停在详情', (tester) async {
    final settings = services.settings;
    await settings.switchProfile(account: true);
    services.reminders.openedNotice.value = 'launch-notice';
    await start(tester);
    expect(find.text(_detailTitle), findsOneWidget);
    expect(_welcome, findsNothing);

    await settings.switchProfile(account: true, accountId: 'student');
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsOneWidget);
    expect(_welcome, findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('搜索通知'), findsOneWidget);
  });

  testApp('停在日历时打开提醒，返回仍是日历', (tester) async {
    await start(tester);
    await tester.tap(find.text('日历'));
    await tester.pumpAndSettle();
    services.reminders.openedNotice.value = 'launch-notice';
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsOneWidget);
    expect(_welcome, findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('月视图'), findsOneWidget);
    expect(_welcome, findsNothing);
  });
}
