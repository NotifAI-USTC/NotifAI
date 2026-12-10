import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/ui/harmony_design.dart';

void main() {
  const tabs = [
    NavigationDestination(icon: Icon(Icons.home_outlined), label: '首页'),
    NavigationDestination(
      icon: Icon(Icons.calendar_month_outlined),
      label: '日历',
    ),
    NavigationDestination(icon: Icon(Icons.star_border), label: '收藏'),
    NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
  ];

  for (final (size, brightness) in [
    (const Size(320, 640), Brightness.dark),
    (const Size(640, 320), Brightness.light),
  ]) {
    testWidgets('Harmony tabs support large text and keyboard at $size', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var index = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: harmonyTheme(brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(2),
              padding: const EdgeInsets.only(bottom: 24),
              viewPadding: const EdgeInsets.only(bottom: 24),
              disableAnimations: true,
            ),
            child: HarmonyDesignScope(child: child!),
          ),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              appBar: adaptivePageBar(context, title: const Text('校园通知')),
              body: Center(child: Text('当前页：${tabs[index].label}')),
              bottomNavigationBar: HarmonyTabBar(
                destinations: tabs,
                selectedIndex: index,
                onDestinationSelected: (value) => setState(() => index = value),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final first = tester.getRect(find.widgetWithText(TextButton, '首页'));
      final last = tester.getRect(find.widgetWithText(TextButton, '我的'));
      expect((first.left + last.right) / 2, closeTo(size.width / 2, 1));

      for (final tab in tabs) {
        final button = find.widgetWithText(TextButton, tab.label);
        expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
        expect(
          tester.getBottomRight(button).dy,
          lessThanOrEqualTo(size.height - 24),
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('当前页：日历'), findsOneWidget);

      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(find.text('当前页：我的'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('Harmony reading and navigation colors meet AA text contrast', () {
    for (final brightness in Brightness.values) {
      final theme = harmonyTheme(brightness);
      final colors = theme.colorScheme;
      for (final (foreground, background) in [
        (colors.onSurface, theme.scaffoldBackgroundColor),
        (colors.onSurface, colors.surface),
        (colors.onSurfaceVariant, colors.surface),
        (colors.onPrimaryContainer, colors.primaryContainer),
        (colors.onPrimary, colors.primary),
      ]) {
        final a = foreground.computeLuminance();
        final b = background.computeLuminance();
        expect(
          (math.max(a, b) + .05) / (math.min(a, b) + .05),
          greaterThanOrEqualTo(4.5),
          reason: '$brightness: $foreground on $background',
        );
      }
    }
  });
}
