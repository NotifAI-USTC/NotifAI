import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/data/schedule_api.dart';
import 'package:notifai_mobile/services/platform_actions.dart';
import 'package:notifai_mobile/ui/share_sheet.dart';
import 'package:qr_flutter/qr_flutter.dart';

const _url = 'https://notifai.test/campus/#/detail/n-1';
const _original = 'https://www.ustc.edu.cn/news/1';
const _registration = DeadlineOccurrence(
  occurrenceId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  label: '报名',
  date: '2026-05-02',
  time: '08:30',
  before: true,
  audience: '本科生',
);
const _submission = DeadlineOccurrence(
  occurrenceId: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
  label: '交材料',
  date: '2026-06-01',
  before: true,
);
const _first = '报名 2026-05-02 08:30前（北京时间） 本科生';
const _last = '交材料 2026-06-01前';
const _group =
    '【教务处】夏季 报名\n截止：$_first\n截止：$_last\n在线 提交\n原文：$_original\n详情：$_url';

Notice _notice({
  String origin = _original,
  String? published = '2026-04-12',
  List<DeadlineOccurrence>? points = const [_submission, _registration],
  String action = '在线\u202e\n 提交',
}) => Notice(
  id: 'n-1',
  title: '夏季\r\n报名',
  source: '教务处',
  originUrl: origin,
  publishDate: published,
  coreAction: action,
  aiSummary: '填写\u0000表格',
  cleanContent: '不应包含整篇正文',
  deadline: '2025-01-01',
  deadlineOccurrences: points,
  metadataUpdatedAt: '2026-04-13T00:00:00Z',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final actions = PlatformActions.forHarmonyOS(
    webBaseUrl: 'https://notifai.test/campus',
  );
  const platform = MethodChannel('notifai/platform_actions');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late List<String> copied;

  setUp(() {
    calls = [];
    copied = [];
    messenger.setMockMethodCallHandler(platform, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(platform, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> open(
    WidgetTester tester, {
    Notice? notice,
    List<ScheduleSession> sessions = const [],
    bool large = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: large ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(large ? 2 : 1),
            disableAnimations: large,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ShareSheet.show(
                context,
                actions: actions,
                notice: notice ?? _notice(),
                sessions: sessions,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final item = find.text(label);
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  String calendar() {
    final call = calls.single;
    expect(call.method, 'saveDocument');
    expect(call.arguments['name'], 'notifai-calendar-n-1.ics');
    return utf8
        .decode(call.arguments['bytes'] as Uint8List)
        .replaceAll('\r\n ', '');
  }

  for (final entry in const {
    '复制群聊短文本': _group,
    '复制链接': _url,
    '复制 App 深链': 'App：notifai://detail/n-1\n网页：$_url',
    '复制原文链接': _original,
    '复制内容':
        '夏季 报名\n填写 表格\n截止: $_first\n截止: $_last\n来源: 教务处\n发布时间: 2026-04-12\n原文: $_original',
    '复制分享文本':
        '【通知】夏季 报名\n【截止】$_first\n【截止】$_last\n【事项】在线 提交\n【摘要】填写 表格\n【来源】教务处\n【原文】$_original\n【链接】$_url',
  }.entries) {
    testWidgets('${entry.key}仅复制对应的公开字段，并提示后关闭', (tester) async {
      await open(tester);
      await tap(tester, entry.key);
      expect(copied, [entry.value]);
      expect(find.textContaining('已复制到剪贴板'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pumpAndSettle();
      expect(find.byType(ShareSheet), findsNothing);
    });
  }

  testWidgets('系统分享使用短文本和清理后的标题', (tester) async {
    await open(tester);
    await tap(tester, '系统分享');
    expect(calls.single.method, 'shareText');
    expect(calls.single.arguments['title'], '夏季 报名');
    expect(calls.single.arguments['text'], _group);
    expect(find.byType(ShareSheet), findsNothing);
  });

  testWidgets('隐藏空原文链接，群聊摘要按 Unicode 字符截断', (tester) async {
    final long = '𠀋' * 80;
    await open(
      tester,
      notice: _notice(origin: '', action: long),
    );
    expect(find.text('复制原文链接'), findsNothing);
    await tap(tester, '复制群聊短文本');
    expect(copied.single, endsWith('${'𠀋' * 71}…\n详情：$_url'));
    expect(copied.single, isNot(contains('原文')));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('剪贴板拒绝写入不显示异常或链接，允许重试', (tester) async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'denied', message: _url);
      }
      return null;
    });
    await open(tester, notice: _notice(origin: 'https://other.test/private'));
    expect(find.text('复制原文链接'), findsNothing);
    await tap(tester, '复制链接');
    expect(find.textContaining('复制失败'), findsOneWidget);
    expect(find.textContaining('https://'), findsNothing);
    expect(find.textContaining('denied'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('复制链接').hitTestable(), findsOneWidget);
  });

  testWidgets('下载全部截止阶段，保留精确时刻、更新版本与原文，不混入发布事件', (tester) async {
    await open(tester);
    expect(find.text('2 项截止 · ICS'), findsOneWidget);
    await tap(tester, '下载日历事项');
    final file = calendar();
    expect('BEGIN:VEVENT'.allMatches(file), hasLength(2));
    expect(
      file,
      contains('UID:n-1-deadline-${_registration.occurrenceId}@notifai'),
    );
    expect(file, contains('DTSTART:20260502T003000Z'));
    expect(file, contains('DTSTART;VALUE=DATE:20260601'));
    expect(file, contains('LAST-MODIFIED:20260413T000000Z'));
    expect(
      file,
      contains('截止: $_first\\n来源: 教务处\\n在线 提交\\n原文: $_original\\n$_url'),
    );
    expect(file, isNot(contains('n-1-publish')));
    expect(file, isNot(contains('20250101')));
  });

  testWidgets('没有经核实的阶段时改用发布日期，忽略旧单一截止', (tester) async {
    await open(tester, notice: _notice(points: null));
    expect(find.text('2026-04-12 · 发布 · ICS'), findsOneWidget);
    await tap(tester, '下载日历事项');
    final file = calendar();
    expect('BEGIN:VEVENT'.allMatches(file), hasLength(1));
    expect(file, contains('DTSTART;VALUE=DATE:20260412'));
    expect(file, contains('UID:n-1-publish@notifai'));
  });

  testWidgets('无有效日期时禁用日历下载并说明原因', (tester) async {
    await open(tester, notice: _notice(points: const [], published: null));
    expect(find.text('暂无有效日期'), findsOneWidget);
    final tile = tester.widget<ListTile>(
      find.widgetWithText(ListTile, '下载日历事项'),
    );
    expect(tile.enabled, isFalse);
    expect(tile.onTap, isNull);
    expect(find.textContaining('2025-01-01'), findsNothing);
  });

  testWidgets('已改期或未经核实的动作不能从旧投影中分享', (tester) async {
    ScheduleAction action(
      DeadlineOccurrence point,
      String verification,
      String time,
    ) => ScheduleAction(
      id: point.occurrenceId,
      sessionId: 's',
      noticeId: 'n-1',
      kind: 'registration',
      label: point.label,
      audience: '',
      date: point.date,
      time: time,
      startDate: '',
      startTime: '',
      endDate: '',
      endTime: '',
      verification: verification,
      status: 'active',
      evidence: '新时间',
      reason: '',
      previousDate: '',
      previousTime: '',
      version: 2,
      capacityLimited: false,
      before: true,
    );
    final session = ScheduleSession(
      id: 's',
      noticeId: 'n-1',
      source: '教务处',
      sourceId: '',
      originUrl: '',
      title: '夏季报名',
      publishDate: '',
      category: '',
      campus: '',
      location: '',
      mode: '',
      organizer: '',
      speaker: '',
      cover: '',
      registration: '',
      audience: '',
      status: 'active',
      sources: const [],
      updatedAt: '',
      actions: [
        action(_registration, 'verified', '09:30'),
        action(_submission, 'inferred', ''),
      ],
    );
    await open(tester, sessions: [session]);
    expect(find.text('2026-04-12 · 发布 · ICS'), findsOneWidget);
    await tap(tester, '系统分享');
    expect(calls.single.arguments['text'], isNot(contains('截止')));
  });

  testWidgets('小屏与横屏大字号下显示网页二维码和可选择链接', (tester) async {
    await tester.binding.setSurfaceSize(const Size(375, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await open(tester, large: true);
    await tap(tester, '显示二维码');
    expect(
      tester.widget<QrImageView>(find.byType(QrImageView)).semanticsLabel,
      '通知分享二维码',
    );
    expect(find.text(_url), findsOneWidget);
    expect(find.text('保存二维码图片').hitTestable(), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(700, 375));
    await tester.pumpAndSettle();
    await tap(tester, '收起二维码');
    expect(find.byType(QrImageView), findsNothing);
  });

  for (final qr in [true, false]) {
    final button = qr ? '保存二维码图片' : '下载分享卡片';
    testWidgets('$button 输出真实的 PNG 文件', (tester) async {
      await open(tester);
      if (qr) await tap(tester, '显示二维码');
      await tester.ensureVisible(find.text(button));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final saved = Completer<MethodCall>();
        messenger.setMockMethodCallHandler(platform, (call) async {
          saved.complete(call);
          return null;
        });
        await tester.tap(find.text(button));
        await tester.pump();
        final call = await saved.future.timeout(const Duration(seconds: 3));
        expect(call.method, 'saveDocument');
        expect(call.arguments['name'], 'notifai-${qr ? 'qr' : 'card'}-n-1.png');
        final bytes = call.arguments['bytes'] as Uint8List;
        expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
        final header = ByteData.sublistView(bytes);
        expect(header.getUint32(16), qr ? 600 : 1080);
        expect(header.getUint32(20), greaterThanOrEqualTo(qr ? 600 : 1080));
      });
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
    });
  }
}
