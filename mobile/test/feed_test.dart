import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/state/notice_feed.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late LocalStore store;
  late UserSettings settings;
  late HttpServer server;
  late NoticeRepository repository;
  NoticeFeed? feed;
  late Future<void> Function(HttpRequest) handle;
  Notice notice(String id, String title) => Notice(
    id: id,
    title: title,
    source: '教务处',
    publishDate: '2026-10-30',
    originUrl: 'https://ustc.edu.cn/$id',
  );
  void respond(
    HttpRequest request,
    List<Notice> items,
    int total, {
    int status = 200,
  }) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'items': items.map((n) => n.toJson()).toList(),
        'total': total,
        'nextCursor': null,
      }),
    );
    unawaited(request.response.close());
  }

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => unawaited(handle(request)));
    repository = NoticeRepository(
      store: store,
      baseUrl: 'http://127.0.0.1:${server.port}/api',
    );
  });
  tearDown(() async {
    feed?.dispose();
    feed = null;
    settings.dispose();
    repository.dispose();
    await server.close(force: true);
    await store.close();
  });
  test('普通搜索保留仅正文命中的轻量结果，跨页及离线恢复不丢失', () async {
    await settings.update(settings.value.copyWith(blacklistKeywords: ['屏蔽']));
    final records = [
      Notice(
        id: 'body-1',
        title: '第一项办理安排',
        source: '教务处',
        publishDate: '2026-10-30',
        originUrl: 'https://ustc.edu.cn/body-1',
        cleanContent: '正文中的量子芯片实验室安排。',
      ),
      Notice(
        id: 'blocked',
        title: '屏蔽通知',
        source: '教务处',
        publishDate: '2026-10-30',
        originUrl: 'https://ustc.edu.cn/blocked',
        cleanContent: '量子芯片实验室安排。',
      ),
      Notice(
        id: 'body-2',
        title: '第二项办理安排',
        source: '教务处',
        publishDate: '2026-10-29',
        originUrl: 'https://ustc.edu.cn/body-2',
        cleanContent: '量子芯片实验室安排。',
      ),
    ];
    var offline = false;
    final requests = <Uri>[];
    handle = (request) async {
      requests.add(request.uri);
      if (offline) {
        respond(request, [], 0, status: 503);
        return;
      }
      final word = request.uri.queryParameters['keyword'] ?? '';
      final matches = records
          .where(
            (n) => '${n.title} ${n.source} ${n.aiSummary} ${n.cleanContent}'
                .contains(word),
          )
          .toList();
      final next = request.uri.queryParameters['cursor'] != null;
      final page = next ? matches.skip(2) : matches.take(2);
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'items': page
              .map((n) => {...n.toJson(), 'cleanContent': ''})
              .toList(),
          'total': matches.length,
          'nextCursor': !next && matches.length > 2 ? 'body-next' : null,
        }),
      );
      await request.response.close();
    };
    feed = NoticeFeed(repository, settings);
    await feed!.search('量子芯片');
    expect(feed!.visible.map((n) => n.id), ['body-1']);
    expect(feed!.visible.single.cleanContent, isEmpty);
    expect(feed!.finished, isFalse);
    await feed!.loadMore();
    expect(feed!.visible.map((n) => n.id), ['body-1', 'body-2']);
    expect(feed!.finished, isTrue);
    expect(
      requests.every(
        (uri) =>
            uri.queryParameters['keyword'] == '量子芯片' &&
            uri.queryParameters['light'] == 'true',
      ),
      isTrue,
    );
    expect(requests.last.queryParameters['cursor'], 'body-next');
    feed!.dispose();
    offline = true;
    feed = NoticeFeed(repository, settings);
    await feed!.search('量子芯片');
    expect(feed!.visible.map((n) => n.id), ['body-1', 'body-2']);
    expect(feed!.error, contains('通知更新失败，仍显示上次内容。'));
  });

  test('高级搜索保留正文命中，同时继续应用本地订阅、已读、收藏、标签和屏蔽规则', () async {
    Notice item(
      String id, {
      String source = '教务处',
      List<String> categories = const ['research'],
      String contentType = 'notice',
    }) => Notice(
      id: id,
      title: id == 'blocked' ? '屏蔽通知' : '办理安排',
      source: source,
      categories: categories,
      contentType: contentType,
      publishDate: '2026-10-30',
      deadline: '2026-11-02',
      originUrl: 'https://ustc.edu.cn/$id',
      cleanContent: '仅正文包含实验室安排。',
    );
    final records = [
      item('kept'),
      item('unread'),
      item('unstarred'),
      item('untagged'),
      item('blocked'),
      item('source', source: '研究生院'),
      item('category', categories: ['exam']),
      item('type', contentType: 'news'),
    ];
    await settings.update(
      settings.value.copyWith(
        subscriptionMode: 'custom',
        subscribedDepts: ['教务处'],
        categoryMode: 'custom',
        subscribedCategories: ['exam'],
        readIds: records
            .where((n) => n.id != 'unread')
            .map((n) => n.id)
            .toList(),
        starredIds: records
            .where((n) => n.id != 'unstarred')
            .map((n) => n.id)
            .toList(),
        customTags: {
          for (final n in records.where((n) => n.id != 'untagged'))
            n.id: ['跟进'],
        },
        blacklistKeywords: ['屏蔽'],
      ),
    );
    handle = (request) async {
      final word = request.uri.queryParameters['keyword'] ?? '';
      final matches = records
          .where((n) => n.cleanContent.contains(word))
          .toList();
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'items': matches
              .map((n) => {...n.toJson(), 'cleanContent': ''})
              .toList(),
          'total': matches.length,
          'nextCursor': null,
        }),
      );
      await request.response.close();
    };
    feed = NoticeFeed(repository, settings);
    await feed!.apply(
      const FeedFilters(
        keyword: '实验室安排',
        categories: ['research'],
        contentType: 'notice',
        isRead: true,
        isStarred: true,
        tags: ['跟进'],
        hasDeadline: true,
        dateFrom: '2026-10-01',
        dateTo: '2026-10-31',
      ),
    );
    expect(feed!.visible.map((n) => n.id), ['kept']);
    expect(feed!.visible.single.cleanContent, isEmpty);
  });
  test('默认分类保留未分析项；显式分类和文体严格，跨订阅标签取并集', () async {
    final dataset = [
      notice('pending', '尚未分析'),
      Notice(
        id: 'other',
        title: '其他院系',
        source: '图书馆',
        publishDate: null,
        contentType: 'notice',
        categories: const ['exam'],
        originUrl: '',
      ),
      Notice(
        id: 'exam',
        title: '考试',
        source: '教务处',
        publishDate: null,
        contentType: 'notice',
        categories: const ['exam'],
        originUrl: '',
      ),
      notice('hidden', '屏蔽项'),
    ];
    await settings.update(
      settings.value.copyWith(
        subscriptionMode: 'custom',
        subscribedDepts: ['教务处'],
        categoryMode: 'custom',
        subscribedCategories: ['exam'],
        blacklistKeywords: ['屏蔽'],
        customTags: {
          'other': ['A'],
          'pending': ['B'],
        },
      ),
    );
    final queries = <Uri>[];
    handle = (request) async {
      queries.add(request.uri);
      respond(request, dataset, dataset.length);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.refresh();
    expect(feed!.visible.map((n) => n.id), ['pending', 'exam']);
    expect(queries.last.queryParameters['includeUnanalyzed'], 'true');
    await feed!.apply(const FeedFilters(categories: ['exam']));
    expect(queries.last.queryParameters['includeUnanalyzed'], isNull);
    expect(feed!.visible.single.id, 'exam');
    await feed!.apply(const FeedFilters(contentType: 'notice'));
    expect(feed!.visible.single.id, 'exam');
    await feed!.apply(const FeedFilters(allSources: true, tags: ['A', 'B']));
    expect(queries.last.queryParameters['sources[]'], isNull);
    expect(queries.last.queryParameters['categories[]'], isNull);
    expect(feed!.visible.map((n) => n.id), ['pending', 'other']);
    await feed!.switchScope(FeedScope.all, clearHidden: true);
    expect(feed!.visible.map((n) => n.id), containsAll(['other', 'hidden']));
    await feed!.switchScope(FeedScope.following);
    expect(feed!.visible.map((n) => n.id), ['pending', 'exam']);
    final count = queries.length;
    await feed!.switchScope(FeedScope.discover);
    expect(feed!.visible, isEmpty);
    expect(queries.length, count);
  });

  test('短词搜索不依赖总数，分页延续快照、排序并保留命中提示', () async {
    const snapshot = '2026-11-01T00:00:00Z';
    handle = (request) async {
      final q = request.uri.queryParameters;
      expect(q['includeSnippet'], 'true');
      expect(q['sort'], 'relevance');
      expect(q['synonyms'], 'true');
      final next = q['cursor'] != null;
      if (next) expect(q['snapshot'], snapshot);
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'items': [
            {
              ...notice(next ? 'b' : 'a', '名额').toJson(),
              'matchField': 'cleanContent',
              'matchSnippet': '推荐免试',
            },
          ],
          'nextCursor': next ? null : 'more',
          'snapshot': snapshot,
          'total': null,
        }),
      );
      await request.response.close();
    };
    feed = NoticeFeed(repository, settings);
    await feed!.apply(
      const FeedFilters(keyword: '推免', sort: 'relevance', synonyms: true),
    );
    expect(feed!.finished, isFalse);
    await feed!.loadMore();
    expect(feed!.finished, isTrue);
    expect(feed!.visible.map((n) => n.id), ['a', 'b']);
    final cached = (await repository.cachedFeed(feed!.query))!.value;
    expect(cached.snapshot, snapshot);
    expect(cached.items.last.matchSnippet, '推荐免试');
  });
  test('来源筛选对旧别名归一后本地匹配', () async {
    handle = (request) async {
      expect(request.uri.queryParameters['source'], '本科招生网');
      respond(request, [
        Notice(
          id: 'alias-source',
          title: '招生通知',
          source: '招生办公室',
          publishDate: '2026-10-30',
          originUrl: 'https://ustc.edu.cn/alias-source',
        ),
      ], 1);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.apply(const FeedFilters(source: '招生办公室'));
    expect(feed!.visible.map((n) => n.id), ['alias-source']);
  });

  test('清除高级筛选后不会留下不可见的旧搜索词', () async {
    final dataset = [notice('course', '课程安排'), notice('award', '奖学金')];
    handle = (request) async {
      final word = request.uri.queryParameters['keyword'];
      final items = dataset
          .where((n) => word == null || n.title.contains(word))
          .toList();
      respond(request, items, items.length);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.search('课程');
    expect(feed!.visible.map((n) => n.id), ['course']);
    await feed!.apply(const FeedFilters(keyword: '课程', isRead: false));
    await feed!.apply(null);
    expect(feed!.visible.map((n) => n.id), ['course', 'award']);
    expect(feed!.keyword, isEmpty);
  });

  test('搜索词和高级筛选可独立更改和清除', () async {
    await settings.markRead('read-award');
    final dataset = [
      notice('course', '课程安排'),
      notice('read-award', '已读奖学金'),
      notice('award', '奖学金'),
    ];
    handle = (request) async {
      final keyword = request.uri.queryParameters['keyword'];
      final items = dataset
          .where((n) => keyword == null || n.title.contains(keyword))
          .toList();
      respond(request, items, items.length);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.apply(const FeedFilters(keyword: '课程', isRead: false));
    await feed!.search('奖学金');
    expect(feed!.visible.map((n) => n.id), ['award']);
    await feed!.search('');
    expect(feed!.visible.map((n) => n.id), ['course', 'award']);
    await feed!.apply(const FeedFilters(keyword: '奖学金'));
    expect(feed!.filters, isNull);
    expect(feed!.visible.map((n) => n.id), ['read-award', 'award']);
  });
  test('标记已读后当前卡片仍保留；刷新隐藏已读，搜索和已读筛选仍能找回', () async {
    final dataset = [notice('course', '课程安排'), notice('award', '奖学金')];
    handle = (request) async {
      final keyword = request.uri.queryParameters['keyword'];
      final items = dataset
          .where((n) => keyword == null || n.title.contains(keyword))
          .toList();
      respond(request, items, items.length);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.refresh();
    await settings.markRead('course');
    expect(feed!.visible.map((n) => n.id), ['course', 'award']);

    await feed!.refresh();
    expect(feed!.visible.map((n) => n.id), ['award']);
    await feed!.search('课程');
    expect(feed!.visible.map((n) => n.id), ['course']);
    await feed!.apply(const FeedFilters(isRead: true));
    expect(feed!.visible.map((n) => n.id), ['course']);
    await feed!.apply(null);
    expect(feed!.visible.map((n) => n.id), ['award']);
  });

  test('首页跨过全已读页面；离线缓存同样隐藏已读通知', () async {
    final firstPage = List.generate(15, (i) => notice('read-$i', '已读通知'));
    await settings.markLoadedRead(firstPage.map((n) => n.id));
    var offline = false;
    handle = (request) async {
      final page = request.uri.queryParameters['page'];
      respond(
        request,
        page == '1' ? firstPage : [notice('unread', '未读通知')],
        16,
        status: offline ? 503 : 200,
      );
    };
    feed = NoticeFeed(repository, settings);
    await feed!.refresh();
    expect(feed!.visible.map((n) => n.id), ['unread']);
    expect(feed!.finished, isTrue);

    feed!.dispose();
    offline = true;
    feed = NoticeFeed(repository, settings);
    await feed!.refresh(useCache: true);
    expect(feed!.visible.map((n) => n.id), ['unread']);
    expect(feed!.error, contains('通知更新失败，仍显示上次内容。'));
  });

  test('较慢的旧筛选响应不能覆盖新搜索结果', () async {
    final oldStarted = Completer<void>(), releaseOld = Completer<void>();
    handle = (request) async {
      final keyword = request.uri.queryParameters['keyword'];
      if (keyword == '旧') {
        oldStarted.complete();
        await releaseOld.future;
      }
      respond(request, [
        notice(keyword == '旧' ? 'old' : 'new', '$keyword通知'),
      ], 1);
    };
    feed = NoticeFeed(repository, settings)..keyword = '旧';
    final old = feed!.refresh();
    await oldStarted.future;
    await feed!.search('新');
    releaseOld.complete();
    await old;
    expect(feed!.visible.map((n) => n.id), ['new']);
    expect(feed!.error, isNull);
  });
  test('空发布日期无日期筛选时可见，设置日期范围时排除', () async {
    handle = (request) async {
      respond(request, [
        Notice(
          id: 'unknown-date',
          title: '发布日期未知',
          source: '教务处',
          publishDate: null,
          originUrl: 'https://ustc.edu.cn/unknown-date',
        ),
      ], 1);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.refresh();
    expect(feed!.visible.single.id, 'unknown-date');
    await feed!.apply(const FeedFilters(dateFrom: '2026-10-01'));
    expect(feed!.visible, isEmpty);
  });
  test('日历查询校验两端、保留发布日期并隔离分页缓存', () {
    final query = NoticeQuery(
      dateFrom: '2026-09-01',
      rangeFrom: '2026-10-30',
      rangeTo: '2026-11-05',
    );
    final next = query.copyWith(page: 2, cursor: 'next');
    expect(next.toParameters(), containsPair('dateFrom', '2026-09-01'));
    expect(next.toParameters(), containsPair('rangeFrom', '2026-10-30'));
    expect(next.toParameters(), containsPair('rangeTo', '2026-11-05'));
    expect(next.cacheKey, query.cacheKey);
    expect(
      query.copyWith(rangeFrom: null, rangeTo: null).cacheKey,
      isNot(query.cacheKey),
    );
    for (final invalid in [
      query.copyWith(rangeFrom: '2026-11-06'),
      query.copyWith(rangeTo: '2026-11-31'),
      query.copyWith(pageSize: 501),
    ]) {
      expect(invalid.toParameters, throwsA(isA<DataValidationException>()));
    }
  });

  test('七天内只选北京时刻未过的确认阶段，过滤整页后续查，换日重置范围', () async {
    var now = DateTime.utc(2026, 10, 30, 4);
    final requests = <Uri>[];
    Notice due(String id, String date, {String? time, bool before = false}) =>
        Notice(
          id: id,
          title: id,
          source: '教务处',
          publishDate: '2026-10-29',
          originUrl: '',
          deadline: date,
          deadlineOccurrences: id == 'legacy'
              ? null
              : [
                  DeadlineOccurrence(
                    occurrenceId: 'a' * 32,
                    label: '报名',
                    date: date,
                    time: time,
                    before: before,
                  ),
                ],
        );
    handle = (request) async {
      requests.add(request.uri);
      final first = request.uri.queryParameters['page'] == '1';
      respond(
        request,
        first
            ? [
                due('legacy', '2026-10-30'),
                due('expired', '2026-10-30', time: '12:00'),
                due('before', '2026-10-30', before: true),
                due('old', '2026-10-29'),
              ]
            : [
                due('next', '2026-10-30', time: '12:01'),
                due('open', '2026-10-30'),
                due('last', '2026-11-05'),
                due('later', '2026-11-06'),
              ],
        19,
      );
    };
    feed = NoticeFeed(repository, settings, clock: () => now);
    await feed!.toggleQuickFilter(FeedQuickFilter.upcoming);
    expect(requests.map((u) => u.queryParameters['page']), ['1', '2']);
    expect(
      requests.last.queryParameters,
      containsPair('rangeFrom', '2026-10-30'),
    );
    expect(
      requests.last.queryParameters,
      containsPair('rangeTo', '2026-11-05'),
    );
    expect(requests.last.queryParameters, containsPair('hasDeadline', 'true'));
    expect(feed!.visible.map((n) => n.id), ['next', 'open', 'last']);
    now = now.add(const Duration(minutes: 1));
    await feed!.updateDeadlineClock();
    expect(feed!.visible.map((n) => n.id), ['open', 'last']);
    expect(requests, hasLength(2));
    now = DateTime.utc(2026, 10, 30, 16);
    await feed!.updateDeadlineClock();
    expect(requests.last.queryParameters['rangeTo'], '2026-11-06');
    expect(feed!.visible.map((n) => n.id), ['last', 'later']);
    await feed!.apply(const FeedFilters(hasDeadline: false));
    expect(feed!.selected(FeedQuickFilter.upcoming), isFalse);
    expect(requests.last.queryParameters['rangeFrom'], isNull);
    expect(requests.last.queryParameters['hasDeadline'], 'false');
  });

  test('截止分页区分还有下一页和本页缺项，总数按接口记录而非有效条目数', () async {
    final row = DeadlineEntry(
      id: 'one',
      title: '报名',
      source: '教务处',
      publishDate: null,
      deadline: '2026-11-01',
      occurrenceId: 'a' * 32,
    ).toJson();
    handle = (request) async {
      final first = request.uri.queryParameters['page'] == '1';
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'items': first
              ? [
                  row,
                  {...row, 'occurrenceId': 'b' * 32},
                ]
              : [
                  row,
                  {...row, 'occurrenceId': 'bad'},
                ],
          'total': 4,
        }),
      );
      await request.response.close();
    };
    final first = await repository.deadlines(pageSize: 2);
    expect(first.total, 4);
    expect(first.incomplete, isFalse);
    final second = await repository.deadlines(page: 2, pageSize: 2);
    expect(second.items.single.id, 'one');
    expect(second.total, 4);
    expect(second.incomplete, isTrue);
  });

  test('长来源拆分后按全局顺序返回第二页和总数，不丢失前一分区的条目', () async {
    final sources = List.generate(8, (i) => '$i${'部' * 100}');
    handle = (request) async {
      final q = request.uri.queryParametersAll;
      final pageSize = int.parse(q['pageSize']!.single);
      final names = q['sources[]']!;
      expect(names.length, lessThan(sources.length));
      final rows = [
        for (final name in names)
          DeadlineEntry(
            id: 'id${name[0]}',
            title: '截止',
            source: name,
            publishDate: null,
            deadline: '2026-11-0${int.parse(name[0]) + 1}',
            occurrenceId: name[0] * 32,
          ).toJson(),
      ];
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'items': rows.take(pageSize).toList(),
          'total': rows.length,
        }),
      );
      await request.response.close();
    };
    final result = await repository.deadlines(
      sources: sources,
      page: 2,
      pageSize: 3,
    );
    expect(result.items.map((n) => n.id), ['id3', 'id4', 'id5']);
    expect(result.total, 8);
    expect(result.incomplete, isFalse);
  });

  test('本地屏蔽仅扫描有限页并提供继续查找，不误报全部为空', () async {
    await settings.update(settings.value.copyWith(blacklistKeywords: ['屏蔽']));
    final requestedPages = <int>[];
    handle = (request) async {
      final page = int.parse(request.uri.queryParameters['page']!);
      requestedPages.add(page);
      respond(
        request,
        page <= 5
            ? List.generate(
                15,
                (index) => notice('page_${page}_$index', '屏蔽内容'),
              )
            : [notice('visible', '有效通知')],
        76,
      );
    };
    feed = NoticeFeed(repository, settings);
    await feed!.refresh();
    expect(feed!.visible, isEmpty);
    expect(feed!.finished, isFalse);
    expect(feed!.scanPaused, isTrue);
    expect(requestedPages, [1, 2, 3, 4, 5]);
    await feed!.loadMore();
    expect(feed!.visible.map((n) => n.id), ['visible']);
    expect(feed!.finished, isTrue);
  });
  test('刷新失败保留数据，收藏与重要操作不重新请求通知流', () async {
    var fail = false, requests = 0;
    handle = (request) async {
      requests++;
      respond(request, [notice('one', '通知')], 1, status: fail ? 503 : 200);
    };
    feed = NoticeFeed(repository, settings);
    await feed!.refresh();
    await settings.favorite('one', 'default');
    await settings.toggleImportant('one');
    expect(requests, 1);
    fail = true;
    await feed!.refresh();
    expect(feed!.visible.map((n) => n.id), ['one']);
    expect(feed!.error, contains('通知更新失败，仍显示上次内容。'));
    expect(settings.value.starredIds, contains('one'));
    expect(settings.value.importantIds, contains('one'));
  });

  test('仅实时非空目录确认失效来源；全失效不退化为全站请求', () async {
    await settings.update(
      settings.value.copyWith(
        subscriptionMode: 'custom',
        subscribedDepts: ['旧来源'],
      ),
    );
    final requests = <Uri>[];
    var known = <Map<String, Object>>[];
    handle = (request) async {
      requests.add(request.uri);
      if (request.uri.path.endsWith('/sources')) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(known));
        await request.response.close();
      } else {
        respond(request, [], 0);
      }
    };
    feed = NoticeFeed(repository, settings);
    await repository.sources();
    expect(feed!.applyLiveSourceCatalog(), isFalse);
    await feed!.refresh();
    expect(requests.last.queryParametersAll['sources[]'], ['旧来源']);

    known = [
      {'name': '教务处', 'group': '校级部门', 'noticeCount': 1},
    ];
    await repository.sources();
    expect(feed!.applyLiveSourceCatalog(), isTrue);
    final count = requests.length;
    await feed!.refresh();
    await feed!.loadMore();
    expect(requests.length, count);
    expect(feed!.visible, isEmpty);
    expect(feed!.finished, isTrue);
    expect(settings.value.subscribedDepts, ['旧来源']);

    known = [
      {'name': '旧来源', 'group': '校级部门', 'noticeCount': 1},
    ];
    await repository.sources();
    expect(feed!.applyLiveSourceCatalog(), isTrue);
    await feed!.refresh();
    expect(requests.last.queryParametersAll['sources[]'], ['旧来源']);
  });
}
