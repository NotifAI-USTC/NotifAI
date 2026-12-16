import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_analysis.dart';
import '../data/personal_workspace.dart';
import '../data/schedule_api.dart';
import '../services/ics.dart';
import '../services/reminder_rules.dart';
import '../ui/common.dart';
import '../ui/deadline_picker.dart';
import '../ui/harmony_design.dart';
import '../ui/session_schedule.dart';

Future<void> _taskOperation(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } on StateError catch (error) {
    if (context.mounted) showMessage(context, error.message, error: true);
  } on Exception {
    if (context.mounted) showMessage(context, '无法处理待办，请稍后重试', error: true);
  }
}

Future<void> createActionTask(
  BuildContext context,
  AppServices services,
  ScheduleSession session,
  ScheduleAction action, {
  bool personalConfirm = false,
  Notice? notice,
}) async {
  final workspace = PersonalWorkspace(services.store, services.settings);
  await _taskOperation(context, () async {
    final task = await workspace.addAction(
      session,
      action,
      personalConfirm: personalConfirm,
      notice: notice,
    );
    if (!context.mounted || !workspace.active) return;
    await _edit(context, services, workspace, task);
  });
}

Future<void> createPersonalTask(
  BuildContext context,
  AppServices services,
  Notice notice, {
  CampusOccurrence? occurrence,
}) async {
  final workspace = PersonalWorkspace(services.store, services.settings);
  final analysis = NoticeAnalysis(notice);
  if (occurrence == null && notice.deadlineOccurrences.length > 1) {
    final stage = await pickDeadline(context, notice.deadlineOccurrences);
    if (!context.mounted || stage == null || !workspace.active) return;
    occurrence = analysis.deadlines.singleWhere(
      (item) => item.occurrenceId == stage.occurrenceId,
    );
  }
  final item =
      occurrence ??
      (analysis.deadlines.length == 1 ? analysis.deadlines.single : null);
  final label = item == null
      ? analysis.actions.firstOrNull
      : [item.label, if (item.audience.isNotEmpty) item.audience].join(' · ');
  final title = label == null ? notice.title : '$label · ${notice.title}';
  final academic = notice.categories.any(
    const {
      'course_selection',
      'exam',
      'course_info',
      'graduation',
      'research',
    }.contains,
  );
  final draft = PersonalTask(
    noticeId: notice.id,
    occurrenceId: item?.occurrenceId,
    source: notice.source,
    title: title,
    type: RegExp('报名|申请|申报').hasMatch(title)
        ? '报名与申请'
        : academic
        ? '学业'
        : notice.categories.contains('campus_event')
        ? '活动'
        : '其他',
    personalDate:
        item?.due ??
        (notice.deadline == null || analysis.deadlines.isNotEmpty
            ? null
            : CampusDue(notice.deadline!)),
    materials: [
      for (final text in analysis.materials) (text: text, checked: false),
    ],
  );
  await _taskOperation(context, () async {
    final existing = (await workspace.tasks())
        .where(
          (t) =>
              t.noticeId == notice.id &&
              (item?.occurrenceId == null
                  ? t.actionId == null && t.occurrenceId == null
                  : (t.actionId ?? t.occurrenceId) == item!.occurrenceId),
        )
        .firstOrNull;
    if (context.mounted && workspace.active) {
      await _edit(
        context,
        services,
        workspace,
        existing ?? draft,
        create: existing == null,
      );
    }
  });
}

/// Opens one existing task from a list, a notice card or the today panel.
Future<void> openPersonalTask(
  BuildContext context,
  AppServices services,
  PersonalTask task,
) => _edit(
  context,
  services,
  PersonalWorkspace(services.store, services.settings),
  task,
);

Future<void> _edit(
  BuildContext context,
  AppServices services,
  PersonalWorkspace workspace,
  PersonalTask task, {
  bool create = false,
}) async {
  final result = await Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (_) => _TaskEditor(
        services: services,
        workspace: workspace,
        task: task,
        create: create,
      ),
    ),
  );
  if (context.mounted && workspace.active && result != null) {
    showMessage(context, result);
  }
}

String _localMinute(DateTime date) =>
    date.toLocal().toIso8601String().substring(0, 16).replaceFirst('T', ' ');

List<IcsEvent> taskCalendarEvents(Iterable<PersonalTask> tasks) {
  final events = <IcsEvent>[];
  for (final task in tasks) {
    final stamp = task.updatedAt.toUtc().toIso8601String();
    final point = task.cancelled ? task.deadlines.firstOrNull : task.latest;
    if (point != null &&
        (task.cancelled ? scheduleActionable(point) : task.confirmed)) {
      final event = point.kind == 'event';
      events.add(
        IcsEvent(
          uid: event
              ? 'session-${point.sessionId}'
              : '${point.noticeId}-deadline-${point.id}',
          start: point.date,
          beijingTime: point.time.isEmpty ? null : point.time,
          endDate: event && point.endDate.isNotEmpty ? point.endDate : null,
          endTime: event && point.endTime.isNotEmpty ? point.endTime : null,
          title:
              '${task.cancelled ? '已取消 · ' : ''}${task.title} · ${point.label}',
          description: '${task.source}\n${actionTime(point)}',
          location: task.location,
          cancelled: task.cancelled,
          updatedAt: stamp,
        ),
      );
    }
    if (task.cancelled) continue;
    if (task.personalDate case final date?) {
      events.add(
        IcsEvent(
          uid: 'task-${task.id}-personal',
          start: date.date,
          beijingTime: date.time,
          title: '${task.title} · 个人截止',
          description: task.source,
          updatedAt: stamp,
        ),
      );
    }
    if (taskReminderTime(task)?.toLocal() case final alarmTime?) {
      events.add(
        IcsEvent(
          uid: 'task-${task.id}-reminder',
          start: dateOnly(alarmTime),
          localTime: alarmTime.toIso8601String().substring(11, 16),
          title: '${task.title} · 个人提醒',
          description: task.source,
          updatedAt: stamp,
        ),
      );
    }
  }
  return events;
}

Future<void> _export(
  BuildContext context,
  AppServices services,
  Iterable<PersonalTask> tasks,
) async {
  final events = taskCalendarEvents(tasks);
  if (events.isEmpty) return showMessage(context, '所选事项没有可导出的日期');
  try {
    await services.actions.exportEvents(events, fileName: 'notifai-agenda.ics');
  } on Exception {
    if (context.mounted) showMessage(context, '日历导出失败，请检查日期和存储空间', error: true);
  }
}

enum TaskView {
  all('全部待办'),
  today('今天'),
  tomorrow('明天'),
  week('未来七天'),
  month('本月'),
  overdue('逾期'),
  later('稍后'),
  done('已完成'),
  hidden('已隐藏');

  const TaskView(this.label);
  final String label;
}

/// One membership pass per task feeds both counts and the visible list.
Set<TaskView> taskViews(PersonalTask task, DateTime now) {
  if (task.hidden) return {TaskView.hidden};
  if (task.done) return {TaskView.done};
  final views = {TaskView.all};
  if (task.cancelled) return views;
  if (task.snoozedUntil?.isAfter(now) == true) views.add(TaskView.later);
  if (taskOverdue(task, now)) views.add(TaskView.overdue);
  final clock = CampusDue.beijing(now);
  final today = dateOnly(clock);
  final tomorrow = dateOnly(clock.add(const Duration(days: 1)));
  final end = dateOnly(clock.add(const Duration(days: 6)));
  void include(String date) {
    if (date == today) views.add(TaskView.today);
    if (date == tomorrow) views.add(TaskView.tomorrow);
    if (date.compareTo(today) >= 0 && date.compareTo(end) <= 0) {
      views.add(TaskView.week);
    }
    if (date.startsWith(today.substring(0, 7))) views.add(TaskView.month);
  }

  if (task.personalDate case final due?) include(due.date);
  if (task.confirmed) include(task.latest!.date);
  if (taskReminderTime(task) case final alarmTime?) {
    include(beijingDay(alarmTime));
  }
  return views;
}

String _sortDate(PersonalTask task, DateTime now) {
  if (task.cancelled) return '~';
  if (task.snoozedUntil?.isAfter(now) == true) {
    return beijingMinute(task.snoozedUntil);
  }
  if (task.personalDate case final due?) {
    return '${due.date}T${due.time ?? '24:00'}';
  }
  if (task.confirmed) {
    final point = task.latest!;
    return '${point.date}T${point.time.isEmpty ? '24:00' : point.time}';
  }
  return task.remindAt == null ? '~' : beijingMinute(task.remindAt);
}

class PersonalTasksScreen extends StatefulWidget {
  const PersonalTasksScreen({super.key, required this.services});
  final AppServices services;
  @override
  State<PersonalTasksScreen> createState() => _PersonalTasksScreenState();
}

class _PersonalTasksScreenState extends State<PersonalTasksScreen> {
  late final _workspace = PersonalWorkspace(
    widget.services.store,
    widget.services.settings,
  );
  late Future<List<PersonalTask>> _tasks = _workspace.tasks();
  late final Timer _clock;
  TaskView _view = TaskView.all;
  String? _source, _type;
  bool _important = false, _filtering = false, _refreshing = false;

  @override
  void initState() {
    super.initState();
    _workspace.taskChanges.addListener(_reload);
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _workspace.taskChanges.removeListener(_reload);
    _clock.cancel();
    super.dispose();
  }

  void _reload() {
    if (!_workspace.active) return;
    setState(() {
      _tasks = _workspace.tasks();
    });
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    _reload();
    await _taskOperation(
      context,
      () => widget.services.reminders.checkTaskReminders(),
    );
    if (mounted) setState(() => _refreshing = false);
  }

  Future<void> _change(PersonalTask old, PersonalTask next) =>
      _taskOperation(context, () => _workspace.changeTask(next, original: old));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.services.settings,
    builder: (context, _) => Scaffold(
      appBar: adaptivePageBar(
        context,
        title: const Text('个人待办'),
        actions: [
          IconButton(
            onPressed: !_workspace.active || _refreshing ? null : _refresh,
            tooltip: '刷新待办',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: !_workspace.active
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _edit(
                context,
                widget.services,
                _workspace,
                PersonalTask(title: ''),
                create: true,
              ),
              icon: const Icon(Icons.add),
              label: const Text('新建待办'),
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: !_workspace.active
                ? const Text('账号已切换，请重新打开待办')
                : FutureBuilder(
                    future: _tasks,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return ErrorNotice(message: '读取待办失败', onRetry: _reload);
                      }
                      if (!snapshot.hasData) return const LoadingView();
                      return ListenableBuilder(
                        listenable: widget.services.reminders,
                        builder: (context, _) => _list(snapshot.requireData),
                      );
                    },
                  ),
          ),
        ),
      ),
    ),
  );

  Widget _list(List<PersonalTask> tasks) {
    final now = DateTime.now();
    final sources = tasks.map((t) => t.source).toSet();
    final counts = <TaskView, int>{};
    final visible = <PersonalTask>[];
    final sortKeys = <String, String>{};
    for (final task in tasks) {
      if ((_important && !task.important) ||
          (_source != null && task.source != _source) ||
          (_type != null && task.type != _type)) {
        continue;
      }
      final views = taskViews(task, now);
      for (final v in views) {
        counts[v] = (counts[v] ?? 0) + 1;
      }
      if (views.contains(_view)) {
        visible.add(task);
        sortKeys[task.id] = _sortDate(task, now);
      }
    }
    visible.sort((a, b) {
      if (_view == TaskView.done) {
        return b.completedAt!.compareTo(a.completedAt!);
      }
      if (a.important != b.important) return a.important ? -1 : 1;
      final date = sortKeys[a.id]!.compareTo(sortKeys[b.id]!);
      return date == 0 ? b.updatedAt.compareTo(a.updatedAt) : date;
    });
    final filtered = _important || _type != null || _source != null;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 104),
      itemCount: visible.length + 1,
      itemBuilder: (context, index) {
        if (index > 0) return _card(visible[index - 1], now);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_refreshing)
              const LinearProgressIndicator(semanticsLabel: '正在核对原文安排'),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () => setState(() => _filtering = !_filtering),
                  icon: const Icon(Icons.filter_list),
                  label: Text(
                    _filtering
                        ? '收起筛选'
                        : filtered
                        ? '已筛选'
                        : '筛选',
                  ),
                ),
                TextButton.icon(
                  onPressed: visible.isEmpty
                      ? null
                      : () => _export(context, widget.services, visible),
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('导出所选范围 ICS'),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final view in TaskView.values)
                  ChoiceChip(
                    label: Text('${view.label} ${counts[view] ?? 0}'),
                    selected: _view == view,
                    onSelected: (_) => setState(() => _view = view),
                  ),
              ],
            ),
            if (_filtering) ...[
              const SizedBox(height: 8),
              _select('来源', _source ?? '', [
                '',
                ...sources,
                if (_source != null && !sources.contains(_source)) _source!,
              ], (v) => setState(() => _source = v.isEmpty ? null : v)),
              const SizedBox(height: 8),
              _select('类型', _type ?? '', const [
                '',
                ...taskTypes,
              ], (v) => setState(() => _type = v.isEmpty ? null : v)),
              CheckboxListTile(
                title: const Text('只看重要'),
                value: _important,
                onChanged: (value) => setState(() => _important = value!),
              ),
            ],
            if (filtered)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() {
                    _source = _type = null;
                    _important = false;
                  }),
                  child: const Text('清空筛选'),
                ),
              ),
            const SizedBox(height: 8),
            if (visible.isEmpty)
              EmptyNotice(
                icon: Icons.task_alt,
                title: tasks.isEmpty ? '暂无个人待办' : '当前范围没有待办',
                message: tasks.isEmpty ? '点“新建待办”，也可从通知详情加入具体安排。' : null,
              ),
          ],
        );
      },
    );
  }

  Widget _card(PersonalTask task, DateTime now) {
    final reminder = taskReminderTime(task);
    final later = task.snoozedUntil?.isAfter(now) == true;
    final failed = widget.services.reminders.uncheckedTaskNotices.contains(
      task.noticeId,
    );
    final label = later
        ? '稍后处理至'
        : reminder != null &&
              task.notifiedAt?.isAtSameMomentAs(reminder) == true
        ? '已提醒'
        : task.remindAt != null
        ? '自定义提醒'
        : '自动提醒';
    void edit() => _edit(context, widget.services, _workspace, task);
    return Card.outlined(
      key: ValueKey(task.id),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(task.title),
              subtitle: Text('${task.source} · ${task.type}'),
              leading: Checkbox(
                value: task.done,
                semanticLabel: '${task.done ? '恢复' : '完成'} ${task.title}',
                onChanged: (_) => _change(task, task.toggle()),
              ),
              trailing: IconButton(
                tooltip: task.important ? '取消重要' : '标为重要',
                icon: Icon(task.important ? Icons.star : Icons.star_border),
                onPressed: () =>
                    _change(task, task.copyWith(important: !task.important)),
              ),
              onTap: edit,
            ),
            if (task.completedAt != null)
              Text('完成于 ${_localMinute(task.completedAt!)}'),
            if (taskOverdue(task, now)) _warning(context, '已逾期'),
            if (task.changed)
              _changeNotice(
                context,
                task,
                () => _change(task, task.acceptDates()),
              )
            else if (task.latest case final point?)
              Text('${point.label} · ${actionTime(point)}（北京时间）'),
            if (task.location.isNotEmpty) Text(task.location),
            if (task.personalConfirm) const Text('推断日期已个人确认，不自动提醒'),
            if (task.personalDate case final due?)
              Text('个人截止 ${due.label}（北京时间）'),
            if (failed && task.actionId != null)
              _warning(context, '未能核对原文，提醒暂停，请刷新重试')
            else if (reminder != null)
              Text('$label ${_localMinute(reminder)}（本地时间）'),
            if (lateReminder(task)) _warning(context, _lateMessage),
            if (task.notes.isNotEmpty)
              Text(task.notes, maxLines: 3, overflow: TextOverflow.ellipsis),
            if (task.materials.isNotEmpty)
              Text(
                '材料清单 ${task.materials.where((m) => m.checked).length}/${task.materials.length}',
              ),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: edit,
                  child: Text(task.changed ? '重新安排' : '编辑待办'),
                ),
                if (task.noticeId != null)
                  TextButton(
                    onPressed: () => openNoticeDetail(
                      context,
                      widget.services,
                      task.noticeId!,
                      sessionId: task.sessionId,
                      actionId: task.actionId,
                    ),
                    child: const Text('原通知'),
                  ),
                if (task.hidden)
                  TextButton(
                    onPressed: () =>
                        _change(task, task.copyWith(hidden: false)),
                    child: const Text('取消隐藏'),
                  )
                else if (task.active &&
                    (task.actionId == null || task.confirmed))
                  TextButton(
                    onPressed: () => _change(
                      task,
                      task.copyWith(
                        snoozedUntil: () => later
                            ? null
                            : DateTime.now().add(const Duration(hours: 1)),
                        notifiedAt: () => null,
                      ),
                    ),
                    child: Text(later ? '取消稍后' : '稍后 1 小时'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

const _lateMessage = '自定义时间不早于截止或开场时间，原值会保留。';
Widget _warning(BuildContext context, String message) => Semantics(
  liveRegion: true,
  child: Text(
    message,
    style: TextStyle(color: Theme.of(context).colorScheme.error),
  ),
);

Widget _select(
  String label,
  String value,
  List<String> options,
  ValueChanged<String> select,
) => DropdownButtonFormField<String>(
  key: ValueKey((label, value)),
  initialValue: value,
  isExpanded: true,
  decoration: InputDecoration(labelText: label),
  items: [
    for (final v in options)
      DropdownMenuItem(
        value: v,
        child: Text(
          v.isEmpty ? '全部$label' : v,
          overflow: TextOverflow.ellipsis,
        ),
      ),
  ],
  onChanged: (v) {
    if (v != null) select(v);
  },
);

Widget _changeNotice(
  BuildContext context,
  PersonalTask task,
  VoidCallback onAccept,
) {
  final point = task.latest;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _warning(
        context,
        task.cancelled ? '${task.changeReason} · 已停止提醒' : '安排有变，旧日期不再自动提醒',
      ),
      Text('原日期：${actionTime(task.deadlines.single)}'),
      if (!task.cancelled || task.proposed?.isNotEmpty == true)
        Text('新日期：${point == null ? '未注明' : actionTime(point)}'),
      if (point != null && point.evidence.isNotEmpty)
        Text('最新依据：${point.evidence}'),
      if (point != null && point.reason.isNotEmpty) Text(point.reason),
      if (!task.cancelled && point != null && point.date.isNotEmpty)
        TextButton(onPressed: onAccept, child: const Text('采用新日期')),
    ],
  );
}

class _TaskEditor extends StatefulWidget {
  const _TaskEditor({
    required this.services,
    required this.workspace,
    required this.task,
    required this.create,
  });
  final AppServices services;
  final PersonalWorkspace workspace;
  final PersonalTask task;
  final bool create;
  @override
  State<_TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends State<_TaskEditor> {
  late PersonalTask _draft = widget.task;
  final _form = GlobalKey<FormState>();
  final _material = TextEditingController();
  late String _title = _draft.title;
  late String _notes = _draft.notes;
  bool _busy = false;

  @override
  void dispose() {
    _material.dispose();
    super.dispose();
  }

  void _set(PersonalTask next) => setState(() => _draft = next);
  void _addMaterial() {
    final text = _material.text.trim();
    if (text.isEmpty) return;
    if (_draft.materials.length >= 100) {
      return showMessage(context, '每项待办最多添加 100 份材料');
    }
    _set(
      _draft.copyWith(
        materials: [..._draft.materials, (text: text, checked: false)],
      ),
    );
    _material.clear();
  }

  Future<void> _save({bool remove = false}) async {
    if (remove) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('删除此待办？'),
          content: Text(_draft.title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
    } else {
      if (!_form.currentState!.validate()) return;
      _addMaterial();
      if (_material.text.trim().isNotEmpty) return;
      final now = DateTime.now();
      final minute = DateTime(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
      );
      if ((_draft.remindAt != widget.task.remindAt &&
              _draft.remindAt?.isBefore(minute) == true) ||
          (_draft.snoozedUntil != widget.task.snoozedUntil &&
              _draft.snoozedUntil?.isBefore(minute) == true)) {
        return showMessage(context, '请选择当前或未来的提醒时间', error: true);
      }
    }
    final changed =
        _draft.remindAt != widget.task.remindAt ||
        _draft.snoozedUntil != widget.task.snoozedUntil ||
        _draft.autoRemind != widget.task.autoRemind;
    final next = _draft.copyWith(
      title: _title.trim(),
      notes: _notes,
      notifiedAt: changed ? () => null : null,
    );
    setState(() => _busy = true);
    await _taskOperation(context, () async {
      await widget.workspace.changeTask(
        next,
        original: widget.create ? null : widget.task,
        create: widget.create,
        remove: remove,
      );
      if (mounted) Navigator.pop(context, remove ? '已删除本机待办' : '待办已保存在本机');
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<DateTime?> _pickDate(DateTime initial) => showDatePicker(
    context: context,
    initialDate: initial,
    firstDate: DateTime(2000),
    lastDate: DateTime(2100, 12, 31),
  );

  Future<void> _personalDate() async {
    final old = _draft.personalDate;
    final date = await _pickDate(
      old == null ? CampusDue.beijing(DateTime.now()) : parseDateOnly(old.date),
    );
    if (mounted && date != null) {
      _set(
        _draft.copyWith(
          personalDate: () => CampusDue(dateOnly(date), old?.time),
        ),
      );
    }
  }

  Future<void> _personalTime(CampusDue old) async {
    final time = await showTimePicker(
      context: context,
      helpText: '选择到期时刻（北京时间）',
      initialTime: old.time == null
          ? const TimeOfDay(hour: 9, minute: 0)
          : TimeOfDay.fromDateTime(DateTime.parse('${old.date} ${old.time}')),
    );
    if (mounted && time != null) {
      _set(
        _draft.copyWith(
          personalDate: () => CampusDue(
            old.date,
            '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
          ),
        ),
      );
    }
  }

  Widget _alarm(
    String label,
    DateTime? value,
    ValueChanged<DateTime?> change,
  ) => ListTile(
    contentPadding: EdgeInsets.zero,
    enabled: !_draft.cancelled,
    title: Text(label),
    subtitle: Text(value == null ? '未设置' : _localMinute(value)),
    trailing: value == null
        ? const Icon(Icons.schedule)
        : IconButton(
            tooltip: '清除$label',
            onPressed: _draft.cancelled ? null : () => change(null),
            icon: const Icon(Icons.clear),
          ),
    onTap: () async {
      final current =
          value?.toLocal() ?? DateTime.now().add(const Duration(hours: 1));
      final day = await _pickDate(current);
      if (!mounted || day == null) return;
      final time = await showTimePicker(
        context: context,
        helpText: '$label（本地时间）',
        initialTime: TimeOfDay.fromDateTime(current),
      );
      if (mounted && time != null) {
        change(DateTime(day.year, day.month, day.day, time.hour, time.minute));
      }
    },
  );

  @override
  Widget build(BuildContext context) {
    final task = _draft;
    final point = task.latest;
    final heading = Theme.of(context).textTheme.titleMedium;
    return Scaffold(
      appBar: adaptivePageBar(
        context,
        title: Text(widget.create ? '添加个人待办' : '编辑待办'),
        actions: [
          TextButton(
            onPressed: _busy ? null : _save,
            child: const Text('保存待办'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_busy) const LinearProgressIndicator(),
                    if (task.changed)
                      _changeNotice(
                        context,
                        task,
                        () => _set(task.acceptDates()),
                      ),
                    TextFormField(
                      initialValue: _title,
                      decoration: const InputDecoration(labelText: '待办内容'),
                      minLines: 1,
                      maxLines: 3,
                      maxLength: 1000,
                      onChanged: (value) => _title = value,
                      validator: (value) =>
                          value == null || value.trim().isEmpty
                          ? '请填写待办内容'
                          : null,
                    ),
                    _select(
                      '事项类型',
                      task.type,
                      taskTypes,
                      (type) => _set(task.copyWith(type: type)),
                    ),
                    CheckboxListTile(
                      title: const Text('重要'),
                      value: task.important,
                      onChanged: (v) => _set(task.copyWith(important: v)),
                    ),
                    CheckboxListTile(
                      title: const Text('已完成'),
                      value: task.done,
                      onChanged: (_) => _set(task.toggle()),
                    ),
                    if (task.noticeId != null) ...[
                      Text('${task.source} · 通知安排', style: heading),
                      if (task.location.isNotEmpty) Text(task.location),
                      if (point != null) ...[
                        Text('${point.label} · ${actionTime(point)}（北京时间）'),
                        Text(
                          '${verificationLabels[point.verification]} · 原文版本 ${task.version}',
                        ),
                        if (!task.changed && point.evidence.isNotEmpty)
                          Text('原文依据：${point.evidence}'),
                        if (!task.changed && point.reason.isNotEmpty)
                          Text(point.reason),
                        if (point.capacityLimited) const Text('额满即止'),
                        if (point.verification == 'inferred' &&
                            point.date.isNotEmpty &&
                            !task.changed)
                          CheckboxListTile(
                            title: const Text('我已核对原文，确认以上日期（仅本机，不自动提醒）'),
                            value: task.personalConfirm,
                            onChanged: (v) =>
                                _set(task.copyWith(personalConfirm: v)),
                          ),
                      ],
                    ],
                    const Divider(),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('个人截止（北京时间）'),
                      subtitle: Text(task.personalDate?.label ?? '未设置'),
                      onTap: _personalDate,
                      trailing: task.personalDate == null
                          ? const Icon(Icons.calendar_today_outlined)
                          : IconButton(
                              tooltip: '清除日期',
                              onPressed: () =>
                                  _set(task.copyWith(personalDate: () => null)),
                              icon: const Icon(Icons.clear),
                            ),
                    ),
                    if (task.personalDate case final due?)
                      Wrap(
                        children: [
                          TextButton(
                            onPressed: () => _personalTime(due),
                            child: Text(due.time == null ? '添加时刻' : '修改时刻'),
                          ),
                          if (due.time != null)
                            TextButton(
                              onPressed: () => _set(
                                task.copyWith(
                                  personalDate: () => CampusDue(due.date),
                                ),
                              ),
                              child: const Text('仅保留日期'),
                            ),
                        ],
                      ),
                    if (!task.cancelled &&
                        point != null &&
                        scheduleActionable(point)) ...[
                      CheckboxListTile(
                        value: task.autoRemind,
                        title: const Text('跟随原文时间自动提醒'),
                        onChanged: (v) => _set(task.copyWith(autoRemind: v)),
                      ),
                      if (automaticReminder(task) case final alarmTime?)
                        Text(
                          '${point.kind == 'event' && point.time.isNotEmpty
                              ? '开场前 1 小时'
                              : point.time.isEmpty
                              ? '前一天北京时间 09:00'
                              : '提前 24 小时'}：${_localMinute(alarmTime)}（本地时间）。自定义提醒会替代自动提醒。',
                        ),
                    ] else if (task.actionId != null &&
                        !task.confirmed &&
                        !task.cancelled)
                      _warning(context, '日期未核实，相关提醒已暂停。'),
                    _alarm(
                      '自定义提醒',
                      task.remindAt,
                      (v) => _set(task.copyWith(remindAt: () => v)),
                    ),
                    _alarm(
                      '稍后处理至',
                      task.snoozedUntil,
                      (v) => _set(task.copyWith(snoozedUntil: () => v)),
                    ),
                    if (lateReminder(task)) _warning(context, _lateMessage),
                    const Text(
                      '提醒使用本地时间，稍后处理优先。应用在前台时检查，未开通知也会在页内提示。完成或隐藏后暂停。',
                    ),
                    const SizedBox(height: 16),
                    Text('材料清单', style: heading),
                    if (task.materials.isNotEmpty)
                      TextButton(
                        onPressed: () async {
                          try {
                            await widget.services.actions.copy(
                              task.materials
                                  .map(
                                    (m) =>
                                        '${m.checked ? '[x]' : '[ ]'} ${m.text}',
                                  )
                                  .join('\n'),
                            );
                            if (context.mounted) {
                              showMessage(context, '材料清单已复制');
                            }
                          } on Exception {
                            if (context.mounted) {
                              showMessage(context, '复制失败，请重试', error: true);
                            }
                          }
                        },
                        child: const Text('复制清单'),
                      ),
                    for (final (i, m) in task.materials.indexed)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(m.text),
                        leading: Checkbox(
                          value: m.checked,
                          semanticLabel: m.text,
                          onChanged: (v) => _set(
                            task.copyWith(
                              materials: [...task.materials]
                                ..[i] = (text: m.text, checked: v!),
                            ),
                          ),
                        ),
                        trailing: IconButton(
                          tooltip: '移除材料：${m.text}',
                          icon: const Icon(Icons.close),
                          onPressed: () => _set(
                            task.copyWith(
                              materials: [...task.materials]..removeAt(i),
                            ),
                          ),
                        ),
                      ),
                    TextFormField(
                      controller: _material,
                      maxLength: 2000,
                      onFieldSubmitted: (_) => _addMaterial(),
                      decoration: InputDecoration(
                        labelText: '添加材料',
                        suffixIcon: IconButton(
                          tooltip: '加入材料清单',
                          icon: const Icon(Icons.add),
                          onPressed: _addMaterial,
                        ),
                      ),
                    ),
                    TextFormField(
                      initialValue: _notes,
                      maxLines: 3,
                      maxLength: 10000,
                      decoration: const InputDecoration(labelText: '个人备注'),
                      onChanged: (v) => _notes = v,
                    ),
                    CheckboxListTile(
                      value: task.hidden,
                      title: const Text('隐藏此事项'),
                      onChanged: (v) => _set(task.copyWith(hidden: v)),
                    ),
                    if (!widget.create)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: () => _export(context, widget.services, [
                              task.copyWith(title: _title.trim()),
                            ]),
                            child: const Text('导出 ICS'),
                          ),
                          TextButton(
                            onPressed: _busy ? null : () => _save(remove: true),
                            child: const Text('删除待办'),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
