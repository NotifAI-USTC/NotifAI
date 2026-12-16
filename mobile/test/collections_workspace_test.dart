import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/ics.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:notifai_mobile/ui/notice_card.dart';
import 'package:notifai_mobile/ui/session_schedule.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String _occurrenceId(String seed) => seed.padRight(32, '0');

Finder cardTitle(String title) =>
    find.descendant(of: find.byType(NoticeCard), matching: find.text(title));

Notice _notice({
  required String id,
  String? title,
  String source = '教务处',
  String? publishDate = '2026-03-01',
  String cleanContent = '',
  String aiSummary = '',
  String coreAction = '',
  String originUrl = '',
  int? revision,
  String? contentUpdatedAt,
  List<DeadlineOccurrence> deadlines = const [],
}) => Notice(
  id: id,
  title: title ?? '通知 ${id.substring(1)}',
  source: source,
  publishDate: publishDate,
  originUrl: originUrl,
  cleanContent: cleanContent,
  aiSummary: aiSummary,
  coreAction: coreAction,
  revision: revision,
  contentUpdatedAt: contentUpdatedAt,
  deadlineOccurrences: deadlines,
);

DeadlineOccurrence _deadline(
  String seed,
  String date, {
  String label = '报名',
  String? time,
}) => DeadlineOccurrence(
  occurrenceId: _occurrenceId(seed),
  label: label,
  date: date,
  time: time,
);

class _FakeRepository extends NoticeRepository {
  _FakeRepository(LocalStore store)
    : super(store: store, baseUrl: 'https://example.org/api');

  final List<List<String>> requests = [];
  final Map<String, Notice> cards = {};
  final Set<String> missingIds = {};
  bool failBatch = false;
  Duration delay = Duration.zero;

  @override
  Future<CachedValue<Notice>?> cachedDetail(String id) async => null;

  @override
  Future<CachedValue<Notice>?> cachedSummary(String id) async => null;

  @override
  Future<NoticeBatchResult> batch(
    List<String> ids, {
    bool light = false,
  }) async {
    requests.add([...ids]);
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (failBatch) throw const ApiException('当前处于离线状态');
    final found = <Notice>[];
    final missing = <String>{};
    for (final id in ids) {
      if (missingIds.contains(id)) {
        missing.add(id);
      } else {
        found.add(cards[id] ?? _notice(id: id));
      }
    }
    return NoticeBatchResult(found: found, missing: missing, unknown: {});
  }
}

void main() {
  late LocalStore store;
  late UserSettings settings;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
  });

  tearDown(() async {
    settings.dispose();
    await store.close();
  });

  PersonalWorkspace open() => PersonalWorkspace(store, settings);

  group('本机收藏工作区', () {
    test('备注最多 500 字，清空即删除，非法数据被拒绝', () async {
      await open().setFavoriteNote(noticeNoteKey('n1'), '  答辩要点  ');
      expect((await open().favorites()).note(noticeNoteKey('n1')), '答辩要点');

      await open().setFavoriteNote(noticeNoteKey('n1'), 'x' * 600);
      expect(
        (await open().favorites()).note(noticeNoteKey('n1')),
        'x' * favoriteNoteLimit,
      );

      await open().setFavoriteNote(noticeNoteKey('n1'), '   ');
      expect((await open().favorites()).notes, isEmpty);

      await open().setFavoriteNote(folderNoteKey(null), '全部收藏夹备注');
      expect((await open().favorites()).note(folderNoteKey(null)), '全部收藏夹备注');

      await expectLater(
        open().setFavoriteNote('tag:n1', '备注'),
        throwsA(isA<DataValidationException>()),
      );

      await store.write('favorites.v1:guest', {
        'archived': ['n1'],
        'order': ['n1'],
        'notes': {'notice:n1': 'x' * (favoriteNoteLimit + 1)},
      });
      await expectLater(
        open().favorites(),
        throwsA(isA<DataValidationException>()),
      );
    });

    test('归档与手动顺序只存本机，账号之间互不继承', () async {
      await open().archiveFavorites(['n1', 'n2'], archived: true);
      await open().reorderFavorites(['n2', 'n1']);
      await open().archiveFavorites(['n1'], archived: false);

      final data = await open().favorites();
      expect(data.archived, {'n2'});
      expect(data.order, ['n2', 'n1']);
      expect(data.rank['n2'], 0);
      expect(data.rank['n1'], 1);

      await settings.switchProfile(account: true, accountId: 'a');
      expect((await open().favorites()).archived, isEmpty);
      expect((await open().favorites()).order, isEmpty);
      await settings.switchProfile(account: false);
      expect((await open().favorites()).archived, {'n2'});
      expect(settings.exportBackup(), isNot(contains('n2')));
    });

    test('离线包逐条状态区分已缓存、待更新、未缓存和无法读取', () async {
      await open().saveOffline([
        _notice(id: 'a', cleanContent: '正文', revision: 1),
      ]);
      final newer = _notice(id: 'a', revision: 2);

      expect(await open().offlineStates(['a']), {'a': OfflineState.cached});
      expect(await open().offlineStates(['a'], cards: {'a': newer}), {
        'a': OfflineState.outdated,
      });
      expect(await open().offlineStates(['b']), {'b': OfflineState.missing});

      await store.write('offline.v1:guest/a', {'broken': true});
      expect(await open().offlineStates(['a']), {'a': OfflineState.unreadable});
    });

    test('联网更新分批保存，可停止并保留已完成更改', () async {
      final repository = _FakeRepository(store);
      addTearDown(repository.dispose);
      final ids = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
      for (final id in ids) {
        repository.cards[id] = _notice(id: id, cleanContent: '正文 $id');
      }
      final progress = <int>[];
      var checks = 0;

      final stopped = await open().refreshOffline(
        repository,
        ids,
        onProgress: (done, total) => progress.add(done),
        // 第一个分批（5 条）完成后停止。
        isStopped: () => ++checks > 6,
      );
      expect(stopped.stopped, isTrue);
      expect(stopped.saved, 5);
      expect(stopped.failed, 0);
      expect(progress.first, 0);
      expect(progress.last, 5);
      expect(repository.requests, hasLength(1));
      expect(await open().offline(), hasLength(5));

      final rest = await open().refreshOffline(repository, ids);
      expect(rest.stopped, isFalse);
      expect(rest.saved, 8);
      expect(await open().offline(), hasLength(8));

      repository.missingIds.add('h');
      final gone = await open().refreshOffline(repository, ['h']);
      expect(gone.missing, {'h'});
      expect(gone.failed, 1);
      expect(await open().offline(), hasLength(8));

      repository.failBatch = true;
      final offline = await open().refreshOffline(repository, ['a']);
      expect(offline.failed, 1);
      expect(offline.missing, isEmpty);

      await expectLater(
        open().refreshOffline(repository, [
          for (var i = 0; i < offlineRunLimit + 1; i++) 'n$i',
        ]),
        throwsStateError,
      );
    });

    test('7 天截止筛选含两端，多截止取最近并按近到远排序', () {
      const today = '2026-03-10';
      final notices = [
        _notice(id: 'n1', deadlines: [_deadline('1', '2026-03-17')]),
        _notice(id: 'n2', deadlines: [_deadline('2', '2026-03-10')]),
        _notice(id: 'n3', deadlines: [_deadline('3', '2026-03-18')]),
        _notice(id: 'n4', deadlines: [_deadline('4', '2026-03-09')]),
        _notice(
          id: 'n5',
          deadlines: [
            _deadline('5', '2026-03-19'),
            _deadline('6', '2026-03-12', label: '补交'),
          ],
        ),
        _notice(id: 'n6', publishDate: '2026-03-01'),
      ];
      final due = <(Notice, DeadlinePoint)>[];
      for (final notice in notices) {
        final point = urgentDeadlinePoint(notice, today: today);
        if (point != null) due.add((notice, point));
      }
      due.sort((a, b) => compareDeadlinePoints(a.$2, b.$2));
      expect(due.map((entry) => entry.$1.id), ['n2', 'n5', 'n1']);
      expect(due[1].$2.label, '补交');
    });
  });

  group('收藏夹导出', () {
    test('ICS 按截止点生成事件并统计无日期通知', () {
      final notice = _notice(
        id: 'a',
        title: '答辩',
        publishDate: '2026-03-01',
        originUrl: 'https://www.ustc.edu.cn/notice',
        deadlines: [
          _deadline('a', '2026-03-10', label: '提交材料', time: '17:00'),
          _deadline('b', '2026-03-20', label: '答辩'),
        ],
      );
      final published = _notice(
        id: 'b',
        title: '讲座',
        publishDate: '2026-03-02',
      );
      final undated = _notice(id: 'c', title: '无日期', publishDate: null);
      final plan = favoritesIcsPlan([
        notice,
        published,
        undated,
      ], detailUrl: (item) => 'https://notifai.top/#/detail/${item.id}');

      expect(plan.skipped, 1);
      expect(plan.events.map((event) => event.uid), [
        'a-deadline-${_occurrenceId('a')}',
        'a-deadline-${_occurrenceId('b')}',
        'b-publish',
      ]);
      expect(plan.events.first.beijingTime, '17:00');
      expect(plan.events[1].beijingTime, isNull);
      expect(plan.events.first.title, '截止 · 提交材料 · 答辩');
      expect(plan.events.last.title, '发布 · 讲座');
      expect(
        plan.events.first.description,
        contains('原文: https://www.ustc.edu.cn/notice'),
      );
      expect(
        plan.events.first.description,
        contains('https://notifai.top/#/detail/a'),
      );

      final ics = buildEventsIcs(
        plan.events,
        generatedAt: DateTime.utc(2026, 3, 1),
      );
      expect(ics, contains('BEGIN:VCALENDAR'));
      expect(ics, contains('UID:a-deadline-${_occurrenceId('a')}@notifai'));
    });

    test('Markdown 含收藏夹名称与截止点，不含备注、标签和正文', () {
      final notice = _notice(
        id: 'a',
        title: '答辩 [通知]',
        publishDate: '2026-03-01',
        cleanContent: '正文内容',
        aiSummary: '摘要',
        coreAction: '事项',
        originUrl: 'https://www.ustc.edu.cn/a(b)',
        deadlines: [_deadline('a', '2026-03-10', label: '提交材料', time: '17:00')],
      );
      final text = favoritesMarkdown('考试', [
        notice,
      ], detailUrl: (item) => 'https://notifai.top/#/detail/${item.id}');

      expect(text, startsWith('# 考试\n'));
      expect(text, contains('## 答辩 \\[通知\\]'));
      expect(text, contains('- 来源：教务处'));
      expect(text, contains('- 发布：2026-03-01'));
      expect(text, contains('- 截止：提交材料 2026-03-10 17\\:00（北京时间）'));
      expect(text, contains('- 事项：事项'));
      expect(text, contains('- 摘要：摘要'));
      expect(text, contains('- [原文](https://www.ustc.edu.cn/a%28b%29)'));
      expect(text, contains('- [通知详情](https://notifai.top/#/detail/a)'));
      expect(text, isNot(contains('正文内容')));
      expect(text, isNot(contains('备注')));
    });
  });

  group('收藏页', () {
    late _FakeRepository repository;
    late AppServices services;

    setUp(() async {
      repository = _FakeRepository(store);
      services = AppServices(
        store: store,
        repository: repository,
        settings: settings,
        actions: PlatformActions(webBaseUrl: defaultWebBase),
        reminders: ReminderService(store, repository, settings),
      );
    });

    tearDown(() {
      services.reminders.dispose();
      repository.dispose();
    });

    // 工作区工具栏较高，足够高的视口让整页卡片都在树里。
    void tallView(WidgetTester tester) {
      tester.view.physicalSize = const Size(1000, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SavedNotices(services: services)),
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

    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
    }

    Future<void> seed(WidgetTester tester, List<String> ids) async {
      await mutate(
        tester,
        () => settings.update(settings.value.copyWith(starredIds: ids)),
      );
      await pump(tester);
    }

    testWidgets('搜索跨页扫描，可停止与继续', (tester) async {
      tallView(tester);
      await seed(tester, [for (var i = 0; i < 250; i++) 'n$i']);
      repository.requests.clear();
      await tester.enterText(find.byType(TextField), '通知 100');
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();

      expect(repository.requests, hasLength(4));
      expect(repository.requests.every((ids) => ids.length == 50), isTrue);
      expect(find.textContaining('已检索 200/250'), findsOneWidget);
      expect(cardTitle('通知 100'), findsOneWidget);
      expect(find.text('继续检索'), findsOneWidget);

      await tester.tap(find.text('继续检索'));
      await tester.pumpAndSettle();
      expect(repository.requests, hasLength(5));
      expect(find.textContaining('已检索 250/250'), findsOneWidget);
      expect(find.text('继续检索'), findsNothing);
    });

    testWidgets('停止检索保留已扫描结果', (tester) async {
      tallView(tester);
      await seed(tester, [for (var i = 0; i < 250; i++) 'n$i']);
      repository.requests.clear();
      repository.delay = const Duration(milliseconds: 200);
      await tester.tap(find.text('搜索'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('停止检索'), findsOneWidget);
      await tester.tap(find.text('停止检索'));
      await tester.pumpAndSettle();

      expect(find.text('停止检索'), findsNothing);
      expect(find.text('继续检索'), findsOneWidget);
      expect(repository.requests, hasLength(1));
      expect(find.textContaining('已检索 0/250'), findsOneWidget);
    });

    testWidgets('未来 7 天截止含两端并按近到远排序', (tester) async {
      tallView(tester);
      final today = DateTime.parse('${beijingDay()}T00:00:00Z');
      String day(int offset) => dateOnly(today.add(Duration(days: offset)));
      repository.cards.addAll({
        'n1': _notice(
          id: 'n1',
          title: '甲今天',
          deadlines: [_deadline('1', day(0), time: '17:00')],
        ),
        'n2': _notice(
          id: 'n2',
          title: '乙三天',
          deadlines: [_deadline('2', day(3))],
        ),
        'n3': _notice(
          id: 'n3',
          title: '丙七天',
          deadlines: [_deadline('3', day(7))],
        ),
        'n4': _notice(
          id: 'n4',
          title: '丁八天',
          deadlines: [_deadline('4', day(8))],
        ),
        'n5': _notice(
          id: 'n5',
          title: '戊过期',
          deadlines: [_deadline('5', day(-1))],
        ),
        'n6': _notice(
          id: 'n6',
          title: '己多截止',
          deadlines: [
            _deadline('6', day(9)),
            _deadline('7', day(2), label: '补交'),
          ],
        ),
      });
      await seed(tester, ['n1', 'n2', 'n3', 'n4', 'n5', 'n6']);
      await tester.tap(find.text('未来 7 天截止'));
      await tester.pumpAndSettle();

      expect(cardTitle('甲今天'), findsOneWidget);
      expect(cardTitle('己多截止'), findsOneWidget);
      expect(cardTitle('乙三天'), findsOneWidget);
      expect(cardTitle('丙七天'), findsOneWidget);
      expect(cardTitle('丁八天'), findsNothing);
      expect(cardTitle('戊过期'), findsNothing);

      double top(String title) => tester.getTopLeft(cardTitle(title)).dy;
      expect(top('甲今天'), lessThan(top('己多截止')));
      expect(top('己多截止'), lessThan(top('乙三天')));
      expect(top('乙三天'), lessThan(top('丙七天')));
    });

    testWidgets('置顶优先，手动上移只保存在本机', (tester) async {
      tallView(tester);
      await seed(tester, ['n0', 'n1', 'n2']);
      await mutate(tester, () => settings.togglePin('n2'));
      expect(settings.value.starredIds, ['n0', 'n1', 'n2']);

      double top(String title) => tester.getTopLeft(cardTitle(title)).dy;
      expect(top('通知 2'), lessThan(top('通知 0')));

      await tester.tap(find.text('批量整理与离线'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('上移 通知 1'));
      await settle(tester);

      final data = await tester.runAsync(() => open().favorites());
      expect(data!.order, ['n2', 'n1', 'n0']);
      expect(settings.value.starredIds, ['n0', 'n1', 'n2']);
      expect(top('通知 2'), lessThan(top('通知 1')));
      expect(top('通知 1'), lessThan(top('通知 0')));
    });

    testWidgets('批量归档后进入已归档视图并可恢复', (tester) async {
      tallView(tester);
      await seed(tester, ['n0', 'n1']);
      await tester.tap(find.text('批量整理与离线'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选本页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('操作（2）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('批量归档'));
      await settle(tester);

      expect(cardTitle('通知 0'), findsNothing);
      expect((await tester.runAsync(() => open().favorites()))!.archived, {
        'n0',
        'n1',
      });

      await tester.tap(find.text('已归档'));
      await tester.pumpAndSettle();
      expect(cardTitle('通知 0'), findsOneWidget);
      expect(cardTitle('通知 1'), findsOneWidget);

      await tester.tap(find.text('全选本页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('操作（2）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复归档'));
      await settle(tester);

      expect(
        (await tester.runAsync(() => open().favorites()))!.archived,
        isEmpty,
      );
      await tester.tap(find.text('返回未归档'));
      await tester.pumpAndSettle();
      expect(cardTitle('通知 0'), findsOneWidget);
    });

    testWidgets('备注可搜索，清空即删除且不进入备份', (tester) async {
      tallView(tester);
      await seed(tester, ['n0']);
      await tester.tap(find.text('备注'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '答辩要点',
      );
      await tester.tap(find.text('保存备注'));
      await settle(tester);
      expect(find.text('答辩要点'), findsOneWidget);
      expect(settings.exportBackup(), isNot(contains('答辩要点')));

      await tester.enterText(find.byType(TextField).first, '答辩');
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.textContaining('搜索结果：1 条'), findsOneWidget);
      expect(cardTitle('通知 0'), findsOneWidget);

      await tester.tap(find.text('退出预览'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('备注'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '',
      );
      await tester.tap(find.text('保存备注'));
      await settle(tester);
      expect(find.text('答辩要点'), findsNothing);
      expect((await tester.runAsync(() => open().favorites()))!.notes, isEmpty);
    });

    testWidgets('失效收藏逐条处理，批量移动按通知 ID 执行', (tester) async {
      tallView(tester);
      repository.missingIds.add('n1');
      await mutate(tester, () => settings.createFolder('考试'));
      final folder = settings.value.folders.firstWhere((f) => f.name == '考试');
      await seed(tester, ['n0', 'n1', 'n2']);

      expect(find.text('n1'), findsOneWidget);
      expect(find.text('查看详情'), findsOneWidget);
      expect(find.text('取消收藏'), findsOneWidget);

      await tester.tap(find.text('批量整理与离线'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选本页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('操作（3）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移至 考试'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('确认'));
      await settle(tester);

      expect(settings.value.starredFolderMap['n1'], folder.id);
      expect(settings.value.starredFolderMap['n0'], folder.id);

      await tester.tap(find.text('取消收藏'));
      await settle(tester);
      expect(settings.value.starredIds, isNot(contains('n1')));
    });
  });
}
