import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/account.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/user_settings.dart';

class _MemoryStore implements LocalStore {
  final values = <String, Object?>{};

  @override
  Future<Object?> read(String key) async => values[key];

  @override
  Future<void> writeAll(Map<String, Object?> changes) async =>
      values.addAll(changes);

  @override
  Future<void> write(String key, Object? value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _id = 'aabbccddaabbccddaabbccddaabbccdd';
const _user = {'id': _id, 'username': 'student', 'displayName': '小明'};
const _current = {
  'current': true,
  'createdAt': '2026-10-10T10:25:30Z',
  'expiresAt': '2026-10-17T10:25:30Z',
};
const _snapshot = {'schemaVersion': 1, 'revision': 0, 'settings': null};

http.Response _json(Object data, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  late AppServices services;
  late AccountController account;
  late AccountSession? session;
  late http.Response Function(http.Request request) respond;
  late List<String> calls;
  late DateTime expires;

  Future<void> initialize() async {
    final store = _MemoryStore();
    final settings = UserSettings(store);
    await settings.initialize();
    await settings.togglePin('guest-notice');
    calls = [];
    session = (userId: _id, token: 't' * 43);
    expires = DateTime.now().toUtc().add(const Duration(minutes: 2));
    account = AccountController(
      settings: settings,
      api: AccountApi(
        baseUrl: defaultApiBase,
        webBaseUrl: defaultWebBase,
        client: MockClient((request) async {
          if (request.url.path == '/api/auth/session') return _json(_user);
          if (request.url.path == '/api/me/settings' &&
              request.method == 'GET') {
            return http.Response(
              jsonEncode(_snapshot),
              200,
              headers: {'etag': '"0"'},
            );
          }
          calls.add(request.url.path);
          return respond(request);
        }),
      ),
      readSession: () async => session,
      writeSession: (value) async => session = value,
      openBrowser: (_) async {},
    );
    await account.restore();
    final repository = NoticeRepository(store: store, baseUrl: defaultApiBase);
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repository, settings),
      account: account,
    );
  }

  setUp(() {
    respond = (request) => switch (request.url.path) {
      '/api/me/delete-challenge' => _json({
        'challenge': 'c' * 43,
        'expiresAt': expires.toIso8601String(),
      }),
      '/api/me/delete' => http.Response('', 204),
      _ => throw StateError('Unexpected request'),
    };
  });

  tearDown(() {
    account.dispose();
    services.reminders.dispose();
    services.settings.dispose();
    services.repository.dispose();
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    Future<bool> Function(Uint8List)? save,
    bool largeText = false,
  }) async {
    await initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(largeText ? Brightness.dark : Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(largeText ? 2 : 1),
            disableAnimations: largeText,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                AccountPanel(account: account),
                AccountPrivacySection(services: services, onExport: save),
              ],
            ),
          ),
        ),
      ),
    );
    await tap(tester, '隐私与账号数据');
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'DELETE');
    await tester.pump();
    await tap(tester, '确认删除本人账号');
  }

  testWidgets('当前与其他会话显示登录和到期时间，注销需确认并重新读取会话', (tester) async {
    var revoked = false;
    respond = (request) {
      if (request.url.path.endsWith('revoke-others')) {
        revoked = true;
        return _json({'revoked': 1});
      }
      return _json({
        'items': [
          _current,
          if (!revoked) {..._current, 'current': false},
        ],
      });
    };
    await open(tester);
    await tap(tester, '查看登录会话');
    expect(find.text('当前会话'), findsOneWidget);
    expect(find.text('其他会话'), findsOneWidget);
    expect(find.textContaining('登录：2026-10-'), findsNWidgets(2));
    expect(find.textContaining('到期：2026-10-'), findsNWidgets(2));
    await tap(tester, '注销其他会话');
    await tap(tester, '取消');
    expect(revoked, isFalse);
    await tap(tester, '注销其他会话');
    await tap(tester, '确认注销其他会话');
    expect(find.text('当前会话'), findsOneWidget);
    expect(find.text('其他会话'), findsNothing);
    expect(find.text('已注销 1 个其他会话。'), findsOneWidget);
    expect(calls, [
      '/api/me/sessions',
      '/api/me/sessions/revoke-others',
      '/api/me/sessions',
    ]);
    expect(session?.userId, _id);
  });

  testWidgets('导出完整 JSON，取消和保存失败不报成功，响应归属错误不交给系统', (tester) async {
    final data = {
      'user': {..._user, 'ssoLinked': false},
      'exportedAt': '2026-10-11T00:01:00Z',
      'cloud': _snapshot,
      'campusPreferences': {'revision': 0, 'preferences': null},
      'recommendationsEnabled': false,
      'alertsEnabled': false,
      'alertPreferences': null,
      'feedback': [],
      'calendarFeeds': [],
      'corrections': [],
      'sessions': [_current],
    };
    respond = (_) => _json(data);
    final saved = <Object?>[];
    await open(
      tester,
      save: (bytes) async {
        saved.add(jsonDecode(utf8.decode(bytes)));
        if (saved.length == 3) throw StateError('storage secret');
        return saved.length == 1;
      },
    );
    await tap(tester, '导出账号数据');
    expect(saved.single, data);
    expect(find.text('账号数据已保存。'), findsOneWidget);
    await tap(tester, '导出账号数据');
    expect(find.text('已取消导出。'), findsOneWidget);
    await tap(tester, '导出账号数据');
    expect(find.textContaining('文件保存失败'), findsOneWidget);
    expect(find.textContaining('storage secret'), findsNothing);
    respond = (_) => _json({
      ...data,
      'user': {..._user, 'ssoLinked': false, 'id': 'f' * 32},
    });
    await tap(tester, '导出账号数据');
    expect(find.textContaining('导出失败'), findsOneWidget);
    expect(saved.length, 3);
  });

  testWidgets('仅精确输入 DELETE 才能删除，成功后恢复游客数据并隐藏隐私操作', (tester) async {
    await open(tester);
    await tap(tester, '删除本人账号');
    expect(
      find.textContaining(
        '小明。请在 ${expires.toLocal().toString().split('.').first} 前确认',
      ),
      findsOneWidget,
    );
    final button = find.widgetWithText(TextButton, '确认删除本人账号');
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'delete');
    await tester.pump();
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    await confirm(tester);
    expect(calls, ['/api/me/delete-challenge', '/api/me/delete']);
    expect(session, isNull);
    expect(services.settings.value.pinnedIds, ['guest-notice']);
    expect(find.text('游客模式'), findsOneWidget);
    expect(find.textContaining('账号已删除'), findsOneWidget);
    expect(find.text('隐私与账号数据'), findsNothing);
  });

  testWidgets('需重新登录或确认失效时可重新申请，不泄露后端错误', (tester) async {
    final success = respond;
    respond = (_) => _json({'detail': 'REAUTH_REQUIRED'}, 403);
    await open(tester);
    await tap(tester, '删除本人账号');
    expect(find.textContaining('请退出后重新登录'), findsOneWidget);
    expect(find.textContaining('REAUTH_REQUIRED'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    respond = (request) => request.url.path.endsWith('/delete')
        ? _json({'detail': 'DELETE_CONFIRMATION_REQUIRED'}, 409)
        : success(request);
    await tap(tester, '删除本人账号');
    await confirm(tester);
    expect(find.text('确认已失效，请重新申请删除。'), findsOneWidget);
    expect(find.textContaining('DELETE_CONFIRMATION_REQUIRED'), findsNothing);
    expect(account.user?.id, _id);
    await tap(tester, '删除本人账号');
    await tap(tester, '取消');
    expect(calls.where((path) => path.endsWith('/delete')).length, 1);
  });

  testWidgets('小屏大字可取消，确认到期后不能提交', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 530));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await open(tester, largeText: true);
    await tap(tester, '删除本人账号');
    await tester.pump(const Duration(minutes: 3));
    expect(find.text('确认已失效，请重新申请删除。'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '确认删除本人账号'))
          .onPressed,
      isNull,
    );
    await tap(tester, '取消');
    expect(calls, ['/api/me/delete-challenge']);
  });

  testWidgets('注销后刷新失败时仍显示注销数量，不保留过期列表', (tester) async {
    respond = (request) {
      if (request.url.path.endsWith('/revoke-others')) {
        return _json({'revoked': 2});
      }
      if (calls.length > 1) throw http.ClientException('unavailable');
      return _json({
        'items': [
          _current,
          {..._current, 'current': false},
        ],
      });
    };
    await open(tester);
    await tap(tester, '查看登录会话');
    await tap(tester, '注销其他会话');
    await tap(tester, '确认注销其他会话');
    expect(find.text('已注销 2 个其他会话。会话列表刷新失败，请重试。'), findsOneWidget);
    expect(find.text('其他会话'), findsNothing);
    expect(account.user?.id, _id);
  });

  testWidgets('会话失效后不再展示上一账号的会话或导出按钮', (tester) async {
    respond = (_) => _json({
      'items': [_current],
    });
    await open(tester);
    await tap(tester, '查看登录会话');
    expect(find.text('当前会话'), findsOneWidget);
    respond = (_) => _json({'detail': 'AUTH_REQUIRED'}, 401);
    await tap(tester, '查看登录会话');
    expect(find.text('当前会话'), findsNothing);
    expect(find.text('导出账号数据'), findsNothing);
    expect(find.text('游客模式'), findsOneWidget);
    expect(find.textContaining('登录已失效'), findsOneWidget);
    expect(session, isNull);
  });

  testWidgets('已有未同步修改时禁止申请删除', (tester) async {
    await open(tester);
    await services.settings.togglePin('pending');
    await tester.pump();
    expect(find.text('请先完成云端同步，再申请删除。'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '删除本人账号'))
          .onPressed,
      isNull,
    );
    expect(calls, isEmpty);
    await services.settings.togglePin('pending');
  });
}
