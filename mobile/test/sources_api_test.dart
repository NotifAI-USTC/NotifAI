import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/sources_api.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const sourceRow = <String, Object?>{
  'sourceId': 'teach',
  'name': '教务处',
  'group': '校级部门',
  'channel': 'website',
  'available': true,
  'status': 'timeout',
  'alerts': ['stale', 'consecutive_failures'],
  'scope': '本科教学',
  'homepage': 'https://www.teach.ustc.edu.cn/',
  'expectedIntervalSeconds': 600,
  'latestArticleDate': '2026-12-10',
  'hasUpdates': null,
  'failureCategory': '采集超时',
  'lastAttemptAt': '2026-12-14T04:00:00Z',
  'lastSuccessAt': '2026-12-13T16:30:00Z',
  'freshnessSeconds': 41400,
  'validCount': 0,
  'discardedCount': 0,
  'retryPending': 3,
  'consecutiveFailures': 2,
  'durationSeconds': 30.5,
  'exitCode': 1,
  'noticeCount': 4,
  'analyzedCount': 2,
  'analysisCoverage': 0.5,
  'bodyCoverage': 0.75,
  'postersChecked': 3,
  'postersRecognized': 1,
  'validSessions': 2,
  'independentSessions': 1,
  'addedSessions': null,
};

http.Response jsonResponse(Object body, [int code = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

http.Response statusResponse(List<Object?> items) =>
    jsonResponse({'generatedAt': '2026-12-14T04:00:00Z', 'items': items});

Future<AppServices> sourceServices({http.Client? client}) async {
  sqfliteFfiInit();
  final store = await LocalStore.open(
    path: inMemoryDatabasePath,
    factory: databaseFactoryFfi,
  );
  final repository = NoticeRepository(
    store: store,
    baseUrl: 'https://example.org/prefix/api',
    client: client,
  );
  final settings = UserSettings(store);
  await settings.initialize();
  final services = AppServices(
    store: store,
    repository: repository,
    settings: settings,
    actions: PlatformActions(webBaseUrl: defaultWebBase),
    reminders: ReminderService(store, repository, settings),
  );
  addTearDown(() async {
    services.reminders.dispose();
    settings.dispose();
    repository.dispose();
    client?.close();
    await store.close();
  });
  return services;
}

SourcesApi sourceClient(
  AppServices services,
  Future<http.Response> Function(http.Request) handler,
) {
  final client = MockClient(handler);
  addTearDown(client.close);
  return SourcesApi(services.repository, client: client);
}

void main() {
  late AppServices services;
  setUp(() async => services = await sourceServices());
  final invalid = throwsA(isA<DataValidationException>());

  test('单一来源按完整标识查询，供稿无周期，不展示未受信任的官网或未知状态码', () async {
    const id = 'partner:official:ustc:club';
    final api = sourceClient(services, (request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/prefix/api/sources/status');
      expect(request.url.queryParameters, {'sourceId': id});
      expect(request.headers.containsKey('X-NotifAI-Account'), isFalse);
      return statusResponse([
        {
          ...sourceRow,
          'sourceId': id,
          'channel': 'wechat',
          'addedSessions': 1,
          'expectedIntervalSeconds': null,
          'homepage': 'https://evil.example.org/',
          'status': 'unexpected',
          'alerts': ['unknown'],
          'failureCategory': 'io_error',
        },
      ]);
    });
    final item = (await api.status(sourceId: id)).items.single;
    expect(item.channel, '公众号');
    expect(item.interval, '按供稿更新');
    expect(item.homepage, isNull);
    expect(item.status, '采集失败');
    expect(item.alerts, ['待核对']);
    expect(item.failureCategory, '待核对');
    expect(item.addedSessions, 1);
  });

  test('拒绝重复、错配、缺失、错误类型、非法时间与不一致计数', () async {
    var response = statusResponse([sourceRow]);
    final api = sourceClient(services, (_) async => response);
    await expectLater(api.status(sourceId: 'another'), invalid);
    await expectLater(api.status(sourceId: 'partner:bad'), invalid);
    for (final bad in [
      http.Response('not json', 200),
      jsonResponse({'generatedAt': '2026-02-29T00:00Z', 'items': []}),
      statusResponse([sourceRow, sourceRow]),
      statusResponse([
        {...sourceRow}..remove('lastSuccessAt'),
      ]),
      for (final entry in <String, Object?>{
        'channel': 'other',
        'name': ' ',
        'sourceId': '../teach',
        'available': 1,
        'alerts': ['ok', 2],
        'durationSeconds': -1,
        'expectedIntervalSeconds': 0,
        'hasUpdates': 'false',
        'latestArticleDate': '2026-02-29',
        'lastAttemptAt': '2026-12-14T04:66:00Z',
        'lastSuccessAt': false,
        'postersRecognized': 4,
        'independentSessions': 3,
        'analyzedCount': 5,
        'validSessions': null,
        'noticeCount': 1.2,
        'bodyCoverage': 1.2,
        'analysisCoverage': -1,
        'retryPending': -1,
        'discardedCount': false,
      }.entries)
        statusResponse([
          {...sourceRow, entry.key: entry.value},
        ]),
    ]) {
      response = bad;
      await expectLater(api.status(), invalid, reason: bad.body);
    }
  });

  test('公开原文排除凭据、查询、片段、伪域名、私密地址与非法编码', () {
    for (final link in [
      'https://math.ustc.edu.cn/article/1',
      'https://mp.weixin.qq.com/s/99_article_link',
    ]) {
      expect(SourceIssue.linkError(link), isNull);
    }
    for (final bad in [
      '',
      'http://www.ustc.edu.cn/news',
      'https://ustc.edu.cn/',
      'https://ustc.edu.cn.evil.org/info',
      'https://u@ustc.edu.cn/1',
      'https://ustc.edu.cn/news?a=b',
      'https://ustc.edu.cn/news#test',
      'https://ustc.edu.cn/%3fsecret',
      'https://ustc.edu.cn/%00test',
      'https://ustc.edu.cn/%ff',
      'https://ustc.edu.cn/%GH',
      'https://ustc.edu.cn/calendar-feeds%2fprivate/token',
      'https://mp.weixin.qq.com/s/short',
      'https://mp.weixin.qq.com/s/99_article_link?x=2',
    ]) {
      expect(() => SourceIssue.link(bad), invalid, reason: bad);
    }
    expect(
      () => SourceIssue.correction(
        noticeId: 'notice',
        revision: 0,
        kind: IssueKind.invalid,
      ),
      invalid,
    );
    expect(
      () => SourceIssue.correction(
        noticeId: 'notice',
        kind: IssueKind.duplicate,
        note: 'www.ustc.edu.cn',
      ),
      invalid,
    );
  });

  test('回执必须处于待核对状态，撤回必须返回相同编号且状态正确', () async {
    final id = 'a' * 32;
    final issue = SourceIssue.correction(
      noticeId: 'n',
      kind: IssueKind.incorrect,
    );
    var response = jsonResponse({'state': 'pending', 'id': 'short'}, 201);
    final api = sourceClient(services, (_) async => response);
    await expectLater(api.submitIssue(issue), invalid);
    response = jsonResponse({'state': 'removed', 'id': id}, 201);
    await expectLater(api.submitIssue(issue), invalid);
    response = jsonResponse({'state': 'pending', 'id': id}, 201);
    final receipt = await api.submitIssue(issue);
    response = jsonResponse({'state': 'withdrawn', 'id': 'b' * 32});
    await expectLater(api.withdrawIssue(receipt), invalid);
    response = jsonResponse({'state': 'pending', 'id': id});
    await expectLater(api.withdrawIssue(receipt), invalid);
  });
}
