import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/discovery_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/related_notices.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _current = {
  'id': 'current',
  'title': '秋季课程报名',
  'source': '教务处',
  'publishDate': '2026-09-01',
  'deadline': '2026-09-05',
  'originUrl': 'https://jwc.ustc.edu.cn/current',
  'targetAudience': '本科生',
  'matchField': '',
  'matchSnippet': '',
  'places': <String>[],
  'reasons': <String>[],
};
final _update = {
  ..._current,
  'id': 'update',
  'title': '报名时间调整',
  'originUrl': 'https://example.org/untrusted',
  'publishDate': '2026-09-03',
  'deadline': '2026-09-08',
};
final _previous = {
  ..._current,
  'id': 'previous',
  'title': '上年度秋季课程报名',
  'originUrl': 'https://jwc.ustc.edu.cn/previous',
  'publishDate': '2025-08-30',
  'deadline': null,
  'matchField': 'targetAudience',
  'matchSnippet': '限在读本科生',
  'places': ['东区'],
  'reasons': ['标题相近'],
};

http.Response _related({
  Map<String, Object?> notice = _current,
  bool update = false,
  bool previous = false,
  bool truncated = false,
  List<String> differences = const [],
}) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'notice': notice,
      'timeline': [notice, if (update) _update],
      'history': [if (previous) _previous],
      'differences': differences,
      'patterns': ['近两年均在秋季报名'],
      'truncated': truncated,
    }),
  ),
  200,
);

class _Actions extends PlatformActions {
  _Actions() : super(webBaseUrl: defaultWebBase);
  final opened = <(String, bool)>[];

  @override
  Future<void> openUrl(String value, {bool trusted = false}) async {
    opened.add((value, trusted));
  }
}

void main() {
  late AppServices services;
  late _Actions actions;
  final opened = <String>[];

  setUp(() async {
    opened.clear();
    sqfliteFfiInit();
    final store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    final settings = UserSettings(store);
    await settings.initialize();
    final repository = NoticeRepository(
      store: store,
      baseUrl: 'https://example.org/api',
    );
    actions = _Actions();
    services = AppServices(
      store: store,
      settings: settings,
      repository: repository,
      actions: actions,
      reminders: ReminderService(store, repository, settings),
    );
  });

  tearDown(() async {
    services.reminders.dispose();
    services.settings.dispose();
    services.repository.dispose();
    await services.store.close();
  });

  Future<void> settleRequest(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> showSection(
    WidgetTester tester,
    Future<http.Response> Function(http.Request) respond, {
    String id = 'current',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RelatedNoticesSection(
              services: services,
              noticeId: id,
              onOpenNotice: opened.add,
              api: DiscoveryApi(
                services.repository,
                client: MockClient(respond),
              ),
            ),
          ),
        ),
      ),
    );
    await settleRequest(tester);
  }

  testWidgets('只有本条时隐藏整个区域，即使附带规律或截断标记', (tester) async {
    late String path;
    await showSection(tester, (request) async {
      path = request.url.path;
      return _related(truncated: true);
    });
    expect(path, '/api/discovery/related/current');
    expect(tester.getSize(find.byType(RelatedNoticesSection)).height, 0);
    expect(find.text('关联事件'), findsNothing);
    expect(find.textContaining('只显示部分关联通知'), findsNothing);
  });

  testWidgets('时间线保留官网原文，本条不可跳转，其他通知打开详情', (tester) async {
    await showSection(
      tester,
      (_) async => _related(update: true, truncated: true),
    );
    expect(find.text('关联事件'), findsOneWidget);
    expect(find.text('只显示部分关联通知。'), findsOneWidget);
    expect(find.text('年度时间对比'), findsNothing);
    await tester.tap(find.text('本条 · 秋季课程报名'));
    expect(opened, isEmpty);
    await tester.tap(find.text('报名时间调整'));
    expect(opened, ['update']);
    await tester.tap(find.text('官网原文'));
    expect(actions.opened, [('https://jwc.ustc.edu.cn/current', true)]);
  });

  testWidgets('小屏年度表并列本条与往年记录，显示规律、差异和可展开的匹配依据', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);
    await showSection(
      tester,
      (_) async =>
          _related(update: true, previous: true, differences: ['报名截止推迟三天']),
    );
    expect(find.text('年度时间对比'), findsOneWidget);
    expect(find.text('往年样本 1 条，按标题相似度匹配。'), findsOneWidget);
    for (final label in [
      '通知',
      '发布日期',
      '截止线索（需核对）',
      '本条',
      '2026-09-01',
      '2026-09-05',
      '上年度秋季课程报名',
      '2025-08-30',
      '未标注',
    ]) {
      expect(
        find.descendant(of: find.byType(Table), matching: find.text(label)),
        findsOneWidget,
      );
    }
    expect(find.text('近两年均在秋季报名'), findsOneWidget);
    expect(find.text('差异线索'), findsOneWidget);
    expect(find.text('报名截止推迟三天'), findsOneWidget);
    expect(find.text('标题相近'), findsNothing);
    final title = find.text('上年度秋季课程报名');
    await tester.ensureVisible(title);
    await tester.tap(title);
    expect(opened, ['previous']);
    final evidence = find.text('往年原文与匹配依据');
    await tester.ensureVisible(evidence);
    await tester.tap(evidence);
    await tester.pumpAndSettle();
    expect(find.text('适用对象：限在读本科生'), findsOneWidget);
    expect(find.text('提及：东区'), findsOneWidget);
    expect(find.text('标题相近'), findsOneWidget);
  });

  testWidgets('关联请求失败后重试，仅有差异线索也应显示', (tester) async {
    var failed = false;
    await showSection(tester, (_) async {
      if (!failed) {
        failed = true;
        return http.Response('private error', 503);
      }
      return _related(differences: ['今年不再限制专业']);
    });
    expect(find.text('暂时无法加载关联通知，请重试。'), findsOneWidget);
    expect(find.textContaining('503'), findsNothing);
    expect(find.textContaining('private error'), findsNothing);
    await tester.tap(find.text('重试关联查询'));
    await settleRequest(tester);
    expect(find.text('今年不再限制专业'), findsOneWidget);
    expect(find.text('没有找到其他相关发布。'), findsOneWidget);
    expect(find.text('重试关联查询'), findsNothing);
  });

  testWidgets('刷新时保留上次结果，失败后可重试并隐藏已不再关联的内容', (tester) async {
    final pending = Completer<http.Response>();
    var count = 0;
    await showSection(
      tester,
      (_) async => switch (++count) {
        1 => _related(update: true),
        2 => pending.future,
        _ => _related(),
      },
    );
    await tester.tap(find.text('刷新关联结果'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('报名时间调整'), findsOneWidget);
    pending.complete(http.Response('unavailable', 503));
    await settleRequest(tester);
    expect(find.text('刷新失败，仍展示上次结果。'), findsOneWidget);
    expect(find.text('报名时间调整'), findsOneWidget);
    await tester.tap(find.text('重试关联查询'));
    await settleRequest(tester);
    expect(find.text('关联事件'), findsNothing);
  });

  testWidgets('无效的截止线索不进入时间线或年度对比表', (tester) async {
    await showSection(
      tester,
      (_) async => _related(
        notice: {..._current, 'deadline': '2026-02-30'},
        previous: true,
      ),
    );
    expect(find.text('重试关联查询'), findsOneWidget);
    expect(find.textContaining('2026-02-30'), findsNothing);
    expect(find.byType(Table), findsNothing);
  });

  testWidgets('切换通知后忽略上条迟到的响应', (tester) async {
    final pending = Completer<http.Response>();
    await showSection(tester, (_) => pending.future);
    await showSection(
      tester,
      (_) async => _related(notice: _update, differences: ['报名延长']),
      id: 'update',
    );
    pending.complete(_related(update: true));
    await settleRequest(tester);
    expect(find.text('本条 · 报名时间调整'), findsOneWidget);
    expect(find.text('报名延长'), findsOneWidget);
    expect(find.text('本条 · 秋季课程报名'), findsNothing);
  });
}
