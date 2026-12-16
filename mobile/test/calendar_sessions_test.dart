import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/features/detail.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'calendar_screen_test.dart'
    show CalendarQuery, FakeCalendarRepository, FakeScheduleApi;

String _id(int number) => number.toRadixString(16).padLeft(32, '0');

Map<String, Object> _session(
  int number,
  String title, {
  String date = '2026-10-02',
  String time = '09:00',
  String endTime = '',
  String endDate = '',
  bool online = false,
  bool cancelled = false,
  String verification = 'verified',
}) => {
  'id': _id(number),
  'noticeId': 'notice-$number',
  'source': '校团委',
  'sourceId': 'tuanwei',
  'originUrl': 'https://www.ustc.edu.cn/$number',
  'title': title,
  'publishDate': '2026-09-01',
  'category': '学术讲座',
  'campus': online ? '' : '东校区',
  'location': online ? '腾讯会议' : '水上报告厅',
  'mode': online ? '线上' : '线下',
  'organizer': '数学学院',
  'speaker': '王老师',
  'cover': '',
  'registration': '无需报名',
  'audience': '',
  'status': cancelled ? 'cancelled' : 'active',
  'updatedAt': '2026-09-30T07:12:00Z',
  'sources': <Object>[],
  'actions': [
    {
      'id': _id(number + 1000),
      'sessionId': _id(number),
      'noticeId': 'notice-$number',
      'kind': 'event',
      'label': '开场',
      'audience': '',
      'date': date,
      'time': time,
      'startDate': '',
      'startTime': '',
      'endDate': endDate,
      'endTime': endTime,
      'verification': verification,
      'status': cancelled ? 'cancelled' : 'active',
      'evidence': '讲座时间：$date $time',
      'reason': '',
      'previousDate': '',
      'previousTime': '',
      'version': 1,
      'capacityLimited': false,
      'before': false,
    },
  ],
};

ScheduleResult _page(List<Map<String, Object>> items, {int? total}) =>
    ScheduleResult(
      items.map(ScheduleSession.fromJson).toList(),
      total ?? items.length,
    );

const _empty = CalendarResult(entries: [], total: 0, truncated: false);
const _notices = CalendarResult(
  entries: [
    CalendarEntry(
      id: 'exam',
      title: '考试报名',
      source: '教务处',
      publishDate: '2026-10-02',
      deadline: '2026-10-03',
    ),
  ],
  total: 1,
  truncated: false,
);

void main() {
  late LocalStore store;
  late UserSettings settings;
  late FakeCalendarRepository repository;
  late AppServices services;
  late List<CalendarQuery> requests;
  late List<String> files;
  late List<String> clipboard;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    repository = FakeCalendarRepository(store: store);
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions.forHarmonyOS(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repository, settings),
    );
    requests = [];
    files = [];
    clipboard = [];
  });

  tearDown(() async {
    services.reminders.dispose();
    settings.dispose();
    repository.dispose();
    await store.close();
  });

  Future<void> show(
    WidgetTester tester,
    FutureOr<ScheduleResult> Function(CalendarQuery query) respond, {
    CalendarResult notices = _empty,
    Size size = const Size(800, 1650),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('notifai/platform_actions');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'saveDocument') {
        files.add(
          utf8
              .decode(call.arguments['bytes'] as Uint8List)
              .replaceAll('\r\n ', ''),
        );
      }
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    repository.results.add(notices);
    final schedule = FakeScheduleApi(repository, (query) {
      requests.add(query);
      return respond(query);
    });
    addTearDown(schedule.close);
    await tester.pumpWidget(
      MaterialApp(
        home: CalendarScreen(
          services: services,
          scheduleApi: schedule,
          clock: () => DateTime(2026, 10, 2),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final chip = find.widgetWithText(FilterChip, text);
    final target = chip.evaluate().isNotEmpty ? chip : find.text(text);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('按月分页加载并切换图层，周议程可单选和恢复整周', (tester) async {
    await show(tester, (query) {
      final first = query.offset == 0;
      return _page([
        if (first)
          _session(1, '晚间讲座', time: '19:00', endTime: '20:30')
        else
          _session(2, '线上讲座', date: '2026-10-03', time: '', online: true),
      ], total: 2);
    });
    await tester.pumpAndSettle();
    expect(requests.map((q) => q.offset), [0, 1]);
    expect(requests.first.from, '2026-10-01');
    expect(requests.first.to, '2026-10-31');
    expect(find.text('晚间讲座'), findsOneWidget);
    expect(find.textContaining('19:00 – 20:30 北京时间'), findsOneWidget);
    expect(find.textContaining('东校区 · 水上报告厅'), findsOneWidget);
    expect(find.text('主办方：数学学院'), findsNWidgets(2));
    expect(find.text('报告人：王老师'), findsNWidgets(2));
    expect(find.text('报名：无需报名'), findsNWidgets(2));
    expect(find.textContaining('具体时刻未注明'), findsOneWidget);
    expect(find.text('线上 · 平台：腾讯会议'), findsOneWidget);
    await tap(tester, '活动');
    expect(find.text('晚间讲座'), findsNothing);
    repository.results.add(_empty);
    await tap(tester, '周议程');
    expect(requests, hasLength(2));
    await tap(tester, '活动');
    expect(requests.last.from, '2026-09-28');
    expect(requests.last.to, '2026-10-04');
    expect(find.text('本周时间轴'), findsOneWidget);
    await tap(tester, '3');
    expect(find.text('当日时间轴'), findsOneWidget);
    expect(find.text('线上讲座'), findsOneWidget);
    expect(find.text('晚间讲座'), findsNothing);
    await tap(tester, '查看整周');
    expect(find.text('晚间讲座'), findsOneWidget);
    expect(find.text('线上讲座'), findsOneWidget);
  });

  testWidgets('跨日和未知结束时刻按半开区间判断，取消与未核验场次不参与冲突', (tester) async {
    await show(
      tester,
      (_) => _page([
        _session(
          1,
          '跨日活动',
          date: '2026-10-01',
          time: '23:00',
          endDate: '2026-10-02',
          endTime: '09:15',
        ),
        _session(2, '早间讲座'),
        _session(3, '相接不冲突', time: '09:15', endTime: '11:30'),
        _session(4, '取消活动', time: '10:00', cancelled: true),
        _session(5, '未核实活动', time: '10:00', verification: 'inferred'),
        _session(6, '范围外活动', date: '2026-11-01'),
      ]),
      size: const Size(800, 2250),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('时间冲突'), findsNWidgets(2));
    expect(find.textContaining('23:00 – 2026-10-02 09:15'), findsOneWidget);
    expect(find.text('相接不冲突'), findsOneWidget);
    expect(find.text('已取消'), findsOneWidget);
    expect(find.text('加入日历'), findsNWidgets(3));
    expect(find.text('未核实活动'), findsNothing);
    expect(find.text('范围外活动'), findsNothing);
    await tap(tester, '2');
    expect(find.textContaining('时间冲突'), findsOneWidget);
    expect(find.text('早间讲座'), findsOneWidget);
  });

  testWidgets('复制单场订阅、导出真实 ICS 并跳到对应场次依据', (tester) async {
    await show(
      tester,
      (_) => _page([_session(3, '数论讲座', endTime: '10:30')]),
      notices: _notices,
    );
    await tester.pumpAndSettle();
    await tap(tester, '加入日历');
    final file = files.single;
    expect(file, contains('DTSTART:20261002T010000Z'));
    expect(file, contains('DTEND:20261002T023000Z'));
    expect(file, contains('LOCATION:东校区 水上报告厅'));
    expect(file, contains('来源: 校团委'));
    expect(file, contains('/detail/notice-3?session=${_id(3)}'));
    expect(file, isNot(contains('考试报名')));
    await tap(tester, '导出日历（ICS）');
    expect(files.last, contains('数论讲座'));
    expect(files.last, contains('考试报名'));
    await tap(tester, '订阅此场');
    expect(
      clipboard.single,
      'https://example.org/api/schedule/events.ics?id=${_id(3)}',
    );
    await tester.tap(find.text('查看依据'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final detail = tester.widget<DetailScreen>(find.byType(DetailScreen));
    expect(detail.id, 'notice-3');
    expect(detail.sessionId, _id(3));
    expect(detail.actionId, _id(1003));
  });

  testWidgets('活动失败仍能导出并筛选发布和截止，可独立重试活动', (tester) async {
    await show(
      tester,
      (_) => requests.length == 1
          ? throw Exception('503 sensitive detail')
          : _page([_session(1, '恢复的活动')]),
      notices: _notices,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('活动暂未加载'), findsOneWidget);
    expect(find.textContaining('503'), findsNothing);
    expect(find.textContaining('发布 · 教务处'), findsOneWidget);
    expect(find.textContaining('截止 · 教务处'), findsOneWidget);
    await tap(tester, '截止');
    await tap(tester, '导出日历（ICS）');
    expect(files.single, contains('发布 · 考试报名'));
    expect(files.single, isNot(contains('截止 · 考试报名')));
    await tap(tester, '重试');
    expect(find.text('恢复的活动'), findsOneWidget);
    expect(find.textContaining('活动暂未加载'), findsNothing);
  });

  testWidgets('最多展示五百场并提示不完整，关闭活动后仍可导出通知', (tester) async {
    await show(tester, (query) {
      return _page(
        List.generate(
          query.limit,
          (i) => _session(i + query.offset + 1, '讲座 $i'),
        ),
        total: 501,
      );
    }, notices: _notices);
    await tester.pumpAndSettle();
    expect(find.textContaining('已加载 500 场活动，共 501 场'), findsOneWidget);
    expect(find.textContaining('活动不完整'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, '导出日历（ICS）'),
          )
          .onPressed,
      isNull,
    );
    await tap(tester, '活动');
    await tap(tester, '导出日历（ICS）');
    expect(files.single, contains('考试报名'));
  });

  testWidgets('窄屏可按转载来源筛选活动，隐藏的活动不再造成冲突', (tester) async {
    await tester.runAsync(
      () => settings.update(
        settings.value.copyWith(
          subscriptionMode: 'custom',
          subscribedDepts: ['教务处'],
        ),
      ),
    );
    final forwarded = _session(1, '多来源讲座')
      ..['sources'] = [
        {
          'noticeId': 'forwarded',
          'source': '教务处',
          'sourceId': 'jwc',
          'originUrl': '',
        },
      ];
    await show(
      tester,
      (_) => _page([forwarded, _session(2, '未订阅活动')]),
      size: const Size(375, 812),
    );
    await tester.pumpAndSettle();
    await tap(tester, '仅订阅来源');
    await tap(tester, '2');
    expect(find.text('多来源讲座'), findsOneWidget);
    expect(find.text('未订阅活动'), findsNothing);
    expect(find.textContaining('时间冲突'), findsNothing);
    expect(
      tester.getSize(find.widgetWithText(TextButton, '订阅此场')).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('过期请求不污染新月份，分页重复时保留同范围上次快照', (tester) async {
    final pending = Completer<ScheduleResult>();
    await show(tester, (query) {
      if (query.from == '2026-10-01') return pending.future;
      if (requests.length == 2) {
        return _page([_session(2, '十一月活动', date: '2026-11-02')]);
      }
      return _page([_session(3, '分页重复', date: '2026-11-02')], total: 2);
    });
    repository.results.add(_empty);
    await tester.tap(find.byTooltip('下一月'));
    await tester.pumpAndSettle();
    pending.complete(_page([_session(1, '旧活动')]));
    await tester.pumpAndSettle();
    expect(find.text('十一月活动'), findsOneWidget);
    expect(find.text('旧活动'), findsNothing);
    await tap(tester, '活动');
    await tap(tester, '活动');
    expect(find.textContaining('活动刷新失败'), findsOneWidget);
    expect(find.text('十一月活动'), findsOneWidget);
    expect(find.text('分页重复'), findsNothing);
  });
}
