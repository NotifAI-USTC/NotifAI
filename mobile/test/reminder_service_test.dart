import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'personal_workspace_test.dart' show taskSessionJson;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('notifai/reminders');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final when = DateTime.now().add(const Duration(days: 1));
  final deadline = dateOnly(when.add(const Duration(days: 2)));
  late LocalStore store;
  late UserSettings settings;
  late ReminderService service;
  late NoticeRepository repository;
  late Set<int> pending, refused, ignored;
  late List<int> cancellations;
  late Map<int, String> payloads;
  late Map<String, Object> response;
  late bool offline, permissionError;
  late List<String> previews;

  Notice notice(String id) => Notice(
    id: id,
    title: '通知 $id',
    source: '教务处',
    originUrl: '',
    publishDate: null,
    deadline: deadline,
    lastCrawl: '2026-10-03T00:00:00Z',
  );

  Future<void> seed(List<String> ids, {String key = 'reminders.v1'}) async {
    await store.write(key, {
      'version': 1,
      'plans': [
        for (final (index, id) in ids.indexed)
          ReminderPlan(
            id: id,
            title: notice(id).title,
            when: when,
            deadline: deadline,
            notificationId: index + 100,
            lastCrawl: notice(id).lastCrawl,
          ).toJson(),
      ],
    });
    response = {
      'items': [for (final id in ids) notice(id).toJson()],
    };
    await settings.update(
      settings.value.copyWith(importantIds: ids, notificationEnabled: true),
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    pending = {};
    previews = [];
    refused = {};
    ignored = {};
    cancellations = [];
    payloads = {};
    offline = false;
    permissionError = false;
    response = {'items': []};
    final client = MockClient((request) async {
      if (offline) throw http.ClientException('offline');
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    });
    addTearDown(client.close);
    repository = NoticeRepository(
      store: store,
      baseUrl: 'https://example.org/api',
      client: client,
    );
    service = ReminderService.harmony(store, repository, settings);
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'isNotificationEnabled':
          if (permissionError) {
            throw PlatformException(code: 'permission query failed');
          }
          return true;
        case 'sendTest':
          previews.add((call.arguments as List).join());
          return null;
        case 'pending':
          return pending.toList();
        case 'schedule':
          final args = call.arguments as List;
          final id = args.first as int;
          payloads[id] = args[1] as String;
          final preview = args.sublist(2, 4).join();
          expect(preview, isNot(contains(notice(args[1] as String).title)));
          expect(preview, isNot(contains(deadline)));
          if (refused.contains(id)) {
            throw PlatformException(code: 'agent limit');
          }
          if (!ignored.contains(id)) pending.add(id);
          return null;
        case 'cancel':
          cancellations.add(call.arguments as int);
          pending.remove(call.arguments);
          return null;
        default:
          throw MissingPluginException();
      }
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    service.dispose();
    repository.dispose();
    settings.dispose();
    await store.close();
  });

  test('前台并发检查只领取一次提醒，完成、隐藏、取消、稍后不显示，通知预览不泄露标题', () async {
    await seed([]);
    await service.initialize();
    final workspace = PersonalWorkspace(store, settings);
    final now = DateTime.utc(2026, 3, 1, 4, 15);
    final messages = <String>[];
    for (final task in [
      PersonalTask(title: '个人隐私', remindAt: now),
      PersonalTask(title: '隐藏', remindAt: now, hidden: true),
      PersonalTask(title: '已完成', remindAt: now, completedAt: now),
      PersonalTask(title: '已取消', remindAt: now, cancelled: true),
      PersonalTask(
        title: '稍后',
        remindAt: now,
        snoozedUntil: now.add(const Duration(hours: 1)),
      ),
    ]) {
      await workspace.changeTask(task, create: true);
    }
    Future<void> check() =>
        service.checkTaskReminders(now: now, onMessage: messages.add);
    await Future.wait([check(), check()]);
    await check();
    expect(messages, ['待办提醒：个人隐私']);
    expect(previews.single, isNot(contains('个人隐私')));
    final tasks = await workspace.tasks();
    expect(tasks.first.notifiedAt, now);
    expect(tasks.skip(1).every((t) => t.notifiedAt == null), isTrue);
    permissionError = true;
    await service.checkTaskReminders(
      now: now.add(const Duration(hours: 1)),
      onMessage: messages.add,
    );
    expect(messages.last, contains('稍后'));
    expect(previews, hasLength(1));
  });

  test('关联动作必须在线核对，改期不触发旧提醒，取消后停止，过旧版本不授权', () async {
    final workspace = PersonalWorkspace(store, settings);
    final session = ScheduleSession.fromJson(taskSessionJson());
    await workspace.addAction(session, session.actions.single);
    final now = DateTime.utc(2026, 3, 1, 4, 15);
    final messages = <String>[];
    var status = 503;
    var latest = taskSessionJson();
    final client = MockClient((request) async {
      expect(request.url.path, '/api/schedule/notice/n');
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [latest],
          }),
        ),
        status,
      );
    });
    addTearDown(client.close);
    final api = ScheduleApi(repository, client: client);
    Future<void> check(DateTime clock) => service.checkTaskReminders(
      now: clock,
      api: api,
      onMessage: messages.add,
    );
    await check(now);
    expect(service.uncheckedTaskNotices, {'n'});
    expect((await workspace.tasks()).single.notifiedAt, isNull);
    status = 200;
    latest = taskSessionJson(date: '2026-03-02', version: 2);
    await check(now);
    final pending = (await workspace.tasks()).single;
    expect(pending.deadlines.single.date, '2026-03-01');
    expect(pending.proposed!.single.date, '2026-03-02');
    expect(service.uncheckedTaskNotices, isEmpty);
    final next = now.add(const Duration(days: 1));
    latest = taskSessionJson();
    await check(next);
    expect(messages, isEmpty);
    expect(service.uncheckedTaskNotices, {'n'});
    latest = taskSessionJson(date: '2026-03-02', version: 2);
    await check(next);
    await check(next);
    expect(messages, ['待办提醒：讲座']);
    latest = taskSessionJson(
      date: '2026-03-03',
      status: 'cancelled',
      version: 3,
    );
    await check(next.add(const Duration(days: 1)));
    expect((await workspace.tasks()).single.cancelled, isTrue);
    expect(messages, hasLength(1));
  });

  const first = '0123456789abcdef0123456789abcdef';
  const second = '123456789abcdef0123456789abcdef0';
  Map<String, dynamic> stage(String id, {String? day, String? time}) => {
    'occurrenceId': id,
    'label': id == first ? '报名' : '上传材料',
    'date': day ?? deadline,
    'time': time,
    'audience': '研究生',
  };

  Map<String, dynamic> article(List<Object> stages, {int revision = 7}) => {
    ...notice('active').toJson(),
    'revision': revision,
    'deadlineOccurrences': stages,
  };

  Future<void> schedulePair() async {
    await settings.update(
      settings.value.copyWith(
        importantIds: ['active'],
        notificationEnabled: true,
      ),
    );
    await service.initialize();
    final data = article([stage(first, time: '10:00'), stage(second)]);
    response = {
      'items': [data],
    };
    final n = Notice.fromJson(data);
    await service.schedule(n, when, occurrenceId: first);
    await service.schedule(n, when, occurrenceId: second);
  }

  test('同日阶段独立注册、替换、取消；系统载荷始终是通知 ID', () async {
    await schedulePair();
    expect(payloads, {100: 'active', 101: 'active'});
    final n = Notice.fromJson(
      article([stage(first, time: '10:00'), stage(second)]),
    );
    await expectLater(
      service.schedule(n, when),
      throwsA(isA<ReminderException>()),
    );
    await expectLater(
      service.schedule(
        n,
        DateTime.parse('${deadline}T10:01:00+08:00'),
        occurrenceId: first,
      ),
      throwsA(isA<ReminderException>()),
    );
    final replacement = when.add(const Duration(minutes: 2));
    await service.schedule(n, replacement, occurrenceId: first);
    service.dispose();
    service = ReminderService.harmony(store, repository, settings);
    await service.initialize();
    expect(
      service.plans.singleWhere((p) => p.occurrenceId == first).when,
      replacement,
    );
    expect(
      service.plans.singleWhere((p) => p.occurrenceId == second).when,
      when,
    );
    await service.cancel('active', occurrenceId: first);
    expect(cancellations, [100]);
    expect(service.plans.single.occurrenceId, second);
    expect(pending, {101});
    await settings.toggleImportant('active');
    await service.initialize();
    expect(pending, isEmpty);
  });

  test('仅核对原阶段；旧服务、脏行和旧版本不取消，改时或删除只取消对应计划', () async {
    await schedulePair();
    for (final item in [
      {...article([]), 'deadline': null}..remove('deadlineOccurrences'),
      article([stage(first, time: '24:01')]),
      article([stage(second), stage(second)]),
      article([], revision: 6),
    ]) {
      response = {
        'items': [item],
      };
      await service.initialize();
      expect(pending, {100, 101});
      expect(service.plans.every((p) => p.deadlineUnchecked), isTrue);
    }
    response = {
      'items': [
        {
          ...article([stage(second), stage(first, time: '09:00')], revision: 9),
          'deadline': dateOnly(when),
        },
      ],
    };
    await service.initialize();
    expect(cancellations, [100]);
    expect(service.plans.single.occurrenceId, second);
    expect(service.plans.single.needsRetry, isFalse);
    response = {
      'items': [article([], revision: 8)],
    };
    await service.initialize();
    expect(pending, {101});
    response = {
      'items': [
        article([stage(first)], revision: 10),
      ],
    };
    await service.initialize();
    expect(service.plans, isEmpty);
    expect(pending, isEmpty);
  });

  test('旧计划同日多项不猜阶段，唯一日期可原编号迁移，后续改期取消', () async {
    await seed(['active']);
    response = {
      'items': [
        article([stage(first), stage(second)]),
      ],
    };
    await service.initialize();
    expect(service.plans.single.deadlineUnchecked, isTrue);
    expect(service.plans.single.occurrenceId, isNull);
    response = {
      'items': [
        article([stage(first, day: dateOnly(when)), stage(second)]),
      ],
    };
    await service.initialize();
    expect(service.plans.single.occurrenceId, second);
    expect(pending, {100});
    service.dispose();
    service = ReminderService.harmony(store, repository, settings);
    response = {
      'items': [
        article([stage(first), stage(second, day: dateOnly(when))]),
      ],
    };
    await service.initialize();
    expect(cancellations, [100]);
    expect(service.plans, isEmpty);
  });

  test(
    'batch distinguishes malformed and omitted rows from explicit absence',
    () async {
      response = {
        'items': [
          notice('found').toJson(),
          {'id': 'invalid'},
          notice('partial').toJson()..remove('deadline'),
          {'id': 'conflict'},
        ],
        'missing': ['gone', 'conflict'],
      };
      final result = await repository.batch([
        'found',
        'invalid',
        'partial',
        'omitted',
        'gone',
        'conflict',
      ], light: true);
      expect(result.found.single.id, 'found');
      expect(result.missing, {'gone'});
      expect(result.unknown, {'invalid', 'partial', 'omitted', 'conflict'});
    },
  );

  test(
    'only explicit absence or confirmed deadline changes remove reminders',
    () async {
      await seed(['invalid', 'omitted', 'gone', 'changed', 'cleared', 'older']);
      pending.addAll([100, 101, 102, 103, 104, 105]);
      response = {
        'items': [
          {'id': 'invalid'},
          {...notice('changed').toJson(), 'deadline': dateOnly(when)},
          {...notice('cleared').toJson(), 'deadline': null},
          {
            ...notice('older').toJson(),
            'deadline': null,
            'lastCrawl': '2026-10-01T00:00:00Z',
          },
        ],
        'missing': ['gone'],
      };
      await service.initialize();
      expect(cancellations, unorderedEquals([102, 103, 104]));
      expect(pending, {100, 101, 105});
      expect(
        service.plans.map((plan) => plan.id),
        unorderedEquals(['invalid', 'omitted', 'older']),
      );
      expect(
        service.plans.every(
          (plan) => plan.deadlineUnchecked && plan.needsRetry,
        ),
        isTrue,
      );
    },
  );

  test(
    'an old full detail cannot cancel a newer plan during an outage',
    () async {
      await seed(['active']);
      await repository.saveDetail(
        Notice.fromJson({
          ...notice('active').toJson(),
          'lastCrawl': '2026-09-01T00:00:00Z',
          'deadline': null,
          'cleanContent': '旧正文',
        }),
      );
      offline = true;
      pending.add(100);
      await service.initialize();
      expect(cancellations, isEmpty);
      expect(service.plans.single.deadlineUnchecked, isTrue);
      offline = false;
      await service.initialize();
      expect(service.plans.single.needsRetry, isFalse);
      final cached = await repository.cachedNotice('active');
      expect(cached!.value.deadline, deadline);
      expect(cached.value.cleanContent, '旧正文');
      final all = await repository.cachedNotices();
      expect(all.single.deadline, deadline);
      expect(all.single.cleanContent, '旧正文');
      await settings.toggleImportant('active');
      await service.initialize();
      expect(service.plans, isEmpty);
      expect(pending, isEmpty);
    },
  );

  test('unverified cold start and warm suspension preserve OS plans; logout clears them', () async {
    await settings.switchProfile(account: true);
    pending.add(100);
    await service.initialize();
    expect(cancellations, isEmpty);
    expect(pending, {100});
    service.dispose();
    await settings.switchProfile(account: true, accountId: 'alice');
    await seed(['active'], key: 'reminders.v1:account:alice');
    service = ReminderService.harmony(store, repository, settings);
    await service.initialize();
    expect(service.plans.single.id, 'active');
    await settings.switchProfile(account: true);
    await service.initialize();
    expect(service.plans, isEmpty);
    expect(pending, {100});
    expect(cancellations, isEmpty);
    await settings.switchProfile(account: false);
    await service.initialize();
    expect(pending, isEmpty);
    expect(cancellations, [100]);
    expect(
      (await store.read('reminders.v1:account:alice') as Map)['plans'],
      isNotEmpty,
    );
  });

  test('repeat initialize retries storage and individual Harmony registration failures', () async {
    await store.write('reminders.v1', {'version': 1, 'plans': 'bad'});
    await expectLater(service.initialize(), throwsA(isA<ReminderException>()));
    expect(service.error, isNotNull);
    refused.add(101);
    ignored.add(102);
    await seed(['ok', 'refused', 'ignored']);
    await service.initialize();
    ReminderPlan plan(String id) =>
        service.plans.singleWhere((plan) => plan.id == id);
    expect(plan('ok').registration, ReminderRegistration.registered);
    expect(plan('refused').registration, ReminderRegistration.failed);
    expect(plan('refused').statusLabel, contains('提醒设置失败，请重试'));
    expect(plan('refused').failure, contains('agent limit'));
    expect(plan('ignored').registration, ReminderRegistration.failed);
    expect(plan('ignored').statusLabel, contains('提醒设置失败，请重试'));
    expect(plan('ignored').failure, contains('HarmonyOS'));
    permissionError = true;
    await service.initialize();
    expect(plan('ok').registration, ReminderRegistration.pending);
    expect(pending, {100});
    permissionError = false;
    refused.clear();
    ignored.clear();
    await service.initialize();
    expect(service.plans.every((plan) => !plan.needsRetry), isTrue);
    expect(pending, {100, 101, 102});
    expect(service.error, isNull);
  });
  // 2026-03-01 12:15 in Beijing.
  final scanNow = DateTime.utc(2026, 3, 1, 4, 15);
  const linkedAction = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  Map<String, dynamic> deadlineRow({
    String id = 'n',
    String? occurrenceId = first,
    String date = '2026-03-01',
    String? time = '14:00',
    String source = '教务处',
    String title = '选课',
    String summary = '',
    bool before = false,
  }) => {
    'id': id,
    'title': title,
    'source': source,
    'publishDate': '2026-02-20',
    'deadline': date,
    if (occurrenceId != null) ...{
      'occurrenceId': occurrenceId,
      'deadlineLabel': '报名',
      'deadlineTime': time,
      'before': before,
    },
    'aiSummary': summary,
    'targetAudience': '研究生',
  };

  Future<void> enableScan(List<Map<String, dynamic>> items) async {
    await settings.update(settings.value.copyWith(notificationEnabled: true));
    await service.initialize();
    response = {'items': items, 'total': items.length};
  }

  test('订阅范围内今明确认截止只提醒一次，排除个人事项、过期、屏蔽词和范围外来源', () async {
    final workspace = PersonalWorkspace(store, settings);
    final session = ScheduleSession.fromJson(taskSessionJson());
    await workspace.addAction(session, session.actions.single);
    await enableScan([
      deadlineRow(),
      deadlineRow(occurrenceId: second, date: '2026-03-02', time: null),
      deadlineRow(id: 'past', occurrenceId: linkedAction, time: '10:00'),
      deadlineRow(
        id: 'later',
        occurrenceId: 'dddddddddddddddddddddddddddddddd',
        date: '2026-03-03',
      ),
      deadlineRow(id: 'legacy', occurrenceId: null, time: null),
      deadlineRow(
        id: 'blocked',
        occurrenceId: 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
        title: '征兵',
      ),
      deadlineRow(
        id: 'other',
        occurrenceId: 'ffffffffffffffffffffffffffffffff',
        source: '图书馆',
      ),
    ]);
    await settings.update(
      settings.value.copyWith(
        subscriptionMode: 'custom',
        subscribedDepts: ['教务处'],
        blacklistKeywords: ['征兵'],
      ),
    );
    final messages = <String>[];
    await service.checkDdlReminders(now: scanNow, onMessage: messages.add);
    expect(messages, ['有 2 项订阅通知今明截止，请查看近期截止']);
    expect(previews, hasLength(2));
    expect(previews.first, contains('选课'));
    expect(previews.first, contains('2026-03-01（北京时间）'));
    final stored = await store.read('ddl-reminders.v1') as List;
    expect(stored, hasLength(2));
    expect(
      stored.every(
        (key) =>
            (key as String).endsWith('2026-03-01') ||
            key.endsWith('2026-03-02'),
      ),
      isTrue,
    );

    await service.checkDdlReminders(now: scanNow, onMessage: messages.add);
    expect(messages, hasLength(1));
    expect(previews, hasLength(2));
  });

  test('按账号隔离已发送记录，扫描失败保留上次结果', () async {
    await settings.switchProfile(account: true, accountId: 'alice');
    await enableScan([deadlineRow()]);
    final messages = <String>[];
    await service.checkDdlReminders(now: scanNow, onMessage: messages.add);
    expect(messages, ['订阅截止提醒：选课']);
    final key = 'ddl-reminders.v1:account:alice';
    expect(await store.read(key), hasLength(1));

    offline = true;
    await service.checkDdlReminders(now: scanNow, onMessage: messages.add);
    expect(messages, hasLength(1));
    expect(await store.read(key), hasLength(1));

    offline = false;
    await settings.switchProfile(account: false);
    await enableScan([deadlineRow()]);
    await service.checkDdlReminders(now: scanNow, onMessage: messages.add);
    expect(messages, hasLength(2));
    expect(await store.read('ddl-reminders.v1'), hasLength(1));
  });

  test('未开启本地通知时不扫描', () async {
    await service.initialize();
    response = {
      'items': [deadlineRow()],
      'total': 1,
    };
    final messages = <String>[];
    await service.checkDdlReminders(now: scanNow, onMessage: messages.add);
    expect(messages, isEmpty);
    expect(previews, isEmpty);
    expect(await store.read('ddl-reminders.v1'), isNull);
  });
}
