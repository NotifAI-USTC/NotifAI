import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/campus_feed.dart';
import 'package:notifai_mobile/state/user_settings.dart';

const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const token = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const accountJson = {'id': id, 'username': 'tester', 'displayName': 'Tester'};
const json = {'content-type': 'application/json; charset=utf-8'};

class _Store extends Fake implements LocalStore {
  final data = <String, Object?>{};

  @override
  Future<Object?> read(String key) async => data[key];

  @override
  Future<void> write(String key, Object? value) async =>
      data[key] = value == null ? null : jsonDecode(jsonEncode(value));

  @override
  Future<void> writeAll(Map<String, Object?> values) async {
    for (final entry in values.entries) {
      await write(entry.key, entry.value);
    }
  }

  @override
  Future<void> remove(String key) => write(key, null);
}

/// A read takes its value when it starts and answers only when released, the
/// way a real store does; the next read of the same key is not held up.
class _SlowStore extends _Store {
  final gates = <String, Completer<void>>{};
  final faults = <String, Object>{};

  @override
  Future<Object?> read(String key) async {
    final gate = gates.remove(key);
    if (gate == null) return super.read(key);
    final value = data[key];
    await gate.future;
    final fault = faults.remove(key);
    if (fault != null) throw fault;
    return value;
  }
}

class _Cloud {
  int revision = 0;
  Map<String, dynamic>? preferences;
  final requests = <String>[];
  final uploads = <Map<String, dynamic>>[];
}

void main() {
  late _SlowStore store;
  late UserSettings settings;
  late AccountController account;
  late CampusPreferencesController campus;
  late _Cloud cloud;
  late AccountSession? session;

  http.Response campusResponse() => http.Response(
    jsonEncode({
      'schemaVersion': 1,
      'revision': cloud.revision,
      'preferences': cloud.preferences,
    }),
    200,
    headers: {...json, 'etag': '"${cloud.revision}"'},
  );

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    if (path.endsWith('/auth/session')) {
      return http.Response(jsonEncode(accountJson), 200, headers: json);
    }
    if (path == '/api/me/settings') {
      return http.Response(
        jsonEncode({'schemaVersion': 1, 'revision': 0, 'settings': null}),
        200,
        headers: {...json, 'etag': '"0"'},
      );
    }
    if (path == '/api/me/campus-preferences') {
      cloud.requests.add(request.method);
      if (request.method == 'GET') return campusResponse();
      if (request.headers['if-match'] != '"${cloud.revision}"') {
        return http.Response(
          jsonEncode({'detail': 'REVISION_CONFLICT'}),
          412,
          headers: json,
        );
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      cloud.preferences = body['preferences'] as Map<String, dynamic>;
      cloud.uploads.add(cloud.preferences!);
      cloud.revision++;
      return campusResponse();
    }
    throw StateError('unexpected request $path');
  }

  Future<void> settle(bool Function() done) async {
    await pumpEventQueue();
    if (done()) return;
    final observed = Completer<void>();
    void listener() {
      if (done() && !observed.isCompleted) observed.complete();
    }

    campus.addListener(listener);
    try {
      await observed.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('等待超时：${campus.role} ${campus.syncing}'),
      );
    } finally {
      campus.removeListener(listener);
    }
  }

  Future<void> signIn() async {
    session = (userId: id, token: token);
    await account.restore();
    await settle(() => settings.accountMode && campus.syncAvailable);
  }

  CampusRules rules() => CampusRules(store, settings, account);

  setUp(() async {
    store = _SlowStore();
    settings = UserSettings(store);
    await settings.initialize();
    cloud = _Cloud();
    session = null;
    account = AccountController(
      api: AccountApi(
        baseUrl: 'https://api.notifai.top/api',
        webBaseUrl: 'https://notifai.top',
        client: MockClient(handle),
      ),
      settings: settings,
      readSession: () async => session,
      writeSession: (value) async => session = value,
      openBrowser: (url) async {},
      draftStore: store,
      draftNamespace: 'campus-test',
    );
    campus = CampusPreferencesController(
      store: store,
      settings: settings,
      account: account,
    );
  });

  tearDown(() {
    campus.dispose();
    account.dispose();
    settings.dispose();
  });

  test('游客身份来自已完成的引导，切换身份不改来源和分类，账号不继承', () async {
    await settings.completeOnboarding(
      identity: 'postgraduate',
      sources: ['教务处'],
      categories: ['exam'],
      keywords: [],
    );
    await settle(() => campus.role == '研究生');
    expect(campus.syncEnabled, isFalse);
    expect(campus.syncAvailable, isFalse);

    final before = settings.value.toJson();
    await campus.setRole('本科生');
    expect(campus.role, '本科生');
    expect(settings.value.toJson(), before);
    expect(cloud.requests, isEmpty);

    final restarted = CampusPreferencesController(
      store: store,
      settings: settings,
      account: account,
    );
    await pumpEventQueue();
    expect(restarted.role, '本科生');
    restarted.dispose();

    final guest = store.data['notifai-campus:v1:guest'];
    await signIn();
    expect(campus.role, '');
    expect(settings.starredSources, isEmpty);
    expect(store.data['notifai-campus:v1:guest'], guest);
  });

  test('游客未完成引导时不推断身份', () async {
    final fresh = CampusPreferencesController(
      store: store,
      settings: settings,
      account: account,
    );
    await pumpEventQueue();
    expect(fresh.role, '');
    fresh.dispose();
  });

  test('开启同步后上传身份、星标来源和保存的搜索，且只含这三类字段', () async {
    await signIn();
    await campus.setRole('研究生');
    await settings.toggleSourceStar('teach');
    await rules().save(
      CampusRule.fromJson({
        'query': {'mode': 'activities', 'category': '讲座'},
      }),
    );
    expect(cloud.requests, isEmpty);

    await campus.setSyncEnabled(true);
    expect(cloud.uploads, hasLength(1));
    final uploaded = cloud.uploads.single;
    expect(uploaded.keys, ['role', 'starredSources', 'searches']);
    expect(uploaded['role'], '研究生');
    expect(uploaded['starredSources'], ['teach']);
    final search = (uploaded['searches'] as List).single as Map;
    // The category filter is part of the saved search and travels as is.
    expect(search['query'], {'mode': 'activities', 'category': '讲座'});
    expect(search['label'], isNotEmpty);
    expect(campus.syncEnabled, isTrue);
    expect(campus.syncError, isNull);
  });

  test('本机保存或删除搜索、星标后自动上传', () async {
    await signIn();
    await campus.setRole('本科生');
    await campus.setSyncEnabled(true);
    expect(cloud.revision, 1);

    final saved = await rules().save(
      CampusRule.fromJson({
        'query': {'mode': 'notices'},
      }),
    );
    await settle(() => cloud.revision == 2);
    expect((cloud.uploads.last['searches'] as List), hasLength(1));

    await settings.toggleSourceStar('teach');
    await settle(() => cloud.revision == 3);
    expect(cloud.uploads.last['starredSources'], ['teach']);

    await rules().remove(saved.single.id);
    await settle(() => cloud.revision == 4);
    expect(cloud.uploads.last['searches'], isEmpty);
  });

  test('登录后拉取云端版本，本机无法回放的规则仍随上传保留', () async {
    cloud.revision = 3;
    cloud.preferences = {
      'role': '新生',
      'starredSources': ['teach'],
      'searches': [
        {
          'id': 'a' * 32,
          'label': '活动',
          'query': {'mode': 'activities'},
          'weekday': 2,
        },
        {
          'id': 'b' * 32,
          'label': '周报',
          'query': {'mode': 'all', 'date': '2026-01-02'},
          'weekday': 3,
        },
      ],
    };
    await signIn();
    await campus.setSyncEnabled(true);

    expect(campus.role, '新生');
    expect(settings.starredSources, {'teach'});
    final local = await rules().read();
    expect(local.map((entry) => entry.id), ['a' * 32]);
    expect(local.single.rule.weekday, 2);
    expect(campus.searches, hasLength(2));
    expect(campus.conflict, isNull);

    await campus.setRole('研究生');
    expect(cloud.revision, 4);
    final searches = cloud.uploads.last['searches'] as List;
    expect(searches.map((row) => row['id']), ['a' * 32, 'b' * 32]);
  });

  test('版本冲突时保留两版，采用云端版本会替换本机', () async {
    await signIn();
    await campus.setRole('本科生');
    await campus.setSyncEnabled(true);
    expect(cloud.revision, 1);

    cloud.preferences = {
      'role': '研究生',
      'starredSources': ['teach'],
      'searches': [],
    };
    cloud.revision = 2;

    await campus.setRole('新生');
    expect(campus.conflict?.revision, 2);
    expect(campus.role, '新生');
    expect(cloud.uploads, hasLength(1));

    await campus.resolveConflict('remote');
    expect(campus.conflict, isNull);
    expect(campus.role, '研究生');
    expect(settings.starredSources, {'teach'});
    expect(cloud.revision, 2);
  });

  test('版本冲突时采用本机版本会覆盖云端', () async {
    await signIn();
    await campus.setRole('本科生');
    await campus.setSyncEnabled(true);

    cloud.preferences = {
      'role': '研究生',
      'starredSources': ['teach'],
      'searches': [],
    };
    cloud.revision = 2;
    await campus.setRole('新生');
    expect(campus.conflict, isNotNull);

    await campus.resolveConflict('local');
    expect(campus.conflict, isNull);
    expect(campus.role, '新生');
    expect(cloud.revision, 3);
    expect(cloud.uploads.last['role'], '新生');
    expect(cloud.uploads.last['starredSources'], isEmpty);
  });

  test('关闭同步时本机与云端各自保留', () async {
    await signIn();
    await campus.setRole('本科生');
    cloud.preferences = {
      'role': '研究生',
      'starredSources': ['teach'],
      'searches': [],
    };
    cloud.revision = 5;

    await campus.refresh();
    expect(campus.role, '本科生');
    expect(campus.syncEnabled, isFalse);
    expect(cloud.requests, isEmpty);
    expect(cloud.uploads, isEmpty);
    expect(cloud.preferences!['role'], '研究生');
  });

  test('读取搜索途中切换账号，旧账号的报错不会落到新账号', () async {
    await rules().save(
      CampusRule.fromJson({
        'query': {'mode': 'notices'},
      }),
    );
    final gate = Completer<void>();
    store.gates['campus-searches.v1:guest'] = gate;
    store.faults['campus-searches.v1:guest'] = const FormatException('broken');
    final second = CampusPreferencesController(
      store: store,
      settings: settings,
      account: account,
    );
    await pumpEventQueue();

    await signIn();
    await pumpEventQueue();
    gate.complete();
    await pumpEventQueue();

    expect(second.error, isNull);
    expect(second.role, '');
    expect(second.searches, isEmpty);
    second.dispose();
  });

  test('采用云端版本途中退出登录，云端冲突和同步报错不会留给游客', () async {
    cloud.revision = 2;
    cloud.preferences = {
      'role': '研究生',
      'starredSources': ['teach'],
      'searches': [
        {
          'id': 'a' * 32,
          'label': '活动',
          'query': {'mode': 'activities'},
        },
      ],
    };
    await signIn();
    final gate = Completer<void>();
    store.gates['campus-searches.v1:account:$id'] = gate;
    unawaited(campus.setSyncEnabled(true));
    await pumpEventQueue();
    expect(campus.syncing, isTrue);

    await account.signOutLocally();
    await pumpEventQueue();
    gate.complete();
    await pumpEventQueue();

    expect(campus.conflict, isNull);
    expect(campus.syncError, isNull);
    expect(campus.role, '');
    expect(campus.searches, isEmpty);
    expect(store.data['notifai-campus:v1:guest'], isNull);
  });

  test('本机校园偏好损坏时只读且不覆盖原数据', () async {
    store.data['notifai-campus:v1:guest'] = {'schemaVersion': 2};
    final broken = CampusPreferencesController(
      store: store,
      settings: settings,
      account: account,
    );
    await pumpEventQueue();
    expect(broken.error, contains('原数据未覆盖'));
    await broken.setRole('本科生');
    expect(store.data['notifai-campus:v1:guest'], {'schemaVersion': 2});
    broken.dispose();
  });
}
