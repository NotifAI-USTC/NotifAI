import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/campus_feed_api.dart';
import 'package:notifai_mobile/data/discovery_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const hit = {
  'id': 'n',
  'title': '开放报名',
  'source': '教务处',
  'sourceId': 'jwc',
  'publishDate': null,
  'deadline': '2026-03-01',
  'originUrl': 'https://example.org/untrusted',
  'targetAudience': '本科生',
  'categories': [],
  'contentType': null,
  'score': 3.2,
  'reasons': ['命中标题'],
  'matchField': 'title',
  'matchSnippet': '<b>报名</b>',
  'places': ['东区'],
};
http.Response response(Object data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

void main() {
  late LocalStore store;
  late AppServices services;
  late NoticeRepository repo;
  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    repo = NoticeRepository(
      store: store,
      baseUrl: 'https://api.example.org/prefix/api',
    );
    final settings = UserSettings(store);
    await settings.initialize();
    services = AppServices(
      store: store,
      repository: repo,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repo, settings),
    );
  });
  tearDown(() async {
    services.reminders.dispose();
    services.settings.dispose();
    repo.dispose();
    await store.close();
  });

  testWidgets('检索显示纯文本、截断和关联记录，不发送账号身份', (tester) async {
    final requests = <http.Request>[];
    final api = DiscoveryApi(
      repo,
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/search')) {
          return response({
            'query': '报名 & 课程',
            'items': [hit],
            'interpretation': ['关键词匹配'],
            'truncated': true,
          });
        }
        return response({
          'notice': hit,
          'history': [
            {...hit, 'id': 'old', 'title': '往年版本'},
          ],
          'timeline': [hit],
          'patterns': ['春季'],
          'differences': ['日期不同'],
          'truncated': false,
        });
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DiscoveryScreen(
          services: services,
          api: api,
          feedApi: CampusFeedApi(
            repo,
            client: MockClient((_) async => http.Response('', 503)),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多服务'));
    await tester.pumpAndSettle();
    expect(find.text('地点'), findsOneWidget);
    expect(find.text('办事服务'), findsOneWidget);
    await tester.tap(find.text('知识检索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '报名 & 课程');
    await tester.tap(find.byTooltip('提交检索'));
    Future<void> settleRequest() async {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }

    await settleRequest();
    expect(requests.single.url.path, '/prefix/api/discovery/search');
    expect(requests.single.url.queryParameters, {'q': '报名 & 课程'});
    expect(requests.single.headers.containsKey('authorization'), isFalse);
    expect(find.textContaining('<b>报名</b>'), findsOneWidget);
    expect(find.textContaining('只显示了部分结果'), findsOneWidget);
    expect(find.text('查看官网'), findsNothing);
    await tester.ensureVisible(find.text('查看关联'));
    await tester.tap(find.text('查看关联'));
    await settleRequest();
    expect(requests.last.url.path, '/prefix/api/discovery/related/n');
    expect(find.text('差异：日期不同'), findsOneWidget);
    expect(find.text('规律：春季'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('往年版本'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('往年版本'), findsOneWidget);
  });

  test('关联拒绝错误 ID 或服务错误，目录分组保留真实通知', () async {
    final api = DiscoveryApi(
      repo,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/related/bad')) {
          return response({'notice': hit});
        }
        if (request.url.path.endsWith('/services')) {
          return response({
            'items': [
              {
                'name': '教务处',
                'group': '部门',
                'keywords': ['选课'],
                'originUrl': 'https://www.ustc.edu.cn/',
                'notices': [hit],
              },
            ],
          });
        }
        return http.Response('', 503);
      }),
    );
    await expectLater(api.related('bad'), throwsA(isA<ApiException>()));
    await expectLater(
      api.search(DiscoveryMode.places, ''),
      throwsA(isA<ApiException>()),
    );
    final groups = (await api.search(DiscoveryMode.services, '选课')).groups;
    expect(groups.single.title, contains('选课'));
    expect(groups.single.hits.single.id, 'n');
    expect(groups.single.url, 'https://www.ustc.edu.cn/');
  });
}
