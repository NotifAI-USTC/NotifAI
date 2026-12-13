import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_repository.dart';
import '../data/notice_analysis.dart';
import '../data/personal_workspace.dart';
import '../services/reminder_rules.dart';
import 'personal_tasks.dart';
import 'notice_evidence.dart';
import '../services/notice_content.dart';
import '../ui/common.dart';
import '../ui/deadline_picker.dart';
import '../ui/harmony_design.dart';
import '../ui/notice_quick_actions.dart';

class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.services,
    required this.id,
    this.preview,
  });
  final AppServices services;
  final String id;
  final Notice? preview;
  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  Notice? _notice;
  NoticeContent? _content;
  String? _error, _cacheMessage;
  bool _loading = true;
  bool _retrying = false;
  Notice? _bodySource;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.services.reminders.addListener(_remindersChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(DetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.services.reminders != oldWidget.services.reminders) {
      oldWidget.services.reminders.removeListener(_remindersChanged);
      widget.services.reminders.addListener(_remindersChanged);
    }
    if (widget.id != oldWidget.id || widget.services != oldWidget.services) {
      _notice = null;
      _content = null;
      _bodySource = null;
      _cacheMessage = null;
      unawaited(_load());
    } else if (widget.preview != oldWidget.preview) {
      _showPreview();
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.services.reminders.removeListener(_remindersChanged);
    super.dispose();
  }

  void _remindersChanged() {
    if (mounted) setState(() {});
  }

  void _showPreview() {
    final preview = widget.preview;
    if (preview != null &&
        preview.id == widget.id &&
        isValidNoticeId(preview.id)) {
      final shown = _notice;
      if (shown == null || compareNoticeFreshness(preview, shown) > 0) {
        _show(preview, detail: _bodySource);
      }
    }
  }

  void _show(Notice notice, {Notice? detail}) {
    _notice = mergeNoticeBody(notice, detail);
    _bodySource = detail;
    _content = detail == null
        ? null
        : sanitizeNoticeContent(detail.cleanContent, detail.originUrl);
    if (!widget.services.settings.readOnly &&
        !widget.services.settings.value.readIds.contains(notice.id)) {
      unawaited(
        perform(context, () => widget.services.settings.markRead(notice.id)),
      );
    }
  }

  Future<void> _load() async {
    final sequence = ++_generation;
    final id = widget.id;
    final repository = widget.services.repository;
    bool current() => mounted && sequence == _generation;

    setState(() {
      _loading = true;
      _error = null;
      if (_notice == null) _showPreview();
    });
    if (!isValidNoticeId(id)) {
      setState(() {
        _loading = false;
        _error = '通知 ID 格式无效';
      });
      return;
    }
    try {
      if (_content == null) {
        try {
          final cached = await repository.cachedNotice(id, includeFeed: true);
          if (!current()) return;
          if (cached != null) {
            final preview = _notice;
            final metadata = cached.metadata.value;
            // A preview has no disk timestamp. Keep a newer server revision
            // (or a live undated preview) while still reading the cached body.
            final preferPreview =
                preview != null &&
                (compareNoticeFreshness(preview, metadata) > 0 ||
                    preview.lastCrawl == null && metadata.lastCrawl == null);
            final stamp = cached.detail ?? cached.metadata;
            final time = stamp.savedAt.toLocal().toString().substring(0, 16);
            final label = cached.detail == null ? '摘要' : '详情';
            setState(() {
              _show(
                preferPreview ? preview : metadata,
                detail: cached.detail?.value,
              );
              _cacheMessage = '${stamp.stale ? '较旧的' : '本地'}$label缓存 · $time';
            });
          }
        } catch (error) {
          if (!current()) return;
          setState(() => _cacheMessage = '本地缓存不可用：$error');
        }
      }
      final notice = await repository.detail(id);
      if (!current()) return;
      if (notice.id != id) throw const ApiException('详情 ID 与请求不一致');
      setState(() {
        final shown = _notice;
        final body = _bodySource;
        final older =
            shown != null && compareNoticeFreshness(notice, shown) < 0;
        _show(
          older ? shown : notice,
          detail: body != null && compareNoticeFreshness(notice, body) < 0
              ? body
              : notice,
        );
        _cacheMessage = older ? '在线详情版本较旧，保留较新的通知信息。' : repository.cacheWarning;
      });
      unawaited(widget.services.reminders.reconcile());
    } catch (e) {
      if (current()) {
        setState(() {
          final fallback = _content == null ? '' : '；当前保留已加载的详情。';
          _error = '加载通知详情失败：$e$fallback';
        });
      }
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<void> _retryRegistration() async {
    setState(() => _retrying = true);
    try {
      await perform(context, widget.services.reminders.initialize);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _remind(Notice notice) async {
    final services = widget.services;
    final profile = services.settings.profileVersion;
    final stages = notice.deadlineOccurrences;
    final stage = stages.length > 1
        ? await pickDeadline(context, stages)
        : stages.firstOrNull;
    if (!mounted || stage == null && stages.isNotEmpty) return;
    final day = stage?.date ?? notice.deadline;
    if (day == null) return;
    final now = DateTime.now();
    final deadline = reminderLimit(
      day,
      time: stage?.time,
      structured: stage != null,
    ).toLocal();
    if (!deadline.isAfter(now)) {
      showMessage(context, '此通知的截止日期已过，无法安排提醒。', error: true);
      return;
    }
    final horizon = now.add(reminderHorizon);
    final end = deadline.isBefore(horizon) ? deadline : horizon;
    final suggested = deadline.subtract(const Duration(days: 1));
    final initial = suggested.isBefore(now)
        ? now
        : suggested.isAfter(end)
        ? end
        : suggested;
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(end.year, end.month, end.day),
      initialDate: DateTime(initial.year, initial.month, initial.day),
      helpText: '选择提醒日期（近期 60 天内）',
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 9, minute: 0),
      helpText: '选择提醒时间',
    );
    if (time == null || !mounted) return;
    final when = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    final rejection = reminderTimeRejection(
      deadline: day,
      deadlineTime: stage?.time,
      structured: stage != null,
      when: when,
      now: DateTime.now(),
    );
    if (rejection != null) {
      showMessage(context, rejection, error: true);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('安排本地提醒'),
        content: Text(
          '截止事项：${stage?.description ?? day}${stage?.time == null ? '（未注明时刻）' : ''}\n\n'
          '将在 ${dateOnly(when)} ${time.format(context)}（设备当前时区）提醒，并将此通知标为重要。再次设置只会替换此项提醒。系统省电和通知权限可能影响提醒；这不是新通知后台推送。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认提醒'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    void checkCurrent() {
      final latest = _notice;
      final current = stage == null
          ? null
          : latest?.occurrence(stage.occurrenceId);
      if (latest == null ||
          latest.id != notice.id ||
          widget.services != services ||
          profile != services.settings.profileVersion ||
          (stage == null
              ? latest.deadline != day || latest.deadlineOccurrences.isNotEmpty
              : current?.date != day || current?.time != stage.time)) {
        throw StateError('截止事项或账号已更新，请重新选择提醒时间。');
      }
    }

    await perform(context, () async {
      checkCurrent();
      final granted = await services.reminders.requestPermission();
      if (!mounted) return;
      checkCurrent();
      if (!granted) throw StateError(services.reminders.error ?? '系统通知权限未获准');
      await services.settings.update(
        services.settings.value.copyWith(notificationEnabled: true),
      );
      if (!mounted) return;
      checkCurrent();
      if (!services.settings.value.importantIds.contains(notice.id)) {
        await services.settings.toggleImportant(notice.id);
      }
      if (!mounted) return;
      checkCurrent();
      await services.reminders.schedule(
        _notice!,
        when,
        occurrenceId: stage?.occurrenceId,
      );
      if (mounted) {
        setState(() {});
        showMessage(context, '系统提醒已注册');
      }
    });
  }

  Future<void> _preview(String url, String? alt) async {
    if (safeHttpUri(url, trusted: true) == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: adaptivePageBar(
            context,
            title: Text(alt?.isNotEmpty == true ? alt! : '通知图片'),
          ),
          body: SafeArea(
            child: InteractiveViewer(
              minScale: .5,
              maxScale: 5,
              child: Center(
                child: Image.network(
                  url,
                  semanticLabel: alt ?? '通知图片',
                  errorBuilder: (_, error, stackTrace) => const EmptyNotice(
                    icon: Icons.broken_image_outlined,
                    title: '图片加载失败',
                    message: '请检查网络，或前往来源页面查看。',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: adaptivePageBar(
      context,
      title: const Text('通知详情'),
      actions: [
        IconButton(
          tooltip: '刷新详情',
          icon: const Icon(Icons.refresh),
          onPressed: _loading ? null : _load,
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              children: [
                if (_loading)
                  const LinearProgressIndicator(semanticsLabel: '正在同步详情'),
                if (_error != null && (_notice == null || _content != null))
                  ErrorNotice(message: _error!, onRetry: _load),
                if (_cacheMessage != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(_cacheMessage!),
                  ),
                if (_notice != null) ..._body(context, _notice!),
                if (!_loading && _notice == null && _error == null)
                  const EmptyNotice(
                    icon: Icons.find_in_page_outlined,
                    title: '通知不存在',
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
    bottomNavigationBar: switch (_notice) {
      final notice? => Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: SafeArea(
          top: false,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 840),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: NoticeQuickActions(
                    services: widget.services,
                    notice: notice,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      null => null,
    },
  );
  List<Widget> _body(BuildContext context, Notice notice) {
    final theme = Theme.of(context);
    final analysis = NoticeAnalysis(notice);
    return [
      const SizedBox(height: 12),
      SelectableText(
        notice.title,
        style: theme.textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.w700,
          height: 1.4,
        ),
      ),
      const SizedBox(height: 12),
      Text(
        '${normalizeSource(notice.source)} · ${publishDateLabel(notice.publishDate)}',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      if (_content == null)
        if (_error != null)
          ErrorNotice(message: '正文尚未缓存。$_error', onRetry: _load)
        else
          const Text('正文尚未缓存，正在尝试获取完整详情。'),
      if (notice.lastCrawl != null)
        Text(
          '最近抓取：${DateTime.parse(notice.lastCrawl!).toLocal().toString().substring(0, 16)}',
          style: theme.textTheme.bodySmall,
        ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          if (notice.contentType != null)
            Chip(label: Text(contentTypeNames[notice.contentType] ?? '未知类型')),
          for (final category in notice.categories)
            Chip(label: Text(categoryNames[category] ?? category)),
        ],
      ),
      ListenableBuilder(
        listenable: widget.services.settings,
        builder: (context, _) {
          final p = widget.services.settings.value;
          final important = p.importantIds.contains(notice.id);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: Icon(important ? Icons.error : Icons.error_outline),
                  label: Text(important ? '已标重要' : '标记重要'),
                  onPressed: () => perform(
                    context,
                    () => widget.services.settings.toggleImportant(notice.id),
                  ),
                ),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.add_task),
                  label: const Text('转为个人待办'),
                  onPressed: !widget.services.settings.profileReady
                      ? null
                      : () => createPersonalTask(
                          context,
                          widget.services,
                          notice,
                        ),
                ),
                if (_bodySource case final detail?
                    when detail.cleanContent.trim().isNotEmpty)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.offline_pin_outlined),
                    label: const Text('存入离线包'),
                    onPressed: !widget.services.settings.profileReady
                        ? null
                        : () => perform(context, () async {
                            final workspace = PersonalWorkspace(
                              widget.services.store,
                              widget.services.settings,
                            );
                            await workspace.saveOffline([detail]);
                            if (context.mounted) {
                              showMessage(context, '已保存正文副本，可在“收藏 → 离线收藏包”阅读');
                            }
                          }),
                  ),
                if (notice.hasDeadline)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.notifications_outlined),
                    label: const Text('提醒我'),
                    onPressed: widget.services.settings.readOnly
                        ? null
                        : () => _remind(notice),
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.sell_outlined),
                  label: const Text('标签'),
                  onPressed: () => editTags(context, widget.services, notice),
                ),
              ],
            ),
          );
        },
      ),
      for (final plan in widget.services.reminders.plans.where(
        (plan) => plan.id == notice.id,
      ))
        Card.filled(
          child: ListTile(
            leading: Icon(
              plan.needsRetry
                  ? Icons.notification_important_outlined
                  : Icons.notifications_active_outlined,
            ),
            title: Semantics(liveRegion: true, child: Text(plan.statusLabel)),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(plan.when.toLocal().toString().substring(0, 16)),
                Text('截止：${plan.deadlineDescription}'),
                if (plan.needsRetry)
                  TextButton.icon(
                    onPressed: _retrying ? null : _retryRegistration,
                    icon: const Icon(Icons.refresh),
                    label: Text(_retrying ? '正在核对…' : '重试提醒'),
                  ),
              ],
            ),
            trailing: IconButton(
              tooltip: '取消提醒：${plan.deadlineDescription}',
              icon: const Icon(Icons.close),
              onPressed: () => perform(context, () async {
                await widget.services.reminders.cancel(
                  notice.id,
                  occurrenceId: plan.occurrenceId,
                );
                if (mounted) setState(() {});
              }),
            ),
          ),
        ),
      Card.filled(
        margin: const EdgeInsets.symmetric(vertical: 12),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.auto_awesome, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('AI 信息提炼', style: theme.textTheme.titleMedium),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  analysis.status,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              if (analysis.summary.isNotEmpty) ...[
                const Divider(height: 24),
                SelectableText(
                  analysis.summary,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.7),
                ),
              ] else
                const Text('暂无 AI 摘要，请以通知原文为准。'),
              if (notice.deadline case final day?
                  when notice.deadlineOccurrences.isEmpty &&
                      analysis.deadlines.every((item) => item.due.date != day))
                _Fact(
                  '截止日期',
                  '$day · ${deadlineLabel(day)}（未注明时刻）',
                  icon: Icons.event,
                ),
              for (final item in analysis.deadlines)
                _occurrence(notice, item, deadline: true),
              if (analysis.available) ...[
                if (notice.targetAudience.isNotEmpty)
                  _Fact(
                    '面向对象',
                    notice.targetAudience,
                    icon: Icons.people_outline,
                  ),
                for (final item in analysis.events)
                  _occurrence(notice, item, deadline: false),
                if (analysis.actions.isNotEmpty)
                  _Fact(
                    '行动',
                    analysis.actions.join('\n'),
                    icon: Icons.checklist,
                  )
                else if (notice.coreAction.isNotEmpty)
                  _Fact('核心行动 / 地点', notice.coreAction, icon: Icons.task_alt),
                if (analysis.location.isNotEmpty)
                  _Fact('地点', analysis.location, icon: Icons.place_outlined),
                if (analysis.materials.isNotEmpty)
                  _Fact(
                    '所需材料',
                    analysis.materials.join('\n'),
                    icon: Icons.inventory_2_outlined,
                  ),
                if (analysis.requirements.isNotEmpty)
                  _Fact(
                    '申请条件',
                    analysis.requirements.join('\n'),
                    icon: Icons.rule,
                  ),
                if (analysis.benefits.isNotEmpty)
                  _Fact(
                    '权益与支持',
                    analysis.benefits.join('\n'),
                    icon: Icons.redeem,
                  ),
                for (final quote in analysis.evidence)
                  EvidenceLink(quote: quote, content: _content),
              ],
              const SizedBox(height: 12),
              Text('AI 提炼仅供参考，请以官网原文为准。', style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(child: Text('通知原文', style: theme.textTheme.titleLarge)),
          if (notice.originUrl.isNotEmpty)
            TextButton(
              onPressed: () => perform(
                context,
                () => widget.services.actions.openUrl(
                  notice.originUrl,
                  trusted: true,
                ),
              ),
              child: const Text('查看官网'),
            ),
        ],
      ),
      const SizedBox(height: 12),
      if (_content != null) ..._fullBody(context, notice, _content!),
    ];
  }

  Widget _occurrence(
    Notice notice,
    CampusOccurrence occurrence, {
    required bool deadline,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Divider(),
      _Fact(
        deadline ? '截止事项' : '活动时间',
        [
          occurrence.label,
          '${occurrence.due.label} · 北京时间',
          if (occurrence.audience.isNotEmpty) '适用对象：${occurrence.audience}',
        ].join('\n'),
        icon: deadline ? Icons.event_busy : Icons.event_available,
      ),
      if (occurrence.evidence.isNotEmpty)
        EvidenceLink(quote: occurrence.evidence, content: _content),
      if (deadline)
        TextButton.icon(
          onPressed: !widget.services.settings.profileReady
              ? null
              : () => createPersonalTask(
                  context,
                  widget.services,
                  notice,
                  occurrence: occurrence,
                ),
          icon: const Icon(Icons.add_task),
          label: const Text('添加此项待办'),
        ),
    ],
  );
  List<Widget> _fullBody(
    BuildContext context,
    Notice notice,
    NoticeContent content,
  ) {
    final theme = Theme.of(context);
    return [
      if (content.limited)
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Text('部分过深或过于复杂的正文结构已安全忽略，可前往官网查看完整内容。'),
        ),
      if (content.html.trim().isNotEmpty)
        SelectionArea(
          child: HtmlWidget(
            content.html,
            textStyle: theme.textTheme.bodyLarge?.copyWith(height: 1.75),
            onTapUrl: (url) async {
              await perform(
                context,
                () => widget.services.actions.openUrl(url),
              );
              return true;
            },
            onTapImage: (image) {
              if (image.sources.isNotEmpty) {
                unawaited(_preview(image.sources.first.url, image.alt));
              }
            },
            onErrorBuilder: (_, element, error) =>
                const Text('部分内容无法显示，可前往官网查看。'),
          ),
        )
      else
        const EmptyNotice(
          icon: Icons.article_outlined,
          title: '暂无原文内容',
          message: '可通过“查看官网”阅读来源页面。',
        ),
      const Divider(height: 40),
      Text('附件', style: theme.textTheme.titleLarge),
      const SizedBox(height: 8),
      if (notice.attachments.isEmpty) const Text('暂无附件'),
      for (final attachment in notice.attachments)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.attach_file),
          title: Text(attachment.name),
          subtitle: const Text('点击在外部应用打开'),
          onTap: () => perform(
            context,
            () => widget.services.actions.openUrl(attachment.url),
          ),
          trailing: IconButton(
            tooltip: '复制附件链接：${attachment.name}',
            icon: const Icon(Icons.content_copy),
            onPressed: () => perform(context, () async {
              await widget.services.actions.copy(attachment.url);
              if (context.mounted) showMessage(context, '附件链接已复制');
            }),
          ),
        ),
    ];
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value, {required this.icon});
  final String label, value;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: 22,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              SelectableText(
                value,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
