import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/feeds_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/features/organizer/feeds.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/account.dart';
import 'package:notifai_mobile/state/saved_searches.dart';
import 'package:notifai_mobile/state/user_settings.dart';

const _user = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _id = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _path =
    '/api/me/calendar-feeds/private/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.ics';

class _Store implements LocalStore {
  final values = <String, Object?>{};
  @override
  Future<Object?> read(String key) async => values[key];
  @override
  Future<void> write(String key, Object? value) async {
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Repository extends NoticeRepository {
  _Repository(LocalStore store)
    : super(store: store, baseUrl: 'https://api.example.org/api');
  @override
  Future<List<SourceItem>> sources() async => const [
    SourceItem(name: '教务处', id: 'teach', group: '校级', noticeCount: 1),
  ];
}

class _Actions extends PlatformActions {
  _Actions() : super(webBaseUrl: defaultWebBase);
  final copied = <Uri>[];
  bool fail = false;
  @override
  Future<void> copy(String text) async {
    if (fail) throw const PlatformActionException('internal clipboard failure');
    copied.add(Uri.parse(text));
  }
}

class _Account extends ChangeNotifier implements AccountController {
  @override
  AccountStatus status = AccountStatus.guest;
  @override
  AccountUser? get user => status == AccountStatus.guest
      ? null
      : const AccountUser(id: _user, username: 'student', displayName: '同学');
  @override
  bool busy = false;
  void change(AccountStatus next) {
    status = next;
    notifyListeners();
  }

  final feeds = <Map<String, dynamic>>[];
  int requests = 0;
  String? revoked;
  bool fail = false;
  Completer<void>? gate;

  @override
  Future<Object?> calendarFeeds(
    String owner, {
    Map<String, dynamic>? create,
    String? revokeId,
  }) async {
    requests++;
    expect(owner, _user);
    if (fail) throw Exception('internal details 503');
    if (create != null) {
      await gate?.future;
      final feed = <String, dynamic>{
        'id': _id,
        'source': null,
        'category': null,
        'keyword': null,
        'createdAt': '2026-07-16T00:00:00Z',
        'expiresAt': '2027-07-16T00:00:00Z',
        ...create,
      };
      feeds.add(feed);
      return {...feed, 'path': _path};
    }
    if (revokeId != null) {
      revoked = revokeId;
      feeds.removeWhere((feed) => feed['id'] == revokeId);
      return null;
    }
    return {'items': feeds};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Feeds extends FeedsApi {
  _Feeds(super.repository);
  int requests = 0;

  @override
  Future<SearchMatches> search(SearchRule rule) async {
    requests++;
    return (
      items: [
        (
          id: 'notice-1',
          title: '${rule.keyword} · $requests',
          source: '教务处',
          date: rule.dateFrom,
        ),
      ],
      truncated: false,
    );
  }
}

class _Schedule extends ScheduleApi {
  _Schedule(super.repository);
  bool fail = true;
  @override
  Future<ScheduleResult> sessions({
    String? from,
    String? to,
    String? campus,
    String? category,
    String? id,
    int limit = 100,
    int offset = 0,
  }) async {
    if (fail) throw Exception('network');
    return ScheduleResult([
      ScheduleSession.fromJson({
        'noticeId': 'notice-1',
        'source': '教务处',
        'sourceId': 'teach',
        'originUrl': '',
        'id': _id,
        'title': '科学讲座',
        'publishDate': '2026-01-01',
        'category': 'lecture',
        'campus': '西区',
        'location': '礼堂',
        'mode': '线下',
        'organizer': '',
        'speaker': '',
        'cover': '',
        'registration': '',
        'audience': '',
        'status': 'active',
        'actions': [
          {
            'id': _user,
            'sessionId': _id,
            'noticeId': 'notice-1',
            'kind': 'event',
            'label': '开场',
            'audience': '',
            'date': '2027-01-01',
            'time': '19:30',
            'startDate': '',
            'startTime': '',
            'endDate': '',
            'endTime': '21:00',
            'verification': 'verified',
            'status': 'active',
            'evidence': '讲座开场',
            'reason': '',
            'previousDate': '',
            'previousTime': '',
            'version': 1,
            'capacityLimited': false,
            'before': false,
          },
        ],
        'sources': [],
        'updatedAt': '2026-01-01T00:00:00Z',
      }),
    ], 1);
  }
}

void main() {
  late _Store store;
  late _Account account;
  late _Actions actions;
  late UserSettings settings;
  late _Repository repository;
  late _Schedule schedule;
  late AppServices services;
  setUp(() async {
    store = _Store();
    account = _Account();
    actions = _Actions();
    settings = UserSettings(store);
    await settings.initialize();
    repository = _Repository(store);
    schedule = _Schedule(repository);
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: actions,
      reminders: ReminderService(store, repository, settings),
      account: account,
    );
  });
  tearDown(() {
    services.reminders.dispose();
    schedule.close();
    repository.dispose();
    settings.dispose();
    account.dispose();
  });

  Future<void> show(
    WidgetTester tester, {
    bool signedIn = false,
    String? sessionId,
    FeedsApi? api,
  }) async {
    if (signedIn) {
      account.status = AccountStatus.synced;
      await tester.runAsync(
        () => settings.switchProfile(account: true, accountId: _user),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.light),
        home: FeedsScreen(
          services: services,
          api: api,
          schedule: schedule,
          sessionId: sessionId,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('每次打开重新检索而不在后台查询', (tester) async {
    await SavedSearches(
      store,
      settings,
    ).save(SearchRule(keyword: '选课', dateFrom: '2026-01-01'));
    final api = _Feeds(repository);
    await show(tester, api: api);
    expect(api.requests, 0);
    await tester.tap(find.text('重新检索'));
    await tester.pumpAndSettle();
    expect(find.text('选课 · 1'), findsOneWidget);
    await tester.tap(find.text('重新检索'));
    await tester.pumpAndSettle();
    expect(find.text('选课 · 2'), findsOneWidget);
    expect(find.text('选课 · 1'), findsNothing);
  });

  testWidgets('单场入口不把其他活动的开场当成目标场次', (tester) async {
    schedule.fail = false;
    await show(tester, sessionId: _user);
    expect(find.text('此场次没有可订阅的已确认开场。'), findsOneWidget);
    expect(find.text('复制全校活动 ICS'), findsNothing);
    expect(find.text('复制单场 ICS'), findsNothing);
  });

  testWidgets('横屏深色模式下仍能读取放大后的订阅范围', (tester) async {
    await tester.binding.setSurfaceSize(const Size(740, 375));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(740, 375),
            disableAnimations: true,
            textScaler: TextScaler.linear(1.8),
          ),
          child: FeedsScreen(services: services, schedule: schedule),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('复制 ICS'));
    await tester.tap(find.text('复制 ICS'));
    await tester.pumpAndSettle();
    expect(actions.copied.single.path, '/api/calendar.ics');
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final finder = find.text(label).last;
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('游客可保存、带入、移除搜索，公开预览和复制不泄漏日期等个人条件', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await show(tester);
    expect(find.text('私有日历'), findsNothing);
    expect(find.text('创建私有日历'), findsNothing);
    expect(account.requests, 0);
    await tap(tester, '新增搜索');
    await tester.enterText(find.byType(TextFormField).first, '校历');
    await tester.enterText(find.byType(TextFormField).at(2), '2026-01-02');
    await tap(tester, '保存搜索');
    expect(find.textContaining('发布 2026-01-02 至 不限'), findsOneWidget);
    await tap(tester, '带入订阅链接');
    expect(find.text('全部来源 · 全部分类 · 关键词「校历」'), findsOneWidget);
    await tap(tester, '复制 Atom');
    expect(actions.copied.single.queryParameters, {'keyword': '校历'});
    await tap(tester, '移除');
    expect(find.text('暂无保存的搜索。'), findsOneWidget);
    expect(
      await SavedSearches(store, settings, account: account).read(),
      isEmpty,
    );
  });

  testWidgets('选择来源、分类和日历内容后仅 ICS 带天数，非法天数禁止复制', (tester) async {
    await show(tester);
    await tap(tester, '全部来源');
    await tap(tester, '教务处');
    await tap(tester, '全部分类');
    await tap(tester, '考试安排');
    await tap(tester, '发布与截止');
    await tap(tester, '仅截止日期');
    await tester.enterText(find.byType(TextField).first, 'C++');
    await tester.enterText(find.byType(TextFormField).last, '91');
    await tester.pumpAndSettle();
    expect(find.text('复制 ICS'), findsNothing);
    await tester.enterText(find.byType(TextFormField).last, '7');
    await tester.pumpAndSettle();
    expect(find.text('教务处 · 考试安排 · 关键词「C++」'), findsOneWidget);
    expect(find.text('仅 ICS：仅截止日期 · 前后各 7 天'), findsOneWidget);
    await tap(tester, '复制 ICS');
    expect(actions.copied.single.queryParameters, {
      'source': 'teach',
      'category': 'exam',
      'keyword': 'C++',
      'days': '7',
      'kind': 'deadline',
    });
  });

  testWidgets('创建私有日历仅本次可复制，刷新不可找回，撤销需要确认', (tester) async {
    await show(tester, signedIn: true);
    expect(find.text('暂无有效私有日历。'), findsOneWidget);
    await tap(tester, '云端收藏');
    await tap(tester, '云端订阅与屏蔽设置');
    await tap(tester, '创建私有日历');
    expect(account.feeds.single['scope'], 'filtered');
    expect(find.textContaining('到期 2027-07-16 08:00'), findsOneWidget);
    expect(find.textContaining('仅本次可复制'), findsOneWidget);
    expect(find.textContaining(_path), findsNothing);
    await tap(tester, '复制私密链接');
    expect(actions.copied.single.toString(), 'https://api.example.org$_path');
    expect(find.text('复制私密链接'), findsNothing);
    await tap(tester, '刷新列表');
    expect(find.text('复制私密链接'), findsNothing);
    expect(store.values.toString(), isNot(contains(_path)));
    await tap(tester, '撤销');
    expect(find.textContaining('请从日历客户端移除旧副本'), findsOneWidget);
    expect(account.revoked, isNull);
    await tap(tester, '取消');
    expect(account.revoked, isNull);
    await tap(tester, '撤销');
    await tap(tester, '确认撤销');
    expect(account.revoked, _id);
    expect(find.text('暂无有效私有日历。'), findsOneWidget);
    expect(find.textContaining('移除旧订阅'), findsOneWidget);
  });

  testWidgets('列表失败可重试，剪贴板失败才显示手动复制，关闭后清除', (tester) async {
    account.fail = true;
    await show(tester, signedIn: true);
    expect(find.textContaining('503'), findsNothing);
    account.fail = false;
    await tap(tester, '重试');
    await tap(tester, '创建私有日历');
    actions.fail = true;
    await tap(tester, '复制私密链接');
    expect(find.text('https://api.example.org$_path'), findsOneWidget);
    expect(find.textContaining('internal'), findsNothing);
    await tap(tester, '关闭并清除');
    expect(find.textContaining(_path), findsNothing);
    expect(find.text('复制私密链接'), findsNothing);
  });

  testWidgets('未确认账号时隐藏本机条件和私有内容，旧请求完成后不再显示一次性链接', (tester) async {
    await show(tester, signedIn: true);
    account.gate = Completer<void>();
    final create = find.text('创建私有日历');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pump();
    expect(account.requests, 2);
    account.change(AccountStatus.unavailable);
    await tester.pumpAndSettle();
    account.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('账号状态未确认'), findsOneWidget);
    expect(find.text('新增搜索'), findsNothing);
    expect(find.text('私有日历'), findsNothing);
    expect(find.text('复制私密链接'), findsNothing);
    expect(find.text('复制 Atom'), findsOneWidget);
  });

  testWidgets('可复制全校活动链接，预览失败重试后按单场订阅', (tester) async {
    await show(tester);
    await tap(tester, '复制全校活动 ICS');
    expect(
      actions.copied.single.toString(),
      'https://api.example.org/api/schedule/events.ics',
    );
    await tap(tester, '预览近期活动');
    expect(find.textContaining('无法刷新活动预览'), findsOneWidget);
    schedule.fail = false;
    await tap(tester, '重试');
    expect(find.text('科学讲座'), findsOneWidget);
    expect(find.text('西区 · 礼堂 · 线下'), findsOneWidget);
    expect(find.text('2027-01-01 19:30 – 21:00'), findsOneWidget);
    await tap(tester, '复制单场 ICS');
    expect(
      actions.copied.last.toString(),
      'https://api.example.org/api/schedule/events.ics?id=$_id',
    );
  });
}
