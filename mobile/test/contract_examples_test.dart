import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _base = 'https://app.invalid';
const _user = '11111111111111111111111111111111';
final _token = 'T' * 43;
final _file = File('../tests/fixtures/examples.json');
final _examples = validatedRecord(jsonDecode(_file.readAsStringSync()));
Map<String, dynamic> _wire(String name) => validatedRecord(_examples[name]);
Map<String, dynamic> _body(String name) => validatedRecord(_wire(name)['body']);

Matcher _error(String code) =>
    throwsA(isA<AccountApiException>().having((e) => e.code, 'code', code));

void main() {
  sqfliteFfiInit();
  test(
    'optional analysis metadata never weakens the light-card boundary',
    () async {
      final wire = _wire('ranked');
      final body = _body('ranked');
      final card = validatedRecord((body['items'] as List).first);
      final headers = Map<String, String>.from(wire['headers'] as Map);
      final generation = headers['x-notifai-recommendation-generation']!;
      for (final change in [
        {...card, 'internal': 'private'},
        {...card, 'cleanContent': 'full body'},
        {...card, 'revision': -1},
        {...card}..remove('cleanContent'),
      ]) {
        final client = MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(
              jsonEncode({
                ...body,
                'items': [change, ...(body['items'] as List).skip(1)],
              }),
            ),
            200,
            headers: headers,
          ),
        );
        addTearDown(client.close);
        final account = AccountApi(
          baseUrl: '$_base/api',
          webBaseUrl: _base,
          client: client,
        );
        addTearDown(account.dispose);
        await expectLater(
          account.getRecommendations(_token, _user, generation: generation),
          _error('INVALID_RESPONSE'),
        );
      }
    },
  );
  late String next;
  late http.Client transport;
  late AccountApi api;
  setUp(() {
    transport = MockClient((request) async {
      final wire = _wire(next);
      expect(request.url.path, wire['path']);
      expect(request.method, wire['method']);
      if (next == 'saved' || next == 'conflict') {
        expect(request.headers['if-match'], '"0"');
        expect(jsonDecode(request.body), {
          'schemaVersion': 1,
          'settings': _body('saved')['settings'],
        });
      }
      if (next == 'batch') expect(jsonDecode(request.body)['light'], isTrue);
      return http.Response.bytes(
        utf8.encode(jsonEncode(wire['body'])),
        wire['status'] as int,
        headers: {
          'content-type': 'application/json',
          ...Map<String, String>.from(wire['headers'] as Map),
        },
      );
    });
    api = AccountApi(
      baseUrl: '$_base/api',
      webBaseUrl: _base,
      client: transport,
    );
  });
  tearDown(() {
    api.dispose();
    transport.close();
  });

  test('the same response bytes are consumed when both checkouts exist', () {
    final override = Platform.environment['NOTIFAI_BACKEND'];
    final backend = override ?? '../../backend';
    if (override != null ||
        File('$backend/scripts/export_examples.py').existsSync()) {
      expect(
        _file.readAsStringSync(),
        File('$backend/contracts/examples.json').readAsStringSync(),
      );
    }
    final page = NoticePage.fromJson(_body('lightList'));
    expect(page.invalidItemCount, 0);
    expect(page.items.map((n) => n.id), ['course', 'exam', 'pending']);
    expect(page.items.every((n) => n.cleanContent.isEmpty), isTrue);
    expect(page.items.last.publishDate, isNull);
    expect(page.items.last.originUrl, isEmpty);
    expect(page.items.first.categories, ['course_selection', 'exam']);
    final calendar = CalendarResult.fromJson(_body('calendar'));
    expect(calendar.entries.single.deadline, '2026-11-10');
    expect(calendar.truncated, isTrue);
    expect(calendar.nextCursor, isNotEmpty);
    expect(calendar.total, 2);
    final stages = (_body('stages')['items'] as List)
        .map(DeadlineEntry.fromJson)
        .toList();
    final multi = CalendarResult.fromJson(_body('stageCalendar'))
        .entries
        .single;
    expect(stages.map((item) => item.id), ['course', 'course']);
    expect(stages.map((item) => item.key).toSet(), hasLength(2));
    expect(stages.map((item) => item.deadlineTime), ['17:00', null]);
    expect(DeadlineEntry.compare(stages.first, stages.last), lessThan(0));
    expect(multi.deadline, '2026-11-09');
    expect(multi.deadlineOccurrences.map((item) => item.label), [
      '报名',
      '材料提交',
      '院系审核',
    ]);
    expect(
      multi.deadlineOccurrences.skip(1).map((item) => item.occurrenceId),
      stages.map((item) => item.occurrenceId),
    );
    expect(
      (_body('deadlines')['items'] as List)
          .map(DeadlineEntry.fromJson)
          .map((e) => e.id),
      ['course', 'exam'],
    );
  });

  test(
    'light batch does not erase cached detail or turn missing into unknown',
    () async {
      final store = await LocalStore.open(
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      addTearDown(store.close);
      final repo = NoticeRepository(
        baseUrl: '$_base/api',
        store: store,
        client: transport,
      );
      addTearDown(repo.dispose);
      next = 'detail';
      final detail = await repo.detail('course');
      expect(detail.cleanContent, contains('学生证'));
      expect(detail.revision, 1);
      expect(detail.attachments.single.name, '课表.pdf');
      next = 'batch';
      final batch = await repo.batch(['course', 'missing'], light: true);
      expect(batch.single.cleanContent, isEmpty);
      expect(batch.missing, {'missing'});
      expect(batch.unknown, isEmpty);
      expect(
        (await repo.cachedDetail('course'))!.value.cleanContent,
        detail.cleanContent,
      );
    },
  );

  test(
    'empty, save, reload and stale settings use real ETags, not device fields',
    () async {
      next = 'empty';
      final empty = await api.getSettings(_token, _user);
      expect(empty.revision, 0);
      expect(empty.settings, isNull);
      final cloud = _body('saved')['settings'] as Map<String, dynamic>;
      expect(cloud.containsKey('importantIds'), isFalse);
      final local = parseCloudSettings(cloud)
          .copyWith(importantIds: ['course'], readIds: ['exam']);
      expect(projectCloudSettings(local), cloud);
      next = 'saved';
      final saved = await api.putSettings(_token, _user, 0, local);
      expect(saved.revision, 1);
      next = 'restored';
      expect(
        projectCloudSettings((await api.getSettings(_token, _user)).settings!),
        cloud,
      );
      next = 'conflict';
      await expectLater(
        api.putSettings(_token, _user, 0, local),
        _error('REVISION_CONFLICT'),
      );
      for (final key in ['unauthorized', 'accountChanged']) {
        next = key;
        await expectLater(
          api.getSettings(_token, _user),
          _error(_body(key)['detail'] as String),
        );
      }
    },
  );

  test('recommendations accept optional NoticeItem metadata but enforce consent generations', () async {
    next = 'consent';
    final off = await api.getRecommendationSettings(_token, _user);
    expect(off.enabled, isFalse);
    next = 'disabled';
    expect(
      (await api.getRecommendations(
        _token,
        _user,
        generation: off.generation,
      )).items,
      isEmpty,
    );
    next = 'enabled';
    final active = await api.putRecommendationSettings(
      _token,
      _user,
      true,
      generation: off.generation,
    );
    expect(active.generation, isNot(off.generation));
    next = 'staleGeneration';
    await expectLater(
      api.getRecommendations(_token, _user, generation: off.generation),
      _error('RECOMMENDATION_GENERATION_CONFLICT'),
    );
    next = 'ranked';
    final result = await api.getRecommendations(
      _token,
      _user,
      generation: active.generation,
    );
    expect(result.source, RecommendationSource.fallback);
    expect(result.items.map((e) => e.id), ['exam', 'pending']);
    expect(result.items.first.sourceId, 'teach');
    expect(result.reasons['exam'], RecommendationReason.deadline);
    next = 'feedback';
    await api.putRecommendationFeedback(
      _token,
      _user,
      'exam',
      RecommendationInterest.interested,
      generation: active.generation,
    );
    next = 'interests';
    final interests = await api.queryRecommendationFeedback(_token, _user, [
      'exam',
    ], generation: active.generation);
    expect(interests.items, {'exam': RecommendationInterest.interested});
  });
}
