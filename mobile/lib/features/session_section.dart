import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/schedule_api.dart';
import '../ui/common.dart';
import '../ui/session_schedule.dart';

class SessionSection extends StatefulWidget {
  const SessionSection({
    super.key,
    required this.services,
    required this.noticeId,
    required this.role,
    this.notice,
    this.selectedSessionId,
    this.selectedActionId,
    this.taskActionIds = const {},
    required this.onAddTask,
    required this.onOpenTask,
    required this.onOpenNotice,
    this.onSessions,
    this.busy = false,
    this.api,
  });

  final AppServices services;
  final String noticeId, role;
  final Notice? notice;
  final String? selectedSessionId, selectedActionId;
  final Set<String> taskActionIds;
  final void Function(ScheduleAction action, {bool personalConfirm}) onAddTask;
  final ValueChanged<String> onOpenTask, onOpenNotice;

  /// Original sessions, including actions hidden from the detail cards, so
  /// sharing can cross-check revisions. An empty list clears stale data.
  final ValueChanged<List<ScheduleSession>>? onSessions;
  final bool busy;

  /// Injected client for tests; otherwise the repository's own client is used.
  final ScheduleApi? api;

  @override
  State<SessionSection> createState() => _SessionSectionState();
}

typedef _Row = ({ScheduleSession session, List<ScheduleAction> actions});

// Unclassified ranges such as database trials are not application windows.
bool _visible(ScheduleAction action) => switch (action.kind) {
  'other' || 'publication' => false,
  'window' => action.label.isNotEmpty && action.label != '办理时段',
  _ => true,
};

final _attendanceRule = RegExp(r'[^。！？\n]{0,80}旁听[^。！？\n]{0,120}');
final _irreversibleRule = RegExp(
  r'[^。！？\n]{0,50}(?:确认|提交|选定|选择)[^。！？\n]{0,18}(?:不能|无法|不可|不得|不再)[^。！？\n]{0,15}(?:变更|修改|更改|撤回|撤销)[^。！？\n]{0,40}',
);

class _SessionSectionState extends State<SessionSection>
    with WidgetsBindingObserver {
  late ScheduleApi _api;
  late Future<List<_Row>> _request;
  Timer? _minute;
  String? _attendance, _irreversible;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initRequest();
  }

  void _initRequest() {
    _api = widget.api ?? ScheduleApi(widget.services.repository);
    _request = _load();
  }

  @override
  void didUpdateWidget(SessionSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.noticeId != widget.noticeId ||
        oldWidget.services.repository != widget.services.repository) {
      _minute?.cancel();
      _minute = null;
      _api.close();
      _initRequest();
      // The parent may call setState. Do not notify it during its own build.
      final api = _api;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && api == _api) widget.onSessions?.call(const []);
      });
    }
    if (widget.notice != oldWidget.notice ||
        widget.noticeId != oldWidget.noticeId) {
      _attendance = _irreversible = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _minute?.cancel();
    _api.close();
    super.dispose();
  }

  Future<List<_Row>> _load() async {
    final api = _api;
    late final List<ScheduleSession> sessions;
    try {
      sessions = await api.forNotice(widget.noticeId);
    } on Exception {
      if (mounted && api == _api) widget.onSessions?.call(const []);
      rethrow;
    }
    if (!mounted || api != _api) return const [];
    widget.onSessions?.call(sessions);
    final rows = <_Row>[];
    for (final session in sessions) {
      final actions = session.actions.where(_visible).toList(growable: false);
      if (session.category.isNotEmpty ||
          actions.any((a) => a.kind != 'result')) {
        rows.add((session: session, actions: actions));
      }
    }
    if (rows.any(
      (row) => row.actions.any(
        (a) =>
            scheduleActionable(a) &&
            const {'registration', 'submission', 'window'}.contains(a.kind),
      ),
    )) {
      _scheduleTick();
    }
    return rows;
  }

  void _scheduleTick() {
    _minute?.cancel();
    final ms = DateTime.now().millisecondsSinceEpoch;
    _minute = Timer(Duration(milliseconds: 60000 - ms % 60000), () {
      setState(_scheduleTick);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_minute == null) return;
    if (state == AppLifecycleState.resumed) {
      setState(_scheduleTick);
    } else {
      _minute?.cancel();
    }
  }

  String get _content =>
      widget.notice?.id == widget.noticeId ? widget.notice!.cleanContent : '';

  String _origin(ScheduleSession session) {
    if (session.originUrl.isNotEmpty) return session.originUrl;
    return widget.notice?.id == session.noticeId
        ? widget.notice!.originUrl
        : '';
  }

  String _link(ScheduleSession session) =>
      '${widget.services.actions.webBaseUrl}#/detail/${Uri.encodeComponent(session.noticeId)}?session=${Uri.encodeComponent(session.id)}';

  Future<void> _copy(
    ScheduleSession session, {
    bool subscription = false,
  }) async {
    try {
      final url = subscription
          ? _api.sessionFeedUrl(session.id).toString()
          : _link(session);
      await widget.services.actions.copy(url);
      if (mounted) {
        showMessage(
          context,
          subscription ? '已复制本场订阅地址，请粘贴到日历的订阅功能中。' : '已复制本场链接',
        );
      }
    } on Exception {
      if (mounted) showMessage(context, '复制失败，请检查剪贴板权限。', error: true);
    }
  }

  Future<void> _download(ScheduleSession session, ScheduleAction event) async {
    try {
      await widget.services.actions.exportSession((
        session: session,
        opening: event,
      ), link: _link(session));
    } on Exception {
      if (mounted) showMessage(context, '未能导出本场日程，请核对时间或检查存储权限。', error: true);
    }
  }

  Future<void> _open(String url) async {
    try {
      await widget.services.actions.openUrl(url, trusted: true);
    } on Exception {
      if (mounted) showMessage(context, '无法打开链接，请查看通知原文。', error: true);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<_Row>>(
    future: _request,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        // The detail page already shows progress while it syncs; an empty
        // section must not add a second bar or shift the body on arrival.
        return const SizedBox.shrink();
      }
      if (snapshot.hasError) {
        return ErrorNotice(
          message: '暂时无法核对办理时间。',
          onRetry: () => setState(() {
            _request = _load();
          }),
        );
      }
      final rows = snapshot.requireData;
      if (rows.isEmpty) return const SizedBox.shrink();
      final sessionId = widget.selectedSessionId ?? '';
      final actionId = widget.selectedActionId ?? '';
      final requested = sessionId.isNotEmpty || actionId.isNotEmpty;
      final selected = requested
          ? rows.indexWhere(
              (row) =>
                  (sessionId.isEmpty || row.session.id == sessionId) &&
                  (actionId.isEmpty ||
                      row.actions.any((a) => a.id == actionId)),
            )
          : -1;
      final now = beijingMinute();
      // Number the original list before moving the linked session to the front.
      Widget card(int index) => _card(
        rows[index],
        rows.length > 1 ? index + 1 : 0,
        index == selected ? actionId : '',
        now,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (requested && selected < 0)
            Semantics(liveRegion: true, child: const Text('未找到该场次，以下为最新记录。')),
          if (selected >= 0) card(selected),
          for (var i = 0; i < rows.length; i++)
            if (i != selected) card(i),
        ],
      );
    },
  );

  Widget _card(_Row row, int ordinal, String selected, String now) {
    final (:session, :actions) = row;
    final active = session.status == 'active';
    final category = session.category.isNotEmpty;
    final groups = groupActions(
      session,
      widget.role,
      selected,
      actions: actions,
    );
    final bare = groups.length == 1 && groups.single.unknown;
    final leadGroup = groups
        .where((g) => !g.other || g.priority == 0)
        .firstOrNull;
    final lead = leadGroup == null
        ? null
        : leadGroup.priority == 0
        ? leadGroup.actions.first
        : leadGroup.actions
                  .where(
                    (a) =>
                        scheduleActionable(a) && deadlineState(a, now) != '已截止',
                  )
                  .firstOrNull ??
              leadGroup.actions.first;
    final event = actions
        .where((a) => a.kind == 'event' && scheduleActionable(a))
        .firstOrNull;
    final title = ordinal != 0 || category
        ? session.title
        : actions.any((a) => a.kind == 'event')
        ? '活动时间'
        : '办理时间';
    final registration = registrationState(session, now);
    final attendance = category && ordinal == 0
        ? (_attendance ??= _attendanceRule.firstMatch(_content)?[0] ?? '')
        : '';
    final irreversible = actions.any((a) => a.kind == 'window')
        ? (_irreversible ??=
              _irreversibleRule.firstMatch(_content)?[0]?.replaceAll('*', '') ??
              '')
        : '';
    final theme = Theme.of(context);
    final heading =
        '${active ? '' : '【${statusLabels[session.status]}】'}${ordinal == 0 ? '' : '场次 $ordinal · '}$title';
    return Card(
      key: ValueKey(session.id),
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              children: [
                Icon(
                  Icons.calendar_month_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(heading, style: theme.textTheme.titleMedium),
                  ),
                ),
              ],
            ),
            if (!active)
              Text(
                '此场次已失效，已停止提醒。',
                style: TextStyle(color: theme.colorScheme.error),
              )
            else if (leadGroup != null && lead != null && actions.length > 1)
              Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.all(12),
                child: Text(
                  _summary(leadGroup, lead),
                  style: theme.textTheme.titleSmall,
                ),
              ),
            if (category) Text(_location(session)),
            if (session.organizer.isNotEmpty) Text('主办方：${session.organizer}'),
            if (session.speaker.isNotEmpty) Text('报告人：${session.speaker}'),
            if (category)
              Text(
                '资格范围：${session.audience.isEmpty ? '未注明' : session.audience}',
              ),
            if (active && (registration.isNotEmpty || category))
              Text(
                '报名：${registration.isEmpty ? '待核对' : registration}${actions.any((a) => a.capacityLimited) ? ' · 名额有限' : ''}',
              ),
            if (attendance.isNotEmpty) Text('旁听规则（原文）：$attendance'),
            if (active && category && event == null)
              const Text('开场时间待核对。')
            else if (event != null && event != lead && actions.length > 1)
              Text('开场：${actionTime(event)}'),
            ..._sources(session, registration),
            for (final group in groups)
              if (bare)
                for (final action in group.actions)
                  _action(session, action, selected, now, irreversible)
              else
                ExpansionTile(
                  key: ValueKey((
                    group.audience,
                    group.other,
                    group.priority == 0,
                  )),
                  initiallyExpanded: !group.other || group.priority == 0,
                  tilePadding: EdgeInsets.zero,
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  title: Text(
                    '${group.other ? '其他角色 · ' : ''}${group.audience} · ${group.actions.length} 项',
                    style: theme.textTheme.titleSmall,
                  ),
                  children: [
                    for (final action in group.actions)
                      _action(session, action, selected, now, irreversible),
                  ],
                ),
            if (ordinal != 0 || category)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _copy(session),
                  icon: const Icon(Icons.link),
                  label: const Text('复制单场链接'),
                ),
              ),
            if (active && category && event != null)
              _subscription(session, event),
          ],
        ),
      ),
    );
  }

  Iterable<Widget> _sources(
    ScheduleSession session,
    String registration,
  ) sync* {
    final first = session.sources.firstOrNull?.originUrl ?? '';
    final official = first.isEmpty ? _origin(session) : first;
    final buttons = [
      if (official.isNotEmpty &&
          session.status == 'active' &&
          registration.isNotEmpty &&
          registration != '无需报名')
        FilledButton(
          onPressed: () => _open(official),
          child: Text(registration == '报名已截止' ? '查看主办方说明' : '查看报名方式'),
        ),
      if (official.isNotEmpty && const {'线上', '混合'}.contains(session.mode))
        TextButton(
          onPressed: () => _open(official),
          child: const Text('查看入会方式'),
        ),
      if (session.sources.isEmpty && session.noticeId != widget.noticeId)
        TextButton(
          onPressed: () => widget.onOpenNotice(session.noticeId),
          child: Text('${session.source}通知'),
        ),
      for (final source in session.sources)
        if (source.noticeId != widget.noticeId)
          TextButton(
            onPressed: () => widget.onOpenNotice(source.noticeId),
            child: Text('${source.source}通知'),
          ),
    ];
    if (buttons.isNotEmpty) {
      yield Wrap(spacing: 8, runSpacing: 8, children: buttons);
    }
  }

  Widget _action(
    ScheduleSession session,
    ScheduleAction action,
    String selected,
    String now,
    String irreversible,
  ) {
    final theme = Theme.of(context);
    final active = session.status == 'active';
    final actionable = active && scheduleActionable(action);
    final deadline = active ? deadlineState(action, now) : '';
    final current = action.id == selected;
    final status = statusLabels[action.status]!;
    final time = actionTime(action);
    final details = [
      verificationLabels[action.verification]!,
      if (deadline.isNotEmpty)
        deadline
      else if (action.date.isNotEmpty && action.time.isEmpty)
        '具体时刻未注明',
      if (action.capacityLimited) '名额有限',
    ];
    return Semantics(
      key: ValueKey(action.id),
      selected: current,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.only(left: 12),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              width: 3,
              color: current
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              '${status.isEmpty ? '' : '【$status】'}${action.label} · $time',
              style: theme.textTheme.titleSmall,
            ),
            Text(
              details.join(' · '),
              style: TextStyle(
                color: actionable
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.error,
              ),
            ),
            if (action.previousDate.isNotEmpty)
              Text(
                '时间有变：原 ${'${action.previousDate} ${action.previousTime}'.trimRight()} → 现 $time（${session.source}）。请核对自定提醒。',
                style: theme.textTheme.titleSmall,
              ),
            if (action.kind == 'window' && irreversible.isNotEmpty)
              Text('原文提醒：$irreversible', style: theme.textTheme.titleSmall),
            if (!actionable) const Text('不用于自动提醒。'),
            if (widget.taskActionIds.contains(action.id))
              FilledButton.tonal(
                onPressed: () => widget.onOpenTask(action.id),
                child: const Text('查看已有待办'),
              )
            else if (actionable)
              FilledButton.tonal(
                onPressed: widget.busy
                    ? null
                    : () => widget.onAddTask(action, personalConfirm: false),
                child: Text(switch (action.kind) {
                  'event' => '加入活动日历',
                  'registration' => '加入报名待办',
                  'window' => '加入办理时段',
                  _ => '加入待办',
                }),
              )
            else if (active &&
                action.status == 'active' &&
                action.verification == 'inferred' &&
                action.date.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('个人确认日期'),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('确认后仅用于个人待办。'),
                  FilledButton.tonal(
                    onPressed: widget.busy
                        ? null
                        : () => widget.onAddTask(action, personalConfirm: true),
                    child: const Text('已核对，加入个人待办'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _subscription(
    ScheduleSession session,
    ScheduleAction event,
  ) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    title: const Text('订阅本场活动'),
    children: [
      Text(
        '公开日程：${session.title} · ${actionTime(event)} · ${session.location.isEmpty ? '地点待核对' : session.location}。含来源，不含个人标记或备注。',
      ),
      const Text('订阅由日历客户端定期刷新。'),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonal(
            onPressed: () => _copy(session, subscription: true),
            child: const Text('复制订阅地址'),
          ),
          TextButton(
            onPressed: () => _download(session, event),
            child: const Text('一次性下载 ICS'),
          ),
        ],
      ),
    ],
  );
}

String _summary(ActionGroup group, ScheduleAction action) {
  final label = action.status != 'active'
      ? statusLabels[action.status]
      : scheduleActionable(action)
      ? null
      : verificationLabels[action.verification];
  return '${group.unknown ? '' : '${group.audience} · '}${action.label} · ${actionTime(action)}${label == null ? '' : '（$label）'}';
}

String _location(ScheduleSession session) {
  final online = session.mode == '线上';
  return [
    session.category,
    if (session.mode.isNotEmpty) session.mode,
    if (!online &&
        (session.campus.isEmpty || !session.location.contains(session.campus)))
      session.campus.isEmpty ? '校区未注明' : session.campus,
    if (session.location.isNotEmpty)
      session.location
    else
      online ? '平台待核对' : '地点待核对',
  ].join(' · ');
}
