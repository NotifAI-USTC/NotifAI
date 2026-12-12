import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/state/account.dart';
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

  test('离线未验证会话可以仅退出本机并恢复游客，保留账号草稿', () async {
    await settings.toggleImportant('guest');
    await settings.update(settings.value.copyWith(notificationEnabled: true));
    session = (userId: id, token: token);
    final key = 'account-cloud-draft.v1:${Uri.encodeComponent(endpoint)}:$id';
    final draft = {
      'revision': 1,
      'settings': jsonEncode(projectCloudSettings(UserPreferences.defaults().copyWith(pinnedIds: ['pending']))),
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
    expect(account.notice, contains('未注销服务器'));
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
    expect((await store.read('account-device.v1:$id') as Map)['importantIds'], ['local']);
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

  test('latest draft survives reopening storage and an unavailable cloud load', () async {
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
      cloudPreferences = parseCloudSettings((jsonDecode(request.body) as Map)['settings']);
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
    await waitFor(account, () => account.status == AccountStatus.dirty && !account.busy);
    expect(revisions, ['"1"', '"2"']);

    canRead = false;
    await restart();
    await account.restore();
    expect(account.status, AccountStatus.unavailable);
    expect(settings.accountMode, isTrue);
    expect(settings.value.pinnedIds, isEmpty);

    canRead = true;
    await account.restore();
    await waitFor(account, () => account.status == AccountStatus.synced && !account.busy);
    expect(revisions, ['"1"', '"2"', '"2"']);
    expect(cloudPreferences.pinnedIds, ['latest']);
    expect(settings.value.pinnedIds, ['latest']);
  });

  test('restored draft conflicts with a newer revision until explicitly discarded', () async {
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
      return snapshot(cloudRevision, cloudRevision == 1
          ? initial
          : initial.copyWith(pinnedIds: ['remote']));
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.toggleImportant('device');
    await settings.update(settings.value.copyWith(notificationEnabled: true));
    await settings.togglePin('local');
    await waitFor(account, () => account.status == AccountStatus.dirty && !account.busy);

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
  });

  test('a matching cloud version confirms a draft even after a lost PUT response', () async {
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
        cloudPreferences = parseCloudSettings((jsonDecode(request.body) as Map)['settings']);
        throw http.ClientException('Lost response after server commit');
      }
      return snapshot(cloudRevision, cloudPreferences);
    };
    session = (userId: id, token: token);
    await account.restore();
    await settings.togglePin('local');
    await waitFor(account, () => account.status == AccountStatus.dirty && !account.busy);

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
  });

  test('draft is not restored for another identity or endpoint after sign-out', () async {
    const otherId = 'cccccccccccccccccccccccccccccccc';
    final initial = UserPreferences.defaults();
    var currentId = id;
    var cloudRevision = 1;
    var writes = 0;
    handle = (request) {
      if (request.url.path.endsWith('/session')) {
        return http.Response(jsonEncode({...accountJson, 'id': currentId}), 200);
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
    await waitFor(account, () => account.status == AccountStatus.dirty && !account.busy);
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
    await restart(draftNamespace: 'session.v1:https://other.example/api|https://other.example');
    await account.restore();
    expect(account.status, AccountStatus.synced);
    expect(settings.value.pinnedIds, isEmpty);

    cloudRevision = 2;
    await restart();
    await account.restore();
    expect(account.status, AccountStatus.conflict);
    expect(settings.value.pinnedIds, ['private-draft']);
    expect(writes, 1);
  });
}
