import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_analysis.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/feed.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:notifai_mobile/ui/home_notice_card.dart';

class _Store implements LocalStore {
  final _values = <String, Object?>{};
  @override
  Future<Object?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, Object? value) => writeAll({key: value});
  @override
  Future<void> writeAll(Map<String, Object?> values) async =>
      _values.addAll(values);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppServices services;
  late UserSettings settings;
  late List<Uri> requests;
  late List<DeadlineEntry> deadlines;
  late List<Notice> records;
  late String tomorrow;

  Notice notice(
    String id, {
    int revision = 1,
    bool due = false,
    String sourceId = 'academic',
    String type = 'notice',
  }) => Notice(
    id: id,
    title: '通知$id',
    source: sourceId == 'academic' ? '教务处' : '图书馆',
    sourceId: sourceId,
    publishDate: null,
    originUrl: '',
    revision: revision,
    contentType: type,
    deadlineOccurrences: [
      if (due)
        DeadlineOccurrence(occurrenceId: 'a' * 32, label: '报名', date: tomorrow),
    ],
  );

  Future<void> createFixture() async {
    requests = [];
    deadlines = [];
    records = [];
    tomorrow = dateOnly(
      CampusDue.beijing(DateTime.now()).add(const Duration(days: 1)),
    );
    final store = _Store();
    settings = UserSettings(store);
    await settings.initialize();
    final client = MockClient((request) async {
      final url = request.url;
      requests.add(url);
      final page = int.parse(url.queryParameters['page'] ?? '1');
      final size = int.parse(url.queryParameters['pageSize'] ?? '10');
      final data = switch (url.path) {
        '/api/notices' => {
          'items': records.map((n) => n.toJson()).toList(),
          'total': records.length,
        },
        '/api/notices/deadlines' => {
          'items': deadlines
              .skip((page - 1) * size)
              .take(size)
              .map((n) => n.toJson())
              .toList(),
          'total': deadlines.length,
        },
        '/api/sources' => [
          {'name': '教务处', 'group': '校级部门', 'noticeCount': 1, 'id': 'academic'},
        ],
        '/api/categories' => [
          for (final entry in categoryNames.entries)
            {
              'key': entry.key,
              'name': entry.value,
              'description': entry.value,
              'noticeCount': 1,
            },
        ],
        _ => throw StateError('未预期的请求：$url'),
      };
      return http.Response(
        jsonEncode(data),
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
      settings: settings,
      repository: repository,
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

  Future<void> render(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: FeedScreen(services: services)));
    await tester.pumpAndSettle();
  }

  Finder chip(String label) => find.widgetWithText(FilterChip, label);
  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('关注默认隐藏已读，未读可切换和复原，清除不切换栏目、不解除屏蔽', (tester) async {
    await createFixture();
    records = [
      notice('read'),
      notice('open'),
      notice('hide'),
      notice('outside', sourceId: 'library'),
    ];
    await settings.update(
      settings.value.copyWith(
        subscriptionMode: 'custom',
        subscribedDepts: ['教务处'],
        readIds: ['read'],
        blacklistKeywords: ['hide'],
      ),
    );
    await render(tester);
    expect(tester.widget<FilterChip>(chip('未读')).selected, isTrue);
    expect(find.byType(HomeNoticeCard), findsOneWidget);
    expect(find.text('通知open'), findsOneWidget);
    await tap(tester, chip('未读'));
    expect(find.text('通知read'), findsOneWidget);
    expect(find.text('通知outside'), findsNothing);
    await tap(tester, chip('未读'));
    expect(find.text('通知read'), findsNothing);
    expect(find.text('清除筛选'), findsNothing);
    await tap(tester, chip('已更新'));
    expect(find.byType(HomeNoticeCard), findsNothing);
    await tap(tester, find.text('清除筛选'));
    expect(find.text('通知open'), findsOneWidget);
    expect(find.byType(HomeNoticeCard), findsOneWidget);
    expect(find.textContaining('已屏蔽 1 个关键词'), findsOneWidget);
  });

  testWidgets('星标为空有专属引导；按来源 ID 过滤并可移除最后一个星标', (tester) async {
    await createFixture();
    records = [notice('one'), notice('two', sourceId: 'library')];
    await render(tester);
    final count = requests.length;
    await tap(tester, chip('星标来源'));
    expect(requests, hasLength(count));
    expect(find.textContaining('还没有星标来源'), findsOneWidget);
    await tap(tester, find.text('清除筛选'));
    await tap(tester, find.byTooltip('星标来源').first);
    await tap(tester, chip('星标来源'));
    expect(find.text('通知one'), findsOneWidget);
    expect(find.text('通知two'), findsNothing);
    await tap(tester, find.byTooltip('取消星标来源'));
    expect(find.textContaining('还没有星标来源'), findsOneWidget);
    expect(find.byType(HomeNoticeCard), findsNothing);
  });

  testWidgets('全部栏目四个条件单独生效且可组合，再叠加搜索和高级筛选', (tester) async {
    await createFixture();
    records = [
      notice('winner', revision: 2, due: true),
      notice('old', due: true),
      notice('noDate', revision: 2),
      notice('read', revision: 3, due: true),
      notice('news', revision: 2, due: true, type: 'news'),
      notice('library', revision: 2, due: true, sourceId: 'library'),
    ];
    await settings.markRead('read');
    await settings.toggleSourceStar('academic');
    await render(tester);
    await tap(tester, find.text('全部'));
    await tap(tester, chip('7 天内截止'));
    expect(find.text('通知old'), findsOneWidget);
    expect(find.text('通知noDate'), findsNothing);
    await tap(tester, chip('7 天内截止'));
    await tap(tester, chip('已更新'));
    expect(find.text('通知old'), findsNothing);
    expect(find.text('通知noDate'), findsOneWidget);
    await tap(tester, chip('7 天内截止'));
    await tap(tester, chip('星标来源'));
    await tap(tester, chip('未读'));
    expect(find.byType(HomeNoticeCard), findsNWidgets(2));
    expect(find.text('通知winner'), findsOneWidget);
    expect(find.text('通知news'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '通知');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('高级搜索'));
    await tap(
      tester,
      find.widgetWithText(DropdownButtonFormField<String>, '内容类型'),
    );
    await tap(tester, find.text('通知/公告').last);
    await tap(tester, find.widgetWithText(FilledButton, '搜索'));
    expect(find.text('高级筛选已启用'), findsOneWidget);
    expect(find.byType(HomeNoticeCard), findsOneWidget);
    expect(find.text('通知winner'), findsOneWidget);
    final query = requests.last.queryParameters;
    expect(query['keyword'], '通知');
    expect(query['contentType'], 'notice');
    expect(query['excludeIds[]'], 'read');
    expect(query['hasDeadline'], 'true');
    expect(query['rangeFrom'], isNotNull);
    await tap(tester, find.text('清除筛选'));
    expect(find.text('高级筛选已启用'), findsNothing);
    expect(find.text('全部来源'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(
      tester
          .widgetList<FilterChip>(find.byType(FilterChip))
          .any((c) => c.selected),
      isFalse,
    );
  });

  testWidgets('首页请求七天截止，继续加载第二页后可展开所有阶段', (tester) async {
    await createFixture();
    deadlines = [
      for (var i = 0; i < 11; i++)
        DeadlineEntry(
          id: 'notice',
          title: '办理$i',
          source: '教务处',
          publishDate: null,
          deadline: tomorrow,
          occurrenceId: i.toRadixString(16).padLeft(32, '0'),
        ),
    ];
    await render(tester);
    final queries = requests.where((r) => r.path.endsWith('/deadlines'));
    expect(queries.single.queryParameters['days'], '7');
    expect(find.text('全部 10 项'), findsOneWidget);
    expect(find.text('仅显示已加载的截止项'), findsOneWidget);
    await tap(tester, find.text('继续加载'));
    expect(queries.map((r) => r.queryParameters['page']), ['1', '2']);
    expect(find.text('仅显示已加载的截止项'), findsNothing);
    await tap(tester, find.text('全部 11 项'));
    expect(find.text('办理0'), findsOneWidget);
    expect(find.text('办理10'), findsOneWidget);
    await tap(tester, find.text('收起截止项'));
    expect(find.text('办理10'), findsNothing);
  });
}
