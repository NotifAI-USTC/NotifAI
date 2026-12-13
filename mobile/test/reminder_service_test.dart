import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('notifai/reminders');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final when = DateTime.now().add(const Duration(days: 1));
  final deadline = dateOnly(when.add(const Duration(days: 2)));
  late LocalStore store;
  late UserSettings settings;
  late ReminderService service;
  late NoticeRepository repository;
  late Set<int> pending, refused, ignored;
  late List<int> cancellations;
  late Map<String, Object> response;
  late bool offline, permissionError;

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
    response = {'items': [for (final id in ids) notice(id).toJson()]};
    await settings.update(settings.value.copyWith(
      importantIds: ids,
      notificationEnabled: true,
    ));
  }

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(path: inMemoryDatabasePath, factory: databaseFactoryFfi);
    settings = UserSettings(store);
    await settings.initialize();
    pending = {};
    refused = {};
    ignored = {};
    cancellations = [];
    offline = false;
    permissionError = false;
    response = {'items': []};
    final client = MockClient((request) async {
      if (offline) throw http.ClientException('offline');
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200);
    });
    addTearDown(client.close);
    repository = NoticeRepository(store: store, baseUrl: 'https://example.org/api', client: client);
    service = ReminderService.harmony(store, repository, settings);
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'isNotificationEnabled':
          if (permissionError) throw PlatformException(code: 'permission query failed');
          return true;
        case 'pending':
          return pending.toList();
        case 'schedule':
          final args = call.arguments as List;
          final id = args.first as int;
          final preview = args.sublist(2, 4).join();
          expect(preview, isNot(contains(notice(args[1] as String).title)));
          expect(preview, isNot(contains(deadline)));
          if (refused.contains(id)) throw PlatformException(code: 'agent limit');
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

  test('batch distinguishes malformed and omitted rows from explicit absence', () async {
    response = {
      'items': [
        notice('found').toJson(),
        {'id': 'invalid'},
        notice('partial').toJson()..remove('deadline'),
        {'id': 'conflict'},
      ],
      'missing': ['gone', 'conflict'],
    };
    final result = await repository.batch(['found', 'invalid', 'partial', 'omitted', 'gone', 'conflict'], light: true);
    expect(result.found.single.id, 'found');
    expect(result.missing, {'gone'});
    expect(result.unknown, {'invalid', 'partial', 'omitted', 'conflict'});
  });

  test('only explicit absence or confirmed deadline changes remove reminders', () async {
    await seed(['invalid', 'omitted', 'gone', 'changed', 'cleared', 'older']);
    pending.addAll([100, 101, 102, 103, 104, 105]);
    response = {
      'items': [
        {'id': 'invalid'},
        {...notice('changed').toJson(), 'deadline': dateOnly(when)},
        {...notice('cleared').toJson(), 'deadline': null},
        {...notice('older').toJson(), 'deadline': null, 'lastCrawl': '2026-10-01T00:00:00Z'},
      ],
      'missing': ['gone'],
    };
    await service.initialize();
    expect(cancellations, unorderedEquals([102, 103, 104]));
    expect(pending, {100, 101, 105});
    expect(service.plans.map((plan) => plan.id), unorderedEquals(['invalid', 'omitted', 'older']));
    expect(service.plans.every((plan) => plan.deadlineUnchecked && plan.needsRetry), isTrue);
  });

  test('an old full detail cannot cancel a newer plan during an outage', () async {
    await seed(['active']);
    await repository.saveDetail(Notice.fromJson({
      ...notice('active').toJson(),
      'lastCrawl': '2026-09-01T00:00:00Z',
      'deadline': null,
      'cleanContent': '旧正文',
    }));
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
  });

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
    expect((await store.read('reminders.v1:account:alice') as Map)['plans'], isNotEmpty);
  });

  test('repeat initialize retries storage and individual Harmony registration failures', () async {
    await store.write('reminders.v1', {'version': 1, 'plans': 'bad'});
    await expectLater(service.initialize(), throwsA(isA<ReminderException>()));
    expect(service.error, isNotNull);
    refused.add(101);
    ignored.add(102);
    await seed(['ok', 'refused', 'ignored']);
    await service.initialize();
    ReminderPlan plan(String id) => service.plans.singleWhere((plan) => plan.id == id);
    expect(plan('ok').registration, ReminderRegistration.registered);
    expect(plan('refused').registration, ReminderRegistration.failed);
    expect(plan('refused').statusLabel, contains('agent limit'));
    expect(plan('ignored').registration, ReminderRegistration.failed);
    expect(plan('ignored').statusLabel, contains('HarmonyOS'));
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
}
