import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class FakeCalendarRepository extends NoticeRepository {
  FakeCalendarRepository({required super.store})
    : super(baseUrl: 'https://example.org/api');
  final List<Object> results = [];
  final cached = <String, CachedValue<CalendarResult>>{};

  @override
  Future<CachedValue<CalendarResult>?> cachedCalendar({
    String? month,
    String? week,
  }) async => cached[month ?? week];

  @override
  Future<CalendarResult> calendar({String? month, String? week}) async {
    final result = results.removeAt(0);
    if (result is Exception) throw result;
    if (result is Future<CalendarResult>) return result;
    return result as CalendarResult;
  }
}

typedef CalendarQuery = ({String? from, String? to, int limit, int offset});

class FakeScheduleApi extends ScheduleApi {
  FakeScheduleApi(super.repository, this.respond);
  final FutureOr<ScheduleResult> Function(CalendarQuery) respond;

  @override
  Future<ScheduleResult> sessions({
    String? from,
    String? to,
    String? campus,
    String? category,
    String? id,
    int limit = 100,
    int offset = 0,
  }) async => respond((from: from, to: to, limit: limit, offset: offset));
}

class _CalendarActions extends PlatformActions {
  _CalendarActions() : super(webBaseUrl: defaultWebBase);

  ({String start, String end, String entryId})? exported;
  List<CalendarEntry> exportedEntries = const [];

  @override
  Future<void> exportCalendar(
    List<CalendarEntry> entries, {
    required String rangeStart,
    required String rangeEnd,
    List<ScheduleOpening> sessions = const [],
    String Function(ScheduleSession session)? sessionLink,
  }) async {
    exportedEntries = entries;
    exported = (start: rangeStart, end: rangeEnd, entryId: entries.first.id);
  }
}

void main() {
  late LocalStore store;
  late UserSettings settings;
  late FakeCalendarRepository repository;
  late AppServices services;
  late ScheduleApi schedule;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    repository = FakeCalendarRepository(store: store);
    schedule = FakeScheduleApi(repository, (_) => const ScheduleResult([], 0));
    addTearDown(schedule.close);
    services = AppServices(
      store: store,
      repository: repository,
      settings: settings,
      actions: PlatformActions(webBaseUrl: defaultWebBase),
      reminders: ReminderService(store, repository, settings),
    );
  });

  tearDown(() async {
    services.reminders.dispose();
    settings.dispose();
    repository.dispose();
    await store.close();
  });

  testWidgets('日历截断有提示且失败保留上次成功快照', (tester) async {
    repository.results.add(
      const CalendarResult(entries: [], total: 501, truncated: true),
    );
    repository.results.add(const ApiException('离线'));
    await tester.pumpWidget(
      MaterialApp(
        home: CalendarScreen(services: services, scheduleApi: schedule),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('日程不完整'), findsOneWidget);
    expect(find.textContaining('暂不能导出'), findsOneWidget);
    expect(find.textContaining('共 501 条'), findsOneWidget);

    await tester.tap(find.byTooltip('下一月'));
    await tester.pumpAndSettle();
    expect(find.textContaining('这段时间的日程加载失败'), findsOneWidget);
    expect(find.textContaining('显示上次加载的日程'), findsOneWidget);
    expect(find.textContaining('共 501 条'), findsOneWidget);
  });

  testWidgets('统计同日发布和截止，导出同一订阅范围且仅保留截止事件', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(
      () => settings.update(
        settings.value.copyWith(
          subscriptionMode: 'custom',
          subscribedDepts: ['教务处'],
        ),
      ),
    );
    repository.results.add(
      const CalendarResult(
        entries: [
          CalendarEntry(
            id: 'first',
            title: '考试报名',
            source: '教务处',
            publishDate: '2026-10-02',
            deadline: '2026-10-03',
            revision: 9,
          ),
          CalendarEntry(
            id: 'same',
            title: '当天截止',
            source: '图书馆',
            publishDate: '2026-10-02',
            deadline: '2026-10-02',
          ),
        ],
        total: 2,
        truncated: false,
      ),
    );
    final actions = _CalendarActions();
    await tester.pumpWidget(
      MaterialApp(
        home: CalendarScreen(
          scheduleApi: schedule,
          clock: () => DateTime(2026, 10, 2),
          services: AppServices(
            store: store,
            repository: repository,
            settings: settings,
            actions: actions,
            reminders: services.reminders,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('发布 2 · 截止 1'), findsOneWidget);
    await tester.tap(find.text('导出日历（ICS）'));
    await tester.pumpAndSettle();
    expect(
      actions.exportedEntries.map((entry) => entry.id),
      unorderedEquals(['first', 'same']),
    );
    await tester.tap(find.text('仅截止'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅订阅来源'));
    await tester.pumpAndSettle();
    expect(find.text('当天截止'), findsNothing);
    await tester.tap(find.text('导出日历（ICS）'));
    await tester.pumpAndSettle();
    final only = actions.exportedEntries.single;
    expect(only.publishDate, isNull);
    expect(only.deadline, '2026-10-03');
    expect(only.revision, 9);
  });

  testWidgets('同日多阶段分别显示，发布计一次，仅截止导出不丢阶段', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1250));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const date = '2026-10-02';
    repository.results.add(
      CalendarResult(
        entries: [
          CalendarEntry(
            id: 'exam',
            title: '考试',
            source: '学院',
            publishDate: date,
            deadline: date,
            deadlineOccurrences: [
              DeadlineOccurrence(
                occurrenceId: 'a' * 32,
                label: '报名',
                date: date,
              ),
              DeadlineOccurrence(
                occurrenceId: 'b' * 32,
                label: '缴费',
                date: date,
                time: '15:00',
              ),
              DeadlineOccurrence(
                occurrenceId: 'c' * 32,
                label: '补交',
                date: '2026-11-01',
              ),
            ],
          ),
        ],
        total: 1,
        truncated: false,
      ),
    );
    final actions = _CalendarActions();
    await tester.pumpWidget(
      MaterialApp(
        home: CalendarScreen(
          scheduleApi: schedule,
          clock: () => DateTime(2026, 10, 2),
          services: AppServices(
            store: store,
            repository: repository,
            settings: settings,
            actions: actions,
            reminders: services.reminders,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('发布 1 · 截止 2'), findsOneWidget);
    expect(find.textContaining('缴费 · $date · 15:00 北京时间'), findsOneWidget);
    expect(find.textContaining('报名 · $date'), findsOneWidget);
    expect(find.textContaining('补交'), findsNothing);
    await tester.tap(find.text('仅截止'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出日历（ICS）'));
    await tester.pumpAndSettle();
    final exported = actions.exportedEntries.single;
    expect(exported.publishDate, isNull);
    expect(
      exported
          .events()
          .where((e) => e.date == date)
          .map((e) => e.occurrence?.label),
      ['报名', '缴费'],
    );
  });
  testWidgets('跨午夜及恢复前台时自动切换到新的本地月份', (tester) async {
    var now = DateTime(2026, 10, 31, 23, 59, 59);
    repository.results.addAll(
      List.filled(
        3,
        const CalendarResult(entries: [], total: 0, truncated: false),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: CalendarScreen(
          scheduleApi: schedule,
          services: services,
          clock: () => now,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2026年10月'), findsOneWidget);
    now = DateTime(2026, 11);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('2026年11月'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    now = DateTime(2026, 12);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('2026年12月'), findsOneWidget);
  });
  testWidgets('先显示对应月或周的缓存，离线时按实际日期范围导出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    final thursday = DateTime.utc(monday.year, monday.month, monday.day + 3);
    final number =
        1 + thursday.difference(DateTime.utc(thursday.year)).inDays ~/ 7;
    final isoWeek = '${thursday.year}-W${number.toString().padLeft(2, '0')}';
    final month = dateOnly(now).substring(0, 7);
    CachedValue<CalendarResult> snapshot({required bool week}) => CachedValue(
      CalendarResult(
        entries: [
          CalendarEntry(
            id: week ? 'week-notice' : 'month-notice',
            title: week ? '离线周议程通知' : '离线月日历通知',
            source: '教务处',
            publishDate: dateOnly(now),
          ),
        ],
        total: week ? 1 : 501,
        truncated: !week,
      ),
      now.subtract(const Duration(hours: 1)),
    );
    final monthResponse = Completer<CalendarResult>();
    final weekResponse = Completer<CalendarResult>();
    repository.cached[month] = snapshot(week: false);
    repository.cached[isoWeek] = snapshot(week: true);
    repository.results.addAll([monthResponse.future, weekResponse.future]);
    final actions = _CalendarActions();
    await tester.pumpWidget(
      MaterialApp(
        home: CalendarScreen(
          scheduleApi: schedule,
          services: AppServices(
            store: store,
            repository: repository,
            settings: settings,
            actions: actions,
            reminders: services.reminders,
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.text('离线月日历通知'), findsOneWidget);
    expect(find.textContaining('共 501 条'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    monthResponse.completeError(const ApiException('离线'));
    await tester.pumpAndSettle();
    expect(find.text('离线月日历通知'), findsOneWidget);

    await tester.tap(find.text('周议程'));
    await tester.pump();
    expect(find.text('离线周议程通知'), findsOneWidget);
    expect(find.text('离线月日历通知'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    weekResponse.completeError(const ApiException('离线'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('导出日历（ICS）'));
    await tester.pumpAndSettle();
    expect(actions.exported, (
      start: dateOnly(monday),
      end: dateOnly(sunday),
      entryId: 'week-notice',
    ));
  });
}
