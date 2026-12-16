import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';

const double _minScale = 0.5;
const double _maxScale = 5;
const double _zoomStep = 1.5;
const double _doubleTapScale = 2;

/// Opens the full-screen viewer over the notice body images.
///
/// Mirrors the web `ImagePreview.vue`: counter, previous/next, zoom toolbar,
/// pinch, drag, double tap and keyboard shortcuts.
Future<void> showImagePreview(
  BuildContext context, {
  required List<String> images,
  int initialIndex = 0,
}) {
  if (images.isEmpty) return Future<void>.value();
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) =>
          ImagePreviewScreen(images: images, initialIndex: initialIndex),
    ),
  );
}

class ImagePreviewScreen extends StatefulWidget {
  const ImagePreviewScreen({
    super.key,
    required this.images,
    this.initialIndex = 0,
  });

  final List<String> images;
  final int initialIndex;

  @override
  State<ImagePreviewScreen> createState() => _ImagePreviewScreenState();
}

class _ImagePreviewScreenState extends State<ImagePreviewScreen> {
  late final TransformationController _transform;
  late int _index;

  int get _last => widget.images.length - 1;

  /// The image scale; the z axis of the matrix is never scaled.
  double get _scale => _transform.value.getColumn(0).length;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, math.max(_last, 0));
    _transform = TransformationController()..addListener(_transformed);
  }

  @override
  void dispose() {
    _transform.removeListener(_transformed);
    _transform.dispose();
    super.dispose();
  }

  void _transformed() {
    if (mounted) setState(() {});
  }

  void _close() => Navigator.of(context).maybePop();

  void _resetTransform() => _transform.value = Matrix4.identity();

  void _applyScale(double target) {
    final scale = target.clamp(_minScale, _maxScale);
    final offset = _transform.value.getTranslation();
    _transform.value = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(0, 3, offset.x)
      ..setEntry(1, 3, offset.y);
  }

  void _zoomIn() => _applyScale(_scale * _zoomStep);

  void _zoomOut() => _applyScale(_scale / _zoomStep);

  void _toggleZoom() {
    if (_scale > 1) {
      _resetTransform();
    } else {
      _applyScale(_doubleTapScale);
    }
  }

  void _show(int index) {
    if (index < 0 || index > _last || index == _index) return;
    setState(() => _index = index);
    _resetTransform();
  }

  void _previous() => _show(_index - 1);

  void _next() => _show(_index + 1);

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (event.scrollDelta.dy < 0) {
      _zoomIn();
    } else {
      _zoomOut();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        _close();
      case LogicalKeyboardKey.arrowLeft:
        _previous();
      case LogicalKeyboardKey.arrowRight:
        _next();
      case LogicalKeyboardKey.equal:
      case LogicalKeyboardKey.add:
      case LogicalKeyboardKey.numpadAdd:
        _zoomIn();
      case LogicalKeyboardKey.minus:
      case LogicalKeyboardKey.numpadSubtract:
        _zoomOut();
      case LogicalKeyboardKey.digit0:
      case LogicalKeyboardKey.numpad0:
        _resetTransform();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.images.isEmpty) return const SizedBox.shrink();
    final zoomed = _scale > 1;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Listener(
          onPointerSignal: _onPointerSignal,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // The double tap must not swallow taps meant for the controls.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: _toggleZoom,
                child: InteractiveViewer(
                  transformationController: _transform,
                  minScale: _minScale,
                  maxScale: _maxScale,
                  // An enlarged image may be dragged freely, like the web one.
                  boundaryMargin: const EdgeInsets.all(double.infinity),
                  // Dragging only makes sense once the image is enlarged.
                  panEnabled: zoomed,
                  child: Center(
                    child: Semantics(
                      container: true,
                      label: '通知原文图片 ${_index + 1}',
                      child: Image.network(
                        widget.images[_index],
                        errorBuilder: (context, error, stackTrace) =>
                            const EmptyNotice(
                              icon: Icons.broken_image_outlined,
                              title: '图片加载失败',
                              message: '请检查网络，或前往来源页面查看。',
                            ),
                      ),
                    ),
                  ),
                ),
              ),
              SafeArea(
                child: Stack(
                  children: [
                    if (widget.images.length > 1)
                      Positioned(
                        top: 16,
                        left: 16,
                        child: Semantics(
                          liveRegion: true,
                          child: Chip(
                            backgroundColor: Colors.black54,
                            label: Text(
                              '${_index + 1} / ${widget.images.length}',
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      top: 8,
                      right: 8,
                      child: IconButton(
                        tooltip: '关闭图片预览',
                        color: Colors.white,
                        icon: const Icon(Icons.close),
                        onPressed: _close,
                      ),
                    ),
                    if (_index > 0)
                      Positioned(
                        left: 8,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: IconButton(
                            tooltip: '上一张图片',
                            iconSize: 28,
                            color: Colors.white,
                            icon: const Icon(Icons.chevron_left),
                            onPressed: _previous,
                          ),
                        ),
                      ),
                    if (_index < _last)
                      Positioned(
                        right: 8,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: IconButton(
                            tooltip: '下一张图片',
                            iconSize: 28,
                            color: Colors.white,
                            icon: const Icon(Icons.chevron_right),
                            onPressed: _next,
                          ),
                        ),
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 16,
                      child: Center(
                        child: Material(
                          color: Colors.black54,
                          shape: const StadiumBorder(),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: '缩小图片',
                                  color: Colors.white,
                                  icon: const Icon(Icons.zoom_out),
                                  onPressed: _scale <= _minScale
                                      ? null
                                      : _zoomOut,
                                ),
                                IconButton(
                                  tooltip: '重置图片缩放',
                                  color: Colors.white,
                                  icon: const Icon(Icons.center_focus_strong),
                                  onPressed: _resetTransform,
                                ),
                                IconButton(
                                  tooltip: '放大图片',
                                  color: Colors.white,
                                  icon: const Icon(Icons.zoom_in),
                                  onPressed: _scale >= _maxScale
                                      ? null
                                      : _zoomIn,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
