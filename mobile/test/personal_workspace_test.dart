import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_analysis.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/features/notice_evidence.dart';
import 'package:notifai_mobile/services/collection_export.dart';
import 'package:notifai_mobile/services/notice_content.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Notice _notice({
  String id = 'n',
  String? status,
  Map<String, dynamic>? details,
}) => Notice(
  id: id,
  title: '讲座',
  source: '教务处',
  publishDate: null,
  originUrl: '',
  cleanContent: '在图书馆举办',
  aiSummary: '原有摘要',
  matchSnippet: '查询上下文',
  analysisStatus: status,
  analysisDetails: details,
);

class _PackRepository extends NoticeRepository {
  _PackRepository(LocalStore store)
    : super(store: store, baseUrl: 'https://example.org/api');
  @override
  Future<NoticeBatchResult> batch(
    List<String> ids, {
    bool light = false,
  }) async {
    expect(light, isFalse);
    expect(ids, ['new', 'missing']);
    return NoticeBatchResult(
      found: [_notice(id: 'new')],
      missing: {'missing'},
      unknown: {},
    );
  }
}

void main() {
  test('日期不生成午夜或最后一分钟；跨北京时间日界才逾期', () {
    final date = CampusDue('2026-02-01');
    expect(date.label, isNot(contains(':')));
    expect(date.time, isNull);
    expect(date.stateAt(DateTime.utc(2026, 2, 1, 15, 59, 59)), '今天到期');
    expect(date.stateAt(DateTime.utc(2026, 2, 1, 16)), '已逾期');
    expect(
      CampusDue('2026-02-01', '09:00').stateAt(DateTime.utc(2026, 2, 1, 2)),
      '已逾期',
    );
  });

  test('损坏的时间不覆盖其他截止事项；需复核优先于完成', () {
    final analysis = NoticeAnalysis(
      _notice(
        status: 'completed',
        details: {
          'deadlines': [
            {'label': '报名', 'date': '2026-02-01'},
            {
              'label': '提交',
              'date': '2026-02-02',
              'time': '18:00',
              'audience': '研究生',
              'timezone': 'Asia/Shanghai',
            },
            {'label': '错误', 'date': '2026-02-29'},
            {'label': '错误', 'date': '2026-02-02', 'time': '24:69'},
            2,
          ],
          'eventTimes': [
            {'date': '2026-03-01', 'label': '讲座'},
          ],
          'actions': ['申请', null, ''],
          'needsReview': true,
        },
      ),
    );
    expect(analysis.deadlines.map((d) => d.label), ['报名', '提交']);
    expect(analysis.deadlines.last.due.time, '18:00');
    expect(analysis.deadlines.last.audience, '研究生');
    expect(analysis.events.single.label, '讲座');
    expect(analysis.actions, ['申请']);
    expect(analysis.status, contains('待核实'));
  });

  test('未完成状态不能沿用陈旧摘要或行动', () {
    for (final status in ['pending', 'failed', 'unavailable']) {
      final a = NoticeAnalysis(
        _notice(
          status: status,
          details: {
            'actions': ['过期行动'],
          },
        ),
      );
      expect(a.summary, isEmpty);
      expect(a.actions, isEmpty);
    }
    expect(NoticeAnalysis(_notice()).summary, '原有摘要');
  });

  test('原文定位跨标签、空白；不命中属性和被过滤内容', () {
    final body = sanitizeNoticeContent(
      '<p>前文 <b>提交</b> 材料 到<a href="https://example.org/attribute">现场</a></p><script>private</script>',
      '',
    );
    final hit = locateEvidence(body, '提交材料');
    expect(hit?.match, '提交 材料');
    expect(hit?.after, contains('现场'));
    expect(locateEvidence(body, 'private'), isNull);
    expect(locateEvidence(body, 'attribute'), isNull);
  });

  test('搜索含正文与标签，导出不附带标签和检索上下文', () {
    final notice = _notice();
    expect(matchesSaved(notice, '图书馆', []), isTrue);
    expect(matchesSaved(notice, 'TEAM', ['Team']), isTrue);
    final data = jsonDecode(utf8.decode(collectionBytes([notice])));
    expect(data['items'].single['cleanContent'], notice.cleanContent);
    expect(data['items'].single.containsKey('matchSnippet'), isFalse);
    expect(data['items'].single.containsKey('customTags'), isFalse);
  });

  group('本机工作区', () {
    late LocalStore store;
    late UserSettings settings;
    PersonalWorkspace open() => PersonalWorkspace(store, settings);
    setUp(() async {
      sqfliteFfiInit();
      store = await LocalStore.open(
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      settings = UserSettings(store);
      await settings.initialize();
    });
    tearDown(() async {
      settings.dispose();
      await store.close();
    });

    test('游客与两个账号独立持久化，旧页面写入被拒绝', () async {
      final guest = open();
      final task = PersonalTask(
        noticeId: 'n',
        title: '报名',
        due: CampusDue('2026-02-01'),
      );
      await guest.changeTask(task, create: true);
      await guest.saveOffline([_notice()]);
      await settings.switchProfile(account: true, accountId: 'a');
      await expectLater(guest.changeTask(task.toggle()), throwsStateError);
      expect(await open().tasks(), isEmpty);
      expect(await open().offline(), isEmpty);
      await open().saveOffline([_notice(id: 'a')]);
      await open().changeTask(task.toggle(), create: true);
      await settings.switchProfile(account: true, accountId: 'b');
      expect(await open().tasks(), isEmpty);
      expect(await open().offline(), isEmpty);
      await settings.switchProfile(account: true, accountId: 'a');
      expect((await open().tasks()).single.done, isTrue);
      expect((await open().offline()).single.id, 'a');
      await settings.switchProfile(account: false);
      expect((await open().tasks()).single.done, isFalse);
      expect((await open().offline()).single.id, 'n');
    });

    test('并发添加同通知多事项，完成、恢复、删除分别生效', () async {
      final task = PersonalTask(
        noticeId: 'n',
        title: '提交',
        due: CampusDue('2026-03-01', '08:00'),
      );
      await Future.wait([
        open().changeTask(task, create: true),
        open().changeTask(
          PersonalTask(noticeId: 'n', title: '登记'),
          create: true,
        ),
      ]);
      await expectLater(
        open().changeTask(task, create: true),
        throwsStateError,
      );
      await open().changeTask(task.toggle());
      final done = (await open().tasks()).firstWhere(
        (t) => t.title == task.title,
      );
      expect(done.status(DateTime.utc(2027)), '已完成');
      await open().changeTask(done.toggle());
      expect((await open().tasks()).every((t) => !t.done), isTrue);
      await open().changeTask(task, remove: true);
      expect((await open().tasks()).single.title, '登记');
    });

    test('批量保存用完整缓存、按需取正文；缓存淘汰和服务端缺失不删除副本', () async {
      final repo = _PackRepository(store);
      addTearDown(repo.dispose);
      await repo.saveDetail(_notice());
      await open().saveOffline([_notice(id: 'missing')]);
      expect(await open().download(repo, {'n', 'new', 'missing'}), 2);
      await store.removePrefix('notice-cache.');
      expect(
        (await open().offline()).map((n) => n.id),
        unorderedEquals(['missing', 'new', 'n']),
      );
      await open().removeOffline({'missing', 'n'});
      expect((await open().offline()).single.cleanContent, '在图书馆举办');
    });
  });
}
