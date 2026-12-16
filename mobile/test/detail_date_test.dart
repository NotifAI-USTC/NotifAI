import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/detail.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class FakeDetailRepository extends NoticeRepository {
  FakeDetailRepository({required super.store})
    : super(
        baseUrl: 'https://example.org/api',
        // Session, related and issue sections borrow this client.
        client: MockClient((_) async => http.Response('{}', 404)),
      );

  static final notice = Notice(
    id: 'null-date',
    title: '空发布日期通知',
    source: '计算机科学与技术学院',
    categories: const [],
    contentType: 'notice',
    publishDate: null,
    originUrl: '',
    cleanContent: '正文内容',
    lastCrawl: '2026-11-07T16:30:00Z',
  );
  CachedValue<Notice>? detailCache = CachedValue(notice, DateTime.now());
  CachedValue<Notice>? summaryCache;
  Future<Notice> Function(String id)? fetch;

  @override
  Future<CachedValue<Notice>?> cachedDetail(String id) async => detailCache;

  @override
  Future<CachedValue<Notice>?> cachedSummary(String id) async => summaryCache;

  @override
  Future<CachedValue<Notice>?> cachedFeedSummary(String id) async => null;

  @override
  Future<Notice> detail(String id) async {
    final load = fetch;
    if (load != null) return load(id);
    return notice;
  }
}

class NoopSettings extends UserSettings {
  NoopSettings(super.store);
  final reads = <String>[];

  @override
  Future<void> markRead(String id) async {
    reads.add(id);
  }
}

void main() {
  late LocalStore store;
  late NoopSettings settings;
  late FakeDetailRepository repository;
  late AppServices services;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = NoopSettings(store);
    await settings.initialize();
    repository = FakeDetailRepository(store: store);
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

  testWidgets('等待分析不把未知字段写成未提及', (tester) async {
    final notice = Notice.fromJson({
      ...FakeDetailRepository.notice.toJson(),
      'analysisStatus': 'pending',
      'aiSummary': '陈旧摘要',
    });
    repository.fetch = (_) async => notice;
    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(services: services, id: notice.id),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('等待分析'), findsOneWidget);
    expect(find.textContaining('未提及'), findsNothing);
    expect(find.text('陈旧摘要'), findsNothing);
  });

  testWidgets('多截止事项可核对证据并按单项创建待办', (tester) async {
    await tester.binding.setSurfaceSize(const Size(480, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final notice = Notice.fromJson({
      ...FakeDetailRepository.notice.toJson(),
      'analysisStatus': 'needs_review',
      'cleanContent': '请先登记，随后提交材料。',
      'analysisDetails': {
        'deadlines': [
          {'label': '登记', 'date': '2026-03-01', 'evidence': '请先登记'},
          {
            'label': '提交',
            'date': '2026-03-02',
            'time': '11:00',
            'evidence': '提交材料',
          },
        ],
        'materials': ['申请表'],
        'location': '教务处',
        'actions': ['登记报名'],
      },
    });
    repository.fetch = (_) async => notice;
    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(services: services, id: notice.id),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('截止事项'), findsNWidgets(2));
    expect(find.text('分析结果待核实'), findsOneWidget);
    expect(find.textContaining('23:59'), findsNothing);
    expect(find.textContaining('11:00'), findsOneWidget);
    expect(find.text('申请表'), findsOneWidget);
    await tester.tap(find.text('查看原文：请先登记'));
    await tester.pumpAndSettle();
    expect(find.text('原文摘录'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    // Opening and saving the editor both wait for SQLite on another isolate.
    Future<void> settleTask(String label) async {
      for (var i = 0; i < 10 && find.text(label).evaluate().isEmpty; i++) {
        await tester.pump();
        await tester.runAsync(() => store.read('tasks.v2:guest'));
      }
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }

    await tester.tap(find.text('添加此项待办').last);
    await settleTask('保存待办');
    expect(find.text('2026-03-02 11:00'), findsOneWidget);
    expect(find.text('提交 · ${notice.title}'), findsOneWidget);
    expect(find.text('申请表'), findsOneWidget);
    await tester.tap(find.text('保存待办'));
    await settleTask('待办已保存在本机');
    final saved = await tester.runAsync(() => store.read('tasks.v2:guest'));
    expect((saved as List).single, containsPair('personalTime', '11:00'));
    expect(saved.single, containsPair('personalDate', '2026-03-02'));
    expect(saved.single, containsPair('title', '提交 · ${notice.title}'));
  });

  testWidgets('轻量截止投影可选第二阶段创建待办和设置提醒', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final day = dateOnly(DateTime.now().add(const Duration(days: 6)));
    final n = Notice.fromJson({
      ...FakeDetailRepository.notice.toJson(),
      'deadlineOccurrences': [
        for (final label in ['登记', '提交材料'])
          {
            'occurrenceId': (label == '登记' ? 'a' : 'b') * 32,
            'label': label,
            'date': day,
            'time': label == '登记' ? null : '15:30',
            'audience': '研究生',
          },
      ],
    });
    repository.fetch = (_) async => n;
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: const TextScaler.linear(1.5),
          ),
          child: child!,
        ),
        home: DetailScreen(services: services, id: n.id),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> choose(String action) async {
      await tester.ensureVisible(find.text(action));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(find.text('选择截止事项'), findsOneWidget);
      await tester.ensureVisible(find.text('提交材料'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('提交材料'));
      await tester.pumpAndSettle();
    }

    Future<void> settleTask(String label) async {
      for (var i = 0; i < 10 && find.text(label).evaluate().isEmpty; i++) {
        await tester.pump();
        await tester.runAsync(() => store.read('tasks.v2:guest'));
      }
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }

    await choose('转为个人待办');
    await settleTask('保存待办');
    expect(find.text('$day 15:30'), findsOneWidget);
    expect(find.text('提交材料 · 研究生 · ${n.title}'), findsOneWidget);
    await tester.tap(find.text('保存待办'));
    await settleTask('待办已保存在本机');
    final saved = await tester.runAsync(() => store.read('tasks.v2:guest'));
    expect((saved as List).single, containsPair('occurrenceId', 'b' * 32));
    expect(saved.single, containsPair('personalTime', '15:30'));
    expect(saved.single, containsPair('personalDate', day));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(820, 375));
    await tester.pumpAndSettle();
    await choose('提醒我');
    expect(find.byType(DatePickerDialog), findsOneWidget);
  });
  testWidgets('空发布日期详情显示未知且隐藏空官网入口', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(services: services, id: 'null-date'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('空发布日期通知'), findsOneWidget);
    expect(find.textContaining('未知'), findsWidgets);
    expect(find.text('null'), findsNothing);
    expect(find.text('查看官网'), findsNothing);
    final local = DateTime.parse('2026-11-07T16:30:00Z')
        .toLocal()
        .toString()
        .substring(0, 16);
    expect(find.text('最近获取：$local'), findsOneWidget);
  });

  testWidgets('详情滚动后底部操作保持可见且可打开分享', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: DetailScreen(services: services, id: 'null-date'),
      ),
    );
    await tester.pumpAndSettle();
    final share = find.byTooltip('分享通知');
    expect(share, findsOneWidget);
    final initial = tester.getCenter(share);
    expect(initial.dy, greaterThan(460));
    expect(tester.getSize(share).shortestSide, greaterThanOrEqualTo(48));
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    await tester.drag(find.byType(ListView), const Offset(0, -310));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(tester.getCenter(share), initial);
    expect(find.byTooltip('置顶通知').hitTestable(), findsOneWidget);
    expect(find.byTooltip('收藏通知').hitTestable(), findsOneWidget);
    await tester.tap(share.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('复制链接'), findsOneWidget);
  });

  testWidgets('打开时立即显示摘要，离线后提示正文未缓存且可重试', (tester) async {
    final preview = Notice.fromJson({
      ...FakeDetailRepository.notice.toJson(),
      'title': '列表上的通知标题',
      'aiSummary': '可离线查看的摘要',
      'cleanContent': '',
    });
    final pending = Completer<Notice>();
    var attempts = 0;
    repository.detailCache = null;
    repository.fetch = (_) {
      return ++attempts == 1
          ? pending.future
          : Future.value(FakeDetailRepository.notice);
    };

    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(
          services: services,
          id: preview.id,
          preview: preview,
        ),
      ),
    );
    expect(find.text(preview.title), findsOneWidget);
    expect(find.textContaining('正在加载正文'), findsOneWidget);

    pending.completeError(const ApiException('离线'));
    await tester.pumpAndSettle();
    expect(find.text(preview.title), findsOneWidget);
    expect(find.text(preview.aiSummary), findsOneWidget);
    expect(find.textContaining('正文尚未缓存'), findsOneWidget);
    expect(find.text('暂无原文'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text(FakeDetailRepository.notice.title), findsOneWidget);
    expect(find.textContaining('正文尚未缓存'), findsNothing);
    expect(settings.reads.toSet(), {preview.id});
  });

  testWidgets('仅有 ID 时显示对应缓存摘要，不读取其他通知', (tester) async {
    final summary = Notice.fromJson({
      ...FakeDetailRepository.notice.toJson(),
      'id': 'correct',
      'title': '正确的离线摘要',
      'cleanContent': '',
    });
    repository.summaryCache = CachedValue(summary, DateTime.now());
    repository.fetch = (_) async => FakeDetailRepository.notice;

    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(
          services: services,
          id: summary.id,
          preview: FakeDetailRepository.notice,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(summary.title), findsOneWidget);
    expect(find.text(FakeDetailRepository.notice.title), findsNothing);
    expect(find.textContaining('正文尚未缓存，加载失败。'), findsOneWidget);
    expect(settings.reads, [summary.id]);
  });

  testWidgets('新摘要提供最新标题和截止日期，仍使用离线完整正文', (tester) async {
    final full = FakeDetailRepository.notice;
    repository.detailCache = CachedValue(full, DateTime.utc(2026, 11, 8));
    repository.summaryCache = CachedValue(
      Notice.fromJson({
        ...full.toJson(),
        'title': '新标题',
        'cleanContent': '',
        'deadline': '2026-11-30',
        'lastCrawl': '2026-11-09T00:00:00Z',
      }),
      DateTime.utc(2026, 11, 9),
    );
    repository.fetch = (_) async => throw const ApiException('离线');
    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(services: services, id: full.id),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新标题'), findsOneWidget);
    expect(find.text('提醒我'), findsOneWidget);
    expect(find.textContaining('正文尚未缓存'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.textContaining('正文内容', findRichText: true), findsWidgets);
  });

  testWidgets('较旧的完整缓存仍优先于列表摘要', (tester) async {
    final full = FakeDetailRepository.notice;
    repository.detailCache = CachedValue(full, DateTime.utc(2000));
    repository.fetch = (_) async => throw const ApiException('离线');
    final preview = Notice.fromJson({
      ...full.toJson(),
      'title': '列表上的新摘要',
      'cleanContent': '',
    });

    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(services: services, id: full.id, preview: preview),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(full.title), findsOneWidget);
    expect(find.text(preview.title), findsNothing);
    expect(find.textContaining('较旧的详情缓存'), findsOneWidget);
    expect(find.textContaining('正文尚未缓存'), findsNothing);
  });
}
