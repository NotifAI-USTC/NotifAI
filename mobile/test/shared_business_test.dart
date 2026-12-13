import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/services/ics.dart';
import 'package:notifai_mobile/state/notice_feed.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> fixture(String file) => validatedRecord(
  jsonDecode(File('../tests/fixtures/$file.json').readAsStringSync()),
);
List<String> strings(Object? value) =>
    value == null ? const [] : (value as List).cast<String>();

void main() {
  sqfliteFfiInit();
  final vectors = fixture('business');
  final examples = fixture('examples');
  test('legacy backups normalize names, duplicate stars and dangling folder references', () {
    final prefs = UserPreferences.fromJson(
      vectors['backup'],
      importing: true,
    ).toJson();
    validatedRecord(vectors['normalized'])
        .forEach((k, v) => expect(prefs[k], v, reason: k));
  });
  for (final row
      in (vectors['calendar'] as List).cast<Map<String, dynamic>>()) {
    test('civil days through ${row['deadline']}', () {
      final today = parseDateOnly(row['today'] as String);
      final deadline = row['deadline'] as String;
      expect(remainingDays(deadline, now: today), row['days']);
      final entry = CalendarEntry.fromJson({
        'id': 'course',
        'title': '选课',
        'source': '教务处',
        'deadline': deadline,
        'publishDate': null,
        'revision': 7,
      });
      final ics = buildCalendarIcs(
        [entry, entry],
        rangeStart: deadline,
        rangeEnd: deadline,
      );
      expect('UID:course-deadline@notifai'.allMatches(ics), hasLength(1));
      expect(ics, contains('DTEND;VALUE=DATE:${row['end']}'));
      expect(ics, contains('SEQUENCE:7'));
    });
  }
  for (final row in (vectors['feed'] as List).cast<Map<String, dynamic>>()) {
    test('filters: ${row['name']}', () async {
      final store = await LocalStore.open(
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      addTearDown(store.close);
      final settings = UserSettings(store);
      addTearDown(settings.dispose);
      await settings.initialize();
      await settings.update(
        settings.value.copyWith(
          customTags: {
            'course': strings(vectors['backup']['customTags']['course']),
          },
          readIds: strings(row['readIds']),
          blacklistKeywords: strings(row['blacklist']),
          subscriptionMode: row.containsKey('subscriptions') ? 'custom' : 'all',
          subscribedDepts: strings(row['subscriptions']),
        ),
      );
      final client = MockClient((request) async {
        final body = request.url.path.endsWith('/sources')
            ? [
                {'id': 'teach', 'name': '教务处', 'group': '教学', 'noticeCount': 3},
              ]
            : examples['lightList']['body'];
        return http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      addTearDown(client.close);
      final repo = NoticeRepository(
        baseUrl: 'https://app.invalid/api',
        store: store,
        client: client,
      );
      addTearDown(repo.dispose);
      await repo.sources();
      final feed = NoticeFeed(repo, settings);
      addTearDown(feed.dispose);
      final filters = FeedFilters(
        tags: strings(row['tags']),
        categories: strings(row['categories']),
        hasDeadline: row['hasDeadline'] as bool?,
      );
      await feed.apply(filters.hasConstraints ? filters : null);
      expect(feed.error, isNull);
      expect(feed.visible.map((n) => n.id), row['ids']);
    });
  }
}
