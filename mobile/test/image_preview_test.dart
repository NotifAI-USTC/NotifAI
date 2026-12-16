import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/ui/image_preview.dart';

const _images = [
  'https://www.ustc.edu.cn/images/one.png',
  'https://www.ustc.edu.cn/images/two.png',
  'https://www.ustc.edu.cn/images/three.png',
];

Finder _imageLabel(int index) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.label == '通知原文图片 $index',
);

Finder _button(IconData icon) =>
    find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton));

double _scale(WidgetTester tester) => tester
    .widget<InteractiveViewer>(find.byType(InteractiveViewer))
    .transformationController!
    .value
    .getColumn(0)
    .length;

Offset _translation(WidgetTester tester) {
  final offset = tester
      .widget<InteractiveViewer>(find.byType(InteractiveViewer))
      .transformationController!
      .value
      .getTranslation();
  return Offset(offset.x, offset.y);
}

Future<void> _open(
  WidgetTester tester, {
  List<String> images = _images,
  int initialIndex = 0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => showImagePreview(
                context,
                images: images,
                initialIndex: initialIndex,
              ),
              child: const Text('打开预览'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开预览'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('打开后全屏显示当前图片、计数和操作入口', (tester) async {
    await _open(tester);
    expect(_imageLabel(1), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.byTooltip('关闭图片预览'), findsOneWidget);
    expect(find.byTooltip('上一张图片'), findsNothing);
    expect(find.byTooltip('下一张图片'), findsOneWidget);
    expect(find.byTooltip('缩小图片'), findsOneWidget);
    expect(find.byTooltip('放大图片'), findsOneWidget);
    // Touch targets stay reachable.
    expect(
      tester.getSize(_button(Icons.close)).shortestSide,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('单张图片不显示计数与翻页', (tester) async {
    await _open(tester, images: [_images.first]);
    expect(find.text('1 / 1'), findsNothing);
    expect(find.byTooltip('上一张图片'), findsNothing);
    expect(find.byTooltip('下一张图片'), findsNothing);
  });

  testWidgets('翻页按钮与方向键切换图片并重置缩放', (tester) async {
    await _open(tester);
    await tester.tap(_button(Icons.zoom_in));
    await tester.pumpAndSettle();
    expect(_scale(tester), greaterThan(1));

    await tester.tap(_button(Icons.chevron_right));
    await tester.pumpAndSettle();
    expect(_imageLabel(2), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(_scale(tester), 1);
    expect(find.byTooltip('上一张图片'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(_imageLabel(3), findsOneWidget);
    expect(find.byTooltip('下一张图片'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(_imageLabel(2), findsOneWidget);

    await tester.tap(_button(Icons.chevron_left));
    await tester.pumpAndSettle();
    expect(_imageLabel(1), findsOneWidget);
  });

  testWidgets('工具栏、双击和键盘缩放，缩放后可拖动', (tester) async {
    await _open(tester, images: [_images.first]);
    expect(
      tester.widget<IconButton>(_button(Icons.zoom_out)).onPressed,
      isNotNull,
    );

    await tester.tap(_button(Icons.zoom_in));
    await tester.pumpAndSettle();
    expect(_scale(tester), closeTo(1.5, 0.001));
    expect(
      tester.widget<IconButton>(_button(Icons.zoom_out)).onPressed,
      isNotNull,
    );

    await tester.tap(_button(Icons.zoom_out));
    await tester.pumpAndSettle();
    expect(_scale(tester), closeTo(1, 0.001));

    // Zooming out stops at the lower bound and disables the control.
    for (var i = 0; i < 4; i++) {
      await tester.tap(_button(Icons.zoom_out));
      await tester.pumpAndSettle();
    }
    expect(_scale(tester), closeTo(0.5, 0.001));
    expect(
      tester.widget<IconButton>(_button(Icons.zoom_out)).onPressed,
      isNull,
    );
    await tester.tap(_button(Icons.center_focus_strong));
    await tester.pumpAndSettle();
    expect(_scale(tester), 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.pumpAndSettle();
    expect(_scale(tester), closeTo(1.5, 0.001));

    await tester.tap(_button(Icons.center_focus_strong));
    await tester.pumpAndSettle();
    expect(_scale(tester), 1);

    final middle = tester.getCenter(find.byType(InteractiveViewer));
    await tester.tapAt(middle);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(middle);
    await tester.pumpAndSettle();
    expect(_scale(tester), closeTo(2, 0.001));

    // An enlarged image can be dragged.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(InteractiveViewer)),
    );
    await tester.pump();
    await gesture.moveBy(const Offset(30, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(30, 20));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_translation(tester).dx, isNot(0));
  });

  testWidgets('双指捏合放大，缩放上限为 5', (tester) async {
    await _open(tester, images: [_images.first]);
    final center = tester.getCenter(find.byType(InteractiveViewer));
    final first = await tester.startGesture(center + const Offset(-40, 0));
    final second = await tester.startGesture(center + const Offset(40, 0));
    await tester.pump();
    await first.moveTo(center + const Offset(-120, 0));
    await second.moveTo(center + const Offset(120, 0));
    await tester.pump();
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(_scale(tester), greaterThan(1));

    for (var i = 0; i < 8; i++) {
      await tester.tap(_button(Icons.zoom_in));
      await tester.pumpAndSettle();
    }
    expect(_scale(tester), closeTo(5, 0.001));
    expect(tester.widget<IconButton>(_button(Icons.zoom_in)).onPressed, isNull);
  });

  testWidgets('关闭按钮与 Esc 关闭预览', (tester) async {
    await _open(tester);
    await tester.tap(_button(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImagePreviewScreen), findsNothing);
    expect(find.text('打开预览'), findsOneWidget);

    await tester.tap(find.text('打开预览'));
    await tester.pumpAndSettle();
    expect(find.byType(ImagePreviewScreen), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ImagePreviewScreen), findsNothing);
  });

  testWidgets('空图片列表不会打开预览', (tester) async {
    await _open(tester, images: const []);
    expect(find.byType(ImagePreviewScreen), findsNothing);
  });
}
