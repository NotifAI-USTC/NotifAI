import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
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


class _CalendarActions extends PlatformActions {
  _CalendarActions() : super(webBaseUrl: defaultWebBase);

  ({String start, String end, String entryId})? exported;

  @override
  Future<void> exportCalendar(
    List<CalendarEntry> entries, {
    required String rangeStart,
    required String rangeEnd,
  }) async {
    exported = (start: rangeStart, end: rangeEnd, entryId: entries.single.id);
  }
}

void main() {
  late LocalStore store;
  late UserSettings settings;
  late FakeCalendarRepository repository;
  late AppServices services;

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
      MaterialApp(home: CalendarScreen(services: services)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('本月通知超过 500 条'), findsOneWidget);
    expect(find.textContaining('共 501 条'), findsOneWidget);

    await tester.tap(find.byTooltip('下一月'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法加载当前范围通知：离线'), findsOneWidget);
    expect(find.textContaining('以下仍显示上次成功内容'), findsOneWidget);
    expect(find.textContaining('共 501 条'), findsOneWidget);
  });

  testWidgets('先显示对应月或周的缓存，离线时按实际日期范围导出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    final thursday = DateTime.utc(monday.year, monday.month, monday.day + 3);
    final number = 1 + thursday.difference(DateTime.utc(thursday.year)).inDays ~/ 7;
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
    await tester.pumpWidget(MaterialApp(
      home: CalendarScreen(services: AppServices(
        store: store,
        repository: repository,
        settings: settings,
        actions: actions,
        reminders: services.reminders,
      )),
    ));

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

    await tester.tap(find.text('导出可见范围 ICS'));
    await tester.pumpAndSettle();
    expect(actions.exported, (start: dateOnly(monday), end: dateOnly(sunday), entryId: 'week-notice'));
  });
}
