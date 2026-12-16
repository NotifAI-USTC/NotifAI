import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_analysis.dart';
import '../data/personal_workspace.dart';
import '../data/schedule_api.dart';
import '../features/personal_tasks.dart';
import '../services/reminder_rules.dart';
import '../state/notice_feed.dart';
import 'common.dart';
import 'notice_card.dart';

class DeadlineNoticeBar extends StatefulWidget {
  const DeadlineNoticeBar({
    super.key,
    required this.notices,
    required this.onOpen,
    this.now,
    this.todayOccurrenceIds = const {},
    this.starredSources = const {},
    this.onLoadMore,
    this.onRefresh,
    this.incomplete = false,
    this.loading = false,
    this.services,
    this.onOpenTask,
  });
  final List<DeadlineEntry> notices;
  final ValueChanged<String> onOpen;
  final DateTime? now;
  final Set<String> todayOccurrenceIds, starredSources;
  final VoidCallback? onLoadMore, onRefresh;
  final bool incomplete, loading;
  final AppServices? services;
  final ValueChanged<PersonalTask>? onOpenTask;

  @override
  State<DeadlineNoticeBar> createState() => _DeadlineNoticeBarState();
}

class _DeadlineNoticeBarState extends State<DeadlineNoticeBar> {
  final _pages = PageController();
  int _index = 0;
  double? _lastWidth;

  bool _expanded = false;
  late List<DeadlineEntry> _urgent = _upcoming();

  int _days(DeadlineEntry notice) =>
      remainingDays(notice.deadline, now: widget.now, beijing: true);

  List<DeadlineEntry> _upcoming() {
    final window = DeadlineWindow(widget.now ?? DateTime.now());
    final seen = {...widget.todayOccurrenceIds};
    final stars = widget.starredSources;
    return widget.notices.where((notice) {
      final id = notice.occurrenceId;
      return id != null &&
          id.isNotEmpty &&
          window.includes(
            notice.deadline,
            notice.deadlineTime,
            notice.before,
          ) &&
          seen.add(id);
    }).toList()..sort((a, b) {
      if (a.deadline == b.deadline && stars.isNotEmpty) {
        final aStar = stars.contains(a.sourceId),
            bStar = stars.contains(b.sourceId);
        if (aStar != bStar) return aStar ? -1 : 1;
      }
      return DeadlineEntry.compare(a, b);
    });
  }

  @override
  void didUpdateWidget(DeadlineNoticeBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _urgent = _upcoming();
    if (_urgent.length < 2) _expanded = false;
    final count = _urgent.length;
    final next = count == 0 ? 0 : _index.clamp(0, count - 1);
    if (next != _index) {
      _index = next;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pages.hasClients) _pages.jumpToPage(_index);
      });
    }
  }

  void _go(int index) {
    final count = _urgent.length;
    if (count == 0) return;
    final next = index.clamp(0, count - 1);
    setState(() => _index = next);
    if (_pages.hasClients) _pages.jumpToPage(next);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  String _remaining(DeadlineEntry notice) {
    final days = _days(notice);
    return days == 0 ? '今天截止' : '剩 $days 天';
  }

  Widget _entry(BuildContext context, DeadlineEntry notice) {
    final colors = Theme.of(context).colorScheme;
    final title = [
      ?notice.deadlineLabel,
      if (notice.deadlineTime != null)
        '${notice.deadlineTime}${notice.before ? '前' : ''} 北京时间',
      if (notice.before && notice.deadlineTime == null) '${notice.deadline}前',
      if (notice.targetAudience.isNotEmpty) notice.targetAudience,
      notice.title,
    ].join(' · ');
    return Semantics(
      button: true,
      onTap: () => widget.onOpen(notice.id),
      label: '查看紧急通知：$title，${notice.source}，${_remaining(notice)}',
      excludeSemantics: true,
      child: Tooltip(
        message: '$title\n${notice.source} · ${notice.deadline}',
        child: InkWell(
          onTap: () => widget.onOpen(notice.id),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Icon(Icons.alarm, size: 20, color: colors.onSecondaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              notice.source,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                          const Text(' · '),
                          Text(
                            _remaining(notice),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: _days(notice) == 0
                                      ? colors.error
                                      : colors.onSecondaryContainer,
                                ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pager(int count) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        tooltip: '上一条截止通知',
        onPressed: _index == 0 ? null : () => _go(_index - 1),
        icon: const Icon(Icons.chevron_left),
      ),
      Semantics(
        liveRegion: true,
        label: '即将截止，第 ${_index + 1} 条，共 $count 条',
        child: ExcludeSemantics(child: Text('${_index + 1}/$count')),
      ),
      IconButton(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        tooltip: '下一条截止通知',
        onPressed: _index >= count - 1 ? null : () => _go(_index + 1),
        icon: const Icon(Icons.chevron_right),
      ),
    ],
  );

  void _toggleExpanded() {
    setState(() {
      _expanded = !_expanded;
      // Reattach the carousel at the same stage when the list is collapsed.
      _lastWidth = null;
    });
  }

  Widget _fullEntry(DeadlineEntry item) {
    final time = item.deadlineTime;
    final due =
        '${item.deadline}${time == null ? '' : ' $time'}${item.before ? '前' : '截止'}${time == null ? '，具体时刻未注明' : ''}';
    final services = widget.services;
    return ListTile(
      title: Text(item.title),
      subtitle: Text(
        [
          due,
          [
            item.source,
            if (item.targetAudience.isNotEmpty) item.targetAudience,
            ?item.deadlineLabel,
          ].join(' · '),
        ].join('\n'),
      ),
      trailing: services == null || item.occurrenceId == null
          ? null
          : NoticeTaskButton(
              services: services,
              noticeId: item.id,
              actionId: item.occurrenceId,
              date: item.deadline,
              time: item.deadlineTime,
              onOpenTask: widget.onOpenTask,
            ),
      onTap: () => widget.onOpen(item.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final partial = widget.incomplete || widget.onLoadMore != null;
    if (_urgent.isEmpty && !partial) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Card.filled(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      color: colors.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '近期截止 · 未来 7 天 · 北京时间',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  if (_urgent.length > 1)
                    Semantics(
                      expanded: _expanded,
                      child: TextButton(
                        onPressed: _toggleExpanded,
                        child: Text(
                          _expanded ? '收起截止项' : '全部 ${_urgent.length} 项',
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_expanded)
              for (final item in _urgent) _fullEntry(item)
            else if (_urgent.isNotEmpty)
              _carousel(context),
            if (partial)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        widget.incomplete ? '部分截止项未能加载' : '仅显示已加载的截止项',
                      ),
                    ),
                    if (widget.onLoadMore != null)
                      TextButton(
                        onPressed: widget.loading ? null : widget.onLoadMore,
                        child: const Text('继续加载'),
                      ),
                    if (widget.onRefresh != null)
                      TextButton(
                        onPressed: widget.loading ? null : widget.onRefresh,
                        child: const Text('刷新截止项'),
                      ),
                  ],
                ),
              ),
            if (widget.loading)
              const LinearProgressIndicator(semanticsLabel: '正在加载截止项'),
          ],
        ),
      ),
    );
  }

  Widget _carousel(BuildContext context) {
    final notices = _urgent;
    final scaler = MediaQuery.textScalerOf(context);
    final height = 24 + scaler.scale(14) * 1.5 + scaler.scale(12) * 1.6;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_lastWidth != constraints.maxWidth) {
          _lastWidth = constraints.maxWidth;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _pages.hasClients) _pages.jumpToPage(_index);
          });
        }
        if (MediaQuery.sizeOf(context).width >= 960) {
          return Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: height,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: notices.length,
                    separatorBuilder: (_, index) =>
                        const VerticalDivider(width: 8),
                    itemBuilder: (context, index) => SizedBox(
                      width: 320,
                      child: _entry(context, notices[index]),
                    ),
                  ),
                ),
              ),
            ],
          );
        }
        final pages = SizedBox(
          height: height,
          child: PageView.builder(
            controller: _pages,
            itemCount: notices.length,
            onPageChanged: (index) {
              if (index != _index) setState(() => _index = index);
            },
            itemBuilder: (context, index) => _entry(context, notices[index]),
          ),
        );
        // Large text and narrow phones need a separate control row, not smaller
        // hit targets or a deadline squeezed out by the source label.
        if (constraints.maxWidth < 320 || scaler.scale(14) > 20) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              pages,
              if (notices.length > 1)
                Align(
                  alignment: Alignment.centerRight,
                  child: _pager(notices.length),
                ),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: pages),
            if (notices.length > 1) _pager(notices.length),
          ],
        );
      },
    );
  }
}

/// One personal item that needs attention today.
typedef TodayTaskEntry = ({
  PersonalTask task,
  List<ScheduleAction> points,
  List<String> labels,
  bool changed,
});

bool _trustedAction(ScheduleAction action) =>
    action.verification == 'explicit' || action.verification == 'verified';

/// The arrangement the reader may rely on. A proposed revision replaces the
/// accepted one, and an unverified date never counts as confirmed.
List<ScheduleAction> activeTaskDates(PersonalTask task) {
  if (task.cancelled) return const [];
  final dates = task.proposed ?? task.deadlines;
  if (dates.every(_trustedAction)) return dates;
  if (task.proposed != null || !task.personalConfirm) {
    return dates.where(_trustedAction).toList();
  }
  return dates
      .where(
        (action) =>
            action.verification != 'conflict' &&
            action.verification != 'unknown',
      )
      .toList();
}

String _rangeStart(ScheduleAction point) {
  final differs =
      point.startDate != point.date ||
      (point.startTime.isNotEmpty && point.startTime != point.time);
  if (point.startDate.isEmpty || !differs) return '';
  return '${[point.startDate, point.startTime].where((p) => p.isNotEmpty).join(' ')} 至 ';
}

String _rangeEnd(ScheduleAction point) {
  final differs =
      point.endDate != point.date ||
      (point.endTime.isNotEmpty && point.endTime != point.time);
  if (point.endDate.isEmpty || !differs) return '';
  return ' 至 ${[point.endDate, point.endTime].where((p) => p.isNotEmpty).join(' ')}';
}

String _actionDateText(ScheduleAction point) => [
  point.label,
  '${point.date}${point.before && point.time.isEmpty ? '前' : ''}',
  if (point.time.isNotEmpty) '${point.time}${point.before ? '前' : ''}（北京时间）',
  point.audience,
].where((part) => part.isNotEmpty).join(' ');

String taskDateSummary(List<ScheduleAction> dates) {
  if (dates.isEmpty) return '未注明';
  return [
    for (final point in dates)
      '${_rangeStart(point)}${_actionDateText(point)}${_rangeEnd(point)}',
  ].join('、');
}

String _pointLabel(PersonalTask task, ScheduleAction point, String minute) {
  final when = task.actionKind == 'event' ? '开场' : '截止';
  final past = point.time.isNotEmpty && point.time.compareTo(minute) <= 0;
  return [
    point.label,
    point.before ? '今天${point.time}前' : point.time,
    if (!point.before) past ? '已$when' : '今天$when',
    if (point.time.isEmpty) '具体时刻未注明',
  ].where((part) => part.isNotEmpty).join(' ');
}

/// Personal items due today: confirmed deadlines, reminders, personal dates,
/// plus arrangements that were rescheduled or cancelled. Changed items come
/// first, then important ones, then the earliest clock time.
List<TodayTaskEntry> todayTaskEntries(List<PersonalTask> tasks, DateTime now) {
  final clock = CampusDue.beijing(now);
  final day = dateOnly(clock);
  final minute = clock.toIso8601String().substring(11, 16);
  final entries = <TodayTaskEntry>[];
  for (final task in tasks) {
    if (task.done || task.hidden) continue;
    final points = activeTaskDates(task)
        .where((point) => point.date == day)
        .toList();
    final reminder = taskReminderTime(task);
    final reminderToday =
        reminder != null && dateOnly(CampusDue.beijing(reminder)) == day;
    final personal = task.personalDate?.date == day;
    final changed = task.proposed != null || task.cancelled;
    if (!changed && points.isEmpty && !personal && !reminderToday) continue;
    entries.add((
      task: task,
      points: points,
      labels: [
        for (final point in points) _pointLabel(task, point, minute),
        if (personal) '个人截止：今天',
        if (reminderToday)
          '提醒 ${reminder.toLocal().toIso8601String().substring(11, 16)}（本地时间）',
      ],
      changed: changed,
    ));
  }
  entries.sort((a, b) {
    if (a.changed != b.changed) return a.changed ? -1 : 1;
    if (a.task.important != b.task.important) {
      return a.task.important ? -1 : 1;
    }
    final left = a.points.isEmpty || a.points.first.time.isEmpty
        ? '24:00'
        : a.points.first.time;
    final right = b.points.isEmpty || b.points.first.time.isEmpty
        ? '24:00'
        : b.points.first.time;
    return left.compareTo(right);
  });
  return entries;
}

/// Occurrence IDs already shown by “今天要办”, so the upcoming list can skip
/// them instead of counting the same arrangement down twice.
Set<String> todayTaskOccurrenceIds(List<PersonalTask> tasks, DateTime now) => {
  for (final entry in todayTaskEntries(tasks, now)) ...[
    if (entry.task.actionId != null) entry.task.actionId!,
    for (final point in entry.points) point.id,
  ],
};

/// Today’s personal items on the home screen.
class HomeTodayCard extends StatefulWidget {
  const HomeTodayCard({
    super.key,
    required this.services,
    required this.tasks,
    this.now,
    this.error,
    this.onRetry,
    this.onOpenTask,
    this.onOpenTasks,
  });
  final AppServices services;
  final List<PersonalTask> tasks;
  final DateTime? now;
  final String? error;
  final VoidCallback? onRetry;
  final ValueChanged<PersonalTask>? onOpenTask;
  final VoidCallback? onOpenTasks;

  @override
  State<HomeTodayCard> createState() => _HomeTodayCardState();
}

class _HomeTodayCardState extends State<HomeTodayCard> {
  bool _expanded = false;

  void _openTasks() {
    final open = widget.onOpenTasks;
    if (open != null) return open();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonalTasksScreen(services: widget.services),
      ),
    );
  }

  void _openTask(PersonalTask task) {
    final open = widget.onOpenTask;
    if (open != null) return open(task);
    _openTasks();
  }

  Widget _note(String message, String action, VoidCallback? onPressed) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Semantics(
          liveRegion: true,
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(message),
              if (onPressed != null)
                TextButton(onPressed: onPressed, child: Text(action)),
            ],
          ),
        ),
      );

  Widget _item(BuildContext context, TodayTaskEntry entry) {
    final task = entry.task;
    final colors = Theme.of(context).colorScheme;
    final label = task.cancelled
        ? '查看变更'
        : entry.changed
        ? '核对改期'
        : task.materials.isNotEmpty
        ? '查看材料'
        : '查看待办';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (entry.changed)
                  Text(
                    task.cancelled ? '已取消' : '时间有变',
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: colors.primary),
                  ),
                if (entry.changed)
                  Text('原安排：${taskDateSummary(task.deadlines)}'),
                if (task.proposed != null && !task.cancelled)
                  Text('新安排：${taskDateSummary(task.proposed!)}'),
                if (task.changeReason.isNotEmpty) Text(task.changeReason),
                Text(
                  task.title,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                for (final text in entry.labels)
                  Text(text, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(88, 44)),
            onPressed: () => _openTask(task),
            child: Text(label),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = todayTaskEntries(
      widget.tasks,
      widget.now ?? DateTime.now(),
    );
    return ListenableBuilder(
      listenable: widget.services.reminders,
      builder: (context, _) {
        final unchecked = widget.services.reminders.uncheckedTaskNotices;
        if (entries.isEmpty && widget.error == null && unchecked.isEmpty) {
          return const SizedBox.shrink();
        }
        final colors = Theme.of(context).colorScheme;
        final visible = _expanded ? entries : entries.take(2).toList();
        return Card.filled(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.event_available,
                      size: 20,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '今天要办',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    if (entries.length > 2)
                      Semantics(
                        expanded: _expanded,
                        child: TextButton(
                          onPressed: () =>
                              setState(() => _expanded = !_expanded),
                          child: Text(
                            _expanded ? '收起待办' : '全部 ${entries.length} 项',
                          ),
                        ),
                      )
                    else
                      TextButton(
                        onPressed: _openTasks,
                        child: const Text('我的待办'),
                      ),
                  ],
                ),
                if (widget.error != null)
                  _note(widget.error!, '重试', widget.onRetry),
                if (unchecked.isNotEmpty)
                  _note('部分个人事项未能核对，以下为本机安排。', '重新核对', () {
                    unawaited(
                      perform(
                        context,
                        () => widget.services.reminders.checkTaskReminders(),
                      ),
                    );
                  }),
                for (final entry in visible) _item(context, entry),
              ],
            ),
          ),
        );
      },
    );
  }
}
