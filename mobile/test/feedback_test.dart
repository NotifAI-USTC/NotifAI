import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/app.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/features/organizer.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/services/reminder_service.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late LocalStore store;
  late UserSettings settings;
  late NoticeRepository repository;
  late http.Client client;
  late AppServices services;

  setUp(() async {
    sqfliteFfiInit();
    store = await LocalStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    settings = UserSettings(store);
    await settings.initialize();
    client = MockClient(
      (_) async => http.Response(
        '{"items":[],"total":0,"nextCursor":null}',
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    repository = NoticeRepository(
      store: store,
      baseUrl: 'https://example.org/api',
      client: client,
    );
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
    client.close();
    await store.close();
  });

  testWidgets('意见反馈先展示邮箱，可复制或发邮件', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: UserScreen(services: services, onOnboardingReset: () {}),
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.text('意见反馈');
    await tester.scrollUntilVisible(entry, 400);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.text('邮件反馈'), findsOneWidget);
    expect(find.text('反馈邮箱'), findsOneWidget);
    expect(find.text(PlatformActions.feedbackEmail), findsOneWidget);
    expect(find.text('复制邮箱'), findsOneWidget);
    expect(find.text('发邮件'), findsOneWidget);
    expect(copied, isEmpty);

    await tester.tap(find.text('复制邮箱'));
    await tester.pumpAndSettle();
    expect(copied, [PlatformActions.feedbackEmail]);
    expect(find.text('邮箱已复制'), findsOneWidget);

    // No mail application is installed in the test environment: the dialog
    // stays open and reports the failure instead of closing silently.
    await tester.tap(find.text('发邮件'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(PlatformActions.feedbackEmail), findsOneWidget);
  });
}
