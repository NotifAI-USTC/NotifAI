import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/features/session_section.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/ui/session_schedule.dart';

import 'schedule_api_test.dart'
    show
        actionId,
        actionJson,
        noticeId,
        otherActionId,
        otherSessionId,
        sessionJson;

class _Repository extends Fake implements NoticeRepository {
  @override
  Uri atomFeedUrl({String? sourceId}) =>
      Uri.parse('https://api.example.org/prefix/api/feed.atom');
}

class _Actions extends PlatformActions {
  _Actions() : super(webBaseUrl: 'https://example.org/app');
  final copies = <String>[];
  final exports = <(String, String, String)>[];
  final links = <(String, bool)>[];

  @override
  Future<void> copy(String text) async => copies.add(text);

  @override
  Future<void> openUrl(String value, {bool trusted = false}) async =>
      links.add((value, trusted));

  @override
  Future<void> exportSession(
    ScheduleOpening opening, {
    required String link,
  }) async => exports.add((opening.session.id, opening.opening.id, link));
}

class _Services extends Fake implements AppServices {
  @override
  final repository = _Repository();
  @override
  final _Actions actions = _Actions();
}

class _Fixture {
  final services = _Services();
  final added = <(String, bool)>[];
  final opened = <String>[];
  final notices = <String>[];
  final requests = <Uri>[];
  final snapshots = <List<ScheduleSession>>[];

  Future<void> show(
    WidgetTester tester,
    List<Map<String, Object?>> items, {
    String? session,
    String? action,
    Set<String> tasks = const {},
    bool failFirst = false,
    bool busy = false,
    String content = '',
    double scale = 1,
  }) async {
    final client = MockClient((request) async {
      requests.add(request.url);
      if (failFirst && requests.length == 1) {
        return http.Response('internal failure', 503);
      }
      return http.Response.bytes(
        utf8.encode(jsonEncode({'items': items})),
        200,
      );
    });
    final section = SessionSection(
      services: services,
      noticeId: noticeId,
      notice: Notice(
        id: noticeId,
        source: '教务处',
        title: '选课安排',
        categories: const [],
        contentType: 'notice',
        originUrl: '',
        publishDate: null,
        cleanContent: content,
      ),
      role: '本科生',
      selectedSessionId: session,
      selectedActionId: action,
      taskActionIds: tasks,
      busy: busy,
      onAddTask: (action, {personalConfirm = false}) =>
          added.add((action.id, personalConfirm)),
      onOpenTask: opened.add,
      onOpenNotice: notices.add,
      onSessions: snapshots.add,
      api: ScheduleApi(services.repository, client: client),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: section,
            ),
          ),
        ),
      ),
    );
    // Loading renders nothing: the detail page already shows progress.
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await _settleRequest(tester);
  }
}

Future<void> _settleRequest(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await _settleRequest(tester);
}

void main() {
  test('北京时间跨日，日前、当天无时刻、精确分钟与开放时间分开计算', () {
    final utc = DateTime.utc(2026, 12, 20, 16, 4, 59);
    expect(beijingDay(utc), '2026-12-21');
    expect(beijingMinute(utc), '2026-12-21T00:04');
    final before = ScheduleAction.fromJson(actionJson(time: '', before: true));
    expect(actionTime(before), '2026-12-21前');
    expect(deadlineState(before, beijingMinute(utc)), '已截止');
    expect(
      deadlineState(
        ScheduleAction.fromJson(actionJson(time: '')),
        beijingMinute(utc),
      ),
      '今日截止，具体时刻未注明',
    );
    final window = ScheduleAction.fromJson({
      ...actionJson(kind: 'window'),
      'startDate': '2026-12-20',
      'startTime': '17:00',
    });
    expect(actionTime(window), '2026-12-20 17:00 至 2026-12-21 17:00');
    expect(deadlineState(window, '2026-12-20T16:59'), '尚未开放');
    expect(deadlineState(window, '2026-12-20T17:00'), '');
    expect(deadlineState(window, '2026-12-21T16:59'), '今日截止');
    expect(deadlineState(window, '2026-12-21T17:00'), '已截止');
    final event = ScheduleAction.fromJson({
      ...actionJson(kind: 'event'),
      'endTime': '18:30',
    });
    expect(actionTime(event), '2026-12-21 17:00 至 2026-12-21 18:30');
    expect(deadlineState(event, '2026-12-22T12:00'), '');
  });

  test('报名状态按已核验的开放区间和各阶段优先级汇总', () {
    String status(
      List<Map<String, Object?>> actions, [
      String registration = '',
    ]) => registrationState(
      ScheduleSession.fromJson({
        ...sessionJson(actions: actions),
        'registration': registration,
      }),
      '2026-12-20T12:00',
    );
    expect(status([actionJson()], '无需报名'), '无需报名');
    expect(status([actionJson()], '长期有效'), '长期有效');
    expect(status([actionJson()]), '尚未到截止日');
    expect(status([actionJson(evidence: '即日起受理')]), '报名期内');
    expect(status([actionJson(verification: 'conflict')]), '待核对');
    expect(status([actionJson(date: '2026-12-20')]), '今日截止');
    expect(status([actionJson(date: '2026-12-19')]), '报名已截止');
    final future = {...actionJson(), 'startDate': '2026-12-21'};
    expect(status([future]), '尚未开放');
    expect(
      status([
        future,
        {...actionJson(id: otherActionId), 'startDate': '2026-12-18'},
      ]),
      '报名期内',
    );
  });

  test('同一适用对象合并，选中动作优先，其次本人和通用对象，最后其他角色', () {
    final session = ScheduleSession.fromJson(
      sessionJson(
        actions: [
          {...actionJson(), 'audience': '各学院'},
          {...actionJson(id: otherActionId), 'audience': '各学院'},
          {...actionJson(id: '1' * 32), 'audience': ''},
          {...actionJson(id: '2' * 32), 'audience': '研究生'},
          {...actionJson(id: '3' * 32), 'audience': '全体本科生'},
          {...actionJson(id: '4' * 32), 'audience': '学院学生'},
        ],
      ),
    );
    final regular = groupActions(session, '本科生', '');
    expect(regular.map((g) => g.audience), [
      '全体本科生',
      UNKNOWN_AUDIENCE,
      '学院学生',
      '各学院',
      '研究生',
    ]);
    expect(regular.map((g) => g.other), [false, false, false, true, true]);
    expect(regular[1].unknown, isTrue);
    final selected = groupActions(session, '本科生', otherActionId);
    expect(selected.first.priority, 0);
    expect(selected.first.actions.map((a) => a.id), [otherActionId, actionId]);
    expect(session.actions.first.id, actionId);
    final fallback = ScheduleSession.fromJson({
      ...sessionJson(
        actions: [
          {...actionJson(), 'audience': ''},
        ],
      ),
      'audience': '新生',
    });
    expect(groupActions(fallback, '新生', '').single.audience, '新生');
  });

  testWidgets('单动作不重复摘要，未注明对象不另设标题，无关时段不展示', (tester) async {
    final fixture = _Fixture();
    await fixture.show(tester, [
      sessionJson(
        actions: [
          {...actionJson(), 'audience': ''},
          {...actionJson(id: otherActionId, kind: 'window'), 'label': '办理时段'},
        ],
      ),
    ]);
    expect(find.text('办理时间'), findsOneWidget);
    expect(find.textContaining('报名 · 2026-12-21 17:00'), findsOneWidget);
    expect(find.textContaining(UNKNOWN_AUDIENCE), findsNothing);
    expect(find.textContaining('办理时段'), findsNothing);
    expect(fixture.snapshots.single.single.actions.map((a) => a.id), [
      actionId,
      otherActionId,
    ]);
    await _tap(tester, '加入报名待办');
    expect(fixture.added, [(actionId, false)]);
  });

  testWidgets('其他角色默认折叠，按需展开并显示不可撤销原文', (tester) async {
    final fixture = _Fixture();
    await fixture.show(tester, [
      sessionJson(
        actions: [
          {...actionJson(kind: 'window'), 'label': '录入成绩', 'audience': '各学院'},
          actionJson(id: otherActionId),
        ],
      ),
    ], content: '成绩一经确认后不可修改。');
    expect(find.textContaining('录入成绩'), findsNothing);
    expect(find.text('加入报名待办'), findsOneWidget);
    await _tap(tester, '其他角色 · 各学院 · 1 项');
    expect(find.text('原文提醒：成绩一经确认后不可修改'), findsOneWidget);
    await _tap(tester, '加入办理时段');
    expect(fixture.added, [(actionId, false)]);
  });

  testWidgets('失效场次不提供加入、个人确认或日历订阅', (tester) async {
    await _Fixture().show(tester, [
      {
        ...sessionJson(
          status: 'cancelled',
          actions: [
            actionJson(kind: 'event', status: 'cancelled'),
            actionJson(id: otherActionId, verification: 'inferred'),
          ],
        ),
        'category': '讲座',
      },
    ]);
    expect(find.text('【已取消】选课安排'), findsOneWidget);
    expect(find.text('此场次已失效，已停止提醒。'), findsOneWidget);
    expect(find.textContaining('加入'), findsNothing);
    expect(find.text('个人确认日期'), findsNothing);
    expect(find.text('订阅本场活动'), findsNothing);
  });

  testWidgets('推断日期必须个人确认，冲突日期不能确认', (tester) async {
    final fixture = _Fixture();
    await fixture.show(tester, [
      sessionJson(
        actions: [
          actionJson(verification: 'inferred'),
          actionJson(id: otherActionId, verification: 'conflict'),
        ],
      ),
    ]);
    expect(find.text('加入报名待办'), findsNothing);
    expect(find.text('不用于自动提醒。'), findsNWidgets(2));
    expect(find.text('已核对，加入个人待办'), findsNothing);
    await _tap(tester, '个人确认日期');
    expect(fixture.added, isEmpty);
    await _tap(tester, '已核对，加入个人待办');
    expect(fixture.added, [(actionId, true)]);
  });

  testWidgets('已有待办只提供查看，不重复加入', (tester) async {
    final fixture = _Fixture();
    await fixture.show(tester, [sessionJson()], tasks: {actionId});
    expect(find.text('加入报名待办'), findsNothing);
    await _tap(tester, '查看已有待办');
    expect(fixture.opened, [actionId]);
    expect(fixture.added, isEmpty);
  });

  testWidgets('加载失败不显示诊断信息，可就地重试', (tester) async {
    final fixture = _Fixture();
    await fixture.show(tester, [sessionJson()], failFirst: true);
    expect(find.text('暂时无法核对办理时间。'), findsOneWidget);
    expect(find.textContaining('503'), findsNothing);
    expect(find.textContaining('internal failure'), findsNothing);
    expect(fixture.snapshots.single, isEmpty);
    await _tap(tester, '重试');
    expect(fixture.snapshots, hasLength(2));
    expect(fixture.snapshots.last.single.actions.single.id, actionId);
    expect(
      fixture.requests.map((r) => r.path),
      List.filled(2, '/prefix/api/schedule/notice/$noticeId'),
    );
    expect(find.text('重试'), findsNothing);
    expect(find.text('加入报名待办'), findsOneWidget);
  });

  testWidgets('没有场次不占空间', (tester) async {
    final fixture = _Fixture();
    await fixture.show(tester, []);
    expect(fixture.snapshots.single, isEmpty);
    expect(tester.getSize(find.byType(SessionSection)).height, 0);
    expect(find.byType(Card), findsNothing);
  });

  testWidgets('小屏大字号下选中场次沿用原编号，展开指定角色，链接与订阅不带个人参数', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = _Fixture();
    await fixture.show(
      tester,
      [
        sessionJson(),
        {
          ...sessionJson(
            id: otherSessionId,
            actions: [
              {
                ...actionJson(
                  id: otherActionId,
                  session: otherSessionId,
                  kind: 'event',
                ),
                'audience': '各学院',
                'label': '开场',
                'endTime': '18:00',
                'previousDate': '2026-12-18',
              },
            ],
          ),
          'category': '讲座',
          'mode': '线上',
          'title': '专题报告',
          'sources': [
            {
              'noticeId': 'source-2',
              'source': '主办单位',
              'sourceId': 'cs',
              'originUrl': 'https://cs.ustc.edu.cn/n',
            },
          ],
        },
      ],
      session: otherSessionId,
      action: otherActionId,
      scale: 2,
    );
    expect(
      find.textContaining('场次 ').first.evaluate().single.widget,
      isA<Text>().having((t) => t.data, 'title', '场次 2 · 专题报告'),
    );
    expect(find.textContaining('原 2026-12-18'), findsOneWidget);
    expect(find.text('加入活动日历'), findsOneWidget);
    await _tap(tester, '查看入会方式');
    expect(fixture.services.actions.links, [
      ('https://cs.ustc.edu.cn/n', true),
    ]);
    await _tap(tester, '主办单位通知');
    expect(fixture.notices, ['source-2']);
    final copy = find.text('复制单场链接').first;
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    const link =
        'https://example.org/app/#/detail/$noticeId?session=$otherSessionId';
    expect(fixture.services.actions.copies.single, link);
    await _tap(tester, '订阅本场活动');
    await _tap(tester, '复制订阅地址');
    expect(
      fixture.services.actions.copies.last,
      'https://api.example.org/prefix/api/schedule/events.ics?id=$otherSessionId',
    );
    await _tap(tester, '一次性下载 ICS');
    expect(fixture.services.actions.exports, [
      (otherSessionId, otherActionId, link),
    ]);
  });

  testWidgets('所选场次失效后展示最新记录，单场显示旁听原文，保存中不可再次加入', (tester) async {
    final fixture = _Fixture();
    await fixture.show(
      tester,
      [
        {
          ...sessionJson(actions: [actionJson(kind: 'event')]),
          'category': '讲座',
        },
      ],
      session: otherSessionId,
      content: '校内同学可旁听。',
      busy: true,
    );
    expect(find.text('未找到该场次，以下为最新记录。'), findsOneWidget);
    expect(find.text('旁听规则（原文）：校内同学可旁听'), findsOneWidget);
    await _tap(tester, '加入活动日历');
    expect(fixture.added, isEmpty);
  });
}
