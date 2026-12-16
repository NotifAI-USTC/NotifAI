import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/campus_feed_api.dart';
import 'package:notifai_mobile/data/discovery_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/campus_feed.dart';
import 'package:notifai_mobile/state/user_settings.dart';

import 'discovery_workspace_test.dart' show hit, response;
import 'schedule_api_test.dart'
    show actionId, otherActionId, noticeId, actionJson, sessionJson;

typedef _Json = Map<String, dynamic>;

class _Store extends Fake implements LocalStore {
  final data = <String, Object?>{};
  @override
  Future<Object?> read(String key) async => data[key];
  @override
  Future<void> write(String key, Object? value) async =>
      data[key] = jsonDecode(jsonEncode(value));
  @override
  Future<void> writeAll(Map<String, Object?> values) async =>
      data.addAll(values);
}

class _Actions extends PlatformActions {
  _Actions() : super(webBaseUrl: 'https://example.org/app');
  String? copied;
  @override
  Future<void> copy(String text) async => copied = text;
}

_Json _notice(String id, {bool pending = false}) => {
  ...hit,
  'id': id,
  'kind': 'notice',
  'session': null,
  'actionId': '',
  'category': '科研',
  'channel': '官网',
  'stage': '',
  'updated': false,
  'summary': '内容摘要',
  'missing': [if (pending) '适用对象'],
};

_Json _event({bool cancelled = false}) => {
  ..._notice(noticeId),
  'kind': 'activity',
  'category': '讲座',
  'sourceId': 'teach',
  'actionId': cancelled ? '' : actionId,
  'session': {
    ...sessionJson(
      status: cancelled ? 'cancelled' : 'active',
      actions: cancelled
          ? []
          : [
              actionJson(kind: 'event', date: '2099-12-25', time: '15:30'),
              {
                ...actionJson(id: otherActionId, date: '2099-12-23'),
                'capacityLimited': true,
              },
            ],
    ),
    'category': '讲座',
    'title': '量子计算讲座',
    'campus': '东校区',
    'mode': '线下',
    'location': '水上报告厅',
    'organizer': '物理学院',
    'speaker': '陈老师',
    'sources': [
      ...sessionJson()['sources'] as List,
      {
        'noticeId': 'second',
        'source': '物理学院',
        'sourceId': 'physics',
        'originUrl': '',
      },
    ],
  },
};

_Json _result({
  String q = '',
  String mode = 'all',
  Map<String, dynamic> filters = const {},
  List<_Json> items = const [],
  List<_Json> pending = const [],
  List<_Json> expanded = const [],
}) => {
  'query': q,
  'mode': mode,
  'filters': filters,
  'literal': false,
  'truncated': false,
  'suggestions': [],
  'items': items,
  'total': items.length,
  'pending': pending,
  'pendingTotal': pending.length,
  'expanded': expanded,
  'expandedTotal': expanded.length,
};

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle(
    const Duration(milliseconds: 100),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 5),
  );
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await _settle(tester);
}

void main() {
  late AppServices services;
  late NoticeRepository repo;
  late _Actions actions;
  late _Store store;
  final requests = <_Json>[];
  Future<void> initialize() async {
    requests.clear();
    store = _Store();
    actions = _Actions();
    repo = NoticeRepository(
      store: store,
      baseUrl: 'https://api.example.org/prefix/api',
      client: MockClient((request) async {
        if (request.url.path.endsWith('/sources')) {
          return response([
            {'id': 'teach', 'name': '教务处', 'group': '部门', 'noticeCount': 4},
          ]);
        }
        return response(
          Notice(
            id: noticeId,
            title: '量子计算讲座',
            source: '教务处',
            originUrl: '',
            publishDate: null,
            aiSummary: '完整摘要',
            cleanContent: '<p>活动正文</p><script>unsafe</script>',
          ).toJson(),
        );
      }),
    );
    final settings = UserSettings(store);
    await settings.initialize();
    services = AppServices(
      store: store,
      repository: repo,
      settings: settings,
      actions: actions,
      reminders: ReminderService(store, repo, settings),
      campusPreferences: CampusPreferencesController(
        store: store,
        settings: settings,
      ),
    );
  }

  tearDown(() {
    services.campusPreferences!.dispose();
    services.reminders.dispose();
    services.settings.dispose();
    repo.dispose();
  });

  CampusFeedApi api(FutureOr<http.Response> Function(_Json data) reply) =>
      CampusFeedApi(
        repo,
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(
            request.url.toString(),
            'https://api.example.org/prefix/api/discovery/feed',
          );
          expect(request.headers.containsKey('authorization'), isFalse);
          expect(request.followRedirects, isFalse);
          final data = jsonDecode(utf8.decode(request.bodyBytes)) as _Json;
          requests.add(data);
          return reply(data);
        }),
      );

  Future<void> show(
    WidgetTester tester,
    CampusFeedApi feed, {
    DiscoveryApi? legacy,
    String? sourceId,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DiscoveryScreen(
          services: services,
          feedApi: feed,
          api: legacy,
          sourceId: sourceId,
        ),
      ),
    );
    await _settle(tester);
  }

  test('三组各自翻页，个人范围只在请求体，未读过滤才传已读记录', () async {
    await initialize();
    final state = CampusFeed(
      api(
        (body) => response({
          ..._result(
            items: [_notice('a${body['offset']}')],
            pending: [_notice('b${body['pendingOffset']}', pending: true)],
            expanded: [_notice('c${body['expandedOffset']}')],
            filters: body['filters'],
          ),
          'total': 25,
          'pendingTotal': 14,
          'expandedTotal': 15,
          'truncated': true,
        }),
      ),
      scope: () => (
        followed: ['teach'],
        starred: ['math'],
        blocked: ['失物'],
        read: ['old'],
      ),
    );
    addTearDown(state.dispose);
    await state.fresh();
    expect(requests.single['read'], isEmpty);
    expect(requests.single['followed'], ['teach']);
    expect(requests.single['starred'], ['math']);
    expect(requests.single['blocked'], ['失物']);
    await state.amend({'unread': '1'});
    expect(requests.last['read'], ['old']);
    await state.paginate(CampusGroup.pending, 1);
    await state.paginate(CampusGroup.items, 1);
    await state.paginate(CampusGroup.expanded, 1);
    await state.paginate(CampusGroup.items, 1);
    await state.paginate(CampusGroup.pending, -1);
    final groups = state.result!.groups;
    expect(state.result!.truncated, isTrue);
    expect(groups[CampusGroup.items]!.hits.single.id, 'a24');
    expect(groups[CampusGroup.pending]!.hits.single.id, 'b0');
    expect(groups[CampusGroup.expanded]!.hits.single.id, 'c12');
    expect(groups[CampusGroup.expanded]!.total, 15);
    expect(requests.last['limit'], 12);
    await state.remove('unread');
    expect(requests.last['read'], isEmpty);
    for (final g in CampusGroup.values) {
      expect(requests.last[g.offsetKey], 0);
    }
  });

  test('移除解析项时明确传空串，换句后恢复解析；同义词和原句分别可切换', () async {
    await initialize();
    final state = CampusFeed(
      api(
        (body) => response({
          ..._result(
            q: body['q'],
            mode: 'activities',
            filters: {'campus': '东校区', 'keyword': 'AI', ...body['filters']},
          ),
          'literal': body['literal'],
        }),
      ),
    );
    addTearDown(state.dispose);
    await state.submit('东区 AI 讲座');
    expect(requests.last['mode'], 'search');
    expect(state.filters['campus'], '东校区');
    await state.remove('campus');
    expect(requests.last['filters'], {'campus': ''});
    expect(requests.last['q'], '东区 AI 讲座');
    await state.amend({'keyword': '生成式 AI'});
    await state.matching(exact: true);
    await state.matching(literal: true);
    expect(requests.last['literal'], isTrue);
    expect(requests.last['exact'], isTrue);
    expect(requests.last['filters'], {'campus': ''});
    await state.submit('西校区活动');
    expect(requests.last['filters'], isEmpty);
    expect(requests.last['literal'], isFalse);
  });

  test('严格拒绝不匹配的场次动作、重复命中、损坏条件与计数', () async {
    await initialize();
    for (final patch in <_Json>[
      {'query': 'other'},
      {'pendingTotal': -1},
      {'literal': 1},
      {'expanded': 'invalid'},
      {
        'items': [_notice('n')],
        'total': 0,
      },
      {
        'pending': [_notice('n')],
        'pendingTotal': 1,
      },
      {
        'filters': {'after': '15:00', 'before': '14:00'},
      },
      {
        'filters': {'date': '2026-02-29'},
      },
      for (final hit in [
        {..._event(), 'actionId': otherActionId},
        {..._event(), 'id': 'other'},
        {..._event(), 'session': null},
        {..._notice('n'), 'contentType': 'unknown'},
        {..._notice('n'), 'sourceId': '../private'},
        {..._notice('n'), 'score': null},
      ])
        {
          'items': [hit],
        },
    ]) {
      final client = api(
        (_) => response({
          ..._result(items: [_notice('n')]),
          ...patch,
        }),
      );
      await expectLater(client.feed(), throwsA(isA<DataValidationException>()));
    }
  });

  test('迟到响应不覆盖新请求；错误保留上次结果，重试失败的查询', () async {
    await initialize();
    final slow = Completer<http.Response>();
    var failing = true;
    final state = CampusFeed(
      api((body) {
        if (body['q'] == '旧') return slow.future;
        if (body['q'] == '失败' && failing) {
          return http.Response('internal server issue', 503);
        }
        return response(_result(q: body['q']));
      }),
    );
    addTearDown(state.dispose);
    final first = state.submit('旧');
    await state.submit('新');
    slow.complete(response(_result(q: '旧')));
    await first;
    await state.submit('失败');
    expect(state.error, isNot(contains('internal')));
    expect(state.result!.query, '新');
    failing = false;
    await state.retry();
    expect(state.result!.query, '失败');
    expect(state.error, isNull);
  });

  test('固定日期、每周规则去重与重放；公开链接仅包含安全条件', () async {
    await initialize();
    const q = '我的私人原句';
    final result = CampusResult.fromJson(
      _result(
        q: q,
        filters: const {
          'date': '2026-12-18',
          'audience': '本科生',
          'keyword': '大一新生',
          'subject': 'AI技术',
          'campus': '东校区',
          'followed': '1',
          'starred': '1',
          'unread': '1',
        },
      ),
      q: q,
    );
    final single = CampusRule.fromResult(result, exact: true);
    final weekly = CampusRule.fromResult(result, exact: true, weekly: true);
    final rules = CampusRules(store, services.settings, null);
    await rules.save(single);
    await rules.save(weekly);
    await expectLater(rules.save(weekly), throwsA(CampusSaveFailure.duplicate));
    final saved = await rules.read();
    expect(
      saved.first.rule.replay(today: '2027-01-01').filters['date'],
      '2027-01-01',
    );
    expect(
      saved.first.rule.replay(today: '2027-01-02').filters['date'],
      '2027-01-08',
    );
    expect(saved.last.rule.replay().filters['date'], '2026-12-18');
    final link = single.publicLink(actions.webBaseUrl, ['ai']);
    expect(Uri.splitQueryString(link.split('?').last), {
      'mode': 'all',
      'date': '2026-12-18',
      'campus': '东校区',
      'exact': '1',
    });
    await rules.remove(saved.last.id);
    expect((await rules.read()).single.rule.weekday, DateTime.friday);
  });

  testWidgets('模式与分类切换、申请中与逐项移除', (tester) async {
    await initialize();
    await show(
      tester,
      api(
        (body) =>
            response(_result(mode: body['mode'], filters: body['filters'])),
      ),
    );
    await _tap(tester, find.text('讲座'));
    expect(requests.last['mode'], 'activities');
    expect(find.text('公示'), findsNothing);
    await _tap(tester, find.text('通知'));
    await _tap(tester, find.text('奖助'));
    await _tap(tester, find.text('申请中'));
    expect(requests.last['filters'], {'category': '奖助', 'stage': '申请中'});
    await _tap(tester, find.byTooltip('移除分类'));
    expect(requests.last['filters'], {'category': '', 'stage': '申请中'});
    await _tap(tester, find.text('清空条件'));
    expect(requests.last['filters'], isEmpty);
    expect(requests.last['mode'], 'notices');
  });

  testWidgets('活动场次、待核对、取消、多来源与净化预览', (tester) async {
    await initialize();
    await tester.binding.setSurfaceSize(const Size(375, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await show(
      tester,
      api(
        (body) => response(
          _result(
            items: [_event(cancelled: body['mode'] == 'activities')],
            pending: [_notice('check', pending: true)],
            expanded: [_notice('extra')],
          ),
        ),
      ),
    );
    for (final text in [
      '符合条件 1 条',
      '量子计算讲座',
      '开场 2099-12-25 15:30',
      '东校区 · 水上报告厅',
      '主办：物理学院',
      '主讲：陈老师',
      '报名截止 2099-12-23',
      '名额有限',
      '另有 1 个来源',
    ]) {
      expect(find.textContaining(text), findsOneWidget);
    }
    await _tap(tester, find.text('预览详情').first);
    expect(find.text('摘要：完整摘要'), findsOneWidget);
    expect(find.textContaining('活动正文'), findsOneWidget);
    expect(find.textContaining('unsafe'), findsNothing);
    await _tap(tester, find.byTooltip('关闭'));
    await tester.ensureVisible(find.text('同义词扩展 1 条'));
    await tester.pumpAndSettle();
    expect(find.text('待核对：适用对象'), findsOneWidget);
    expect(find.text('同义词扩展 1 条'), findsOneWidget);
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(0);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('活动'));
    expect(find.text('【已取消】量子计算讲座'), findsOneWidget);
    expect(find.text('加入日历'), findsNothing);
  });

  testWidgets('保存每周搜索并预览、复制脱敏链接', (tester) async {
    await initialize();
    await show(
      tester,
      api(
        (_) => response(
          _result(
            filters: const {
              'date': '2026-12-18',
              'keyword': 'AI',
              'audience': '本科生',
              'starred': '1',
            },
          ),
        ),
      ),
    );
    await _tap(tester, find.text('保存搜索'));
    expect(find.text('仅这一天'), findsOneWidget);
    await _tap(tester, find.text('每周五'));
    await _tap(tester, find.text('已保存'));
    expect(find.textContaining('全部 · 每周五'), findsWidgets);
    await _tap(tester, find.byType(ListTile).last);
    expect(requests.last['filters']['date'], isNot(''));
    await _tap(tester, find.text('分享搜索'));
    await _tap(tester, find.text('复制公开链接'));
    expect(actions.copied, startsWith('https://example.org/app/#/discover?'));
    expect(Uri.splitQueryString(actions.copied!.split('?').last), {
      'mode': 'all',
      'keyword': 'AI',
      'date': '2026-12-18',
    });
  });

  testWidgets('信息流失败时改用知识检索，仅保留关键词、来源和对象', (tester) async {
    await initialize();
    Uri? fallback;
    final legacy = DiscoveryApi(
      repo,
      client: MockClient((request) async {
        fallback = request.url;
        return response({
          'query': '讲座',
          'items': [hit],
          'interpretation': [],
          'truncated': false,
        });
      }),
    );
    await show(
      tester,
      api(
        (body) => body['q'] == ''
            ? response(_result(mode: 'notices', filters: body['filters']))
            : http.Response('raw server message', 500),
      ),
      legacy: legacy,
      sourceId: 'teach',
    );
    await services.campusPreferences!.setRole('新生');
    await _tap(tester, find.text('更多筛选'));
    await _tap(tester, find.text('使用身份：新生'));
    await _tap(tester, find.text('仅未读'));
    await _tap(tester, find.text('应用筛选'));
    await tester.enterText(find.byType(TextField), '讲座');
    await _tap(tester, find.byTooltip('搜索'));
    expect(find.text('知识检索只保留关键词、来源和对象。'), findsOneWidget);
    expect(find.textContaining('raw server message'), findsNothing);
    await _tap(tester, find.text('改用知识检索'));
    expect(fallback!.queryParameters, {
      'q': '讲座',
      'sourceId': 'teach',
      'audience': '新生',
    });
    expect(find.text('开放报名'), findsOneWidget);
  });
}
