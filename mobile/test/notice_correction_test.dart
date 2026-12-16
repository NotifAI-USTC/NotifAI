import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/features/notice_correction.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _token = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _notice = 'notice-1';

Map<String, dynamic> _report({
  String id = 'report-1',
  String noticeId = _notice,
  int revision = 3,
  String type = 'deadline',
  String status = 'pending',
  String? description = '截止日期应为 3 月 1 日',
}) => {
  'id': id,
  'noticeId': noticeId,
  'revision': revision,
  'type': type,
  'status': status,
  'description': description,
  'createdAt': '2026-11-01T08:00:00Z',
  'updatedAt': '2026-11-01T08:00:00Z',
};

http.Response _json(
  Object? data, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(data),
  status,
  headers: {'content-type': 'application/json; charset=utf-8', ...headers},
);

class _SignedInAccount extends AccountController {
  _SignedInAccount({required super.api, required super.settings})
    : super(
        readSession: () async => null,
        writeSession: (_) async {},
        openBrowser: (_) async {},
      );

  @override
  AccountUser? get user =>
      const AccountUser(id: _id, username: 'tester', displayName: 'Tester');

  @override
  AccountStatus get status => AccountStatus.synced;
}

class FakeCorrections implements NoticeCorrectionApi {
  FakeCorrections({this.rows = const [], this.readError, this.submitError});

  List<CorrectionReport> rows;
  Object? readError, submitError;
  final reads = <String>[];
  final submitted = <Map<String, Object?>>[];

  @override
  Future<List<CorrectionReport>> reports(String noticeId) async {
    reads.add(noticeId);
    final error = readError;
    if (error != null) throw error;
    return rows;
  }

  @override
  Future<CorrectionReport> submit({
    required String noticeId,
    required int revision,
    required CorrectionType type,
    String? description,
  }) async {
    final error = submitError;
    if (error != null) throw error;
    submitted.add({
      'noticeId': noticeId,
      'revision': revision,
      'type': type,
      'description': description,
    });
    return CorrectionReport.fromJson(
      _report(
        id: 'report-${submitted.length}',
        type: type.name,
        description: description,
      ),
      noticeId: noticeId,
    );
  }
}

void main() {
  late LocalStore store;
  late UserSettings settings;
  late AccountApi accountApi;
  late AccountController account, signedIn;
  AccountSession? stored;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    stored = null;
    accountApi = AccountApi(
      baseUrl: 'https://api.notifai.test/api',
      webBaseUrl: 'https://notifai.test/app',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/auth/login') {
          return _json(
            {'id': _id, 'username': 'tester', 'displayName': 'Tester'},
            headers: {
              'set-cookie': 'notifai_session=$_token; HttpOnly; Secure',
            },
          );
        }
        if (path == '/api/me/settings') {
          return _json(
            {'schemaVersion': 1, 'revision': 0, 'settings': null},
            headers: {'etag': '"0"'},
          );
        }
        return _json({'detail': 'NOT_FOUND'}, status: 404);
      }),
    );
    account = AccountController(
      api: accountApi,
      settings: settings,
      readSession: () async => stored,
      writeSession: (value) async => stored = value,
      openBrowser: (_) async {},
    );
    signedIn = _SignedInAccount(api: accountApi, settings: settings);
  });

  tearDown(() async {
    signedIn.dispose();
    account.dispose();
    accountApi.dispose();
    settings.dispose();
    await store.close();
  });

  Future<void> pumpSection(
    WidgetTester tester,
    NoticeCorrectionApi? api, {
    int? revision = 3,
    bool asUser = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NoticeCorrectionSection(
            account: asUser ? signedIn : account,
            noticeId: _notice,
            revision: revision,
            api: api,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('HttpNoticeCorrectionApi', () {
    HttpNoticeCorrectionApi client(
      FutureOr<http.Response> Function(http.Request) handle, {
      String baseUrl = 'https://api.notifai.test/api',
      String webOrigin = 'https://notifai.test/app',
      String userId = _id,
      String token = _token,
    }) => HttpNoticeCorrectionApi(
      baseUrl: baseUrl,
      webOrigin: webOrigin,
      userId: userId,
      token: token,
      client: MockClient((request) async => handle(request)),
    );

    test('读取与提交使用会话绑定的请求头和严格校验', () async {
      final requests = <http.Request>[];
      final api = client((request) {
        requests.add(request);
        if (request.method == 'GET') return _json([_report()]);
        return _json(_report(type: 'summary', description: null));
      });

      final rows = await api.reports(_notice);
      expect(rows.single.type, CorrectionType.deadline);
      expect(rows.single.status, CorrectionStatus.pending);
      expect(requests.first.method, 'GET');
      expect(requests.first.url.path, '/api/me/alerts/corrections');
      expect(requests.first.url.queryParameters['noticeId'], _notice);
      expect(requests.first.headers['cookie'], 'notifai_session=$_token');
      expect(requests.first.headers['x-notifai-account'], _id);
      expect(requests.first.headers['origin'], isNull);

      final submitted = await api.submit(
        noticeId: _notice,
        revision: 3,
        type: CorrectionType.summary,
        description: null,
      );
      expect(submitted.type, CorrectionType.summary);
      final post = requests.last;
      expect(post.method, 'POST');
      expect(post.headers['origin'], 'https://notifai.test');
      expect(post.headers['content-type'], contains('application/json'));
      expect(jsonDecode(post.body), {
        'noticeId': _notice,
        'revision': 3,
        'type': 'summary',
        'description': null,
      });
    });

    test('非法响应不会成为纠错记录', () async {
      for (final bad in [
        {..._report(), 'private': true},
        _report(noticeId: 'other'),
        _report(revision: 0),
        _report(type: 'unknown'),
        _report(status: 'unknown'),
        _report(description: 'x' * 501),
        _report(id: '../escape'),
        {'id': 'report-1'},
      ]) {
        final malformed = client((_) => _json([bad]));
        await expectLater(
          malformed.reports(_notice),
          throwsA(isA<DataValidationException>()),
          reason: '$bad',
        );
      }

      final echoed = client((_) => _json(_report(type: 'category')));
      await expectLater(
        echoed.submit(
          noticeId: _notice,
          revision: 3,
          type: CorrectionType.summary,
        ),
        throwsA(isA<NoticeCorrectionException>()),
      );
    });

    test('错误码映射为可读提示，未知结果不泄漏原始响应', () async {
      for (final (code, status, message) in [
        ('ALREADY_REPORTED', 409, '此版本已有同类反馈，请重新读取审核状态。'),
        ('NOTICE_VERSION_NOT_FOUND', 404, '找不到此版本，请刷新通知。'),
        ('REPORT_LIMIT', 429, '提交过于频繁，请稍后再试。'),
        ('AUTH_REQUIRED', 401, '登录已过期，请重新登录。'),
      ]) {
        final api = client((_) => _json({'detail': code}, status: status));
        await expectLater(
          api.reports(_notice),
          throwsA(
            isA<NoticeCorrectionException>().having(
              (e) => e.code,
              'code',
              code,
            ),
          ),
        );
        expect(
          correctionErrorMessage(NoticeCorrectionException(code)),
          message,
        );
      }
      final unknown = client((_) => _json({'detail': 'boom'}, status: 500));
      await expectLater(
        unknown.reports(_notice),
        throwsA(isA<NoticeCorrectionException>()),
      );
      expect(
        correctionErrorMessage(const NoticeCorrectionException('UNKNOWN')),
        '无法确认操作结果，请检查网络后重试。',
      );
      expect(
        correctionErrorMessage(const DataValidationException('内部字段')),
        '无法确认操作结果，请检查网络后重试。',
      );
    });

    test('传输失败、非法凭据和非法地址不会发出请求', () async {
      final offline = client((_) => throw http.ClientException('offline'));
      await expectLater(
        offline.reports(_notice),
        throwsA(
          isA<NoticeCorrectionException>().having(
            (e) => e.code,
            'code',
            'NETWORK',
          ),
        ),
      );

      final badToken = client((_) => fail('无效凭据不得发出请求'), token: 'short');
      await expectLater(
        badToken.reports(_notice),
        throwsA(
          isA<NoticeCorrectionException>().having(
            (e) => e.code,
            'code',
            'AUTH_REQUIRED',
          ),
        ),
      );

      for (final base in [
        'http://api.notifai.test/api',
        'https://user:pass@api.notifai.test/api',
        'https://api.notifai.test/api?x=1',
        'not-a-url',
      ]) {
        expect(
          () => client((_) => fail('非法地址不得发出请求'), baseUrl: base),
          throwsA(
            isA<NoticeCorrectionException>().having(
              (e) => e.code,
              'code',
              'CONFIGURATION',
            ),
          ),
          reason: base,
        );
      }
    });
  });

  group('NoticeCorrectionSection', () {
    testWidgets('游客不显示纠错入口', (tester) async {
      await pumpSection(tester, FakeCorrections());
      expect(find.text('通知纠错'), findsNothing);
      expect(find.text('提交纠错'), findsNothing);
    });

    testWidgets('未配置会话客户端时不显示', (tester) async {
      await pumpSection(tester, null, asUser: true);
      expect(find.text('通知纠错'), findsNothing);
    });

    testWidgets('缺少版本号时提示刷新详情', (tester) async {
      final api = FakeCorrections();
      await pumpSection(tester, api, revision: null, asUser: true);
      await tester.tap(find.text('通知纠错'));
      await tester.pumpAndSettle();
      expect(find.text('当前缓存缺少版本号，请联网刷新详情后再试。'), findsOneWidget);
      expect(find.text('提交纠错'), findsNothing);
      expect(api.reads, isEmpty);
    });

    testWidgets('提交纠错并展示审核状态', (tester) async {
      final api = FakeCorrections(
        rows: [
          CorrectionReport.fromJson(
            _report(
              id: 'existing',
              type: 'source',
              status: 'resolved',
              description: null,
            ),
            noticeId: _notice,
          ),
        ],
      );
      await pumpSection(tester, api, asUser: true);
      expect(find.text('通知纠错'), findsOneWidget);
      expect(find.text('来源失效 · 已处理'), findsNothing);

      await tester.tap(find.text('通知纠错'));
      await tester.pumpAndSettle();
      expect(api.reads, [_notice]);
      expect(find.text('反馈对应第 3 版，由管理员审核。请勿填写个人敏感信息。'), findsOneWidget);
      expect(find.text('来源失效 · 已处理'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );

      await tester.tap(find.byType(DropdownButton<CorrectionType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('截止日期错误').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '  截止日期应为 3 月 1 日  ');
      await tester.pump();
      await tester.tap(find.text('提交纠错'));
      await tester.pumpAndSettle();

      expect(api.submitted, [
        {
          'noticeId': _notice,
          'revision': 3,
          'type': CorrectionType.deadline,
          'description': '截止日期应为 3 月 1 日',
        },
      ]);
      expect(find.text('已提交，可在此查看审核状态。'), findsOneWidget);
      expect(find.text('截止日期错误 · 待审核'), findsOneWidget);
      expect(find.text('来源失效 · 已处理'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
    });

    testWidgets('同类反馈已存在时不再重复提交', (tester) async {
      final api = FakeCorrections(
        rows: [CorrectionReport.fromJson(_report(), noticeId: _notice)],
      );
      await pumpSection(tester, api, asUser: true);
      await tester.tap(find.text('通知纠错'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButton<CorrectionType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('截止日期错误').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(api.submitted, isEmpty);
    });

    testWidgets('读取失败时只显示可读提示并可重新读取', (tester) async {
      final api = FakeCorrections(
        readError: const NoticeCorrectionException('ACCOUNT_CHANGED'),
      );
      await pumpSection(tester, api, asUser: true);
      await tester.tap(find.text('通知纠错'));
      await tester.pumpAndSettle();
      expect(find.text('账号已切换，请刷新页面。'), findsOneWidget);

      api.readError = null;
      api.rows = [
        CorrectionReport.fromJson(
          _report(type: 'duplicate', status: 'reviewing', description: null),
          noticeId: _notice,
        ),
      ];
      await tester.tap(find.text('重新读取'));
      await tester.pumpAndSettle();
      expect(find.text('账号已切换，请刷新页面。'), findsNothing);
      expect(find.text('重复通知 · 审核中'), findsOneWidget);
    });

    testWidgets('切换通知后清空表单与状态', (tester) async {
      final api = FakeCorrections();
      await pumpSection(tester, api, asUser: true);
      await tester.tap(find.text('通知纠错'));
      await tester.pumpAndSettle();
      expect(find.text('提交纠错'), findsOneWidget);

      await pumpSection(tester, api, revision: 4, asUser: true);
      expect(find.text('提交纠错'), findsNothing);
      expect(find.text('通知纠错'), findsOneWidget);
    });
  });
}
