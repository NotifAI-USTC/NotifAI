import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const actionId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const sessionId = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const otherSessionId = 'cccccccccccccccccccccccccccccccc';
const otherActionId = 'dddddddddddddddddddddddddddddddd';
const noticeId = 'notice-1';

Map<String, Object?> actionJson({
  String id = actionId,
  String session = sessionId,
  String kind = 'registration',
  String date = '2026-12-21',
  String time = '17:00',
  String verification = 'explicit',
  String status = 'active',
  String evidence = '报名截止 2026 年 12 月 21 日 17:00',
  bool before = false,
}) => {
  'id': id,
  'sessionId': session,
  'noticeId': noticeId,
  'kind': kind,
  'label': '报名',
  'audience': '全体本科生',
  'date': date,
  'time': time,
  'startDate': '',
  'startTime': '',
  'endDate': '',
  'endTime': '',
  'verification': verification,
  'status': status,
  'evidence': evidence,
  'reason': '',
  'previousDate': '',
  'previousTime': '',
  'version': 1,
  'capacityLimited': false,
  'before': before,
};

Map<String, Object?> sessionJson({
  String id = sessionId,
  String status = 'active',
  List<Map<String, Object?>>? actions,
}) => {
  'noticeId': noticeId,
  'source': '教务处',
  'sourceId': 'teach',
  'originUrl': 'https://www.ustc.edu.cn/notice/1',
  'id': id,
  'title': '选课安排',
  'publishDate': '2026-12-14',
  'category': '',
  'campus': '',
  'location': '',
  'mode': '',
  'organizer': '',
  'speaker': '',
  'cover': 'https://evil.example/poster.png',
  'registration': '',
  'audience': '',
  'status': status,
  'actions': actions ?? [actionJson()],
  'sources': [
    {
      'noticeId': noticeId,
      'source': '教务处',
      'sourceId': 'teach',
      'originUrl': 'https://www.ustc.edu.cn/notice/1',
    },
  ],
  'updatedAt': '2026-12-15T00:00:00Z',
};

void main() {
  late LocalStore store;
  late NoticeRepository repository;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    repository = NoticeRepository(
      store: store,
      baseUrl: 'https://api.example.org/prefix/api',
    );
  });
  tearDown(() async {
    repository.dispose();
    await store.close();
  });

  ScheduleApi apiReturning(Object? body, {int status = 200, List<Uri>? seen}) =>
      ScheduleApi(
        repository,
        client: MockClient((request) async {
          seen?.add(request.url);
          return http.Response.bytes(utf8.encode(jsonEncode(body)), status);
        }),
      );

  test('parses verified actions and keeps untrusted links out', () async {
    final seen = <Uri>[];
    final api = apiReturning({
      'items': [sessionJson()],
      'total': 1,
    }, seen: seen);
    final sessions = await api.forNotice(noticeId);
    expect(seen.single.path, '/prefix/api/schedule/notice/$noticeId');
    final session = sessions.single;
    expect(session.id, sessionId);
    expect(session.cover, isEmpty);
    expect(session.actions.single.label, '报名');
    expect(scheduleActionable(session.actions.single), isTrue);
    expect(session.action(actionId)?.time, '17:00');
    api.close();
  });

  test(
    'only explicit or verified active actions with a date are actionable',
    () {
      ScheduleAction build({
        String verification = 'explicit',
        String status = 'active',
        String date = '2026-12-21',
      }) => ScheduleAction.fromJson(
        actionJson(verification: verification, status: status, date: date),
      );
      expect(scheduleActionable(build()), isTrue);
      expect(scheduleActionable(build(verification: 'verified')), isTrue);
      expect(scheduleActionable(build(verification: 'inferred')), isFalse);
      expect(scheduleActionable(build(verification: 'conflict')), isFalse);
      expect(scheduleActionable(build(status: 'cancelled')), isFalse);
      expect(scheduleActionable(build(date: '')), isFalse);
    },
  );

  test(
    'rejects an actionable action without evidence or from another session',
    () {
      expect(
        () => ScheduleAction.fromJson(actionJson(evidence: ' ')),
        throwsA(isA<DataValidationException>()),
      );
      expect(
        () => ScheduleSession.fromJson(
          sessionJson(actions: [actionJson(session: otherSessionId)]),
        ),
        throwsA(isA<DataValidationException>()),
      );
      expect(
        () => ScheduleSession.fromJson(
          sessionJson(
            status: 'cancelled',
            actions: [actionJson(status: 'active')],
          ),
        ),
        throwsA(isA<DataValidationException>()),
      );
      expect(
        () => ScheduleSession.fromJson(
          sessionJson(actions: [actionJson(date: '2026-02-30')]),
        ),
        throwsA(isA<DataValidationException>()),
      );
    },
  );

  test(
    'rejects duplicate sessions, foreign actions and short totals',
    () async {
      final duplicate = apiReturning({
        'items': [sessionJson(), sessionJson()],
        'total': 2,
      });
      await expectLater(
        duplicate.forNotice(noticeId),
        throwsA(isA<DataValidationException>()),
      );
      duplicate.close();
      final foreign = apiReturning({
        'items': [
          sessionJson(actions: [actionJson()]),
          sessionJson(
            id: otherSessionId,
            actions: [
              {...actionJson(id: otherActionId), 'noticeId': 'notice-2'},
            ],
          ),
        ],
        'total': 2,
      });
      await expectLater(
        foreign.sessions(from: '2026-12-01', to: '2026-12-31'),
        throwsA(isA<DataValidationException>()),
      );
      foreign.close();
      final short = apiReturning({
        'items': [sessionJson()],
        'total': 0,
      });
      await expectLater(
        short.sessions(limit: 10, offset: 0),
        throwsA(isA<DataValidationException>()),
      );
      short.close();
    },
  );

  test('sends session filters and builds the activity feed link', () async {
    final seen = <Uri>[];
    final api = apiReturning({'items': [], 'total': 0}, seen: seen);
    final result = await api.sessions(
      from: '2026-12-01',
      to: '2026-12-31',
      campus: '东校区',
      limit: 50,
      offset: 10,
    );
    expect(result.items, isEmpty);
    expect(result.total, 0);
    expect(seen.single.path, '/prefix/api/schedule/sessions');
    expect(seen.single.queryParameters, {
      'from': '2026-12-01',
      'to': '2026-12-31',
      'campus': '东校区',
      'limit': '50',
      'offset': '10',
    });
    expect(
      api.sessionFeedUrl().toString(),
      'https://api.example.org/prefix/api/schedule/events.ics',
    );
    expect(
      api.sessionFeedUrl(sessionId).toString(),
      'https://api.example.org/prefix/api/schedule/events.ics?id=$sessionId',
    );
    expect(() => api.sessions(limit: 501), throwsA(isA<ApiException>()));
    api.close();
  });

  test('reports a failed request without leaking the response', () async {
    final api = apiReturning({'detail': 'internal'}, status: 503);
    await expectLater(api.forNotice(noticeId), throwsA(isA<ApiException>()));
    api.close();
  });
}
