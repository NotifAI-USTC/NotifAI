import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/feed.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/account.dart';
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
const _launchLink = '$defaultWebBase/#/detail/launch-notice';
const _detailTitle = '直达的校园通知';
final _welcome = find.text('设置订阅', skipOffstage: false);

void main() {
  late AppServices services;
  const desktop = MethodChannel('notifai/desktop');
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      desktop,
      (call) async => call.method == 'drain' ? <String>[] : false,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(desktop, null));
  });

  Future<void> createFixture({
    List<Map<String, Object>> sources = const [],
    http.Response? Function(http.Request)? respond,
    bool withAccount = false,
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
      if (respond?.call(request) case final response?) return response;
      // The detail page looks for related notices in the background; a notice
      // without related records answers 404 and the section stays hidden.
      if (request.url.path.startsWith('/api/discovery/related/')) {
        return http.Response(
          '{}',
          404,
          headers: {'content-type': 'application/json'},
        );
      }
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
    final account = withAccount
        ? AccountController(
            api: AccountApi(
              baseUrl: defaultApiBase,
              webBaseUrl: defaultWebBase,
              client: client,
            ),
            settings: settings,
            readSession: () async => null,
            writeSession: (_) async {},
            openBrowser: (_) async {},
          )
        : null;
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repository, settings),
      account: account,
      recommendations: account?.recommendations,
    );
    addTearDown(() {
      account?.dispose();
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

  testWidgets('切换标签保留首页搜索和列表位置，切换账号清空旧状态', (tester) async {
    var feedRequests = 0;
    final items = [
      for (var i = 0; i < 20; i++)
        Notice(
          id: 'search-$i',
          title: '量子通知 $i',
          source: '教务处',
          publishDate: '2026-11-30',
          originUrl: '',
        ).toJson(),
    ];
    await createFixture(
      respond: (request) {
        if (request.url.path != '/api/notices') return null;
        feedRequests++;
        return http.Response(
          jsonEncode({
            'items': items,
            'total': items.length,
            'nextCursor': null,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      },
    );
    await services.settings.completeOnboarding(
      identity: 'custom',
      sources: [],
      categories: [],
      keywords: [],
    );
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await start(tester);

    final search = find.widgetWithText(TextField, '搜索通知');
    final list = find.byType(CustomScrollView);
    await tester.enterText(search, '量子');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.drag(list, const Offset(0, -500));
    await tester.pumpAndSettle();
    double offset() => tester.widget<CustomScrollView>(list).controller!.offset;
    final scrolled = offset();
    expect(scrolled, greaterThan(0));
    final before = feedRequests;

    await tester.tap(find.text('日历'));
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, '量子');
    expect(offset(), scrolled);
    expect(feedRequests, before);

    await services.settings.switchProfile(account: true, accountId: 'student');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(offset(), 0);
  });

  testApp('Android 调色板跟随系统，关闭后保留深色品牌主题', (tester) async {
    const platform = MethodChannel('io.material.plugins/dynamic_color');
    final messenger = tester.binding.defaultBinaryMessenger;
    const tones = [
      0xff000000,
      0xff191919,
      0xff333333,
      0xff4c4c4c,
      0xff666666,
      0xff808080,
      0xff999999,
      0xffb3b3b3,
      0xffcccccc,
      0xffe6e6e6,
      0xfff2f2f2,
      0xfffcfcfc,
      0xffffffff,
    ];
    var available = false;
    messenger.setMockMethodCallHandler(platform, (call) async {
      expect(call.method, 'getCorePalette');
      return available
          ? Int32List.fromList([for (var i = 0; i < 5; i++) ...tones])
          : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    await tester.binding.setSurfaceSize(const Size(390, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await services.settings.setTheme('light');
    await start(tester);
    ColorScheme colors() =>
        Theme.of(tester.element(find.byType(Scaffold).first)).colorScheme;
    expect(colors().primary, appTheme(Brightness.light).colorScheme.primary);
    available = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(colors().primary, const Color(0xff666666));
    await services.settings.setTheme('dark');
    await tester.pumpAndSettle();
    expect(colors().primary, const Color(0xffcccccc));

    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    final toggle = find.widgetWithText(SwitchListTile, '使用系统动态配色');
    final scroll = find
        .descendant(
          of: find.byType(UserScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    final tappable = toggle.hitTestable();
    await tester.scrollUntilVisible(tappable, 180, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.tap(tappable);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(colors().brightness, Brightness.dark);
    expect(colors().primary, appTheme(Brightness.dark).colorScheme.primary);
  });

  testWidgets('推荐从设置主动开启；置顶优先、去重，反馈在首页与详情共享', (tester) async {
    const userId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final pinned = Notice(
      id: 'pinned',
      title: '首页置顶通知',
      source: '教务处',
      publishDate: '2026-12-08',
      originUrl: '',
    );
    final featured = Notice(
      id: 'featured',
      title: '量子计算报告',
      source: '图书馆',
      publishDate: '2026-12-07',
      originUrl: '',
      categories: const ['research'],
    );
    var enabled = false;
    var featuredInOrdinaryFeed = false;
    final interests = <String, String>{};
    Map<String, dynamic>? dismissal;
    var requestedRecommendations = 0;
    http.Response jsonResponse(
      Object value, {
      Map<String, String> headers = const {},
    }) => http.Response(
      jsonEncode(value),
      200,
      headers: {'content-type': 'application/json', ...headers},
    );
    await createFixture(
      withAccount: true,
      respond: (request) {
        final path = request.url.path;
        if (path == '/api/auth/login') {
          return jsonResponse(
            {'id': userId, 'username': 'student', 'displayName': 'Student'},
            headers: {
              'set-cookie': 'notifai_session=${'x' * 43}; HttpOnly; Secure',
            },
          );
        }
        if (path == '/api/me/settings') {
          return jsonResponse(
            {
              'schemaVersion': 1,
              'revision': 1,
              'settings': projectCloudSettings(
                UserPreferences.defaults().copyWith(pinnedIds: ['pinned']),
              ),
            },
            headers: {'etag': '"1"'},
          );
        }
        const generation = '0123456789abcdef0123456789abcdef';
        const header = 'x-notifai-recommendation-generation';
        if (path.startsWith('/api/me/recommendation')) {
          expect(
            request.headers[header],
            path.endsWith('-settings') && request.method == 'GET'
                ? isNull
                : generation,
          );
        }
        if (path == '/api/me/recommendation-settings') {
          if (request.method == 'PUT') {
            enabled = (jsonDecode(request.body) as Map)['enabled'] as bool;
            if (!enabled) interests.clear();
          }
          return jsonResponse(
            {'available': true, 'enabled': enabled},
            headers: {header: generation},
          );
        }
        if (path == '/api/me/recommendations') {
          requestedRecommendations++;
          expect(enabled, isTrue);
          return jsonResponse(
            {
              'source': 'fallback',
              'items': [
                if (interests['featured'] != 'not_interested')
                  featured.toJson(),
              ],
            },
            headers: {
              header: generation,
              if (interests['featured'] != 'not_interested')
                'x-notifai-recommendation-reasons': 'topic',
            },
          );
        }
        if (path == '/api/me/recommendation-feedback/query') {
          final ids = (jsonDecode(request.body) as Map)['ids'] as List;
          return jsonResponse(
            {
              'enabled': enabled,
              'items': {
                for (final id in ids.cast<String>()) id: ?interests[id],
              },
            },
            headers: {header: generation},
          );
        }
        if (path == '/api/me/recommendation-feedback/featured') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final interest = body['interest'] as String?;
          if (interest == null) {
            interests.remove('featured');
          } else {
            interests['featured'] = interest;
            if (interest == 'not_interested') dismissal = body;
          }
          return jsonResponse(
            {'enabled': enabled, 'interest': interest},
            headers: {header: generation},
          );
        }
        if (path == '/api/notices') {
          return jsonResponse({
            'items': [
              if (featuredInOrdinaryFeed) featured.toJson(),
              pinned.toJson(),
            ],
            'total': featuredInOrdinaryFeed ? 2 : 1,
            'nextCursor': null,
          });
        }
        if (path == '/api/notices/featured') {
          return jsonResponse(featured.toJson());
        }
        return null;
      },
    );
    await services.account!.signIn('student', 'test-password');
    await tester.binding.setSurfaceSize(const Size(390, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await start(tester);
    expect(requestedRecommendations, 0);
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('我的'));
    final toggle = find.widgetWithText(SwitchListTile, '个性化通知推荐');
    final profileScroll = find
        .descendant(
          of: find.byType(UserScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(toggle, 160, scrollable: profileScroll);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tap(toggle);
    expect(enabled, isTrue);
    await tap(find.text('首页'));
    expect(find.text('为你推荐'), findsOneWidget);
    expect(find.text('符合订阅分类'), findsOneWidget);
    expect(find.text(featured.title), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(pinned.title)).dy,
      lessThan(tester.getTopLeft(find.text(featured.title)).dy),
    );

    // The same candidate is returned on refresh; only its Web feedback changed.
    expect(find.byTooltip('撤销感兴趣'), findsNothing);
    interests['featured'] = 'interested';
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 450));
    await tester.pumpAndSettle();
    expect(find.byTooltip('撤销感兴趣'), findsOneWidget);

    featuredInOrdinaryFeed = true;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 450));
    await tester.pumpAndSettle();
    expect(find.text(featured.title), findsOneWidget);

    await tap(find.text(featured.title));
    await tap(find.byTooltip('不感兴趣'));
    final reasons = find.byType(AlertDialog);
    await tap(find.descendant(of: reasons, matching: find.text('来源：图书馆')));
    await tap(find.descendant(of: reasons, matching: find.text('科研通知')));
    await tap(find.text('其他'));
    await tap(find.text('提交'));
    expect(dismissal, {
      'interest': 'not_interested',
      'reasons': {
        'source': true,
        'categories': ['research'],
        'other': true,
      },
    });
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(featured.title), findsOneWidget);
    expect(find.byTooltip('已标记不感兴趣'), findsOneWidget);
    await services.settings.toggleRead('featured');
    await tester.pumpAndSettle();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 450));
    await tester.pumpAndSettle();
    expect(find.text(featured.title), findsNothing);
    expect(find.text(pinned.title), findsOneWidget);
    expect(find.text('为你推荐'), findsNothing);

    await tap(find.text('我的'));
    await tester.scrollUntilVisible(toggle, 160, scrollable: profileScroll);
    await tap(toggle);
    await tap(find.text('确认关闭'));
    expect(interests, isEmpty);
    await tap(find.text('首页'));
    expect(find.text(featured.title), findsOneWidget);
    expect(find.byTooltip('不感兴趣'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('高级搜索一个目录失败时另一目录仍可使用并可重试', (tester) async {
    var failedPath = '/api/categories';
    await createFixture(
      sources: [
        {'name': '本科招生网', 'group': '校级部门', 'noticeCount': 2},
      ],
      respond: (request) => request.url.path == failedPath
          ? http.Response('Internal Server Error', 500)
          : null,
    );
    await tester.pumpWidget(MaterialApp(home: FeedScreen(services: services)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('高级搜索'));
    await tester.pumpAndSettle();
    expect(find.text('分类更新失败，仍可按来源筛选。'), findsOneWidget);
    final source = find.widgetWithText(DropdownButtonFormField<String>, '来源');
    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('本科招生网').last);
    await tester.pumpAndSettle();

    failedPath = '/api/sources';
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('来源更新失败，仍可按分类筛选。'), findsOneWidget);
    expect(find.text('本科招生网'), findsOneWidget);
    expect(
      find.widgetWithText(FilterChip, categoryNames['research']!),
      findsOneWidget,
    );
  });

  testWidgets('首页主列表和截止接口分开恢复，截止更新失败时保留结果', (tester) async {
    var failNotices = true;
    var failDeadline = true;
    final date = dateOnly(DateTime.now().add(const Duration(days: 1)));
    final deadline = DeadlineEntry(
      id: 'ddl',
      title: '近期办理截止',
      source: '教务处',
      publishDate: null,
      deadline: date,
      occurrenceId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    final item = Notice(
      id: 'public',
      title: '正常校园通知',
      source: '教务处',
      publishDate: null,
      originUrl: '',
    );
    await createFixture(
      respond: (request) {
        final path = request.url.path;
        if (path == '/api/notices' && failNotices ||
            path == '/api/notices/deadlines' && failDeadline) {
          return http.Response('Internal Server Error', 500);
        }
        final entry = switch (path) {
          '/api/notices' => item.toJson(),
          '/api/notices/deadlines' => deadline.toJson(),
          _ => null,
        };
        return entry == null
            ? null
            : http.Response(
                jsonEncode({
                  'items': [entry],
                  'total': 1,
                  'nextCursor': null,
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
      },
    );
    await tester.pumpWidget(MaterialApp(home: FeedScreen(services: services)));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    expect(find.textContaining('近期截止通知也未更新'), findsOneWidget);

    failNotices = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    final retryDeadline = find.byTooltip('重试加载近期截止通知');
    expect(find.text(item.title), findsOneWidget);
    expect(retryDeadline, findsOneWidget);

    failDeadline = false;
    await tester.tap(retryDeadline);
    await tester.pumpAndSettle();
    expect(find.text(deadline.title), findsOneWidget);
    expect(retryDeadline, findsNothing);

    failDeadline = true;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 450));
    await tester.pumpAndSettle();
    expect(find.text(deadline.title), findsOneWidget);
    expect(find.text(item.title), findsOneWidget);
    expect(find.text('近期截止通知未更新，显示上次结果'), findsOneWidget);
  });

  testApp('高级搜索历史跨页面重开保存，可复用和清空，游客与账号隔离', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 750));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(home: FeedScreen(services: services)));
    await tester.pumpAndSettle();
    final advanced = find.byTooltip('高级搜索');
    final keyword = find.widgetWithText(TextField, '关键词');
    final historyItem = find.widgetWithText(ActionChip, '量子力学');
    final search = find.widgetWithText(FilledButton, '搜索');
    await tap(advanced);
    await tester.enterText(keyword, '  量子力学  ');
    tester.view.viewInsets = FakeViewPadding(
      bottom: 240 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tap(search);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '量子力学'), findsOneWidget);

    await tap(advanced);
    await tap(find.byTooltip('清空关键词'));
    await tap(historyItem);
    expect(tester.widget<TextField>(keyword).controller!.text, '量子力学');
    await tap(find.byTooltip('清空关键词'));
    await tap(find.text('清空搜索历史'));
    expect(historyItem, findsNothing);

    await tester.enterText(keyword, '访客检索记录');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, '访客检索记录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await services.settings.switchProfile(account: true, accountId: 'student');
    await tester.pumpWidget(MaterialApp(home: FeedScreen(services: services)));
    await tester.pumpAndSettle();
    await tap(advanced);
    expect(find.widgetWithText(ActionChip, '访客检索记录'), findsNothing);
    expect(find.text('搜索历史'), findsNothing);
  });

  testApp('高级搜索重置只修改草稿，返回保留首页筛选', (tester) async {
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(MaterialApp(home: FeedScreen(services: services)));
    await tester.pumpAndSettle();
    final advanced = find.byTooltip('高级搜索');
    final search = find.widgetWithText(FilledButton, '搜索');
    final active = find.text('高级筛选已启用');
    await tap(advanced);
    await tap(find.widgetWithText(DropdownButtonFormField<String>, '内容类型'));
    await tap(find.text('通知/公告').last);
    await tap(search);
    expect(active, findsOneWidget);

    await tap(advanced);
    await tap(find.text('重置'));
    expect(find.text('全部（含未分析）'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(active, findsOneWidget);

    await tap(advanced);
    expect(find.text('通知/公告'), findsOneWidget);
    await tap(find.text('重置'));
    await tap(search);
    expect(active, findsNothing);
  });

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

  testWidgets('Atom 入口复制全部链接和有效来源的链接，不改变订阅', (tester) async {
    await createFixture(
      sources: [
        {'id': 'teach', 'name': '教务处', 'group': '校级部门', 'noticeCount': 1},
        {'name': '旧来源', 'group': '其他', 'noticeCount': 2},
        {'id': 'a&source=b', 'name': '坏标识', 'group': '其他', 'noticeCount': 3},
      ],
    );
    await tester.binding.setSurfaceSize(const Size(375, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(home: SubscriptionScreen(services: services)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制全部通知的 Atom 链接'));
    await tester.pumpAndSettle();
    expect(clipboard, '$defaultApiBase/atom.xml');
    expect(find.text('已复制 Atom 链接'), findsOneWidget);
    final source = find.byTooltip('复制教务处的 Atom 链接');
    await tester.ensureVisible(source);
    await tester.tap(source);
    await tester.pumpAndSettle();
    expect(clipboard, '$defaultApiBase/atom.xml?source=teach');
    expect(
      tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, '教务处'),
          )
          .value,
      isTrue,
    );

    for (final name in ['旧来源', '坏标识']) {
      await tester.enterText(find.widgetWithText(TextField, '搜索来源'), name);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(CheckboxListTile, name), findsOneWidget);
      expect(find.byTooltip('复制$name的 Atom 链接'), findsNothing);
    }
  });

  testApp('首次引导仅在首页，其他标签无需先完成引导', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await start(tester);
    expect(_welcome, findsOneWidget);

    for (final (tab, content) in [
      ('日历', '月视图'),
      ('收藏', '还没有收藏'),
      ('我的', '通知概览'),
    ]) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(find.text(content), findsOneWidget);
      expect(find.text('设置订阅'), findsNothing);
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
    final restart = find.text('重新设置身份与订阅');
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

  Future<void> desktopInbox(WidgetTester tester, List<String> inbox) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_linkMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_linkEvents, (_) async => null);
    messenger.setMockMethodCallHandler(desktop, (call) async {
      if (call.method == 'drain') {
        final batch = inbox.toList();
        inbox.clear();
        return batch;
      }
      return false;
    });
    addTearDown(() {
      for (final channel in [_linkMethods, _linkEvents, desktop]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    await start(tester, handleAppLinks: true);
  }

  testApp('桌面搜索不自动提交系统查询，分享导入后返回原搜索', (tester) async {
    final inbox = ['search:量子'];
    await desktopInbox(tester, inbox);
    final search = find.widgetWithText(TextField, '搜索全部公开通知');
    expect(tester.widget<TextField>(search).controller!.text, '量子');
    expect(find.text('没有找到通知'), findsNothing);
    inbox.add('share:【链接】$_launchLink');
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      desktop.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('available'),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, '量子');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // Run the same public journey with the real app shell and both Material
  // platform behaviors. Native binaries are checked separately by the OS jobs.
  testWidgets(
    '平台矩阵：大字、离线分享直达、日历提醒返回与收藏导航',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var online = true;
      await createFixture(
        respond: (request) {
          if (!online && request.url.path == '/api/notices/launch-notice') {
            throw http.ClientException('offline');
          }
          return null;
        },
      );
      await services.repository.detail('launch-notice');
      online = false;
      await desktopInbox(tester, ['share:$_launchLink']);
      expect(find.text(_detailTitle), findsOneWidget);
      expect(find.textContaining('本地详情缓存'), findsOneWidget);
      expect(find.textContaining('详情更新失败，仍显示上次内容。'), findsOneWidget);
      expect(_welcome, findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('日历'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('周议程'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('下一周'), findsOneWidget);
      online = true;
      services.reminders.openedNotice.value = 'launch-notice';
      await tester.pumpAndSettle();
      expect(find.text(_detailTitle), findsOneWidget);
      expect(find.textContaining('详情更新失败，仍显示上次内容。'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('下一周'), findsOneWidget);
      await tester.tap(find.text('收藏'));
      await tester.pumpAndSettle();
      expect(find.text('还没有收藏'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testApp('冷启动分享不会显示首页，后续日历链接不会清空详情', (tester) async {
    await desktopInbox(tester, ['share:$_launchLink']);
    expect(find.text(_detailTitle), findsOneWidget);
    expect(_welcome, findsNothing);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _linkEvents.name,
      const StandardMethodCodec().encodeSuccessEnvelope(
        '$defaultWebBase/#/calendar',
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('月视图'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testApp('折叠屏按铰链位置避让而非固定等分，重复导入保留一次返回', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(930, 900);
    tester.view.displayFeatures = const [
      DisplayFeature(
        bounds: Rect.fromLTWH(492, 0, 18, 900),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.postureFlat,
      ),
    ];
    addTearDown(tester.view.resetDisplayFeatures);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await start(tester);
    await tester.tap(find.text('日历'));
    await tester.pumpAndSettle();
    unawaited(
      openNoticeDetail(
        tester.element(find.byType(CalendarScreen)),
        services,
        'launch-notice',
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text(_detailTitle)).dx,
      greaterThanOrEqualTo(510),
    );
    services.reminders.openedNotice.value = 'launch-notice';
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('月视图'), findsOneWidget);
    expect(find.text(_detailTitle), findsNothing);
  });
  testApp('横屏保留日历和详情，折回手机后返回原标签', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await start(tester);
    await tester.tap(find.text('日历'));
    await tester.pumpAndSettle();
    services.reminders.openedNotice.value = 'launch-notice';
    await tester.pumpAndSettle();
    // Flutter finders skip non-current routes even when a second pane is transparent.
    final month = find.text('月视图', skipOffstage: false).hitTestable();
    expect(tester.getCenter(month).dx, lessThan(540));
    expect(tester.getCenter(find.text(_detailTitle)).dx, greaterThan(540));
    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    expect(find.text(_detailTitle), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('月视图'), findsOneWidget);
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

  testApp('从日历收到网站首页链接时切回首页', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_linkMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_linkEvents, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_linkMethods, null);
      messenger.setMockMethodCallHandler(_linkEvents, null);
    });
    await start(tester, handleAppLinks: true);
    await tester.tap(find.text('日历'));
    await tester.pumpAndSettle();
    expect(find.text('月视图'), findsOneWidget);
    await messenger.handlePlatformMessage(
      _linkEvents.name,
      const StandardMethodCodec().encodeSuccessEnvelope(defaultWebBase),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(_welcome, findsOneWidget);
    expect(find.text('无法打开此通知链接。'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testApp('冷启动的 SSO 唤醒链接不会被当成通知链接', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      _linkMethods,
      (_) async => 'notifai://auth/complete',
    );
    messenger.setMockMethodCallHandler(_linkEvents, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_linkMethods, null);
      messenger.setMockMethodCallHandler(_linkEvents, null);
    });
    await start(tester, handleAppLinks: true);
    expect(_welcome, findsOneWidget);
    expect(find.text('无法打开此通知链接。'), findsNothing);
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
    expect(find.text('设置订阅'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('月视图'), findsOneWidget);
    expect(find.text('设置订阅'), findsNothing);
  });
}
