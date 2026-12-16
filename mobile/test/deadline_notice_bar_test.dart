import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/data/models.dart';
import 'package:notifai_mobile/ui/deadline_notice_bar.dart';

void main() {
  final today = DateTime.utc(2026, 10, 30, 4);
  DeadlineEntry entry(String id, String date, {String? title}) => DeadlineEntry(
    id: id,
    title: title ?? id,
    source: '教务处',
    publishDate: '2026-10-29',
    deadline: date,
    occurrenceId: id.codeUnits.first.toRadixString(16).padLeft(32, '0'),
  );
  Future<void> render(
    WidgetTester tester,
    List<DeadlineEntry> entries, {
    double width = 390,
    double scale = 1,
    ValueChanged<String>? onOpen,
    Set<String> todayOccurrenceIds = const {},
    VoidCallback? onLoadMore,
    bool incomplete = false,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 900),
              textScaler: TextScaler.linear(scale),
            ),
            child: DeadlineNoticeBar(
              notices: entries,
              now: today,
              todayOccurrenceIds: todayOccurrenceIds,
              onLoadMore: onLoadMore,
              incomplete: incomplete,
              onOpen: onOpen ?? (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('排除过期和远期，按日期排序并打开当前紧急通知', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? opened;
    final semantics = tester.ensureSemantics();
    await render(tester, [
      entry('远期', '2026-11-06'),
      entry('第三天', '2026-11-02'),
      entry('过期', '2026-10-29'),
      entry('今天', '2026-10-30'),
    ], onOpen: (id) => opened = id);
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('远期'), findsNothing);
    expect(find.text('过期'), findsNothing);
    expect(
      tester.getSemantics(find.bySemanticsLabel('查看紧急通知：今天，教务处，今天截止')),
      matchesSemantics(
        label: '查看紧急通知：今天，教务处，今天截止',
        isButton: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
    await tester.tap(find.text('今天'));
    expect(opened, '今天');
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '上一条截止通知',
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.byTooltip('下一条截止通知'));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '下一条截止通知',
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('第三天'));
    expect(opened, '第三天');
    await tester.tap(find.byTooltip('上一条截止通知'));
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
  });
  testWidgets('七天含今天，排除无确认阶段、当天到点、日前及今天要办，支持展开和收起', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    DeadlineEntry due(String id, {String? time, bool before = false}) =>
        DeadlineEntry(
          id: id,
          title: id,
          source: '教务处',
          publishDate: null,
          deadline: '2026-10-30',
          occurrenceId: id == 'legacy' ? null : id * 32,
          deadlineTime: time,
          before: before,
        );
    final opened = <String>[];
    await render(
      tester,
      [
        due('legacy'),
        due('a', time: '12:00'),
        due('b', before: true),
        due('c', time: '12:01'),
        due('c', time: '12:01'),
        due('d'),
        due('e'),
        entry('末日', '2026-11-05'),
        entry('远期', '2026-11-06'),
      ],
      todayOccurrenceIds: {'d' * 32},
      onOpen: opened.add,
    );
    await tester.tap(find.text('全部 3 项'));
    await tester.pumpAndSettle();
    expect(find.text('c'), findsOneWidget);
    expect(find.text('e'), findsOneWidget);
    expect(find.textContaining('12:01截止'), findsOneWidget);
    expect(find.text('远期'), findsNothing);
    await tester.tap(find.text('末日'));
    expect(opened, ['末日']);
    await tester.tap(find.text('收起截止项'));
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsOneWidget);
  });

  testWidgets('本页全部过滤后仍可继续加载，不完整结果保留提示', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var requested = false;
    await render(tester, [
      entry('旧', '2026-10-29'),
    ], onLoadMore: () => requested = true);
    expect(find.text('仅显示已加载的截止项'), findsOneWidget);
    await tester.tap(find.text('继续加载'));
    expect(requested, isTrue);
    await render(tester, [entry('新', '2026-10-31')], incomplete: true);
    expect(find.text('新'), findsOneWidget);
    expect(find.text('部分截止项未能加载'), findsOneWidget);
    expect(find.text('继续加载'), findsNothing);
  });

  testWidgets('同一通知不同截止阶段均可打开，打开目标始终为原通知', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final opened = <String>[];
    await render(tester, [
      for (final id in ['a', 'b'])
        DeadlineEntry(
          id: 'notice',
          title: '考试',
          source: '学院',
          publishDate: null,
          deadline: '2026-10-31',
          occurrenceId: id * 32,
          deadlineLabel: id == 'a' ? '报名' : '缴费',
          deadlineTime: id == 'a' ? '15:00' : '17:00',
        ),
    ], onOpen: opened.add);
    await tester.tap(find.textContaining('报名 · 15:00'));
    await tester.tap(find.byTooltip('下一条截止通知'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('缴费 · 17:00'));
    expect(opened, ['notice', 'notice']);
  });

  testWidgets('手势翻页同步页码，缩减列表后不保留越界页', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final notices = [
      entry('一', '2026-10-30'),
      entry('二', '2026-10-31'),
      entry('三', '2026-11-01'),
    ];
    await render(tester, notices);
    await tester.drag(
      find.byType(PageView),
      Offset(-tester.getSize(find.byType(PageView)).width * .8, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsOneWidget);
    await tester.tap(find.text('全部 3 项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('收起截止项'));
    await tester.pumpAndSettle();
    expect(find.text('二').hitTestable(), findsOneWidget);
    expect(find.text('2/3'), findsOneWidget);
    await tester.tap(find.byTooltip('下一条截止通知'));
    await tester.pumpAndSettle();
    await render(tester, notices.take(2).toList());
    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('二').hitTestable(), findsOneWidget);
    await render(tester, [notices.first]);
    expect(find.byTooltip('下一条截止通知'), findsNothing);
    expect(find.text('一').hitTestable(), findsOneWidget);
    await render(tester, []);
    expect(find.byType(PageView), findsNothing);
    await render(tester, notices);
    expect(find.text('1/3'), findsOneWidget);
  });
  testWidgets('旋转和桌面切换后保留当前通知，长来源不遮挡截止时间', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final notices = [entry('一', '2026-10-30'), entry('二', '2026-10-31')];
    await render(tester, notices);
    await tester.tap(find.byTooltip('下一条截止通知'));
    await tester.pumpAndSettle();
    await render(tester, notices, width: 800);
    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('二').hitTestable(), findsOneWidget);
    await render(tester, notices, width: 1200);
    expect(find.textContaining('近期截止'), findsOneWidget);
    await render(tester, notices, width: 390);
    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('二').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('窄屏与两倍字体下保留可操作翻页及完整截止信息', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final notices = [
      entry('一', '2026-10-30', title: '非常长的通知标题用于验证手机截断与可访问名称'),
      entry('二', '2026-10-31'),
    ];
    for (final width in [320.0, 390.0]) {
      await render(tester, notices, width: width, scale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('今天截止').hitTestable(), findsOneWidget);
      expect(
        tester
            .getSize(
              find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.tooltip == '下一条截止通知',
              ),
            )
            .width,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(find.byTooltip('下一条截止通知'));
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);
      expect(find.text('剩 1 天').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('上一条截止通知'));
      await tester.pumpAndSettle();
    }
  });
}
