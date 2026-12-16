import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/features/source_status.dart';

import 'sources_api_test.dart'
    show jsonResponse, sourceClient, sourceRow, sourceServices, statusResponse;

final quiet = {
  ...sourceRow,
  'sourceId': 'library',
  'name': '图书馆',
  'scope': '书刊借阅',
  'status': 'ok',
  'alerts': [],
  'failureCategory': null,
  'channel': 'wechat',
  'hasUpdates': false,
  'lastSuccessAt': '2026-12-14T04:00:00Z',
  'freshnessSeconds': 0,
};

void main() {
  late AppServices services;
  setUp(() async {
    services = await sourceServices(
      client: MockClient(
        (_) async => jsonResponse([
          {'name': '图书馆', 'group': '校级部门', 'noticeCount': 4, 'id': 'library'},
        ]),
      ),
    );
  });

  Future<void> settleRequest(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> showPage(
    WidgetTester tester,
    Future<http.Response> Function(http.Request) handler,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.light),
        home: SourceStatusScreen(
          services: services,
          api: sourceClient(services, handler),
        ),
      ),
    );
    await settleRequest(tester);
  }

  testWidgets('按计划周期汇总，显示北京时间、正文与海报分析，按内容、来源和渠道筛选', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 812));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var requests = 0;
    await showPage(tester, (request) async {
      requests++;
      expect(request.url.hasQuery, isFalse);
      return statusResponse([
        sourceRow,
        quiet,
        {
          ...sourceRow,
          'sourceId': 'other',
          'name': '其他部门',
          'scope': '综合服务',
          'status': 'unavailable',
          'available': false,
          'alerts': ['unavailable'],
          'expectedIntervalSeconds': null,
          'lastSuccessAt': null,
          'latestArticleDate': null,
        },
      ]);
    });
    expect(find.textContaining('官网 0/1 · 公众号 1/1'), findsOneWidget);
    expect(find.textContaining('更新可能延迟 · 采集超时 · 约每 10 分钟'), findsOneWidget);
    expect(find.textContaining('连续失败'), findsOneWidget);
    expect(find.text('最近成功：2026-12-14 00:30'), findsOneWidget);
    expect(find.text('最近文章：2026-12-10'), findsWidgets);
    expect(find.textContaining('75.0% · 分析覆盖率：50.0%'), findsWidgets);
    expect(find.textContaining('1 / 3 张已识别'), findsWidgets);
    expect(find.textContaining('timeout'), findsNothing);
    await tester.tap(find.text('维护信息').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('有效场次：2 · 独立场次：1'), findsOneWidget);
    for (final term in ['图书', ' 借阅 ', '公众号', 'LIBRARY']) {
      await tester.enterText(find.byType(TextField), term);
      await tester.pumpAndSettle();
      expect(find.text('图书馆'), findsOneWidget);
      expect(find.text('教务处'), findsNothing);
      expect(find.textContaining('暂无新发布'), findsOneWidget);
    }
    await tester.enterText(find.byType(TextField), '综合服务');
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无检查记录'), findsOneWidget);
    expect(find.text('最近文章：日期未知'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '未知学院');
    await tester.pumpAndSettle();
    expect(find.textContaining('没有匹配的来源'), findsOneWidget);
    await tester.tap(find.byTooltip('清空筛选'));
    await tester.pumpAndSettle();
    expect(find.text('教务处'), findsOneWidget);
    expect(requests, 1);
  });

  testWidgets('首次失败显示本机来源目录，重试保留筛选，刷新失败不清空旧结果', (tester) async {
    await tester.runAsync(services.repository.sources);
    var attempt = 0;
    await showPage(tester, (_) async {
      attempt++;
      if (attempt.isOdd) return http.Response('internal failure', 503);
      return statusResponse([
        quiet,
        attempt == 2
            ? sourceRow
            : {
                ...sourceRow,
                'status': 'ok',
                'alerts': [],
                'hasUpdates': true,
                'lastSuccessAt': '2026-12-14T04:00:00Z',
                'freshnessSeconds': 0,
              },
      ]);
    });
    await tester.runAsync(() => services.repository.cachedSources());
    await tester.pumpAndSettle();
    expect(find.textContaining('本地来源目录'), findsOneWidget);
    expect(find.text('图书馆'), findsOneWidget);
    expect(find.textContaining('internal failure'), findsNothing);
    await tester.enterText(find.byType(TextField), '教务');
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await settleRequest(tester);
    expect(find.text('教务处'), findsOneWidget);
    expect(find.text('图书馆'), findsNothing);
    await tester.tap(find.byTooltip('刷新状态'));
    await settleRequest(tester);
    expect(find.textContaining('仍展示上次'), findsOneWidget);
    expect(find.text('最近文章：2026-12-10'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await settleRequest(tester);
    expect(find.textContaining('检查成功 · 约每'), findsOneWidget);
    expect(find.textContaining('更新可能延迟'), findsNothing);
    expect(find.text('最近成功：2026-12-14 12:00'), findsOneWidget);
  });
}
