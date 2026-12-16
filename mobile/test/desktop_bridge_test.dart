import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/services/desktop_bridge.dart';
import 'package:notifai_mobile/services/notice_link.dart';
import 'package:notifai_mobile/services/platform_actions.dart';

class _PublicDeadlines implements NoticeRepository {
  bool offline = false;
  bool empty = false;
  int requests = 0;
  @override
  Future<({List<DeadlineEntry> items, int total, bool incomplete})> deadlines({
    int days = 3,
    List<String> sources = const [],
    List<String> sourceIds = const [],
    int page = 1,
    int pageSize = 50,
  }) async {
    requests++;
    expect(sources, isEmpty);
    expect(sourceIds, isEmpty);
    if (offline) throw const ApiException('offline');
    if (empty) {
      return (items: const <DeadlineEntry>[], total: 0, incomplete: false);
    }
    return (
      items: [
        DeadlineEntry(
          id: 'personal',
          title: '不要展示标题',
          source: '院系',
          publishDate: null,
          deadline: '2028-02-29',
        ),
      ],
      total: 1,
      incomplete: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const web = 'https://notifai.top';
  const channel = MethodChannel('notifai/desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('只允许单条可信 HTTPS 分享，拒绝嵌套、混淆、歧义与认证回调', () {
    String? parse(String value) => noticeIdFromShare(value, webBaseUrl: web);
    expect(parse('【通知】报名\n【链接】$web/#/detail/abc_1'), 'abc_1');
    expect(parse('$web/n/abc-2'), 'abc-2');
    for (final raw in [
      '$web/#/detail/abc?state=secret',
      '$web/?next=evil#/detail/a',
      'https://x.invalid/?url=$web/n/abc',
      'https://user@notifai.top/n/abc',
      '$web.evil.org/n/abc',
      '$web:8443/n/abc',
      '$web/a/../n/abc',
      '$web/#/detail/a%2fb',
      '$web/#/detail/a/b',
      '$web/n/a $web/n/b',
      '$web/n/a\u202E',
      '$web/#/detail/a#b',
      'http://notifai.top/n/abc',
      'notifai://auth/complete',
      'notifai://detail/abc',
      'file:///etc/hosts',
      '${'x' * 16384} $web/n/abc',
    ]) {
      expect(parse(raw), isNull, reason: raw.length > 100 ? 'oversize' : raw);
    }
    expect(
      isWebsiteRootLink(Uri.parse('$web/#/detail/bad/extra'), webBaseUrl: web),
      isFalse,
    );
  });

  test('无小组件不查询，离线不把上次截止当作空结果，传输仅日期', () async {
    final repo = _PublicDeadlines();
    final bridge = DesktopBridge(repo, (_) => fail('意外导航'));
    addTearDown(bridge.dispose);
    var installed = false;
    final updates = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'hasWidget') return installed;
      updates.add(call.arguments);
      return null;
    });
    await bridge.refreshWidget();
    expect(repo.requests, 0);
    installed = true;
    await bridge.refreshWidget();
    repo.offline = true;
    await bridge.refreshWidget();
    expect(updates, ['2028-02-29']);
    repo.offline = false;
    repo.empty = true;
    await bridge.refreshWidget();
    expect(updates, ['2028-02-29', '']);
  });

  test('系统日历不把指定时刻变成全天，也不偷带同日的其他阶段', () async {
    final actions = PlatformActions.forHarmonyOS(webBaseUrl: web);
    final id = 'd' * 32;
    const date = '2028-02-29';
    final entry = CalendarEntry(
      id: 'exam',
      title: '考试',
      source: '教务处',
      publishDate: date,
      deadline: date,
      deadlineOccurrences: [
        DeadlineOccurrence(occurrenceId: 'e' * 32, label: '笔试', date: date),
        DeadlineOccurrence(
          occurrenceId: id,
          label: '面试',
          date: date,
          time: '15:10',
        ),
      ],
    );
    const files = MethodChannel('notifai/platform_actions');
    addTearDown(() => messenger.setMockMethodCallHandler(files, null));
    late String ics;
    messenger.setMockMethodCallHandler(files, (call) async {
      ics = utf8.decode((call.arguments as Map)['bytes'] as List<int>);
      return null;
    });
    await expectLater(
      actions.addCalendarEvent(entry, date: date),
      throwsA(isA<PlatformActionException>()),
    );
    await actions.addCalendarEvent(entry, date: date, occurrenceId: id);
    expect(ics, contains('UID:exam-deadline-$id@notifai'));
    expect(ics, contains('DTSTART:20280229T071000Z'));
    expect(ics, isNot(contains('笔试')));
    expect('BEGIN:VEVENT'.allMatches(ics), hasLength(1));
  });

  test('日历只传选中的全天事项及排他结束日，无法打开时备选单项 ICS', () async {
    final actions = PlatformActions.forHarmonyOS(webBaseUrl: web);
    const entry = CalendarEntry(
      id: 'a',
      title: '报名',
      source: '教务处',
      publishDate: '2028-02-10',
      deadline: '2028-02-29',
    );
    final drafts = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      drafts.add(call.arguments);
      if (drafts.length > 1) throw PlatformException(code: 'unavailable');
      return null;
    });
    await expectLater(
      actions.addCalendarEvent(entry, date: '2028-02-13'),
      throwsA(isA<PlatformActionException>()),
    );
    await actions.addCalendarEvent(entry, date: '2028-02-29');
    expect(drafts, [
      {
        'title': '截止 · 报名',
        'date': '2028-02-29',
        'nextDate': '2028-03-01',
        'link': '$web/#/detail/a',
      },
    ]);
    const files = MethodChannel('notifai/platform_actions');
    addTearDown(() => messenger.setMockMethodCallHandler(files, null));
    late String ics;
    messenger.setMockMethodCallHandler(files, (call) async {
      ics = String.fromCharCodes((call.arguments as Map)['bytes'] as List<int>);
      return null;
    });
    await actions.addCalendarEvent(entry, date: '2028-02-10');
    expect(ics, contains('DTSTART;VALUE=DATE:20280210'));
    expect(ics, isNot(contains('DTSTART;VALUE=DATE:20280229')));
  });
}
