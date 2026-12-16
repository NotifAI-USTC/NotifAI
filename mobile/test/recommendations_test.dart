import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/recommendations.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:notifai_mobile/ui/recommendations.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _token = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _nextId = 'cccccccccccccccccccccccccccccccc';
const _nextToken = 'ddddddddddddddddddddddddddddddddddddddddddd';
const _generationHeader = 'x-notifai-recommendation-generation';
const _reasons = 'x-notifai-recommendation-reasons';
const _generation = '0123456789abcdef0123456789abcdef';
const _newGeneration = '9876543210abcdef9876543210abcdef';
const _settings = '/api/me/recommendation-settings';
const _items = '/api/me/recommendations';
const _feedback = '/api/me/recommendation-feedback';
const _query = '$_feedback/query';

http.Response _json(
  Object? data, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response(
  jsonEncode(data),
  status,
  headers: {
    'content-type': 'application/json; charset=utf-8',
    if (status == 200 &&
        data is Map &&
        (data.containsKey('enabled') || data.containsKey('source')))
      _generationHeader: _generation,
    ...headers,
  },
);

http.Response _preferences(
  bool enabled, {
  bool available = true,
  String generation = _generation,
}) => _json(
  {'available': available, 'enabled': enabled},
  headers: {_generationHeader: generation},
);

http.Response _interest(String? value) =>
    _json({'enabled': true, 'interest': value});

Map<String, dynamic> _notice(String id) => Notice(
  id: id,
  title: '奖学金申请通知',
  source: '教务处',
  publishDate: '2026-09-01',
  categories: const ['scholarship'],
  originUrl: 'https://www.ustc.edu.cn/news',
).toJson();

http.Response _candidates(String id) => _json(
  {
    'source': 'fallback',
    'items': [_notice(id)],
  },
  headers: {_reasons: 'recent'},
);

Matcher _apiError(String code) =>
    throwsA(isA<AccountApiException>().having((e) => e.code, 'code', code));

void main() {
  late LocalStore store;
  late UserSettings userSettings;
  late AccountApi api;
  late AccountController account;
  late AccountSession? stored;
  late String accountId;
  late String token;
  late FutureOr<http.Response> Function(http.Request) handle;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    userSettings = UserSettings(store);
    await userSettings.initialize();
    stored = null;
    accountId = _id;
    token = _token;
    api = AccountApi(
      baseUrl: 'https://api.notifai.test/api',
      webBaseUrl: 'https://notifai.test/app',
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/auth/login') {
          return _json(
            {'id': accountId, 'username': 'tester', 'displayName': 'Tester'},
            headers: {'set-cookie': 'notifai_session=$token; HttpOnly; Secure'},
          );
        }
        if (path == '/api/me/settings') {
          return _json(
            {'schemaVersion': 1, 'revision': 0, 'settings': null},
            headers: {'etag': '"0"'},
          );
        }
        expect(request.url.origin, 'https://api.notifai.test');
        expect(request.headers['cookie'], 'notifai_session=$token');
        expect(request.headers['x-notifai-account'], accountId);
        expect(request.headers['if-match'], isNull);
        expect(
          request.headers['origin'],
          request.method == 'GET' ? null : 'https://notifai.test',
        );
        return handle(request);
      }),
    );
    account = AccountController(
      api: api,
      settings: userSettings,
      readSession: () async => stored,
      writeSession: (value) async => stored = value,
      openBrowser: (_) async {},
    );
  });

  tearDown(() async {
    account.dispose();
    userSettings.dispose();
    await store.close();
  });

  test('opt-in and reasoned feedback use account-bound routes without eager list loading', () async {
    final requests = <String>[];
    final settingsReady = Completer<http.Response>();
    var optedIn = false;
    handle = (request) {
      final path = request.url.path;
      requests.add('${request.method} $path');
      if (path == _settings && request.method == 'GET') {
        return optedIn ? _preferences(true) : settingsReady.future;
      }
      if (path == _settings) {
        expect(jsonDecode(request.body), {'enabled': true});
        optedIn = true;
        return _preferences(true);
      }
      if (path == _items) return _candidates('a');
      if (path == _query) {
        expect(jsonDecode(request.body), {
          'ids': ['a', 'b'],
        });
        return _json({
          'enabled': true,
          'items': {'b': 'not_interested'},
        });
      }
      if (path == '$_feedback/a') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final interest = body['interest'] as String?;
        expect(
          body,
          interest == null
              ? {'interest': null}
              : {
                  'interest': 'not_interested',
                  'reasons': {
                    'source': true,
                    'categories': ['scholarship'],
                    'keyword': '奖学金',
                    'other': true,
                  },
                },
        );
        return _interest(interest);
      }
      throw StateError('Unexpected request: $path');
    };
    final rec = account.recommendations;
    await rec.loadSettings();
    await rec.refreshRecommendations();
    expect(requests, isEmpty);
    await account.signIn('tester', 'password');
    expect(rec.signedIn, isTrue);
    expect(requests, isEmpty);
    final first = rec.loadSettings();
    final second = rec.loadSettings(force: true);
    settingsReady.complete(_preferences(false));
    await Future.wait([first, second]);
    expect(rec.preferences, (
      available: true,
      enabled: false,
      generation: _generation,
    ));
    await rec.refreshRecommendations();
    await rec.loadFeedback(['a']);
    expect(requests, ['GET $_settings', 'GET $_settings']);
    await rec.setEnabled(true);
    expect(requests, ['GET $_settings', 'GET $_settings', 'PUT $_settings']);
    await rec.refreshRecommendations();
    expect(rec.items.single.id, 'a');
    final items = rec.items;
    await rec.loadFeedback(['a', 'a', 'b']);
    expect(rec.isDismissedForFeed('b'), isTrue);
    await rec.saveFeedback(
      'a',
      RecommendationInterest.notInterested,
      reasons: const RecommendationReasons(
        source: true,
        categories: ['scholarship'],
        keyword: '奖学金',
        other: true,
      ),
    );
    expect(rec.interest('a'), RecommendationInterest.notInterested);
    expect(rec.isDismissedForFeed('a'), isFalse);
    expect(rec.items, same(items));
    rec.beginFeedRefresh();
    expect(rec.isDismissedForFeed('a'), isTrue);
    await rec.saveFeedback('a', null);
    expect(rec.interest('a'), isNull);
    expect(rec.isDismissedForFeed('a'), isFalse);
    expect(requests, [
      'GET $_settings',
      'GET $_settings',
      'PUT $_settings',
      'GET $_settings',
      'GET $_items',
      'POST $_query',
      'PUT $_feedback/a',
      'PUT $_feedback/a',
    ]);
  });

  test('推荐仅接受公开的完整截止投影，拒绝额外键和局部损坏', () async {
    final stage = {
      'occurrenceId': 'a' * 32,
      'label': '报名',
      'date': '2028-02-29',
      'time': '10:00',
      'audience': null,
    };
    Future<RecommendationList> load(Object? projection) {
      handle = (_) => _json(
        {
          'source': 'fallback',
          'items': [
            {..._notice('a'), 'deadlineOccurrences': projection},
          ],
        },
        headers: {_reasons: 'recent'},
      );
      return api.getRecommendations(_token, _id, generation: _generation);
    }

    expect(
      (await load([stage])).items.single.deadlineOccurrences.single.label,
      '报名',
    );
    final midnight = (await load([
      {...stage, 'time': '24:00', 'sessionId': 'b' * 32, 'before': false},
    ])).items.single.deadlineOccurrences.single;
    expect(midnight.instant, DateTime.utc(2028, 2, 29, 16));
    for (final bad in [
      null,
      [stage, stage],
      [
        {...stage, 'private': true},
      ],
      [
        {...stage, 'time': '24:01'},
      ],
      [
        {...stage, 'date': '2028-02-30'},
      ],
    ]) {
      await expectLater(load(bad), _apiError('INVALID_RESPONSE'));
    }
  });

  test(
    'malformed wire results never become preferences, notices or feedback',
    () async {
      late http.Response response;
      handle = (_) => response;
      response = _json(
        {'available': true, 'enabled': false},
        headers: {'etag': '"0"'},
      );
      await expectLater(
        api.getRecommendationSettings(_token, _id),
        _apiError('INVALID_RESPONSE'),
      );
      response = _preferences(false);
      await expectLater(
        api.putRecommendationSettings(
          _token,
          _id,
          true,
          generation: _generation,
        ),
        _apiError('INVALID_RESPONSE'),
      );
      for (final bad in [
        {'source': 'remote', 'items': []},
        {
          'source': null,
          'items': [_notice('a')],
        },
        {'source': 'gorse', 'items': []},
        {
          'source': 'fallback',
          'items': [_notice('a'), _notice('b'), _notice('c'), _notice('d')],
        },
        {
          'source': 'fallback',
          'items': [_notice('a'), _notice('a')],
        },
        {
          'source': 'fallback',
          'items': [
            {..._notice('a'), 'publishDate': '2026-09-01T08:00:00Z'},
          ],
        },
        {
          'source': 'fallback',
          'items': [
            {..._notice('a'), 'private': true},
          ],
        },
        {'source': 'fallback', 'items': [], 'total': 0},
      ]) {
        response = _json(bad);
        await expectLater(
          api.getRecommendations(_token, _id, generation: _generation),
          _apiError('INVALID_RESPONSE'),
        );
      }
      for (final bad in [
        {
          'enabled': true,
          'items': {'b': 'interested'},
        },
        {
          'enabled': true,
          'items': {'a': 'neutral'},
        },
        {
          'enabled': false,
          'items': {'a': 'interested'},
        },
        {'enabled': true, 'feedback': {}},
      ]) {
        response = _json(bad);
        await expectLater(
          api.queryRecommendationFeedback(_token, _id, [
            'a',
          ], generation: _generation),
          _apiError('INVALID_RESPONSE'),
        );
      }
      response = _json({'enabled': true, 'other': null});
      await expectLater(
        api.putRecommendationFeedback(
          _token,
          _id,
          'a',
          null,
          generation: _generation,
        ),
        _apiError('INVALID_RESPONSE'),
      );
      handle = (_) => fail('Invalid input must never reach the account API');
      await expectLater(
        api.queryRecommendationFeedback(_token, _id, [
          'a',
          'a',
        ], generation: _generation),
        _apiError('INVALID_INPUT'),
      );
      await expectLater(
        api.putRecommendationFeedback(
          _token,
          _id,
          '../a',
          null,
          generation: _generation,
        ),
        _apiError('INVALID_INPUT'),
      );
      await expectLater(
        api.putRecommendationFeedback(
          _token,
          _id,
          'a',
          RecommendationInterest.interested,
          generation: _generation,
          reasons: const RecommendationReasons(other: true),
        ),
        _apiError('INVALID_INPUT'),
      );
      await expectLater(
        api.putRecommendationFeedback(
          _token,
          _id,
          'a',
          RecommendationInterest.notInterested,
          generation: _generation,
          reasons: RecommendationReasons(keyword: '😀' * 41),
        ),
        _apiError('INVALID_INPUT'),
      );
    },
  );

  test('feedback queries batch and deduplicate, and late reads cannot override a write or undo', () async {
    final delayed = Completer<http.Response>();
    final queries = <List<String>>[];
    handle = (request) {
      final body = request.body.isEmpty
          ? null
          : jsonDecode(request.body) as Map<String, dynamic>;
      switch (request.url.path) {
        case _settings:
          return _preferences(true);
        case _query:
          final ids = (body!['ids'] as List).cast<String>();
          queries.add(ids);
          if (queries.length == 3) return delayed.future;
          return _json({
            'enabled': true,
            'items': {if (ids.contains('n0')) 'n0': 'not_interested'},
          });
        case '$_feedback/n0' || '$_feedback/n1':
          return _interest(body!['interest'] as String?);
        default:
          throw StateError('Unexpected request: ${request.url.path}');
      }
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.loadSettings();
    final first = rec.loadFeedback(List.generate(501, (i) => 'n$i'));
    final overlapping = rec.loadFeedback(['n100', 'n500', 'n100']);
    await Future.wait([first, overlapping]);
    expect(queries.map((ids) => ids.length), [500, 1]);
    expect(queries.expand((ids) => ids).toSet().length, 501);
    expect(rec.isDismissedForFeed('n0'), isTrue);
    final stale = rec.loadFeedback(['n0', 'n1'], force: true);
    await rec.saveFeedback('n0', null);
    await rec.saveFeedback('n1', RecommendationInterest.interested);
    delayed.complete(
      _json({
        'enabled': true,
        'items': {'n0': 'not_interested', 'n1': 'not_interested'},
      }),
    );
    await stale;
    expect(rec.interest('n0'), isNull);
    expect(rec.interest('n1'), RecommendationInterest.interested);
  });

  test(
    'a dismissal confirmed after feed refresh is not retained in the new feed',
    () async {
      final reply = Completer<http.Response>();
      handle = (request) => switch (request.url.path) {
        _settings => _preferences(true),
        '$_feedback/a' => reply.future,
        _ => throw StateError('Unexpected request: ${request.url.path}'),
      };
      await account.signIn('tester', 'password');
      final rec = account.recommendations;
      await rec.loadSettings();
      final save = rec.saveFeedback('a', RecommendationInterest.notInterested);
      expect(rec.isDismissedForFeed('a'), isFalse);
      rec.beginFeedRefresh();
      reply.complete(_interest('not_interested'));
      await save;
      expect(rec.isDismissedForFeed('a'), isTrue);
    },
  );

  test('opt-out supersedes pending settings, list, feedback query and write responses', () async {
    final lateSettings = Completer<http.Response>();
    final lateItems = Completer<http.Response>();
    final lateQuery = Completer<http.Response>();
    final lateFeedback = Completer<http.Response>();
    final disable = Completer<http.Response>();
    final listStarted = Completer<void>();
    var delaySettings = false;
    var delay = false;
    handle = (request) => switch (request.url.path) {
      _settings when request.method == 'PUT' => disable.future,
      _settings => delaySettings ? lateSettings.future : _preferences(true),
      _items when delay => () {
        listStarted.complete();
        return lateItems.future;
      }(),
      _items => _candidates('initial'),
      _query =>
        delay
            ? lateQuery.future
            : _json({
                'enabled': true,
                'items': {'initial': 'interested'},
              }),
      '$_feedback/a' => lateFeedback.future,
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.refreshRecommendations();
    await rec.loadFeedback(['initial']);
    expect(rec.items.single.id, 'initial');
    delay = true;
    final list = rec.refreshRecommendations();
    await listStarted.future;
    delaySettings = true;
    final readSettings = rec.loadSettings(force: true);
    final query = rec.loadFeedback(['a']);
    final write = expectLater(
      rec.saveFeedback('a', RecommendationInterest.interested),
      throwsStateError,
    );
    final turningOff = rec.setEnabled(false);
    expect(rec.enabled, isFalse);
    expect(rec.items, isEmpty);
    expect(rec.interest('initial'), isNull);
    disable.complete(_preferences(false));
    await turningOff;
    lateSettings.complete(_preferences(true));
    lateItems.complete(_candidates('late'));
    lateQuery.complete(
      _json({
        'enabled': true,
        'items': {'a': 'not_interested'},
      }),
    );
    lateFeedback.complete(_interest('interested'));
    await Future.wait([readSettings, list, query, write]);
    expect(rec.preferences, (
      available: true,
      enabled: false,
      generation: _generation,
    ));
    expect(rec.settingsError, isNull);
    expect(rec.items, isEmpty);
    expect(rec.interest('a'), isNull);
    expect(rec.savingFeedback('a'), isFalse);
  });

  test(
    'failed opt-out rechecks state without restoring old recommendations',
    () async {
      var available = true;
      handle = (request) => switch (request.url.path) {
        _settings when request.method == 'PUT' => _json({
          'detail': 'ACCOUNT_STORAGE_UNAVAILABLE',
        }, status: 503),
        _settings => _preferences(true, available: available),
        _items => _candidates('a'),
        _query => _json({
          'enabled': true,
          'items': {'a': 'not_interested'},
        }),
        _ => throw StateError('Unexpected request: ${request.url.path}'),
      };
      await account.signIn('tester', 'password');
      final rec = account.recommendations;
      await rec.refreshRecommendations();
      await rec.loadFeedback(['a']);
      expect(rec.isDismissedForFeed('a'), isTrue);
      await rec.setEnabled(false);
      expect(rec.settingsError, isNotNull);
      expect(rec.revokePending, isTrue);
      expect(rec.items, isEmpty);
      expect(rec.interest('a'), isNull);
      available = false;
      await rec.loadSettings(force: true);
      expect(rec.preferences, (
        available: false,
        enabled: true,
        generation: _generation,
      ));
      // A pending opt-out stays pending while the server still says enabled.
      expect(rec.revokePending, isTrue);
      expect(rec.settingsError, contains('仍处于开启状态'));
      expect(rec.enabled, isFalse);
      expect(rec.items, isEmpty);
      expect(rec.interest('a'), isNull);
    },
  );

  test('云端偏好不可用时仍可撤回授权，且不提供开启', () async {
    var changes = 0;
    handle = (request) => switch (request.url.path) {
      _settings when request.method == 'PUT' => () {
        changes++;
        return _preferences(false, available: false);
      }(),
      _settings => _preferences(true, available: false),
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.loadSettings();
    expect(rec.preferences, (
      available: false,
      enabled: true,
      generation: _generation,
    ));
    expect(rec.enabled, isFalse);

    await rec.setEnabled(true);
    expect(changes, 0);
    expect(rec.preferences!.enabled, isTrue);

    await rec.setEnabled(false);
    expect(changes, 1);
    expect(rec.preferences, (
      available: false,
      enabled: false,
      generation: _generation,
    ));
    expect(rec.settingsError, isNull);
    expect(rec.revokePending, isFalse);
    expect(rec.enabled, isFalse);
  });

  test('关闭失败后重新核实仍为开启时继续暂停，并可重试关闭', () async {
    var failing = true;
    var writes = 0;
    handle = (request) => switch (request.url.path) {
      _settings when request.method == 'PUT' => () {
        writes++;
        return failing
            ? _json({'detail': 'ACCOUNT_STORAGE_UNAVAILABLE'}, status: 503)
            : _preferences(false);
      }(),
      _settings => _preferences(true),
      _items => _candidates('a'),
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.refreshRecommendations();
    expect(rec.items.single.id, 'a');

    await rec.setEnabled(false);
    expect(writes, 1);
    expect(rec.revokePending, isTrue);
    expect(rec.preferences!.enabled, isTrue);
    expect(rec.settingsError, contains('仍处于开启状态'));
    expect(rec.enabled, isFalse);
    expect(rec.items, isEmpty);

    // Neither a re-read nor a refresh may resume recommendations.
    await rec.loadSettings(force: true);
    await rec.refreshRecommendations();
    expect(rec.revokePending, isTrue);
    expect(rec.enabled, isFalse);
    expect(rec.items, isEmpty);
    expect(writes, 1);

    failing = false;
    await rec.setEnabled(false);
    expect(writes, 2);
    expect(rec.revokePending, isFalse);
    expect(rec.settingsError, isNull);
    expect(rec.preferences, (
      available: true,
      enabled: false,
      generation: _generation,
    ));
  });

  test(
    'late responses after logout cannot affect a subsequent account',
    () async {
      final lateList = Completer<http.Response>();
      final lateQuery = Completer<http.Response>();
      final logout = Completer<http.Response>();
      final listStarted = Completer<void>();
      final queryStarted = Completer<void>();
      handle = (request) => switch (request.url.path) {
        _settings => _preferences(accountId == _id),
        _items => () {
          listStarted.complete();
          return lateList.future;
        }(),
        _query => () {
          queryStarted.complete();
          return lateQuery.future;
        }(),
        '/api/auth/logout' => logout.future,
        _ => throw StateError('Unexpected request: ${request.url.path}'),
      };
      await account.signIn('tester', 'password');
      final rec = account.recommendations;
      await rec.loadSettings();
      final list = rec.refreshRecommendations();
      final query = rec.loadFeedback(['a']);
      await Future.wait([listStarted.future, queryStarted.future]);
      final leaving = account.signOut();
      expect(rec.signedIn, isFalse);
      logout.complete(http.Response('', 204));
      await leaving;
      accountId = _nextId;
      token = _nextToken;
      await account.signIn('tester', 'password');
      await rec.loadSettings();
      lateList.complete(_candidates('old'));
      lateQuery.complete(_json({'detail': 'ACCOUNT_CHANGED'}, status: 409));
      await Future.wait([list, query]);
      expect(rec.signedIn, isTrue);
      expect(stored, (userId: _nextId, token: _nextToken));
      expect(rec.preferences, (
        available: true,
        enabled: false,
        generation: _generation,
      ));
      expect(rec.items, isEmpty);
    },
  );

  test(
    'a disabled feedback query clears data and rechecks the stored opt-in',
    () async {
      var remoteEnabled = true;
      var settingsReads = 0;
      handle = (request) => switch (request.url.path) {
        _settings => () {
          settingsReads++;
          return _preferences(remoteEnabled);
        }(),
        _items => _candidates('a'),
        _query => _json({
          'enabled': remoteEnabled,
          'items': {if (remoteEnabled) 'a': 'interested'},
        }),
        _ => throw StateError('Unexpected request: ${request.url.path}'),
      };
      await account.signIn('tester', 'password');
      final rec = account.recommendations;
      await rec.refreshRecommendations();
      await rec.loadFeedback(['a']);
      expect(rec.interest('a'), RecommendationInterest.interested);
      remoteEnabled = false;
      await rec.loadFeedback(['a'], force: true);
      expect(rec.enabled, isFalse);
      expect(rec.items, isEmpty);
      expect(rec.interest('a'), isNull);
      await rec.loadSettings();
      expect(rec.preferences, (
        available: true,
        enabled: false,
        generation: _generation,
      ));
      expect(settingsReads, 2);
    },
  );

  test('关闭响应丢失后立即隐藏，读回失败仅允许重新核实', () async {
    var reads = 0;
    var changes = 0;
    handle = (request) {
      if (request.url.path == _items) return _candidates('old');
      if (request.method == 'PUT') {
        changes++;
        throw http.ClientException('lost response');
      }
      if (++reads == 2) throw http.ClientException('offline');
      return _preferences(reads == 1);
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.refreshRecommendations();
    expect(rec.items.single.id, 'old');
    await rec.setEnabled(false);
    expect(rec.items, isEmpty);
    expect(rec.preferences, isNull);
    expect(rec.settingsError, contains('无法确认'));
    await rec.loadSettings(force: true);
    expect(rec.preferences!.enabled, isFalse);
    expect(rec.settingsError, isNull);
    expect(changes, 1);
  });

  test('授权代次冲突丢弃结果和反馈，仅重新读取设置，不重放操作', () async {
    final calls = <String>[];
    var generation = _generation;
    handle = (request) {
      final path = request.url.path;
      calls.add(path);
      if (path == _settings) return _preferences(true, generation: generation);
      if (path == _items) return _candidates('a');
      if (path == _query) {
        return _json({
          'enabled': true,
          'items': {'a': 'interested'},
        });
      }
      generation = _newGeneration;
      return _json({
        'detail': 'RECOMMENDATION_GENERATION_CONFLICT',
      }, status: 412);
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.refreshRecommendations();
    await rec.loadFeedback(['a']);
    expect(rec.interest('a'), RecommendationInterest.interested);
    expect(rec.reason('a'), RecommendationReason.recent);
    await expectLater(rec.saveFeedback('a', null), throwsStateError);
    expect(calls, [_settings, _items, _query, '$_feedback/a', _settings]);
    expect(rec.preferences!.generation, _newGeneration);
    expect(rec.items, isEmpty);
    expect(rec.interest('a'), isNull);
    expect(rec.reason('a'), isNull);
  });

  test('新授权与严格订阅替换旧列表，迟到候选不改变解释', () async {
    final modes = <String?>[];
    final generations = <String?>[];
    final delayed = Completer<http.Response>();
    final started = Completer<void>();
    http.Response list(String id) => _json(
      {
        'source': 'fallback',
        'items': [_notice(id)],
      },
      headers: {_generationHeader: _newGeneration, _reasons: 'source'},
    );
    handle = (request) {
      generations.add(request.headers[_generationHeader]);
      if (request.url.path == _settings) {
        return request.method == 'GET'
            ? _preferences(false)
            : _preferences(true, generation: _newGeneration);
      }
      modes.add(request.headers['x-notifai-recommendation-mode']);
      if (modes.length == 1) {
        started.complete();
        return delayed.future;
      }
      return list('strict');
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.loadSettings();
    await rec.setEnabled(true);
    final old = rec.loadRecommendations();
    await started.future;
    await rec.setStrict(true);
    delayed.complete(list('old'));
    await old;
    expect(modes, ['discover', 'strict']);
    expect(generations, [null, _generation, _newGeneration, _newGeneration]);
    expect(rec.items.single.id, 'strict');
    expect(rec.reason('strict'), RecommendationReason.source);
    expect(rec.reason('old'), isNull);
  });

  test('缺失、非法和错误代次不得成为授权或推荐数据', () async {
    handle = (_) => http.Response('{"available":true,"enabled":false}', 200);
    await expectLater(
      api.getRecommendationSettings(_token, _id),
      _apiError('INVALID_RESPONSE'),
    );
    handle = (_) => _preferences(true, generation: 'Z' * 32);
    await expectLater(
      api.getRecommendationSettings(_token, _id),
      _apiError('INVALID_RESPONSE'),
    );
    handle = (_) => _candidates('stale');
    await expectLater(
      api.getRecommendations(_token, _id, generation: _newGeneration),
      _apiError('RECOMMENDATION_GENERATION_CONFLICT'),
    );
    handle = (_) => _json(
      {
        'source': 'fallback',
        'items': [_notice('a')],
      },
      headers: {_reasons: 'unknown'},
    );
    await expectLater(
      api.getRecommendations(_token, _id, generation: _generation),
      _apiError('INVALID_RESPONSE'),
    );
  });

  test('首页刷新读取 Web 上新开启的推荐设置', () async {
    var remoteEnabled = false;
    handle = (request) => switch (request.url.path) {
      _settings => _preferences(remoteEnabled),
      _items when remoteEnabled => _candidates('new'),
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.refreshRecommendations();
    expect(rec.items, isEmpty);
    remoteEnabled = true;
    await rec.refreshRecommendations();
    expect(rec.items.single.id, 'new');
    remoteEnabled = false;
    await rec.refreshRecommendations();
    expect(rec.items, isEmpty);
  });

  Future<RecommendationController> mountSettings(WidgetTester tester) async {
    final rec = RecommendationController(
      api,
      settings: userSettings,
      onIdentityFailure: (_, _) {},
    );
    addTearDown(rec.dispose);
    rec.updateSession((userId: _id, token: _token));
    // Account requests only settle in a real async zone.
    await tester.runAsync(rec.loadSettings);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RecommendationSettingsSection(controller: rec),
          ),
        ),
      ),
    );
    await tester.pump();
    return rec;
  }

  Future<void> settleSettings(
    WidgetTester tester,
    RecommendationController rec,
  ) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(() async {
      for (var i = 0; i < 200 && rec.settingsBusy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('云端偏好不可用时仍可从开关撤回授权', (tester) async {
    var changes = 0;
    handle = (request) => switch (request.url.path) {
      _settings when request.method == 'PUT' => () {
        changes++;
        return _preferences(false, available: false);
      }(),
      _settings => _preferences(true, available: false),
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    final rec = await mountSettings(tester);
    expect(find.text('个性化推荐暂不可用；仍可关闭并清除兴趣反馈。'), findsOneWidget);
    expect(find.text('只推荐订阅范围内的通知'), findsNothing);

    await tester.tap(find.text('个性化通知推荐'));
    await tester.pumpAndSettle();
    expect(find.text('关闭个性化推荐？'), findsOneWidget);
    await tester.tap(find.text('确认关闭'));
    await settleSettings(tester, rec);

    expect(changes, 1);
    expect(rec.preferences!.enabled, isFalse);
    expect(find.text('重试关闭'), findsNothing);
  });

  testWidgets('关闭失败后重新核实仍为开启时暂停展示并提供重试关闭', (tester) async {
    var failing = true;
    var writes = 0;
    handle = (request) => switch (request.url.path) {
      _settings when request.method == 'PUT' => () {
        writes++;
        return failing
            ? _json({'detail': 'ACCOUNT_STORAGE_UNAVAILABLE'}, status: 503)
            : _preferences(false);
      }(),
      _settings => _preferences(true),
      _items => _candidates('a'),
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    final rec = await mountSettings(tester);
    await tester.runAsync(rec.loadRecommendations);
    expect(rec.items, isNotEmpty);

    await tester.tap(find.text('个性化通知推荐'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认关闭'));
    await settleSettings(tester, rec);

    expect(writes, 1);
    expect(rec.enabled, isFalse);
    expect(rec.items, isEmpty);
    expect(find.textContaining('推荐仍处于开启状态'), findsOneWidget);
    expect(find.text('重试关闭'), findsOneWidget);
    expect(find.text('只推荐订阅范围内的通知'), findsNothing);

    failing = false;
    await tester.tap(find.text('重试关闭'));
    await settleSettings(tester, rec);

    expect(writes, 2);
    expect(rec.revokePending, isFalse);
    expect(rec.settingsError, isNull);
    expect(find.text('重试关闭'), findsNothing);
  });

  test('an active account mismatch retires secure storage and prevents new recommendation requests', () async {
    var queries = 0;
    handle = (request) => switch (request.url.path) {
      _settings => _preferences(true),
      _query => () {
        queries++;
        return _json({'detail': 'ACCOUNT_CHANGED'}, status: 409);
      }(),
      _ => throw StateError('Unexpected request: ${request.url.path}'),
    };
    await account.signIn('tester', 'password');
    final rec = account.recommendations;
    await rec.loadSettings();
    final retired = Completer<void>();
    account.addListener(() {
      if (!account.busy &&
          account.status == AccountStatus.guest &&
          !retired.isCompleted) {
        retired.complete();
      }
    });
    await rec.loadFeedback(['a']);
    expect(rec.signedIn, isFalse);
    expect(account.user, isNull);
    await retired.future;
    expect(stored, isNull);
    expect(userSettings.accountMode, isFalse);
    await rec.loadFeedback(['a']);
    expect(queries, 1);
  });
}
