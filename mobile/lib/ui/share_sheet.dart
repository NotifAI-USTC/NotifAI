import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/models.dart';
import '../data/schedule_api.dart';
import '../services/ics.dart';
import '../services/notice_content.dart';
import '../services/platform_actions.dart';

final _separators = RegExp(
  r'[\s\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]+',
);

String _line(String value) => value.replaceAll(_separators, ' ').trim();

String _short(String text, int limit) {
  if (text.length <= limit || text.runes.length <= limit) return text;
  return '${String.fromCharCodes(text.runes.take(limit - 1))}…';
}

String? _validDate(String? date) {
  if (date == null) return null;
  try {
    parseDateOnly(date);
    return date;
  } on DataValidationException {
    return null;
  }
}

String _deadlineText(DeadlineOccurrence point, {bool compact = false}) => _line(
  [
    compact ? _short(_line(point.label), 14) : point.label,
    '${point.date}${point.before && point.time == null ? '前' : ''}',
    if (point.time != null) '${point.time}${point.before ? '前' : ''}（北京时间）',
    if (point.audience case final audience?)
      compact ? _short(_line(audience), 14) : audience,
  ].join(' '),
);

// A legacy deadline is not a verified phase. If the detail screen has loaded
// sessions, exclude phases whose action has moved or is no longer actionable.
List<DeadlineOccurrence> _deadlines(
  Notice notice,
  List<ScheduleSession> sessions,
) {
  bool current(DeadlineOccurrence point) =>
      sessions.isEmpty ||
      sessions.any((session) {
        if (session.status != 'active') return false;
        final action = session.action(point.occurrenceId);
        return action != null &&
            scheduleActionable(action) &&
            action.date == point.date &&
            action.time == (point.time ?? '');
      });
  return notice.deadlineOccurrences
      .where((point) => _validDate(point.date) != null && current(point))
      .toList()
    ..sort((a, b) {
      final date = a.date.compareTo(b.date);
      if (date != 0) return date;
      final time = (a.time ?? '24:00').compareTo(b.time ?? '24:00');
      if (time != 0) return time;
      final label = a.label.compareTo(b.label);
      return label != 0 ? label : a.occurrenceId.compareTo(b.occurrenceId);
    });
}

class _ShareData {
  _ShareData(Notice notice, this.url, List<ScheduleSession> sessions)
    : id = notice.id,
      title = _line(notice.title),
      source = _line(notice.source),
      summary = _line(notice.aiSummary),
      action = _line(notice.coreAction),
      published = _validDate(notice.publishDate),
      original = safeHttpUri(notice.originUrl, trusted: true)?.toString(),
      points = _deadlines(notice, sessions),
      revision = notice.revision,
      updatedAt = notice.metadataUpdatedAt;

  final String id, url, title, source, summary, action;
  final String? original, published, updatedAt;
  final int? revision;
  final List<DeadlineOccurrence> points;
  late final deadlines = points.map(_deadlineText).toList(growable: false);
  String get highlight => action.isNotEmpty ? action : summary;

  String get group => [
    '【${_short(source, 24)}】${_short(title, 56)}',
    for (final deadline in deadlines) '截止：$deadline',
    if (highlight.isNotEmpty) _short(highlight, 72),
    if (original != null) '原文：$original',
    '详情：$url',
  ].join('\n');

  String get content => [
    title,
    if (summary.isNotEmpty) summary,
    for (final deadline in deadlines) '截止: $deadline',
    '来源: $source',
    '发布时间: ${publishDateLabel(published)}',
    if (original != null) '原文: $original',
  ].join('\n');

  String get full => [
    '【通知】$title',
    for (final deadline in deadlines) '【截止】$deadline',
    if (action.isNotEmpty) '【事项】$action',
    if (summary.isNotEmpty) '【摘要】$summary',
    '【来源】$source',
    if (original != null) '【原文】$original',
    '【链接】$url',
  ].join('\n');

  String? get calendarLabel {
    if (points.isEmpty) {
      return published == null ? null : '$published · 发布 · ICS';
    }
    if (points.length > 1) return '${points.length} 项截止 · ICS';
    return '${points.single.date} · 截止 · ICS';
  }

  List<IcsEvent> calendar() {
    final common = [
      '来源: $source',
      if (highlight.isNotEmpty) _short(highlight, 300),
      if (original != null) '原文: $original',
      url,
    ].join('\n');
    return [
      if (points.isEmpty && published != null)
        IcsEvent(
          uid: '$id-publish',
          start: published!,
          title: '发布 · $title',
          description: common,
          revision: revision,
          updatedAt: updatedAt,
        ),
      for (final (index, point) in points.indexed)
        IcsEvent(
          uid: '$id-deadline-${point.occurrenceId}',
          start: point.date,
          beijingTime: point.time,
          title: '截止 · ${_line(point.label)} · $title',
          description: '截止: ${deadlines[index]}\n$common',
          revision: revision,
          updatedAt: updatedAt,
        ),
    ];
  }
}

enum _Export { calendar, qr, card }

class ShareSheet extends StatefulWidget {
  const ShareSheet({
    super.key,
    required this.notice,
    required this.actions,
    this.sessions = const [],
  });

  final Notice notice;
  final PlatformActions actions;
  final List<ScheduleSession> sessions;

  static Future<void> show(
    BuildContext context, {
    required Notice notice,
    required PlatformActions actions,
    List<ScheduleSession> sessions = const [],
  }) => showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) =>
        ShareSheet(notice: notice, actions: actions, sessions: sessions),
  );

  @override
  State<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<ShareSheet> {
  final _qr = GlobalKey();
  final _card = GlobalKey();
  final _qrSection = GlobalKey();
  late _ShareData _data = _snapshot();
  _ShareData _snapshot() => _ShareData(
    widget.notice,
    widget.actions.noticeUrl(widget.notice),
    widget.sessions,
  );
  Timer? _closeTimer;
  bool _busy = false, _failed = false, _showQr = false, _renderCard = false;
  String _message = '';

  @override
  void didUpdateWidget(ShareSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notice == widget.notice &&
        oldWidget.sessions == widget.sessions &&
        oldWidget.actions == widget.actions) {
      return;
    }
    _closeTimer?.cancel();
    _data = _snapshot();
    _busy = _failed = _showQr = _renderCard = false;
    _message = '';
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  void _close() {
    if (mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.maybePop(context);
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    required String failure,
    String success = '',
    bool autoClose = false,
  }) async {
    if (_busy) return;
    final snapshot = _data;
    _closeTimer?.cancel();
    setState(() {
      _busy = true;
      _message = '';
      _failed = false;
    });
    var failed = false;
    try {
      await action();
    } on Exception {
      // Clipboard, native share and file pickers can include the shared data in
      // their exception messages. Only display the action's own failure text.
      failed = true;
    }
    if (!mounted || snapshot != _data) return;
    setState(() {
      _busy = false;
      _renderCard = false;
      _failed = failed;
      _message = failed ? failure : success;
    });
    if (autoClose && !failed) {
      _closeTimer = Timer(const Duration(milliseconds: 1500), _close);
    }
  }

  Future<void> _share() => _run(() async {
    final data = _data;
    final box = context.findRenderObject() as RenderBox;
    final shared = await widget.actions.shareMessage(
      title: data.title,
      text: data.group,
      origin: box.localToGlobal(Offset.zero) & box.size,
    );
    if (mounted && shared && data == _data) _close();
  }, failure: '系统分享失败，请改用复制链接');

  Future<void> _save(_Export kind) => _run(
    () async {
      final data = _data;
      if (kind == _Export.calendar) {
        return widget.actions.exportEvents(
          data.calendar(),
          fileName: 'notifai-calendar-${data.id}.ics',
        );
      }
      if (kind == _Export.card) setState(() => _renderCard = true);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || data != _data) return;
      final key = kind == _Export.card ? _card : _qr;
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 3);
      final bytes = await image
          .toByteData(format: ui.ImageByteFormat.png)
          .whenComplete(image.dispose);
      if (bytes == null) throw const PlatformActionException('图片生成失败');
      if (!mounted || data != _data) return;
      await widget.actions.saveShareImage(
        noticeId: data.id,
        qr: kind == _Export.qr,
        bytes: bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        ),
      );
    },
    success: '已请求保存，请在文件中查看',
    failure: '保存失败，请重试或复制链接',
  );

  void _toggleQr() {
    _closeTimer?.cancel();
    setState(() {
      _showQr = !_showQr;
      _message = '';
    });
    if (_showQr) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _qrSection.currentContext;
        if (target != null) Scrollable.ensureVisible(target);
      });
    }
  }

  Widget _option(
    IconData icon,
    String title,
    String subtitle,
    VoidCallback? onTap,
  ) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    enabled: !_busy && onTap != null,
    onTap: _busy ? null : onTap,
  );

  Widget _copy(
    IconData icon,
    String label,
    String subtitle,
    String Function() text,
  ) => _option(
    icon,
    '复制$label',
    subtitle,
    () => _run(
      () => widget.actions.copy(text()),
      failure: '复制失败，请检查剪贴板权限',
      success: '${label.trim()}已复制到剪贴板',
      autoClose: true,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _data;
    final calendar = data.calendarLabel;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 16, end: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('分享通知', style: theme.textTheme.titleLarge),
                ),
                IconButton(
                  tooltip: '关闭分享弹窗',
                  onPressed: _close,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          if (_busy)
            const LinearProgressIndicator()
          else
            const Divider(height: 4),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  Container(
                    margin: const EdgeInsets.all(16),
                    padding: const EdgeInsets.all(12),
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(data.title, style: theme.textTheme.titleMedium),
                        Text(data.source, style: theme.textTheme.bodySmall),
                        for (final deadline in data.deadlines)
                          Text(
                            '截止 $deadline',
                            style: theme.textTheme.labelLarge,
                          ),
                        if (data.highlight.isNotEmpty)
                          Text(_short(data.highlight, 120)),
                      ],
                    ),
                  ),
                  _option(Icons.share_outlined, '系统分享', '用其他应用发送群聊短文本', _share),
                  _copy(
                    Icons.chat_bubble_outline,
                    '群聊短文本',
                    '来源、事项、截止日期和链接',
                    () => data.group,
                  ),
                  _copy(Icons.link, '链接', '在网页查看最新通知', () => data.url),
                  Semantics(
                    expanded: _showQr,
                    child: _option(
                      Icons.qr_code_2,
                      _showQr ? '收起二维码' : '显示二维码',
                      '扫码查看通知，也可保存图片',
                      _toggleQr,
                    ),
                  ),
                  if (_showQr)
                    Padding(
                      key: _qrSection,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        spacing: 8,
                        children: [
                          RepaintBoundary(
                            key: _qr,
                            child: _code(data.url, 200),
                          ),
                          SelectableText(
                            data.url,
                            style: theme.textTheme.bodySmall,
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _busy ? null : () => _save(_Export.qr),
                            icon: const Icon(Icons.download_outlined),
                            label: const Text('保存二维码图片'),
                          ),
                        ],
                      ),
                    ),
                  _copy(
                    Icons.phone_android_outlined,
                    ' App 深链',
                    '同时附上网页链接',
                    () => 'App：notifai://detail/${data.id}\n网页：${data.url}',
                  ),
                  if (data.original case final link?)
                    _copy(Icons.open_in_new, '原文链接', '在发布网站查看原文', () => link),
                  _copy(
                    Icons.content_copy,
                    '内容',
                    '标题、摘要、截止日期、来源和发布日期',
                    () => data.content,
                  ),
                  _copy(
                    Icons.text_snippet_outlined,
                    '分享文本',
                    '包含事项、摘要和通知链接',
                    () => data.full,
                  ),
                  _option(
                    Icons.event_available_outlined,
                    '下载日历事项',
                    calendar ?? '暂无有效日期',
                    calendar == null ? null : () => _save(_Export.calendar),
                  ),
                  _option(
                    Icons.image_outlined,
                    '下载分享卡片',
                    '含网页二维码的 PNG 图片',
                    () => _save(_Export.card),
                  ),
                  if (_renderCard)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: RepaintBoundary(
                        key: _card,
                        child: _ShareCard(data),
                      ),
                    ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
          if (_message.isNotEmpty)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  _message,
                  style: TextStyle(
                    color: _failed
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Widget _code(String url, double size) => QrImageView(
  data: url,
  size: size,
  backgroundColor: Colors.white,
  padding: EdgeInsets.all(size / 9),
  errorCorrectionLevel: QrErrorCorrectLevel.M,
  semanticsLabel: '通知分享二维码',
);

// Fixed logical width renders a 1080px PNG independently of the device theme,
// accessibility text scale or screen width. Each deadline gets its own row.
class _ShareCard extends StatelessWidget {
  const _ShareCard(this.data);
  final _ShareData data;

  @override
  Widget build(BuildContext context) {
    const blue = Color(0xff3454d1);
    const ink = Color(0xff142346);
    return MediaQuery.withNoTextScaling(
      child: DefaultTextStyle(
        style: const TextStyle(color: ink, fontSize: 13, height: 1.45),
        child: Container(
          width: 360,
          constraints: const BoxConstraints(minHeight: 360),
          decoration: const BoxDecoration(
            color: Color(0xfff5f7ff),
            border: Border(top: BorderSide(color: blue, width: 7)),
          ),
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: 16,
            children: [
              const Text(
                'NotifAI   /   校园通知',
                style: TextStyle(color: blue, fontWeight: FontWeight.bold),
              ),
              Text(
                data.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  height: 1.3,
                ),
              ),
              if (data.highlight.isNotEmpty)
                Text(
                  _short(data.highlight, 200),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              if (data.points.isNotEmpty)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final point in data.points)
                      Text(
                        '截止  ${_deadlineText(point, compact: true)}',
                        style: const TextStyle(
                          color: blue,
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                  ],
                ),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 6,
                      children: [
                        Text(
                          _short(data.source, 18),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        if (data.published != null) Text(data.published!),
                        const Text('扫码查看最新通知与原文'),
                      ],
                    ),
                  ),
                  _code(data.url, 88),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
