import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/local_store.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/notice_analysis.dart';
import 'package:notifai_mobile/data/notice_repository.dart';
import 'package:notifai_mobile/data/personal_workspace.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/features/notice_evidence.dart';
import 'package:notifai_mobile/services/collection_export.dart';
import 'package:notifai_mobile/services/notice_content.dart';
import 'package:notifai_mobile/state/user_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, Object> taskSessionJson({
  String date = '2026-03-01',
  String time = '13:15',
  String status = 'active',
  String verification = 'explicit',
  String kind = 'event',
  int version = 1,
  String evidence = '原定安排',
  bool before = false,
}) {
  const sessionId = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  return {
    'noticeId': 'n',
    'id': sessionId,
    'source': '教务处',
    'sourceId': 'teach',
    'originUrl': '',
    'title': '讲座',
    'publishDate': '2026-01-01',
    'category': '报告',
    'campus': '东区',
    'location': '图书馆',
    'mode': '',
    'organizer': '',
    'speaker': '',
    'cover': '',
    'registration': '',
    'audience': '',
    'status': status,
    'sources': [],
    'updatedAt': '2026-01-01T00:00:00Z',
    'actions': [
      {
        'id': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        'sessionId': sessionId,
        'noticeId': 'n',
        'kind': kind,
        'label': '参加',
        'date': date,
        'time': time,
        'startDate': '',
        'startTime': '',
        'endDate': '',
        'endTime': kind == 'event' && time.isNotEmpty ? '15:00' : '',
        'before': before,
        'audience': '学生',
        'evidence': evidence,
        'reason': '',
        'capacityLimited': false,
        'verification': verification,
        'status': status,
        'previousDate': '',
        'previousTime': '',
        'version': version,
      },
    ],
  };
}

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

    test('迁移 v1 所有日期、阶段、完成状态，重复读取和改名不变更 ID', () async {
      final legacy = [
        {
          'noticeId': 'n',
          'occurrenceId': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          'title': '提交',
          'done': true,
          'date': '2026-03-01',
          'time': '24:00',
        },
        {'noticeId': 'n', 'title': '待定', 'done': false},
      ];
      await store.write('tasks.v1:guest', legacy);
      final results = await Future.wait([open().tasks(), open().tasks()]);
      final first = results.first.first;
      expect(results.last.first.id, first.id);
      expect(first.occurrenceId, legacy.first['occurrenceId']);
      expect(first.done, isTrue);
      expect(first.personalDate!.label, '2026-03-01 24:00');
      expect(results.first.last.personalDate, isNull);
      expect(await store.read('tasks.v1:guest'), legacy);
      expect(await store.read('tasks.v2:guest'), hasLength(2));
      await open().changeTask(
        first.copyWith(title: '新标题', personalDate: () => null),
      );
      final saved = (await open().tasks()).first;
      expect(saved.id, first.id);
      expect(saved.title, '新标题');
      expect(saved.personalDate, isNull);
    });

    test('旧数据有错误时迁移不生成残缺副本', () async {
      final invalid = [
        {'noticeId': 'n', 'title': '保留', 'done': false},
        {'noticeId': 'bad/path', 'title': '无效', 'done': false},
      ];
      await store.write('tasks.v1:guest', invalid);
      await expectLater(
        open().tasks(),
        throwsA(isA<DataValidationException>()),
      );
      expect(await store.read('tasks.v1:guest'), invalid);
      expect(await store.read('tasks.v2:guest'), isNull);
    });

    test('并发加入相同动作只保存一项，重排、接受改期、取消均保留个人资料', () async {
      final session = ScheduleSession.fromJson(taskSessionJson());
      final notice = _notice(
        details: {
          'materials': ['学生证'],
        },
      );
      Future<PersonalTask> add(ScheduleSession s) =>
          open().addAction(s, s.actions.single, notice: notice);
      final created = await Future.wait([add(session), add(session)]);
      expect(created.first.id, created.last.id);
      final first = (await open().tasks()).single;
      expect(first.materials.single.text, '学生证');
      expect(first.autoRemind, isTrue);
      final edited = first.copyWith(
        title: '我的标题',
        important: true,
        personalDate: () => CampusDue('2026-02-18'),
        remindAt: () => DateTime.utc(2026, 2, 17),
        notes: '准备提问',
        materials: [(text: '学生证', checked: true)],
      );
      await open().changeTask(edited, original: first);
      await expectLater(
        open().changeTask(first.toggle(), original: first),
        throwsStateError,
      );
      final revised = ScheduleSession.fromJson(
        taskSessionJson(version: 2, date: '2026-03-05', evidence: '延期四天'),
      );
      final pending = await add(revised);
      expect(pending.deadlines.single.date, '2026-03-01');
      expect(pending.proposed!.single.date, '2026-03-05');
      expect(pending.proposed!.single.evidence, '延期四天');
      expect((await add(session)).version, 2);
      final accepted = pending.acceptDates();
      await open().changeTask(accepted, original: pending);
      expect((await add(revised)).proposed, isNull);
      for (final status in ['cancelled', 'withdrawn', 'superseded']) {
        final cancelled = await add(
          ScheduleSession.fromJson(
            taskSessionJson(
              status: status,
              version: 3,
              date: '2026-03-05',
              evidence: '已失效',
            ),
          ),
        );
        expect(cancelled.cancelled, isTrue);
        expect(cancelled.changeReason, isNotEmpty);
        expect(cancelled.acceptDates, throwsStateError);
        expect(cancelled.deadlines.single.date, '2026-03-05');
        expect(cancelled.latest!.evidence, '已失效');
        expect(cancelled.notes, edited.notes);
        expect(cancelled.personalDate!.date, '2026-02-18');
        expect(cancelled.remindAt, edited.remindAt);
        expect(cancelled.materials.single.checked, isTrue);
        expect(cancelled.title, edited.title);
      }
    });

    test('仅主动确认后的推断日期可加入，变更使旧确认失效', () async {
      final session = ScheduleSession.fromJson(
        taskSessionJson(verification: 'inferred'),
      );
      await expectLater(
        open().addAction(session, session.actions.single),
        throwsStateError,
      );
      final confirmed = await open().addAction(
        session,
        session.actions.single,
        personalConfirm: true,
      );
      expect(confirmed.confirmed, isTrue);
      expect(confirmed.autoRemind, isFalse);
      final revised = ScheduleSession.fromJson(
        taskSessionJson(verification: 'inferred', version: 2),
      );
      expect(confirmed.reconcileAction([revised]).confirmed, isFalse);
      final conflict = ScheduleSession.fromJson(
        taskSessionJson(verification: 'conflict'),
      );
      await open().changeTask(confirmed, remove: true);
      await expectLater(
        open().addAction(
          conflict,
          conflict.actions.single,
          personalConfirm: true,
        ),
        throwsStateError,
      );
    });

    test('游客与两个账号独立持久化，旧页面写入被拒绝', () async {
      final guest = open();
      final task = PersonalTask(
        noticeId: 'n',
        title: '报名',
        personalDate: CampusDue('2026-02-01'),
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
        personalDate: CampusDue('2026-03-01', '08:00'),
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
      expect(done.completedAt, isNotNull);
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
