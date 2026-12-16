import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/discovery_api.dart';
import '../data/models.dart';
import '../ui/common.dart';

class RelatedNoticesSection extends StatefulWidget {
  const RelatedNoticesSection({
    super.key,
    required this.services,
    required this.noticeId,
    this.onOpenNotice,
    this.api,
  });

  final AppServices services;
  final String noticeId;
  final ValueChanged<String>? onOpenNotice;

  /// Injected client for tests; otherwise the repository's own client is used.
  final DiscoveryApi? api;

  @override
  State<RelatedNoticesSection> createState() => _RelatedNoticesSectionState();
}

// DiscoveryApi.related returns ordered groups and prefixes the two kinds of notes.
class _Related {
  _Related(DiscoveryResult result)
    : notice = result.groups[0].hits.single,
      timeline = result.groups[1].hits,
      history = result.groups[2].hits,
      truncated = result.truncated {
    _validateHit(notice);
    _validateGroup(timeline, includesCurrent: true);
    _validateGroup(history, includesCurrent: false);
    for (final note in result.notes) {
      if (note.startsWith('差异：')) {
        differences.add(note.substring('差异：'.length));
      } else if (note.startsWith('规律：')) {
        patterns.add(note.substring('规律：'.length));
      }
    }
  }

  void _validateGroup(
    List<DiscoveryHit> group, {
    required bool includesCurrent,
  }) {
    if (group.length > 50) {
      throw const DataValidationException('关联通知数量过多');
    }
    final ids = <String>{};
    for (final hit in group) {
      if (!ids.add(hit.id)) {
        throw const DataValidationException('关联通知重复');
      }
      _validateHit(hit);
    }
    if (ids.contains(notice.id) != includesCurrent) {
      throw const DataValidationException('关联通知与本条不匹配');
    }
  }

  static void _validateHit(DiscoveryHit hit) {
    if (hit.title.trim().isEmpty || hit.source.trim().isEmpty) {
      throw const DataValidationException('缺少通知标题或来源');
    }
    if (hit.date case final date? when date.isNotEmpty) parseDateOnly(date);
    if (hit.deadline case final deadline?) parseDateOnly(deadline);
  }

  final DiscoveryHit notice;
  final List<DiscoveryHit> timeline, history;
  final bool truncated;
  final differences = <String>[];
  final patterns = <String>[];

  bool get shown =>
      timeline.length > 1 || history.isNotEmpty || differences.isNotEmpty;
}

class _RelatedNoticesSectionState extends State<RelatedNoticesSection> {
  late DiscoveryApi _api;
  _Related? _data;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(RelatedNoticesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.noticeId != oldWidget.noticeId ||
        widget.services.repository != oldWidget.services.repository) {
      _api.close();
      _start();
    }
  }

  void _start() {
    _api = widget.api ?? DiscoveryApi(widget.services.repository);
    _data = null;
    _busy = false;
    _failed = false;
    if (widget.noticeId.isNotEmpty) unawaited(_load());
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    final api = _api;
    setState(() => _busy = true);
    _Related? next;
    try {
      next = _Related(await api.related(widget.noticeId));
    } on Exception {
      // Keep the last successful result on a network or validation failure.
    } on TypeError {
      // DiscoveryHit also uses checked casts for required response fields.
    }
    if (!mounted || api != _api) return;
    setState(() {
      _busy = false;
      _failed = next == null;
      if (next != null) _data = next;
    });
  }

  void _open(String id) {
    final callback = widget.onOpenNotice;
    if (callback != null) {
      callback(id);
    } else {
      openNoticeDetail(context, widget.services, id);
    }
  }

  Widget _origin(DiscoveryHit hit, String url, String label) => TextButton(
    onPressed: () async {
      try {
        await widget.services.actions.openUrl(url, trusted: true);
      } on Exception {
        if (mounted) showMessage(context, '无法打开官网原文，请稍后重试。', error: true);
      }
    },
    child: Text(label, semanticsLabel: '官网原文：${hit.title}'),
  );

  Widget _title(DiscoveryHit hit, {bool compact = false}) {
    final style = Theme.of(context).textTheme.titleMedium;
    if (hit.id == widget.noticeId) {
      return Text(compact ? '本条' : '本条 · ${hit.title}', style: style);
    }
    return TextButton(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 8),
        alignment: AlignmentDirectional.centerStart,
        textStyle: compact ? null : style,
      ),
      onPressed: () => _open(hit.id),
      child: Text(hit.title),
    );
  }

  Widget _evidence(DiscoveryHit hit) {
    final theme = Theme.of(context);
    final field = hit.field == 'targetAudience'
        ? '适用对象'
        : matchFieldNames[hit.field] ?? '摘录';
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            _title(hit),
            Text(
              '${hit.source} · 发布：${publishDateLabel(hit.date)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (hit.deadline case final deadline?) Text('截止线索：$deadline'),
            if (hit.audience.isNotEmpty) Text('对象：${hit.audience}'),
            if (hit.snippet.isNotEmpty) SelectableText('$field：${hit.snippet}'),
            if (hit.places.isNotEmpty) Text('提及：${hit.places.join('、')}'),
            if (hit.reasons.isNotEmpty)
              Text(hit.reasons.join(' · '), style: theme.textTheme.bodySmall),
            if (hit.url case final url?) _origin(hit, url, '官网原文'),
          ],
        ),
      ),
    );
  }

  Widget _timelineItem(
    DiscoveryHit hit, {
    required bool first,
    required bool last,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        if (!first || !last)
          PositionedDirectional(
            start: 5,
            top: first ? 26 : 0,
            bottom: last ? null : 0,
            height: last ? 26 : null,
            width: 2,
            child: ColoredBox(color: colors.outlineVariant),
          ),
        PositionedDirectional(
          start: 0,
          top: 20,
          child: Icon(
            Icons.circle,
            size: 12,
            color: hit.id == widget.noticeId
                ? colors.primary
                : colors.secondary,
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 16),
          child: _evidence(hit),
        ),
      ],
    );
  }

  Widget _comparison(_Related data) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep dates on one line even on a narrow screen with enlarged text.
        final width = MediaQuery.textScalerOf(context).scale(14) * 23;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width > constraints.maxWidth ? width : constraints.maxWidth,
            child: Table(
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              columnWidths: const {0: FlexColumnWidth(1.3)},
              border: TableBorder(
                horizontalInside: BorderSide(
                  color: theme.colorScheme.outlineVariant,
                ),
              ),
              children: [
                TableRow(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainer,
                  ),
                  children: [
                    for (final label in ['通知', '发布日期', '截止线索（需核对）'])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Semantics(
                          header: true,
                          child: Text(label, style: theme.textTheme.labelLarge),
                        ),
                      ),
                  ],
                ),
                for (final hit in [data.notice, ...data.history])
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: 8,
                          top: 8,
                          bottom: 8,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _title(hit, compact: true),
                            if (hit.url case final url?)
                              _origin(hit, url, '查看原文'),
                          ],
                        ),
                      ),
                      Text(publishDateLabel(hit.date)),
                      Text(hit.deadline ?? '未标注'),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (!_failed && (data == null || !data.shown)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    Widget heading(String label) => Semantics(
      header: true,
      child: Text(label, style: theme.textTheme.titleMedium),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                header: true,
                child: Text('关联事件', style: theme.textTheme.titleLarge),
              ),
              TextButton(
                onPressed: _busy ? null : _load,
                child: Text(_failed ? '重试关联查询' : '刷新关联结果'),
              ),
            ],
          ),
          if (_busy) const LinearProgressIndicator(semanticsLabel: '正在查找相关通知'),
          if (_failed && !_busy)
            Semantics(
              liveRegion: true,
              child: Text(
                data == null ? '暂时无法加载关联通知，请重试。' : '刷新失败，仍展示上次结果。',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (data != null) ...[
            if (data.truncated) const Text('只显示部分关联通知。'),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, hit) in data.timeline.indexed)
                  _timelineItem(
                    hit,
                    first: index == 0,
                    last: index == data.timeline.length - 1,
                  ),
              ],
            ),
            if (data.timeline.length == 1) const Text('没有找到其他相关发布。'),
            if (data.history.isNotEmpty) ...[
              heading('年度时间对比'),
              Text('往年样本 ${data.history.length} 条，按标题相似度匹配。'),
              _comparison(data),
              for (final pattern in data.patterns) Text(pattern),
              ExpansionTile(
                title: const Text('往年原文与匹配依据'),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final hit in data.history) _evidence(hit)],
              ),
            ],
            if (data.differences.isNotEmpty) ...[
              heading('差异线索'),
              for (final difference in data.differences) Text(difference),
            ],
          ],
        ],
      ),
    );
  }
}
