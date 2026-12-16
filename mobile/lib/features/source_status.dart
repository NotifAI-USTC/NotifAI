import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/sources_api.dart';
import '../ui/common.dart';
import '../ui/harmony_design.dart';
import 'report_issue.dart';

String _beijing(DateTime value) => value
    .toUtc()
    .add(const Duration(hours: 8))
    .toIso8601String()
    .substring(0, 16)
    .replaceFirst('T', ' ');

String _summary(List<SourceStatus> items) {
  final groups = <String, ({int checked, int due})>{};
  for (final item in items) {
    if (item.expectedIntervalSeconds == null) continue;
    final group = groups[item.channel] ?? (checked: 0, due: 0);
    groups[item.channel] = (
      checked: group.checked + (item.onTime ? 1 : 0),
      due: group.due + 1,
    );
  }
  return groups.entries
      .map((entry) => '${entry.key} ${entry.value.checked}/${entry.value.due}')
      .join(' · ');
}

class SourceStatusScreen extends StatefulWidget {
  const SourceStatusScreen({
    super.key,
    required this.services,
    this.api,
    this.sourceId,
    this.onOpenNotices,
  });

  final AppServices services;
  final SourcesApi? api;
  final String? sourceId;
  final ValueChanged<String>? onOpenNotices;

  @override
  State<SourceStatusScreen> createState() => _SourceStatusScreenState();
}

class _SourceStatusScreenState extends State<SourceStatusScreen> {
  late final _api = widget.api ?? SourcesApi(widget.services.repository);
  final _filter = TextEditingController();
  SourceStatusResult? _result;
  String _summaryText = '';
  List<SourceItem> _catalog = const [];
  bool _busy = false;
  bool _failed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(SourceStatusScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sourceId != oldWidget.sourceId) {
      _filter.clear();
      _result = null;
      _catalog = const [];
      _refresh();
    }
  }

  @override
  void dispose() {
    _filter.dispose();
    if (widget.api == null) _api.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    final request = ++_request;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final result = await _api.status(sourceId: widget.sourceId);
      if (!mounted || request != _request) return;
      setState(() {
        _result = result;
        _summaryText = _summary(result.items);
        _catalog = const [];
        _busy = false;
      });
    } on Exception {
      if (!mounted || request != _request) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
      if (_result != null || _catalog.isNotEmpty) return;
      try {
        final cached = await widget.services.repository.cachedSources();
        if (!mounted || request != _request || cached == null) return;
        setState(() => _catalog = cached.value);
      } on Exception {
        // A missing or unreadable directory does not prevent retrying the live status.
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.sourceId == null;
    final term = _filter.text.trim().toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(term);
    final items = _result?.items ?? const <SourceStatus>[];
    final shown = term.isEmpty
        ? items
        : items
              .where(
                (row) =>
                    matches(row.name) ||
                    matches(row.sourceId) ||
                    matches(row.group) ||
                    matches(row.scope) ||
                    matches(row.channel),
              )
              .toList();
    final fallback = _catalog
        .where(
          (item) =>
              (all || item.id == widget.sourceId) &&
              (term.isEmpty ||
                  matches(item.name) ||
                  matches(item.group) ||
                  matches(item.id ?? '')),
        )
        .toList();
    return Scaffold(
      appBar: adaptivePageBar(
        context,
        title: Text(all ? '来源状态' : '来源详情'),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: RefreshIndicator(
              onRefresh: () async {
                if (!_busy) await _refresh();
              },
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_result case final result?) ...[
                            Text(
                              '北京时间 · 统计于 ${_beijing(result.generatedAt)}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            if (all && _summaryText.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text('最近一个计划周期内检查成功：$_summaryText（不含不定期供稿）'),
                            ],
                            const SizedBox(height: 12),
                          ],
                          if (all)
                            TextField(
                              controller: _filter,
                              onChanged: (_) => setState(() {}),
                              textInputAction: TextInputAction.search,
                              decoration: InputDecoration(
                                labelText: '筛选来源、内容或渠道',
                                prefixIcon: const Icon(Icons.search),
                                suffixIcon: _filter.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: '清空筛选',
                                        onPressed: () =>
                                            setState(_filter.clear),
                                        icon: const Icon(Icons.clear),
                                      ),
                              ),
                            ),
                          ReportIssueForm(services: widget.services, api: _api),
                          if (_busy)
                            const LinearProgressIndicator(
                              semanticsLabel: '正在加载来源状态',
                            ),
                          if (_failed)
                            ErrorNotice(
                              message: _result != null
                                  ? '刷新失败，仍展示上次加载的结果。'
                                  : _catalog.isNotEmpty
                                  ? '来源状态加载失败，可先查看本地来源目录。'
                                  : '来源状态加载失败，请稍后重试。',
                              onRetry: _refresh,
                            ),
                          if ((_result != null || _catalog.isNotEmpty) &&
                              shown.isEmpty &&
                              fallback.isEmpty)
                            EmptyNotice(
                              icon: Icons.search_off,
                              title: term.isEmpty
                                  ? '暂无公开来源。'
                                  : '没有匹配的来源，请调整筛选。',
                            ),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    sliver: SliverList.builder(
                      itemCount: shown.length + fallback.length,
                      itemBuilder: (context, index) {
                        if (index < shown.length) {
                          final item = shown[index];
                          return _SourceCard(
                            key: ValueKey(item.sourceId),
                            item: item,
                            services: widget.services,
                            onOpenNotices: widget.onOpenNotices,
                          );
                        }
                        final item = fallback[index - shown.length];
                        final id = item.id;
                        return ListTile(
                          title: Text(item.name),
                          subtitle: Text(
                            '${item.group} · 在库通知 ${item.noticeCount} 条',
                          ),
                          onTap: id == null || widget.onOpenNotices == null
                              ? null
                              : () => widget.onOpenNotices!(id),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _percent(num? value) =>
    value == null ? '暂无记录' : '${(value * 100).toStringAsFixed(1)}%';

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required super.key,
    required this.item,
    required this.services,
    required this.onOpenNotices,
  });
  final SourceStatus item;
  final AppServices services;
  final ValueChanged<String>? onOpenNotices;

  Future<void> _open(BuildContext context, String url) async {
    try {
      await services.actions.openUrl(url, trusted: true);
    } on Exception {
      if (context.mounted) showMessage(context, '无法打开官网，请稍后再试。', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final alerts = {...item.alerts}..remove(item.status);
    if (item.delayed) alerts.remove('更新可能延迟');
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(item.name, style: theme.textTheme.titleMedium),
            ),
            Text(
              '${item.channel} · ${item.group}',
              style: theme.textTheme.labelMedium,
            ),
            Text(item.scope),
            const SizedBox(height: 8),
            Text(
              '${item.delayed ? '更新可能延迟 · ' : ''}${item.status} · ${item.interval}',
              style: theme.textTheme.titleSmall?.copyWith(
                color: item.delayed
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
              ),
            ),
            if (alerts.isNotEmpty) Text('告警：${alerts.join(' · ')}'),
            Text(
              '最近成功：${item.lastSuccessAt == null ? '暂无记录' : _beijing(item.lastSuccessAt!)}',
            ),
            Text('最近文章：${item.latestArticleDate ?? '日期未知'}'),
            const SizedBox(height: 8),
            Text(
              '正文可用率：${_percent(item.bodyCoverage)} · 分析覆盖率：${_percent(item.analysisCoverage)}',
            ),
            Text(
              item.postersChecked == 0
                  ? '海报识别：暂无有效检测记录'
                  : '海报识别：${item.postersRecognized} / ${item.postersChecked} 张已识别',
            ),
            if (item.analyzedCount < item.noticeCount) const Text('部分通知暂缺摘要。'),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (item.homepage case final url?)
                  TextButton(
                    onPressed: () => _open(context, url),
                    child: const Text('访问官网'),
                  )
                else
                  const Text('暂无可核实的官网链接'),
                if (onOpenNotices != null)
                  TextButton(
                    onPressed: () => onOpenNotices!(item.sourceId),
                    child: const Text('查看在库通知'),
                  ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('维护信息'),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              childrenPadding: const EdgeInsets.only(bottom: 12),
              children: [
                Text('失败类别：${item.failureCategory ?? '无'}'),
                Text(
                  '最近尝试：${item.lastAttemptAt == null ? '暂无记录' : _beijing(item.lastAttemptAt!)}',
                ),
                if (item.freshnessSeconds case final seconds?)
                  Text('距上次成功：$seconds 秒'),
                Text(
                  '待重试：${item.retryPending ?? '—'} · 连续失败：${item.consecutiveFailures ?? '—'}',
                ),
                Text('在库通知：${item.noticeCount} · 已分析：${item.analyzedCount}'),
                Text(
                  '有效记录：${item.validCount ?? '—'} · 丢弃记录：${item.discardedCount ?? '—'}',
                ),
                Text(
                  '有效场次：${item.validSessions ?? '—'} · 独立场次：${item.independentSessions ?? '—'}',
                ),
                if (item.partner) Text('本批新增独立场次：${item.addedSessions ?? '—'}'),
                if (item.durationSeconds case final seconds?)
                  Text('耗时：$seconds 秒'),
                const SizedBox(height: 8),
                const Text('分析覆盖率为已处理通知的占比。独立场次按已确认开场时间的有效活动去重统计。'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
