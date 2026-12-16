import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class FakeRepository extends NoticeRepository {
  FakeRepository({required super.store})
    : super(baseUrl: 'https://example.org/api');
  final List<List<String>> requests = [];
  final Map<String, Notice> details = {};
  final Map<String, Notice> summaries = {};
  bool failBatch = false;

  static Notice noticeFor(String id) => Notice(
    id: id,
    title: '通知 ${id.substring(1)}',
    source: '教务处',
    categories: const [],
    publishDate: id == 'n0' ? null : '2026-10-30',
    originUrl: '',
    cleanContent: '',
  );

  @override
  Future<CachedValue<Notice>?> cachedDetail(String id) async =>
      details[id] == null ? null : CachedValue(details[id]!, DateTime.now());

  @override
  Future<CachedValue<Notice>?> cachedSummary(String id) async =>
      summaries[id] == null
      ? null
      : CachedValue(summaries[id]!, DateTime.now());

  @override
  Future<NoticeBatchResult> batch(
    List<String> ids, {
    bool light = false,
  }) async {
    requests.add([...ids]);
    if (failBatch) throw const ApiException('当前处于离线状态');
    return NoticeBatchResult(
      found: ids.map(noticeFor),
      missing: const {},
      unknown: const {},
    );
  }
}

void main() {
  late LocalStore store;
  late UserSettings settings;
  late FakeRepository repository;
  late AppServices services;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    repository = FakeRepository(store: store);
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
    repository.dispose();
    await store.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    bool important = false,
    bool readHistory = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SavedNotices(
            services: services,
            important: important,
            readHistory: readHistory,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> mutate(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    await tester.runAsync(action);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> seed(WidgetTester tester, int count) async {
    final ids = [for (var i = 0; i < count; i++) 'n$i'];
    await mutate(
      tester,
      () => settings.update(settings.value.copyWith(starredIds: ids)),
    );
    await pump(tester);
  }

  testWidgets('搜索后批量整理只移动匹配收藏并保留已有标签', (tester) async {
    await seed(tester, 3);
    await mutate(tester, () async {
      await settings.createFolder('考试');
      await settings.addTag('n1', '期末');
    });
    final folder = settings.value.folders.firstWhere((f) => f.name == '考试');
    await tester.enterText(find.byType(TextField), '期末');
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('通知 0'), findsNothing);
    expect(find.text('通知 1'), findsOneWidget);
    await tester.tap(find.text('批量整理与离线'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选本页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('操作（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移至 考试'));
    // The progress indicator stays active until the dialog is resolved.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('确认'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    expect(settings.value.starredFolderMap['n1'], folder.id);
    expect(settings.value.starredFolderMap['n0'], isNot(folder.id));
    expect(settings.value.customTags['n1'], ['期末']);
    expect(settings.value.starredIds, ['n0', 'n1', 'n2']);
  });

  testWidgets('一万条收藏首屏只请求最新的 50 条', (tester) async {
    await seed(tester, 10000);
    expect(repository.requests, hasLength(1));
    expect(repository.requests.single, hasLength(50));
    expect(repository.requests.single.first, 'n9999');
    // 页内按发布日期倒序、ID 升序排列，首屏显示窗口中最小的一条。
    expect(find.text('通知 9950'), findsOneWidget);
  });

  testWidgets('滚动加载下一页且不重复请求第一页', (tester) async {
    await seed(tester, 200);
    expect(repository.requests.single.first, 'n199');
    for (var i = 0; i < 30 && repository.requests.length == 1; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();
    }
    expect(repository.requests.length, greaterThanOrEqualTo(2));
    expect(repository.requests[1], hasLength(50));
    expect(repository.requests[1].first, 'n149');
    expect(repository.requests[1], isNot(contains('n199')));
  });

  testWidgets('已读变化不重新请求，删除收藏立即移除', (tester) async {
    await seed(tester, 200);
    final requests = repository.requests.length;
    await mutate(tester, () => settings.markRead('n0'));
    expect(repository.requests.length, requests);
    await mutate(tester, () => settings.unfavorite('n0'));
    expect(find.text('通知 0'), findsNothing);
    expect(repository.requests.length, requests);
  });

  testWidgets('切换收藏夹重置窗口并只加载该收藏夹', (tester) async {
    await seed(tester, 200);
    await mutate(tester, () => settings.createFolder('重点'));
    final folder = settings.value.folders.firstWhere(
      (item) => item.name == '重点',
    );
    await mutate(
      tester,
      () => settings.update(
        settings.value.copyWith(
          starredFolderMap: {for (var i = 0; i < 75; i++) 'n$i': folder.id},
        ),
      ),
    );
    await tester.tap(find.text('重点'));
    await tester.pumpAndSettle();
    expect(repository.requests.last, hasLength(50));
    expect(repository.requests.last.first, 'n74');
    expect(
      repository.requests.last.every((id) => int.parse(id.substring(1)) < 75),
      isTrue,
    );
  });

  testWidgets('已读历史按最近阅读倒序加载首屏', (tester) async {
    await mutate(
      tester,
      () =>
          settings.update(settings.value.copyWith(readIds: ['n0', 'n1', 'n2'])),
    );
    await pump(tester, readHistory: true);
    expect(repository.requests.single, ['n2', 'n1', 'n0']);
    expect(find.text('通知 2'), findsOneWidget);
  });

  testWidgets('离线时首屏展示完整详情与摘要缓存且不请求网络', (tester) async {
    final ids = [for (var i = 0; i < 60; i++) 'n$i'];
    await mutate(
      tester,
      () => settings.update(settings.value.copyWith(starredIds: ids)),
    );
    // 首屏窗口是最新收藏 n59…n10，其中一半只有摘要缓存。
    for (var i = 10; i < 35; i++) {
      repository.details['n$i'] = FakeRepository.noticeFor('n$i');
    }
    for (var i = 35; i < 60; i++) {
      repository.summaries['n$i'] = FakeRepository.noticeFor('n$i');
    }
    repository.failBatch = true;
    await pump(tester);
    expect(repository.requests, isEmpty);
    expect(find.text('通知 10'), findsOneWidget);
    expect(find.textContaining('显示 50 条本地记录'), findsOneWidget);
  });

  for (final kind in ['收藏', '重要', '已读']) {
    testWidgets('$kind主动刷新核对已有摘要，失败仍保留缓存', (tester) async {
      await mutate(
        tester,
        () => settings.update(
          settings.value.copyWith(
            starredIds: ['n1'],
            importantIds: ['n1'],
            readIds: ['n1'],
          ),
        ),
      );
      repository.summaries['n1'] = Notice.fromJson({
        ...FakeRepository.noticeFor('n1').toJson(),
        'title': '旧标题',
      });
      await pump(tester, important: kind == '重要', readHistory: kind == '已读');
      expect(repository.requests, isEmpty);
      expect(find.text('旧标题'), findsOneWidget);
      repository.failBatch = true;
      if (kind == '重要') {
        await tester.tap(find.text('刷新重要通知'));
      } else {
        await tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
      }
      await tester.pumpAndSettle();
      expect(repository.requests.single, ['n1']);
      expect(find.text('旧标题'), findsOneWidget);
      repository.failBatch = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('通知 1'), findsOneWidget);
      expect(find.text('旧标题'), findsNothing);
    });
  }

  testWidgets('未核对账号时不显示空收藏或上一账号内容', (tester) async {
    await seed(tester, 1);
    await mutate(tester, () => settings.switchProfile(account: true));
    expect(find.text('通知 0'), findsNothing);
    expect(find.text('还没有收藏'), findsNothing);
    expect(find.textContaining('账号偏好尚未加载'), findsOneWidget);
    await mutate(tester, () => settings.switchProfile(account: false));
    expect(find.text('通知 0'), findsOneWidget);
  });

  testWidgets('离线连续翻页只请求新增页，重试将整个窗口拆为至多 500 项', (tester) async {
    // 失败加载时没有卡片，足够高的视口让“继续加载”始终在树里。
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    repository.failBatch = true;
    await seed(tester, 550);
    // 失效记录逐条占一行，“继续加载”需要滚动到列表末尾才能点到。
    for (var i = 0; i < 60 && repository.requests.length < 11; i++) {
      final button = find.byType(OutlinedButton);
      if (button.evaluate().isEmpty) {
        await tester.drag(find.byType(ListView), const Offset(0, -1200));
        await tester.pumpAndSettle();
        continue;
      }
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      final visible = find.byType(OutlinedButton);
      if (visible.evaluate().isNotEmpty) {
        await tester.tap(visible);
        await tester.pumpAndSettle();
      }
    }
    expect(repository.requests, hasLength(11));
    expect(
      repository.requests.expand((ids) => ids),
      List.generate(550, (i) => 'n${549 - i}'),
    );
    repository.requests.clear();
    repository.failBatch = false;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(repository.requests.map((ids) => ids.length), [500, 50]);
    // 页内按发布日期倒序、ID 升序，无日期的记录排在最后。
    await tester.scrollUntilVisible(
      find.text('通知 1'),
      -2000,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 80,
    );
    expect(find.text('通知 1'), findsOneWidget);
  });

  testWidgets('新增收藏加入当前窗口而不重载首屏', (tester) async {
    await seed(tester, 60);
    await mutate(tester, () => settings.favorite('n60', 'default'));
    expect(repository.requests.last, ['n60']);
  });
}
