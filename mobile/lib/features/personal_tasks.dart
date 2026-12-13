import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_analysis.dart';
import '../data/personal_workspace.dart';
import '../ui/common.dart';
import '../ui/deadline_picker.dart';
import '../ui/harmony_design.dart';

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
    if (!context.mounted || stage == null) return;
    occurrence = analysis.deadlines.singleWhere(
      (item) => item.occurrenceId == stage.occurrenceId,
    );
  }
  final single = analysis.deadlines.length == 1
      ? analysis.deadlines.single
      : null;
  final item = occurrence ?? single;
  final due =
      item?.due ??
      (notice.deadline == null || analysis.deadlines.isNotEmpty
          ? null
          : CampusDue(notice.deadline!));
  final action = item == null
      ? analysis.actions.firstOrNull
      : [item.label, if (item.audience.isNotEmpty) item.audience].join(' · ');
  final initial = action == null ? notice.title : '$action · ${notice.title}';
  final task = await showDialog<PersonalTask>(
    context: context,
    builder: (_) => _TaskDialog(
      noticeId: notice.id,
      occurrenceId: item?.occurrenceId,
      initial: initial,
      due: due,
    ),
  );
  if (!context.mounted || task == null) return;
  await perform(context, () async {
    await workspace.changeTask(task, create: true);
    if (context.mounted) showMessage(context, '已添加到“我的 → 个人待办”');
  });
}

class _TaskDialog extends StatefulWidget {
  const _TaskDialog({
    required this.noticeId,
    required this.occurrenceId,
    required this.initial,
    required this.due,
  });
  final String noticeId, initial;
  final String? occurrenceId;
  final CampusDue? due;
  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late String _title = widget.initial;
  late String? _date = widget.due?.date;
  late String? _time = widget.due?.time;

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100, 12, 31),
      initialDate: _date == null
          ? CampusDue.beijing(DateTime.now())
          : parseDateOnly(_date!),
    );
    if (mounted && date != null) setState(() => _date = dateOnly(date));
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      helpText: '选择到期时刻（北京时间）',
      initialTime: _time == null
          ? const TimeOfDay(hour: 9, minute: 0)
          : TimeOfDay.fromDateTime(DateTime.parse('$_date $_time')),
    );
    if (mounted && time != null) {
      setState(
        () => _time =
            '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('添加个人待办'),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFormField(
          initialValue: _title,
          decoration: const InputDecoration(labelText: '待办内容'),
          maxLines: 3,
          maxLength: 1000,
          onChanged: (value) => setState(() => _title = value),
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(onPressed: _pickDate, child: Text(_date ?? '设置到期日期')),
            if (_date != null) ...[
              TextButton(onPressed: _pickTime, child: Text(_time ?? '添加时刻')),
              if (_time != null)
                TextButton(
                  onPressed: () => setState(() => _time = null),
                  child: const Text('仅保留日期'),
                ),
              TextButton(
                onPressed: () => setState(() {
                  _date = null;
                  _time = null;
                }),
                child: const Text('清除日期'),
              ),
            ],
          ],
        ),
        const Text('请核对日期和时刻（北京时间）。待办只保存在本机，不会设置系统提醒。'),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _title.trim().isEmpty
            ? null
            : () => Navigator.pop(
                context,
                PersonalTask(
                  noticeId: widget.noticeId,
                  occurrenceId: widget.occurrenceId,
                  title: _title.trim(),
                  due: _date == null ? null : CampusDue(_date!, _time),
                ),
              ),
        child: const Text('保存待办'),
      ),
    ],
  );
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
  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  void _reload() => setState(() => _tasks = _workspace.tasks());
  Future<void> _change(PersonalTask task, {bool remove = false}) async {
    if (remove) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('删除此待办？'),
          content: Text(task.title),
          scrollable: true,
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
    }
    await perform(context, () async {
      await _workspace.changeTask(task, remove: remove);
      if (mounted) _reload();
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: adaptivePageBar(
      context,
      title: const Text('个人待办'),
      actions: [
        IconButton(
          onPressed: _reload,
          tooltip: '刷新待办',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: ListenableBuilder(
            listenable: widget.services.settings,
            builder: (context, _) {
              if (!_workspace.active) return const Text('账号已切换，请重新打开待办');
              return FutureBuilder(
                future: _tasks,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return ErrorNotice(message: '读取待办失败', onRetry: _reload);
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final tasks = snapshot.requireData;
                  if (tasks.isEmpty) {
                    return const EmptyNotice(
                      icon: Icons.task_alt,
                      title: '暂无个人待办',
                      message: '在通知详情选择“转为个人待办”，也可以单独添加某个截止事项。',
                    );
                  }
                  tasks.sort((a, b) {
                    if (a.done != b.done) return a.done ? 1 : -1;
                    final days = (a.due?.date ?? '~').compareTo(
                      b.due?.date ?? '~',
                    );
                    return days != 0
                        ? days
                        : (a.due?.time ?? '').compareTo(b.due?.time ?? '');
                  });
                  final now = DateTime.now();
                  return ListView.builder(
                    itemCount: tasks.length + 1,
                    padding: const EdgeInsets.all(16),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return const Text(
                          '按北京时间显示。仅注明日期的事项在次日标记为逾期。点击内容查看来源通知。',
                        );
                      }
                      final task = tasks[index - 1];
                      final status = task.status(now);
                      return Card.outlined(
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          leading: Checkbox(
                            value: task.done,
                            semanticLabel: '完成 ${task.title}',
                            onChanged: (_) => _change(task.toggle()),
                          ),
                          title: Text(
                            task.title,
                            style: TextStyle(
                              decoration: task.done
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                          subtitle: Text(
                            [
                              status,
                              if (task.due != null) task.due!.label,
                            ].join(' · '),
                            style: TextStyle(
                              color: status == '已逾期'
                                  ? Theme.of(context).colorScheme.error
                                  : null,
                            ),
                          ),
                          trailing: IconButton(
                            onPressed: () => _change(task, remove: true),
                            tooltip: '删除待办',
                            icon: const Icon(Icons.delete_outline),
                          ),
                          onTap: () async {
                            await openNoticeDetail(
                              context,
                              widget.services,
                              task.noticeId,
                            );
                            if (mounted && _workspace.active) _reload();
                          },
                        ),
                      );
                    },
                  );
                },
              );
            },
          ),
        ),
      ),
    ),
  );
}
