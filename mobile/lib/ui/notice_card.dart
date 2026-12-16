import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_analysis.dart';
import '../data/personal_workspace.dart';
import '../data/schedule_api.dart';
import '../features/personal_tasks.dart';
import 'common.dart';
import 'share_sheet.dart';

class NoticeCard extends StatefulWidget {
  const NoticeCard({
    super.key,
    required this.notice,
    required this.services,
    this.onOpen,
    this.onSourceStar,
    this.showActions = true,
    this.recommended = false,
    this.footer,
    this.showTasks = false,
    this.onOpenTask,
  });
  final Notice notice;
  final AppServices services;
  final VoidCallback? onOpen;
  final ValueChanged<String>? onSourceStar;
  final bool showActions;
  final bool recommended;
  final Widget? footer;

  /// Personal task buttons belong to the home feed, not to plain lists.
  final bool showTasks;
  final ValueChanged<PersonalTask>? onOpenTask;

  @override
  State<NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<NoticeCard> {
  bool _allDates = false;

  static bool _passed(DeadlineOccurrence point, String day, String minute) =>
      point.date.compareTo(day) < 0 ||
      (point.date == day &&
          (point.time == null
              ? point.before
              : point.time!.compareTo(minute) <= 0));

  String _dueText(DeadlineOccurrence point, String day, String minute) {
    final time = point.time == null ? '' : ' ${point.time}';
    final date = point.date == day ? '今天' : point.date;
    final passed = _passed(point, day, minute);
    return '$date$time${point.before ? '前' : '截止'}'
        '${passed
            ? ' · 已截止'
            : point.time != null
            ? '（北京时间）'
            : '，具体时刻未注明'}';
  }

  Widget _taskRow(
    BuildContext context,
    Notice notice,
    DeadlineOccurrence point,
    String day,
    String minute,
  ) {
    final colors = Theme.of(context).colorScheme;
    final audience = point.audience ?? '';
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: () => openNoticeDetail(
              context,
              widget.services,
              notice.id,
              preview: notice,
              sessionId: point.sessionId,
              actionId: point.occurrenceId,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [
                      point.label,
                      if (audience.isNotEmpty) audience,
                    ].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    _dueText(point, day, minute),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colors.primary),
                  ),
                ],
              ),
            ),
          ),
        ),
        NoticeTaskButton(
          services: widget.services,
          noticeId: notice.id,
          actionId: point.occurrenceId,
          date: point.date,
          time: point.time,
          notice: notice,
          onOpenTask: widget.onOpenTask,
        ),
      ],
    );
  }

  /// Without a confirmed date the manual button shares the action row, exactly
  /// like the web card, so a plain notice keeps its height.
  Widget _manualTask() => NoticeTaskButton(
    services: widget.services,
    noticeId: widget.notice.id,
    notice: widget.notice,
    onOpenTask: widget.onOpenTask,
    compact: true,
  );

  Widget _tasks(BuildContext context, Notice notice) {
    final points = notice.deadlineOccurrences;
    final now = CampusDue.beijing(DateTime.now());
    final day = dateOnly(now);
    final minute = now.toIso8601String().substring(11, 16);
    // Show the next arrangement that is still ahead, not every stage at once.
    final visible = _allDates || points.length < 2
        ? points
        : [
            points.where((point) => !_passed(point, day, minute)).firstOrNull ??
                points.last,
          ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final point in visible)
            _taskRow(context, notice, point, day, minute),
          if (points.length > 1)
            Semantics(
              expanded: _allDates,
              child: TextButton(
                onPressed: () => setState(() => _allDates = !_allDates),
                child: Text(_allDates ? '收起截止项' : '查看全部 ${points.length} 个截止项'),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.services.settings,
    builder: (context, _) {
      final services = widget.services;
      final notice = widget.notice;
      final onOpen = widget.onOpen;
      final onSourceStar = widget.onSourceStar;
      final showActions = widget.showActions;
      final recommended = widget.recommended;
      final footer = widget.footer;
      final preferences = services.settings.value;
      final analysis = NoticeAnalysis(notice);
      final stages = notice.deadlineOccurrences;
      final stage = stages.isEmpty
          ? null
          : stages.where((item) => item.date == notice.deadline).firstOrNull ??
                stages.first;
      final deadline = stage?.date ?? notice.deadline;
      final days = deadline == null
          ? null
          : remainingDays(deadline, beijing: stage != null);
      final sourceId = notice.sourceId;
      final sourceStarred = services.settings.starredSources.contains(sourceId);
      final important = preferences.importantIds.contains(notice.id);
      final starred = preferences.starredIds.contains(notice.id);
      final read = preferences.readIds.contains(notice.id);
      final pinned = preferences.pinnedIds.contains(notice.id);
      final colors = Theme.of(context).colorScheme;
      return Card.outlined(
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        color: important
            ? colors.errorContainer.withValues(alpha: .18)
            : colors.surface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap:
                  onOpen ??
                  () => openNoticeDetail(
                    context,
                    services,
                    notice.id,
                    preview: notice,
                  ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, showActions ? 8 : 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (pinned)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Icon(
                              Icons.push_pin,
                              size: 16,
                              color: colors.primary,
                              semanticLabel: '已置顶',
                            ),
                          ),
                        Expanded(
                          child: Text(
                            '${normalizeSource(notice.source)} · ${publishDateLabel(notice.publishDate)}',
                            style: Theme.of(context).textTheme.labelMedium,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (sourceId != null && onSourceStar != null)
                          IconButton(
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            tooltip: sourceStarred ? '取消星标来源' : '星标来源',
                            isSelected: sourceStarred,
                            icon: const Icon(Icons.star_border, size: 20),
                            selectedIcon: Icon(
                              Icons.star,
                              size: 20,
                              color: colors.primary,
                            ),
                            onPressed: services.settings.readOnly
                                ? null
                                : () => onSourceStar(sourceId),
                          ),
                        if (read)
                          const Padding(
                            padding: EdgeInsets.only(left: 8),
                            child: Text('已读'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      notice.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      analysis.summary.isEmpty ? '暂无 AI 摘要' : analysis.summary,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        height: 1.55,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (recommended) ...[
                          const _Badge(text: '为你推荐'),
                          if (services.recommendations?.reason(notice.id)
                              case final reason?)
                            _Badge(text: reason.label),
                        ],
                        _Badge(text: analysis.status),
                        if ((notice.revision ?? 0) >= 2)
                          const _Badge(text: '已更新'),
                        if (analysis.deadlines.length > 1)
                          _Badge(text: '${analysis.deadlines.length} 项截止事项'),
                        if (notice.contentType != null)
                          _Badge(
                            text:
                                contentTypeNames[notice.contentType] ?? '未知类型',
                          ),
                        for (final category in notice.categories)
                          _Badge(text: categoryNames[category] ?? category),
                        if (deadline != null && days != null)
                          _Badge(
                            text: deadlineLabel(
                              deadline,
                              beijing: stage != null,
                            ),
                            urgent: days >= 0 && days <= 3,
                          ),
                        if (stage != null) _Badge(text: stage.description),
                        for (final tag
                            in preferences.customTags[notice.id] ?? <String>[])
                          _Badge(text: '#$tag'),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (widget.showTasks && notice.deadlineOccurrences.isNotEmpty)
              _tasks(context, notice),
            if (footer != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: widget.showTasks && notice.deadlineOccurrences.isEmpty
                    ? Row(
                        children: [
                          Expanded(child: footer),
                          const SizedBox(width: 8),
                          _manualTask(),
                        ],
                      )
                    : footer,
              )
            else if (widget.showTasks && notice.deadlineOccurrences.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _manualTask(),
                ),
              ),
            if (showActions)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: important ? '取消重要标记' : '标记为重要',
                      isSelected: important,
                      selectedIcon: Icon(Icons.error, color: colors.error),
                      icon: const Icon(Icons.error_outline),
                      onPressed: () => perform(context, () async {
                        await services.settings.toggleImportant(notice.id);
                        await HapticFeedback.selectionClick();
                      }),
                    ),
                    IconButton(
                      tooltip: starred ? '管理收藏' : '收藏通知',
                      isSelected: starred,
                      selectedIcon: Icon(Icons.star, color: colors.primary),
                      icon: const Icon(Icons.star_border),
                      onPressed: () =>
                          chooseFavorite(context, services, notice),
                    ),
                    PopupMenuButton<String>(
                      tooltip: '更多通知操作',
                      onSelected: (action) => perform(context, () async {
                        switch (action) {
                          case 'read':
                            await services.settings.markRead(notice.id);
                          case 'pin':
                            await services.settings.togglePin(notice.id);
                          case 'tags':
                            if (context.mounted) {
                              await editTags(context, services, notice);
                            }
                          case 'share':
                            if (context.mounted) {
                              await ShareSheet.show(
                                context,
                                notice: notice,
                                actions: services.actions,
                              );
                            }
                        }
                      }),
                      itemBuilder: (_) => [
                        if (!read)
                          const PopupMenuItem(
                            value: 'read',
                            child: Text('标记已读'),
                          ),
                        PopupMenuItem(
                          value: 'pin',
                          child: Text(pinned ? '取消置顶' : '置顶通知'),
                        ),
                        const PopupMenuItem(value: 'tags', child: Text('管理标签')),
                        const PopupMenuItem(
                          value: 'share',
                          child: Text('分享通知'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, this.urgent = false});
  final String text;
  final bool urgent;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: urgent ? colors.errorContainer : colors.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: urgent
                ? colors.onErrorContainer
                : colors.onSecondaryContainer,
          ),
        ),
      ),
    );
  }
}

String _manualTaskType(Notice notice, NoticeAnalysis analysis) {
  const academic = {
    'course_selection',
    'exam',
    'course_info',
    'graduation',
    'research',
  };
  final text = [notice.title, ...analysis.actions, notice.coreAction].join(' ');
  if (RegExp('报名|申请|申报').hasMatch(text)) return '报名与申请';
  if (notice.categories.any(academic.contains)) return '学业';
  return notice.categories.contains('campus_event') ? '活动' : '其他';
}

/// Adds or locates the personal task of one confirmed deadline occurrence.
/// A new task is only saved after the latest arrangement has been verified.
class NoticeTaskButton extends StatefulWidget {
  const NoticeTaskButton({
    super.key,
    required this.services,
    required this.noticeId,
    this.actionId,
    this.date,
    this.time,
    this.notice,
    this.onOpenTask,
    this.compact = false,
  });
  final AppServices services;
  final String noticeId;
  final String? actionId, date, time;

  /// Required for the manual mode used when no confirmed date exists.
  final Notice? notice;
  final ValueChanged<PersonalTask>? onOpenTask;
  final bool compact;

  @override
  State<NoticeTaskButton> createState() => _NoticeTaskButtonState();
}

class _NoticeTaskButtonState extends State<NoticeTaskButton> {
  PersonalWorkspace? _workspace;
  PersonalTask? _existing;
  bool _busy = false;

  PersonalWorkspace get _space => _workspace ??= PersonalWorkspace(
    widget.services.store,
    widget.services.settings,
  );

  @override
  void initState() {
    super.initState();
    final workspace = _space;
    if (!workspace.active) return;
    workspace.taskChanges.addListener(_reload);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _workspace?.taskChanges.removeListener(_reload);
    super.dispose();
  }

  PersonalTask? _find(List<PersonalTask> tasks) {
    final actionId = widget.actionId;
    for (final task in tasks) {
      if (actionId != null
          ? task.actionId == actionId
          : task.actionId == null && task.noticeId == widget.noticeId) {
        return task;
      }
    }
    return null;
  }

  Future<void> _reload() async {
    final workspace = _workspace;
    if (workspace == null || !workspace.active) return;
    try {
      final tasks = await workspace.tasks();
      if (!mounted || !workspace.active) return;
      final found = _find(tasks);
      if (found?.id != _existing?.id) setState(() => _existing = found);
    } on Exception {
      // A failed read never hides the add path; saving re-checks the tasks.
    } on StateError {
      // The account switched while reading local tasks.
    }
  }

  void _open(PersonalTask task) {
    final open = widget.onOpenTask;
    if (open != null) return open(task);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonalTasksScreen(services: widget.services),
      ),
    );
  }

  Future<void> _addAction(PersonalWorkspace workspace, String actionId) async {
    final api = ScheduleApi(widget.services.repository);
    List<ScheduleSession> sessions;
    try {
      sessions = await api.forNotice(widget.noticeId);
    } on Exception {
      if (mounted) {
        showMessage(context, '无法核对最新安排，请检查网络后重试。', error: true);
      }
      return;
    }
    if (!mounted) return;
    final session = sessions
        .where(
          (item) =>
              item.noticeId == widget.noticeId &&
              item.status == 'active' &&
              item.action(actionId) != null,
        )
        .firstOrNull;
    final action = session?.action(actionId);
    if (session == null ||
        action == null ||
        !scheduleActionable(action) ||
        action.date != widget.date ||
        action.time != (widget.time ?? '')) {
      showMessage(context, '安排已变更或待核对，请查看通知原文后再加入。');
      return;
    }
    await createActionTask(
      context,
      widget.services,
      session,
      action,
      notice: widget.notice,
    );
    await _reload();
  }

  Future<void> _addManual(PersonalWorkspace workspace) async {
    final notice = widget.notice;
    if (notice == null) return;
    final analysis = NoticeAnalysis(notice);
    final task = PersonalTask(
      noticeId: notice.id,
      source: notice.source,
      title: notice.title,
      type: _manualTaskType(notice, analysis),
      materials: [
        for (final text in analysis.materials) (text: text, checked: false),
      ],
    );
    await workspace.changeTask(task, create: true);
    if (!mounted) return;
    setState(() => _existing = task);
    _open(task);
  }

  Future<void> _pressed() async {
    if (_busy) return;
    final workspace = _space;
    if (!workspace.active) {
      showMessage(context, '账号状态未确认，暂不能保存本机事项。', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final existing = _find(await workspace.tasks());
      if (!mounted) return;
      if (existing != null) {
        setState(() => _existing = existing);
        _open(existing);
        return;
      }
      final actionId = widget.actionId;
      if (actionId != null) {
        await _addAction(workspace, actionId);
      } else {
        await _addManual(workspace);
      }
    } on StateError catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    } on Exception {
      if (mounted) {
        showMessage(context, '无法保存待办，请稍后重试。', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = _existing != null
        ? '查看已有待办'
        : widget.actionId != null
        ? '加入待办'
        : '手动加入待办';
    if (widget.compact) {
      // The action row of a home card has no room for a label next to the
      // quick actions, so the state moves into the icon and its tooltip.
      return IconButton(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        tooltip: label,
        isSelected: _existing != null,
        icon: const Icon(Icons.playlist_add),
        selectedIcon: const Icon(Icons.playlist_add_check),
        onPressed: _busy ? null : _pressed,
      );
    }
    return TextButton.icon(
      style: TextButton.styleFrom(minimumSize: const Size(88, 44)),
      onPressed: _busy ? null : _pressed,
      icon: const Icon(Icons.playlist_add, size: 18),
      label: Text(label),
    );
  }
}
