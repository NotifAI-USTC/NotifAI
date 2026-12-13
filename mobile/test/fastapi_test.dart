import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/account_api.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final backend = Platform.environment['NOTIFAI_BACKEND'];
  test(
    'login, save and recover over real loopback FastAPI',
    () async {
      final python = Platform.isWindows
          ? '.venv/Scripts/python.exe'
          : '.venv/bin/python';
      final server = await Process.start('$backend/$python', [
        'scripts/export_examples.py',
        '--serve',
        '--port',
        '0',
      ], workingDirectory: backend);
      addTearDown(() async {
        server.kill();
        await server.exitCode.timeout(const Duration(seconds: 5));
      });
      final ready = await server.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((l) => l.contains('Uvicorn running on'))
          .timeout(const Duration(seconds: 15));
      final url = RegExp(r'http://127\.0\.0\.1:[0-9]+')
          .firstMatch(ready)!
          .group(0)!;
      final api = AccountApi(
        baseUrl: '$url/api',
        webBaseUrl: 'http://127.0.0.1:4173',
      );
      addTearDown(api.dispose);
      final first = await api.login('reader', 'local-contract-only');
      final id = first.user.id;
      final initial = await api.getSettings(first.token, id);
      expect(initial.revision, 0);
      final preferences = UserPreferences.defaults().copyWith(
        starredIds: ['course'],
        starredFolderMap: {'course': 'default'},
        importantIds: ['exam'],
      );
      await api.putSettings(first.token, id, 0, preferences);
      final second = await api.login('reader', 'local-contract-only');
      final restored = await api.getSettings(second.token, id);
      expect(restored.settings!.starredIds, ['course']);
      expect(restored.settings!.importantIds, isEmpty);
      sqfliteFfiInit();
      final store = await LocalStore.open(
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      addTearDown(store.close);
      final repository = NoticeRepository(store: store, baseUrl: '$url/api');
      addTearDown(repository.dispose);
      final page = await repository.list(NoticeQuery(keyword: '跨院'));
      expect(page.items.map((item) => item.id), ['course', 'exam']);
      expect((await repository.detail('course')).cleanContent, contains('学生证'));
      expect(
        (await repository.batch(['course', 'missing'], light: true)).missing,
        {'missing'},
      );
      await api.logout(second.token, id);
      expect(await api.getSession(second.token), isNull);
    },
    skip: backend == null
        ? 'Set NOTIFAI_BACKEND to the absolute path of a uv-synced backend checkout'
        : false,
  );
}
