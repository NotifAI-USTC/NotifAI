import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/features/report_issue.dart';

import 'sources_api_test.dart' show jsonResponse, sourceClient, sourceServices;

void main() {
  late AppServices services;
  final requests = <http.Request>[];
  final id = 'a' * 32;
  setUp(() async {
    services = await sourceServices();
    requests.clear();
  });

  Future<void> showForm(
    WidgetTester tester, {
    bool link = false,
    Set<int> failAt = const {},
  }) async {
    final api = sourceClient(services, (request) async {
      requests.add(request);
      if (failAt.contains(requests.length)) {
        return http.Response('internal details', 503);
      }
      if (request.url.path.endsWith('/withdraw')) {
        return jsonResponse({'id': id, 'state': 'withdrawn'});
      }
      return jsonResponse({'id': id, 'state': 'pending'}, 201);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReportIssueForm(
              services: services,
              api: api,
              noticeId: link ? null : 'notice-1',
              revision: link ? null : 4,
            ),
          ),
        ),
      ),
    );
    if (link) {
      await tester.tap(find.text('提交公开活动链接'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.tap(find.text(text));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  testWidgets('提交纠错重试复用凭证，撤回失败保留回执，成功后移除', (tester) async {
    await showForm(tester, failAt: {1, 3});
    await tap(tester, '重复收录');
    await tester.enterText(find.byType(TextField), ' 两条通知内容相同 ');
    await tap(tester, '提交纠错');
    expect(find.textContaining('反馈暂不可用'), findsOneWidget);
    expect(find.textContaining('internal details'), findsNothing);
    await tap(tester, '提交纠错');
    expect(find.textContaining('等待人工核对'), findsOneWidget);
    expect(find.text('回执 aaaaaaaa'), findsOneWidget);
    final body = jsonDecode(requests.first.body) as Map<String, dynamic>;
    expect(body, {
      'kind': 'duplicate',
      'noticeId': 'notice-1',
      'version': 4,
      'note': '两条通知内容相同',
      'token': matches(RegExp(r'^[a-f0-9]{64}$')),
    });
    expect(requests[0].body, requests[1].body);
    expect(find.textContaining(body['token'] as String), findsNothing);
    await tap(tester, '撤回提交');
    expect(find.text('回执 aaaaaaaa'), findsOneWidget);
    await tap(tester, '撤回提交');
    expect(find.textContaining('已撤回'), findsOneWidget);
    expect(find.text('撤回提交'), findsNothing);
    expect(requests.first.url.path, '/prefix/api/sources/issues');
    expect(requests.last.url.path, '/prefix/api/sources/issues/withdraw');
    expect(jsonDecode(requests.last.body), {'token': body['token']});
    for (final request in requests) {
      expect(request.method, 'POST');
      expect(request.url.hasQuery, isFalse);
      expect(request.headers.containsKey('X-NotifAI-Account'), isFalse);
      expect(request.headers.containsKey('authorization'), isFalse);
    }
  });

  testWidgets('纠错拒绝链接与过长说明，修改后生成新凭证', (tester) async {
    await showForm(tester, failAt: {1});
    await tester.enterText(
      find.byType(TextField),
      '有误 https://www.ustc.edu.cn/article/1',
    );
    await tap(tester, '提交纠错');
    expect(find.text('说明中请勿填写链接。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '错' * 301);
    await tap(tester, '提交纠错');
    expect(find.textContaining('不能超过 300 字'), findsOneWidget);
    expect(requests, isEmpty);
    await tester.enterText(find.byType(TextField), '日期错误');
    await tap(tester, '提交纠错');
    await tap(tester, '原文失效');
    await tester.enterText(find.byType(TextField), '原文已被删除');
    await tap(tester, '提交纠错');
    final first = jsonDecode(requests.first.body);
    final last = jsonDecode(requests.last.body);
    expect(first['kind'], 'incorrect');
    expect(last['kind'], 'invalid');
    expect(first['token'], isNot(last['token']));
  });

  testWidgets('仅提交公开链接，不带通知、版本或说明，离开后不恢复回执', (tester) async {
    await showForm(tester, link: true);
    await tester.enterText(
      find.byType(TextField),
      'https://ustc.edu.cn/news?private=1',
    );
    await tap(tester, '提交链接');
    expect(find.textContaining('不要携带查询参数'), findsOneWidget);
    expect(requests, isEmpty);
    const url = 'https://mp.weixin.qq.com/s/99_article_link';
    await tester.enterText(find.byType(TextField), url);
    await tap(tester, '提交链接');
    expect(jsonDecode(requests.single.body), {
      'kind': 'link',
      'url': url,
      'token': matches(RegExp(r'^[a-f0-9]{64}$')),
    });
    expect(find.text('回执 aaaaaaaa'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await showForm(tester, link: true);
    expect(find.text('撤回提交'), findsNothing);
  });
}
