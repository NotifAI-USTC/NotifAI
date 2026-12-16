import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/feeds_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _owner = '11111111111111111111111111111111';
const _id = '22222222222222222222222222222222';
const _path =
    '/api/me/calendar-feeds/private/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.ics';
const _feed = <String, dynamic>{
  'id': _id,
  'scope': 'starred',
  'kind': 'all',
  'days': 30,
  'source': null,
  'category': null,
  'keyword': null,
  'createdAt': '2026-01-01T00:00:00Z',
  'expiresAt': '2027-01-01T00:00:00Z',
};

void main() {
  late LocalStore store;
  late NoticeRepository repository;
  final invalid = throwsA(isA<DataValidationException>());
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

  test('公开链接只带明确选择的条件，Atom 不带日历选项，预览与实际范围一致', () {
    final api = FeedsApi(repository);
    final all = api.publicLinks(FeedOptions());
    expect(all.atom.toString(), 'https://api.example.org/prefix/api/atom.xml');
    expect(
      all.ics.toString(),
      'https://api.example.org/prefix/api/calendar.ics?kind=all&days=30',
    );
    final options = FeedOptions(
      source: 'partner:api:campus:office',
      category: 'exam',
      keyword: '  英语 & C++  ',
      kind: FeedKind.deadline,
      days: 90,
    );
    final urls = api.publicLinks(options);
    const selectors = {
      'source': 'partner:api:campus:office',
      'category': 'exam',
      'keyword': '英语 & C++',
    };
    expect(urls.atom.queryParameters, selectors);
    expect(urls.ics.queryParameters, {
      ...selectors,
      'kind': 'deadline',
      'days': '90',
    });
    expect(
      options.preview({options.source: '教务处'}),
      '教务处 · 考试安排 · 关键词「英语 & C++」',
    );
    expect(options.calendar, '仅截止日期 · 前后各 90 天');
  });

  test('拒绝无效来源、私密链接、控制字符和超范围条件', () {
    for (final keyword in [_path, '考试\n报名', 'A' * 129]) {
      expect(() => FeedOptions(keyword: keyword), invalid);
    }
    expect(() => FeedOptions(source: 'x&scope=starred'), invalid);
    expect(() => FeedOptions(category: 'unknown'), invalid);
    for (final days in [0, 91]) {
      expect(() => FeedOptions(days: days), invalid);
    }
  });

  test('私有日历请求绑定账号，创建路径只从服务站点解析，撤销先校验编号', () async {
    var calls = 0;
    final api = FeedsApi(
      repository,
      calendar: (owner, {create, revokeId}) async {
        expect(owner, _owner);
        calls++;
        if (create != null) {
          expect(create, {
            'scope': 'filtered',
            'kind': 'campus',
            'days': 7,
            'keyword': '讲座',
          });
          return {..._feed, ...create, 'path': _path};
        }
        if (revokeId != null) {
          expect(revokeId, _id);
          return null;
        }
        return {
          'items': [_feed],
        };
      },
    );
    final feeds = await api.list(_owner);
    expect(feeds.single.scope, FeedScope.starred);
    expect(feeds.single.expiresAt, DateTime.utc(2027));
    final issued = await api.create(
      _owner,
      FeedScope.filtered,
      FeedOptions(kind: FeedKind.campus, days: 7, keyword: '讲座'),
    );
    expect(issued.url.toString(), 'https://api.example.org$_path');
    expect(issued.item.options.keyword, '讲座');
    await api.revoke(_owner, issued.item.id);
    await expectLater(api.revoke(_owner, '../escape'), invalid);
    await expectLater(api.list('guest'), invalid);
    expect(calls, 3);
  });

  test('列表禁止凭据、重复编号、无效期限或选择器，创建必须回显原条件', () async {
    Object? response;
    final api = FeedsApi(
      repository,
      calendar: (owner, {create, revokeId}) async => response,
    );
    for (final rows in [
      [_feed, _feed],
      List.filled(101, _feed),
      for (final entry in [
        {'path': _path},
        {'keyword': ''},
        {'source': 123},
        {'category': 'invalid'},
        {'scope': 'unknown'},
        {'kind': 'unknown'},
        {'days': 1.5},
        {'id': 'bad'},
        {'expiresAt': _feed['createdAt']},
        {'createdAt': '2026-02-30T00:00:00Z'},
      ])
        [
          {..._feed, ...entry},
        ],
    ]) {
      response = {'items': rows};
      await expectLater(api.list(_owner), invalid);
    }
    for (final entry in [
      {'path': 'https://evil.example$_path'},
      {'path': '$_path?x=1'},
      {'path': '/api/me/calendar-feeds/private/short.ics'},
      {'scope': 'filtered'},
      {'kind': 'deadline'},
      {'days': 31},
      {'source': 'teach'},
      {'keyword': '其他'},
    ]) {
      response = {..._feed, 'path': _path, ...entry};
      await expectLater(
        api.create(_owner, FeedScope.starred, FeedOptions()),
        invalid,
      );
    }
    response = {'unexpected': true};
    await expectLater(api.revoke(_owner, _id), invalid);
  });

  test('重新检索完整传递日期与筛选条件，不带账号凭据，并核对查询回显', () async {
    var echo = '竞赛';
    final api = FeedsApi(
      repository,
      client: MockClient((request) async {
        expect(request.url.path, '/prefix/api/discovery/search');
        expect(request.url.queryParameters, {
          'q': '竞赛',
          'sourceId': 'teach',
          'category': 'competition',
          'dateFrom': '2026-01-02',
          'deadlineTo': '2026-02-03',
          'openOnly': 'true',
          'limit': '20',
        });
        expect(request.headers.containsKey('Cookie'), isFalse);
        expect(request.headers.containsKey('X-NotifAI-Account'), isFalse);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'query': echo,
              'truncated': false,
              'items': [
                {
                  'id': 'notice-1',
                  'title': '竞赛报名',
                  'source': '教务处',
                  'publishDate': '2026-01-03',
                },
              ],
            }),
          ),
          200,
        );
      }),
    );
    final query = SearchRule(
      keyword: '竞赛',
      sourceId: 'teach',
      category: 'competition',
      dateFrom: '2026-01-02',
      deadlineTo: '2026-02-03',
      openOnly: true,
    );
    expect((await api.search(query)).items.single.title, '竞赛报名');
    echo = '其他';
    await expectLater(api.search(query), invalid);
  });
}
