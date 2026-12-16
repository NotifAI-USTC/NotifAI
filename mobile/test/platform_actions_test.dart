import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const channel = MethodChannel('notifai/platform_actions');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final actions = PlatformActions.forHarmonyOS(
    webBaseUrl: 'https://app.notifai.test',
  );

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Matcher actionError(String message) => isA<PlatformActionException>().having(
    (error) => error.message,
    'message',
    message,
  );

  test('trusted links cannot escape the HTTPS host allowlist', () async {
    final opened = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      opened.add(call.arguments as String);
      return null;
    });
    for (final rejected in [
      'https://ustc.edu.cn.example.test/original',
      'https://user:pass@ustc.edu.cn/original',
      'http://ustc.edu.cn/original',
      'mailto:recipient@example.test',
    ]) {
      await expectLater(
        actions.openUrl(rejected, trusted: true),
        throwsA(isA<PlatformActionException>()),
      );
    }
    await actions.openUrl('https://www.ustc.edu.cn/original', trusted: true);
    expect(opened, ['https://www.ustc.edu.cn/original']);
  });

  test(
    'failed SSO launch does not expose the URL or fall back in-app',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(
          code: 'unavailable',
          message: call.arguments as String,
        );
      });
      await expectLater(
        actions.openAccountAuthentication(
          'https://auth.example.test/start?state=private',
        ),
        throwsA(actionError('无法打开统一身份认证页面')),
      );
    },
  );

  test(
    'feedback prefills the recipient and a percent-encoded subject',
    () async {
      late Uri opened;
      messenger.setMockMethodCallHandler(channel, (call) async {
        opened = Uri.parse(call.arguments as String);
        return null;
      });
      await actions.feedback();
      expect(opened.scheme, 'mailto');
      expect(opened.path, PlatformActions.feedbackEmail);
      expect(opened.query, 'subject=${Uri.encodeComponent('NotifAI 意见反馈')}');
    },
  );

  test(
    'picker cancellation and invalid files do not overwrite preferences',
    () async {
      final store = await LocalStore.open(
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      addTearDown(store.close);
      final settings = UserSettings(store);
      addTearDown(settings.dispose);
      await settings.initialize();
      await settings.setTheme('light');

      Object? selected;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments, maxPreferenceBytes);
        final response = selected;
        if (response is PlatformException) throw response;
        return response;
      });
      await actions.importPreferences(settings);
      expect(settings.value.darkMode, 'light');

      selected = PlatformException(code: 'file_too_large');
      await expectLater(
        actions.importPreferences(settings),
        throwsA(actionError('偏好文件不能超过 5 MiB')),
      );
      expect(settings.value.darkMode, 'light');

      selected = Uint8List(0);
      await expectLater(
        actions.importPreferences(settings),
        throwsA(actionError('偏好文件为空')),
      );
      expect(settings.value.darkMode, 'light');

      selected = Uint8List.fromList([0xf0, 0x9f]);
      await expectLater(
        actions.importPreferences(settings),
        throwsA(actionError('偏好文件必须为有效的 UTF-8 编码')),
      );
      expect(settings.value.darkMode, 'light');

      selected = utf8.encoder.convert(
        '\uFEFF{"darkMode":"dark","blacklistKeywords":["讲座"]}',
      );
      await actions.importPreferences(settings);
      expect(settings.value.darkMode, 'dark');
      expect(settings.value.blacklistKeywords, ['讲座']);

      late Map<Object?, Object?> document;
      messenger.setMockMethodCallHandler(channel, (call) async {
        document = call.arguments as Map<Object?, Object?>;
        return null;
      });
      await actions.exportPreferences(settings);
      expect(
        document['name'],
        matches(r'^notifai-settings-\d{4}-\d{2}-\d{2}\.json$'),
      );
      final backup = jsonDecode(
        utf8.decode(document['bytes'] as Uint8List),
      ) as Map<String, Object?>;
      expect(backup['darkMode'], 'dark');
      expect(backup['blacklistKeywords'], ['讲座']);
    },
  );

  test('calendar picker receives a named UTF-8 ICS file', () async {
    late Map<Object?, Object?> document;
    messenger.setMockMethodCallHandler(channel, (call) async {
      document = call.arguments as Map<Object?, Object?>;
      return null;
    });
    await actions.exportCalendar(
      [
        CalendarEntry.fromJson({
          'id': 'notice-1',
          'title': '科学讲座',
          'source': '中国科学技术大学',
          'publishDate': '2026-11-08',
        }),
      ],
      rangeStart: '2026-11-01',
      rangeEnd: '2026-11-30',
    );
    expect(document['name'], 'notifai-calendar-2026-11-01.ics');
    final content = utf8.decode(document['bytes'] as Uint8List);
    expect(content, startsWith('BEGIN:VCALENDAR\r\n'));
    expect(content, contains('DTSTART;VALUE=DATE:20261108\r\n'));
    expect(content, contains('SUMMARY:发布 · 科学讲座\r\n'));
    expect(content, endsWith('END:VCALENDAR\r\n'));
  });
}
