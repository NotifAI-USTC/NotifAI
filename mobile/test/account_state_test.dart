import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/cloud_merge.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const endpoint = 'session.v1:https://api.notifai.top/api|https://notifai.top';
const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const token = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const accountJson = {'id': id, 'username': 'tester', 'displayName': 'Tester'};

http.Response snapshot(int revision, UserPreferences? settings) =>
    http.Response(
      jsonEncode({
        'schemaVersion': 1,
        'revision': revision,
        'settings': settings == null ? null : projectCloudSettings(settings),
      }),
      200,
      headers: {
        'etag': '"$revision"',
        'content-type': 'application/json; charset=utf-8',
      },
    );

Future<void> waitFor(
  AccountController account,
  bool Function() condition,
) async {
  if (condition()) return;
  final observed = Completer<void>();
  void listener() {
    if (condition() && !observed.isCompleted) observed.complete();
  }

  account.addListener(listener);
  try {
    await observed.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => fail('最后观测到 ${account.status}：${account.notice}'),
    );
  } finally {
    account.removeListener(listener);
  }
}

void main() {
  late Directory directory;
  late LocalStore store;
  late UserSettings settings;
  late AccountController account;
  late AccountSession? session;
  late FutureOr<http.Response> Function(http.Request) handle;
  late String? browserUrl;

  Future<void> openController(String draftNamespace) async {
    store = await LocalStore.open(
      path: '${directory.path}/settings.sqlite',
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    account = AccountController(
      api: AccountApi(
        baseUrl: 'https://api.notifai.top/api',
        webBaseUrl: 'https://notifai.top',
        client: MockClient((request) async => handle(request)),
      ),
      settings: settings,
      readSession: () async => session,
      writeSession: (value) async => session = value,
      openBrowser: (url) async => browserUrl = url,
      draftStore: store,
      draftNamespace: draftNamespace,
    );
  }

  Future<void> closeController() async {
    account.dispose();
    settings.dispose();
    await store.close();
  }

  Future<void> restart({String draftNamespace = endpoint}) async {
    await closeController();
    await openController(draftNamespace);
  }

  setUp(() async {
    sqfliteFfiInit();
    directory = await Directory.systemTemp.createTemp('notifai-account-test');
    session = null;
    browserUrl = null;
    await openController(endpoint);
  });

  tearDown(() async {
    await closeController();
    await directory.delete(recursive: true);
  });

  test(
    'SSO hands a first-party session to secure storage without guest import',
    () async {
      final launch = 'a' * 43;
      await settings.toggleImportant('guest-important');
      handle = (request) {
        expect(
          request.headers['origin'],
          request.method == 'POST' ? 'https://notifai.top' : null,
        );
        return switch (request.url.path) {
          '/api/auth/sso/oidc/app' => http.Response(
            jsonEncode({
              'launch': launch,
              'proof': token,
              'startUrl': 'https://api.notifai.top/api/auth/sso/oidc/start',
            }),
            201,
          ),
          '/api/auth/sso/oidc/app/redeem' => http.Response(
            jsonEncode({...accountJson, 'username': null}),
            200,
            headers: {'set-cookie': 'notifai_session=$token; HttpOnly; Secure'},
          ),
          '/api/me/settings' => snapshot(0, null),
          _ => throw StateError('unexpected path ${request.url.path}'),
        };
      };
      final flow = await account.beginOidc();
      expect(
        flow.browserUrl.toString(),
        'https://api.notifai.top/api/auth/sso/oidc/start?app=$launch',
      );
      expect(flow.proof, token);
      expect(browserUrl, isNull);
      await account.openOidcInBrowser(flow.browserUrl);
      expect(browserUrl, flow.browserUrl.toString());
      expect(session, isNull);
      await account.finishOidc(flow.proof);
      expect(account.status, AccountStatus.synced);
      expect(account.user?.id, id);
      expect(session, (userId: id, token: token));
      expect(settings.value.importantIds, isEmpty);
      expect(account.hasImportCandidate, isFalse);
    },
  );

  Future<void> restorePrivacyAccount() async {
    session = (userId: id, token: token);
    handle = (request) => request.url.path.endsWith('/session')
        ? http.Response(jsonEncode(accountJson), 200)
        : snapshot(0, null);
    await account.restore();
  }

  Matcher failure(String code) => throwsA(
    isA<AccountApiException>().having((error) => error.code, 'code', code),
  );

  http.Response challenge({bool expired = false}) => http.Response(
    jsonEncode({
      'challenge': 'c' * 43,
      'expiresAt': DateTime.now()
          .toUtc()
          .add(Duration(minutes: expired ? -1 : 2))
          .toIso8601String(),
    }),
    200,
  );

  test('删除成功清理当前账号和已落盘草稿，保留游客与其他账号', () async {
    await settings.togglePin('guest-pin');
    await settings.markRead('guest-read');
    await restorePrivacyAccount();
    final prefix = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:';
    await store.write('${prefix}other', {'revision': 2});
    await store.write('$prefix$id', {'obsolete': true});
    final calls = <String>[];
    handle = (request) {
      calls.add(request.url.path);
      if (request.url.path.endsWith('/delete-challenge')) return challenge();
      expect(jsonDecode(request.body), {
        'challenge': 'c' * 43,
        'confirmation': 'DELETE',
      });
      return http.Response('', 204);
    };
    await account.beginDelete();
    await account.deleteSelf('DELETE');
    expect(calls, ['/api/me/delete-challenge', '/api/me/delete']);
    expect(account.user, isNull);
    expect(session, isNull);
    expect(account.hasUnsynced, isFalse);
    expect(account.status, AccountStatus.guest);
    expect(account.notice, contains('账号已删除'));
    expect(settings.accountMode, isFalse);
    expect(settings.value.pinnedIds, ['guest-pin']);
    expect(settings.value.readIds, ['guest-read']);
    expect(await store.read('$prefix$id'), isNull);
    expect(await store.read('${prefix}other'), {'revision': 2});
  });

  test('过期、取消、确认词不匹配、出现未同步修改时均不提交删除', () async {
    await restorePrivacyAccount();
    var expired = true;
    final calls = <String>[];
    handle = (request) {
      calls.add(request.url.path);
      return challenge(expired: expired);
    };
    final invalid = failure('DELETE_CONFIRMATION_REQUIRED');
    await expectLater(account.beginDelete(), invalid);
    expired = false;
    await account.beginDelete();
    account.cancelDelete();
    await expectLater(account.deleteSelf('DELETE'), invalid);
    await account.beginDelete();
    await expectLater(account.deleteSelf('DELETE '), invalid);
    await account.beginDelete();
    await settings.togglePin('pending');
    expect(account.hasUnsynced, isTrue);
    await expectLater(
      account.deleteSelf('DELETE'),
      failure('ACCOUNT_UNSYNCED'),
    );
    await expectLater(account.beginDelete(), failure('ACCOUNT_UNSYNCED'));
    expect(calls, List.filled(4, '/api/me/delete-challenge'));
    expect(session?.userId, id);
    expect(settings.value.pinnedIds, ['pending']);
  });

  test('私密日历拒绝过期页面的账号，服务器身份失效时退回游客', () async {
    await restorePrivacyAccount();
    var calls = 0;
    handle = (request) {
      calls++;
      return http.Response('{"detail":"AUTH_REQUIRED"}', 401);
    };
    await expectLater(
      account.calendarFeeds('other'),
      failure('ACCOUNT_CHANGED'),
    );
    expect(calls, 0);
    expect(session?.userId, id);
    await expectLater(account.calendarFeeds(id), failure('AUTH_REQUIRED'));
    expect(calls, 1);
    expect(session, isNull);
    expect(account.status, AccountStatus.guest);
    expect(settings.accountMode, isFalse);
  });

  test('离线未验证会话可以仅退出本机并恢复游客，保留账号草稿', () async {
    await settings.toggleImportant('guest');
    await settings.update(settings.value.copyWith(notificationEnabled: true));
    session = (userId: id, token: token);
    final key = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:$id';
    final draft = {
      'revision': 1,
      'settings': jsonEncode(
        projectCloudSettings(
          UserPreferences.defaults().copyWith(pinnedIds: ['pending']),
        ),
      ),
    };
    await store.write(key, draft);
    final requests = <String>[];
    handle = (request) {
      requests.add(request.url.path);
      throw http.ClientException('Offline');
    };
    await account.restore();
    expect(account.status, AccountStatus.unavailable);
    expect(account.user, isNull);
    expect(settings.exportBackup, throwsStateError);
    await account.signOutLocally();
    expect(requests, ['/api/auth/session']);
    expect(session, isNull);
    expect(account.notice, contains('服务器上的登录仍有效'));
    expect(settings.accountMode, isFalse);
    expect(settings.value.importantIds, ['guest']);
    expect(settings.value.notificationEnabled, isTrue);
    expect(await store.read(key), draft);
  });

  test('旧草稿的重要标记先迁移到设备，后续恢复不能复活已取消标记', () async {
    final key = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:$id';
    final legacy = {
      'revision': 1,
      'settings': jsonEncode({
        ...projectCloudSettings(UserPreferences.defaults()),
        'importantIds': ['old'],
      }),
    };
    await store.write(key, legacy);
    await store.write('account-device.v1:$id', {
      'schemaVersion': 3,
      'notificationEnabled': true,
      'readIds': ['seen'],
    });
    session = (userId: id, token: token);
    final requests = <String>[];
    handle = (request) {
      requests.add(request.method);
      return request.url.path.endsWith('/session')
          ? http.Response(jsonEncode(accountJson), 200)
          : snapshot(1, UserPreferences.defaults());
    };
    await account.restore();
    expect(settings.value.importantIds, ['old']);
    expect(settings.value.notificationEnabled, isTrue);
    expect(settings.value.readIds, ['seen']);
    expect(await store.read(key), isNull);
    await settings.toggleImportant('old');
    expect(account.hasUnsynced, isFalse);
    await store.write(key, legacy);
    await restart();
    await account.restore();
    expect(settings.value.importantIds, isEmpty);
    expect(account.status, AccountStatus.synced);
    expect(requests, everyElement('GET'));
  });

  test('仅退出本机保留防抖期的同步草稿与本机标记', () async {
    session = (userId: id, token: token);
    handle = (request) => request.url.path.endsWith('/session')
        ? http.Response(jsonEncode(accountJson), 200)
        : snapshot(1, UserPreferences.defaults());
    await account.restore();
    expect(account.hasImportCandidate, isFalse);
    await settings.toggleImportant('local');
    expect(account.status, AccountStatus.synced);
    await settings.togglePin('pending');
    await account.signOutLocally();
    expect(session, isNull);
    expect(settings.value.importantIds, isEmpty);
    final key = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:$id';
    final record = await store.read(key) as Map;
    final draft = jsonDecode(record['settings'] as String) as Map;
    expect(draft['pinnedIds'], ['pending']);
    expect(draft, isNot(contains('importantIds')));
    expect((await store.read('account-device.v1:$id') as Map)['importantIds'], [
      'local',
    ]);
  });

  test('saved login hides guest preferences before verification and through cloud failure', () async {
    await settings.toggleImportant('guest-important');
    session = (userId: id, token: token);
    final auth = Completer<http.Response>();
    handle = (request) => request.url.path.endsWith('/session')
        ? auth.future
        : http.Response('{"detail":"ACCOUNT_STORAGE_UNAVAILABLE"}', 503);
    await account.initialize();
    expect(settings.accountMode, isTrue);
    expect(settings.value.importantIds, isEmpty);
    await expectLater(
      settings.toggleImportant('wrong-profile'),
      throwsStateError,
    );
    auth.complete(http.Response(jsonEncode(accountJson), 200));
    await waitFor(
      account,
      () => account.status == AccountStatus.unavailable && !account.busy,
    );
    expect(account.user?.id, id);
    expect(settings.value.importantIds, isEmpty);
    final guest = await store.read(settingsStorageKey) as Map;
    expect(guest['importantIds'], ['guest-important']);
  });

  test('explicit guest import projects only cloud fields; logout restores guest', () async {
    await settings.toggleImportant('guest-important');
    await settings.markRead('guest-read');
    await settings.setTheme('dark');
    await settings.togglePin('guest-pin');
    final written = <Map<String, dynamic>>[];
    handle = (request) {
      if (request.url.path.endsWith('/login')) {
        return http.Response(
          jsonEncode(accountJson),
          200,
          headers: {
            'set-cookie':
                'notifai_session=$token; Path=/api; HttpOnly; Secure; SameSite=Lax',
          },
        );
      }
      if (request.url.path.endsWith('/logout')) return http.Response('', 204);
      if (request.method == 'PUT') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final cloud = body['settings'] as Map<String, dynamic>;
        written.add(cloud);
        return snapshot(1, UserPreferences.fromJson(cloud));
      }
      return snapshot(0, null);
    };
    await account.signIn('tester', 'temporary password');
    expect(account.hasImportCandidate, isTrue);
    expect(settings.value.importantIds, isEmpty);
    expect(settings.value.readIds, isEmpty);
    expect(settings.value.darkMode, 'auto');
    await settings.markRead('account-read');
    await settings.toggleImportant('account-only');
    expect(account.hasUnsynced, isFalse);
    await account.importLocal();
    expect(account.status, AccountStatus.synced);
    expect(written.single['pinnedIds'], ['guest-pin']);
    expect(written.single, isNot(contains('importantIds')));
    expect(settings.value.importantIds, ['account-only']);
    expect(written.single, isNot(contains('readIds')));
    expect(written.single, isNot(contains('darkMode')));
    expect(settings.value.readIds, ['account-read']);
    await account.signOut();
    expect(session, isNull);
    expect(settings.value.readIds, ['guest-read']);
    expect(settings.value.importantIds, ['guest-important']);
    expect(settings.value.darkMode, 'dark');
  });

  test(
    'conflict never auto-overwrites; explicit overwrite uses observed revision',
    () async {
      final writes = <String?>[];
      final initial = UserPreferences.defaults();
      final remote = initial.copyWith(pinnedIds: ['remote']);
      var revision = 1;
      handle = (request) {
        if (request.url.path.endsWith('/session')) {
          return http.Response(jsonEncode(accountJson), 200);
        }
        if (request.method != 'PUT') {
          return snapshot(revision, revision == 1 ? initial : remote);
        }
        writes.add(request.headers['If-Match']);
        if (revision == 1) {
          revision = 2;
          return http.Response('{"detail":"REVISION_CONFLICT"}', 412);
        }
        return snapshot(
          3,
          UserPreferences.fromJson(
            (jsonDecode(request.body) as Map)['settings'],
          ),
        );
      };
      session = (userId: id, token: token);
      await account.restore();
      expect(account.status, AccountStatus.synced, reason: account.notice);
      await settings.togglePin('local');
      await waitFor(
        account,
        () => account.status == AccountStatus.conflict && !account.busy,
      );
      expect(writes, ['"1"']);
      expect(account.canOverwrite, isTrue);
      expect(settings.value.pinnedIds, ['local']);
      await account.overwriteCloud();
      expect(writes, ['"1"', '"2"']);
      expect(account.status, AccountStatus.synced);
    },
  );

  test('retry after a lost write response checks the revision even when the draft reverted', () async {
    final initial = UserPreferences.defaults();
    var revision = 1;
    var writes = 0;
    handle = (request) {
      if (request.url.path.endsWith('/session')) {
        return http.Response(jsonEncode(accountJson), 200);
      }
      if (request.method != 'PUT') {
        return snapshot(
          revision,
          revision == 1 ? initial : initial.copyWith(pinnedIds: ['local']),
        );
      }
      if (++writes == 1) {
        revision++;
        throw http.ClientException('Lost response after server commit');
      }
      return http.Response('{"detail":"REVISION_CONFLICT"}', 412);
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.togglePin('local');
    await waitFor(
      account,
      () => account.status == AccountStatus.dirty && !account.busy,
    );
    await settings.togglePin('local');
    expect(settings.value.pinnedIds, isEmpty);
    await account.retrySave();
    expect(writes, 2);
    expect(account.status, AccountStatus.conflict);
  });

  test(
    'latest draft survives reopening storage and an unavailable cloud load',
    () async {
      await settings.toggleImportant('guest');
      final initial = UserPreferences.defaults();
      final firstPut = Completer<void>();
      final firstReply = Completer<http.Response>();
      final revisions = <String?>[];
      var cloudRevision = 1;
      var cloudPreferences = initial;
      var canRead = true;
      handle = (request) {
        if (request.url.path.endsWith('/session')) {
          return http.Response(jsonEncode(accountJson), 200);
        }
        if (request.method != 'PUT') {
          return canRead
              ? snapshot(cloudRevision, cloudPreferences)
              : http.Response('{"detail":"ACCOUNT_STORAGE_UNAVAILABLE"}', 503);
        }
        revisions.add(request.headers['If-Match']);
        if (revisions.length == 1) {
          firstPut.complete();
          return firstReply.future;
        }
        if (revisions.length == 2) throw http.ClientException('Offline');
        cloudRevision++;
        cloudPreferences = parseCloudSettings(
          (jsonDecode(request.body) as Map)['settings'],
        );
        return snapshot(cloudRevision, cloudPreferences);
      };
      session = (userId: id, token: token);
      await account.restore();
      await settings.togglePin('older');
      await firstPut.future.timeout(const Duration(seconds: 3));
      await settings.togglePin('latest');
      await settings.togglePin('older');
      cloudRevision = 2;
      cloudPreferences = initial.copyWith(pinnedIds: ['older']);
      firstReply.complete(snapshot(cloudRevision, cloudPreferences));
      await waitFor(
        account,
        () => account.status == AccountStatus.dirty && !account.busy,
      );
      expect(revisions, ['"1"', '"2"']);

      canRead = false;
      await restart();
      await account.restore();
      expect(account.status, AccountStatus.unavailable);
      expect(settings.accountMode, isTrue);
      expect(settings.value.pinnedIds, isEmpty);

      canRead = true;
      await account.restore();
      await waitFor(
        account,
        () => account.status == AccountStatus.synced && !account.busy,
      );
      expect(revisions, ['"1"', '"2"', '"2"']);
      expect(cloudPreferences.pinnedIds, ['latest']);
      expect(settings.value.pinnedIds, ['latest']);
    },
  );

  test(
    'restored draft conflicts with a newer revision until explicitly discarded',
    () async {
      final initial = UserPreferences.defaults();
      var cloudRevision = 1;
      var writes = 0;
      handle = (request) {
        if (request.url.path.endsWith('/session')) {
          return http.Response(jsonEncode(accountJson), 200);
        }
        if (request.method == 'PUT') {
          writes++;
          throw http.ClientException('Offline');
        }
        return snapshot(
          cloudRevision,
          cloudRevision == 1
              ? initial
              : initial.copyWith(pinnedIds: ['remote']),
        );
      };
      session = (userId: id, token: token);
      await account.restore();
      await settings.toggleImportant('device');
      await settings.update(settings.value.copyWith(notificationEnabled: true));
      await settings.togglePin('local');
      await waitFor(
        account,
        () => account.status == AccountStatus.dirty && !account.busy,
      );

      cloudRevision = 2;
      await restart();
      await account.restore();
      expect(account.status, AccountStatus.conflict);
      expect(account.canOverwrite, isTrue);
      expect(settings.value.pinnedIds, ['local']);
      expect(writes, 1);

      expect(settings.value.importantIds, ['device']);
      expect(settings.value.notificationEnabled, isTrue);
      await account.useCloudVersion();
      expect(settings.value.importantIds, ['device']);
      expect(settings.value.notificationEnabled, isTrue);
      await restart();
      await account.restore();
      expect(account.status, AccountStatus.synced);
      expect(settings.value.pinnedIds, ['remote']);
      expect(writes, 1);
    },
  );

  test(
    'a matching cloud version confirms a draft even after a lost PUT response',
    () async {
      var cloudRevision = 1;
      var cloudPreferences = UserPreferences.defaults();
      var writes = 0;
      handle = (request) {
        if (request.url.path.endsWith('/session')) {
          return http.Response(jsonEncode(accountJson), 200);
        }
        if (request.method == 'PUT') {
          writes++;
          cloudRevision++;
          cloudPreferences = parseCloudSettings(
            (jsonDecode(request.body) as Map)['settings'],
          );
          throw http.ClientException('Lost response after server commit');
        }
        return snapshot(cloudRevision, cloudPreferences);
      };
      session = (userId: id, token: token);
      await account.restore();
      await settings.togglePin('local');
      await waitFor(
        account,
        () => account.status == AccountStatus.dirty && !account.busy,
      );

      await restart();
      await account.restore();
      expect(account.status, AccountStatus.synced);
      expect(account.hasUnsynced, isFalse);
      expect(settings.value.pinnedIds, ['local']);

      cloudRevision++;
      cloudPreferences = cloudPreferences.copyWith(pinnedIds: ['remote']);
      await restart();
      await account.restore();
      expect(account.status, AccountStatus.synced);
      expect(settings.value.pinnedIds, ['remote']);
      expect(writes, 1);
    },
  );

  test(
    'draft is not restored for another identity or endpoint after sign-out',
    () async {
      const otherId = 'cccccccccccccccccccccccccccccccc';
      final initial = UserPreferences.defaults();
      var currentId = id;
      var cloudRevision = 1;
      var writes = 0;
      handle = (request) {
        if (request.url.path.endsWith('/session')) {
          return http.Response(
            jsonEncode({...accountJson, 'id': currentId}),
            200,
          );
        }
        if (request.url.path.endsWith('/logout')) return http.Response('', 204);
        if (request.method == 'PUT') {
          writes++;
          throw http.ClientException('Offline');
        }
        return snapshot(cloudRevision, initial);
      };
      session = (userId: id, token: token);
      await account.restore();
      await settings.togglePin('private-draft');
      await waitFor(
        account,
        () => account.status == AccountStatus.dirty && !account.busy,
      );
      await account.signOut();
      expect(settings.accountMode, isFalse);
      expect(settings.value.pinnedIds, isEmpty);

      currentId = otherId;
      session = (userId: id, token: token);
      await restart();
      await account.restore();
      expect(account.status, AccountStatus.guest);
      expect(settings.value.pinnedIds, isEmpty);
      session = (userId: otherId, token: token);
      await account.restore();
      expect(account.user?.id, otherId);
      expect(account.status, AccountStatus.synced);
      expect(settings.value.pinnedIds, isEmpty);

      currentId = id;
      session = (userId: id, token: token);
      await restart(
        draftNamespace:
            'session.v1:https://other.example/api|https://other.example',
      );
      await account.restore();
      expect(account.status, AccountStatus.synced);
      expect(settings.value.pinnedIds, isEmpty);

      cloudRevision = 2;
      await restart();
      await account.restore();
      expect(account.status, AccountStatus.conflict);
      expect(settings.value.pinnedIds, ['private-draft']);
      expect(writes, 1);
    },
  );

  test('合并基线随草稿持久化，重启后仍能区分本机与云端的新增', () async {
    final initial = UserPreferences.defaults();
    final key = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:$id';
    final revisions = <String?>[];
    var cloudRevision = 1;
    var cloudPreferences = initial;
    handle = (request) {
      if (request.url.path.endsWith('/session')) {
        return http.Response(jsonEncode(accountJson), 200);
      }
      if (request.method == 'PUT') {
        revisions.add(request.headers['If-Match']);
        if (cloudRevision == 1) throw http.ClientException('Offline');
        cloudRevision++;
        cloudPreferences = parseCloudSettings(
          (jsonDecode(request.body) as Map)['settings'],
        );
        return snapshot(cloudRevision, cloudPreferences);
      }
      return snapshot(cloudRevision, cloudPreferences);
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.togglePin('local-pin');
    await waitFor(
      account,
      () => account.status == AccountStatus.dirty && !account.busy,
    );
    final record = await store.read(key) as Map;
    expect(jsonDecode(record['base'] as String), projectCloudSettings(initial));

    cloudRevision = 2;
    cloudPreferences = initial.copyWith(blacklistKeywords: ['云端词']);
    await restart();
    await account.restore();
    expect(account.status, AccountStatus.conflict);
    final conflict = account.conflict!;
    expect(conflict.revision, 2);
    final plan = planCloudMerge(
      base: conflict.base,
      local: conflict.local,
      remote: conflict.remote,
    );
    expect(plan.conflicts, isEmpty);
    expect(plan.settings!.pinnedIds, ['local-pin']);
    expect(plan.settings!.blacklistKeywords, ['云端词']);

    expect(await account.mergeConflict(conflict), isTrue);
    expect(revisions, ['"1"', '"2"']);
    expect(account.status, AccountStatus.synced);
    expect(settings.value.pinnedIds, ['local-pin']);
    expect(settings.value.blacklistKeywords, ['云端词']);
    expect(await store.read(key), isNull);
  });

  test('旧草稿没有基线时不做三方合并，仍可整份选择', () async {
    final initial = UserPreferences.defaults();
    final key = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:$id';
    await store.write(key, {
      'revision': 1,
      'settings': jsonEncode(
        projectCloudSettings(initial.copyWith(pinnedIds: ['legacy'])),
      ),
    });
    session = (userId: id, token: token);
    handle = (request) => request.url.path.endsWith('/session')
        ? http.Response(jsonEncode(accountJson), 200)
        : snapshot(2, initial.copyWith(pinnedIds: ['remote']));
    await account.restore();
    expect(account.status, AccountStatus.conflict);
    expect(account.conflict, isNull);
    expect(account.canOverwrite, isTrue);
    expect(settings.value.pinnedIds, ['legacy']);

    await account.useCloudVersion();
    expect(settings.value.pinnedIds, ['remote']);
    expect(account.status, AccountStatus.synced);
    expect(await store.read(key), isNull);
  });

  test('核对期间云端版本再次变化时更新预览并要求重新确认', () async {
    final initial = UserPreferences.defaults();
    var cloudRevision = 1;
    var cloudPreferences = initial;
    handle = (request) {
      if (request.url.path.endsWith('/session')) {
        return http.Response(jsonEncode(accountJson), 200);
      }
      if (request.method == 'PUT') {
        cloudRevision = 2;
        return http.Response('{"detail":"REVISION_CONFLICT"}', 412);
      }
      return snapshot(cloudRevision, cloudPreferences);
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.togglePin('local-pin');
    await waitFor(
      account,
      () => account.status == AccountStatus.conflict && !account.busy,
    );
    expect(account.conflict!.revision, 2);

    cloudRevision = 3;
    cloudPreferences = initial.copyWith(blacklistKeywords: ['云端新词']);
    await expectLater(account.useCloudVersion(), failure('REVISION_CONFLICT'));
    expect(account.status, AccountStatus.conflict);
    expect(account.conflict!.revision, 3);
    expect(account.hasUnsynced, isTrue);
    expect(settings.value.pinnedIds, ['local-pin']);
  });

  test('合并前云端版本已变化时拒绝，并按新版本重新提交', () async {
    final initial = UserPreferences.defaults();
    final revisions = <String?>[];
    var cloudRevision = 1;
    var cloudPreferences = initial;
    var puts = 0;
    handle = (request) {
      if (request.url.path.endsWith('/session')) {
        return http.Response(jsonEncode(accountJson), 200);
      }
      if (request.method == 'PUT') {
        revisions.add(request.headers['If-Match']);
        if (++puts == 1) {
          cloudRevision = 2;
          return http.Response('{"detail":"REVISION_CONFLICT"}', 412);
        }
        cloudRevision++;
        cloudPreferences = parseCloudSettings(
          (jsonDecode(request.body) as Map)['settings'],
        );
        return snapshot(cloudRevision, cloudPreferences);
      }
      return snapshot(cloudRevision, cloudPreferences);
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.togglePin('local-pin');
    await waitFor(
      account,
      () => account.status == AccountStatus.conflict && !account.busy,
    );
    final reviewed = account.conflict!;

    cloudRevision = 3;
    cloudPreferences = initial.copyWith(blacklistKeywords: ['云端新词']);
    await account.refreshConflict();
    expect(account.conflict!.revision, 3);
    expect(await account.mergeConflict(reviewed), isFalse);
    expect(revisions, ['"1"']);

    final current = account.conflict!;
    expect(await account.mergeConflict(current), isTrue);
    expect(revisions, ['"1"', '"3"']);
    expect(account.status, AccountStatus.synced);
    expect(settings.value.pinnedIds, ['local-pin']);
    expect(settings.value.blacklistKeywords, ['云端新词']);
  });

  test('冲突项未选择一侧时不合并，选择后按该侧提交', () async {
    final initial = UserPreferences.defaults();
    final written = <Map<String, dynamic>>[];
    var cloudRevision = 1;
    var cloudPreferences = initial;
    var puts = 0;
    handle = (request) {
      if (request.url.path.endsWith('/session')) {
        return http.Response(jsonEncode(accountJson), 200);
      }
      if (request.method == 'PUT') {
        if (++puts == 1) {
          // Another device saved first, so this write is rejected.
          cloudRevision = 2;
          cloudPreferences = initial.copyWith(
            subscriptionMode: 'custom',
            subscribedDepts: ['云端来源'],
          );
          return http.Response('{"detail":"REVISION_CONFLICT"}', 412);
        }
        final settings =
            (jsonDecode(request.body) as Map)['settings']
                as Map<String, dynamic>;
        written.add(settings);
        cloudRevision++;
        cloudPreferences = parseCloudSettings(settings);
        return snapshot(cloudRevision, cloudPreferences);
      }
      return snapshot(cloudRevision, cloudPreferences);
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.update(
      settings.value.copyWith(
        subscriptionMode: 'custom',
        subscribedDepts: ['本机来源'],
      ),
    );
    await waitFor(
      account,
      () => account.status == AccountStatus.conflict && !account.busy,
    );
    final conflict = account.conflict!;
    expect(await account.mergeConflict(conflict), isFalse);
    expect(written, isEmpty);

    expect(
      await account.mergeConflict(conflict, side: MergeSide.remote),
      isTrue,
    );
    expect(written.single['subscribedDepts'], ['云端来源']);
    expect(account.status, AccountStatus.synced);
  });
}
