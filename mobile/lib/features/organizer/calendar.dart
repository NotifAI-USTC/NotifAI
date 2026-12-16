part of '../organizer.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({
    super.key,
    required this.services,
    this.clock = DateTime.now,
    this.scheduleApi,
  });
  final AppServices services;
  final ScheduleApi? scheduleApi;
  final DateTime Function() clock;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

sealed class _AgendaEvent {
  String get date;
  String get time;
  String get title;
  String get group => time.isNotEmpty
      ? '按时段'
      : this is _ActivityEvent
      ? '具体时段待定'
      : '仅注明日期';
}

class _NoticeEvent extends _AgendaEvent {
  _NoticeEvent(this.notice, this.event);
  final CalendarEntry notice;
  final CalendarEvent event;
  @override
  String get date => event.date;
  @override
  String get time => event.occurrence?.time ?? '';
  @override
  String get title => notice.title;
  bool get deadline => event.deadline;
  bool get published => event.published;
  DeadlineOccurrence? get stage => event.occurrence;
}

class _ActivityEvent extends _AgendaEvent {
  _ActivityEvent(this.session, this.opening);
  final ScheduleSession session;
  final ScheduleAction opening;
  bool conflict = false;
  bool get cancelled =>
      session.status == 'cancelled' || opening.status == 'cancelled';
  @override
  String get date => opening.date;
  @override
  String get time => opening.time;
  @override
  String get title => session.title;

  String get slot {
    if (time.isEmpty) return '具体时刻未注明';
    final end = opening.endDate;
    final until = opening.endTime.isEmpty
        ? ''
        : ' – ${end.isNotEmpty && end != date ? '$end ' : ''}${opening.endTime}';
    return '$time$until 北京时间';
  }

  static _ActivityEvent? fromSession(ScheduleSession session) {
    if (session.category.isEmpty ||
        (session.status != 'active' && session.status != 'cancelled')) {
      return null;
    }
    ScheduleAction? cancelled;
    for (final action in session.actions) {
      if (action.kind != 'event') continue;
      if (scheduleActionable(action)) return _ActivityEvent(session, action);
      if (action.status == 'cancelled' &&
          action.date.isNotEmpty &&
          (action.verification == 'explicit' ||
              action.verification == 'verified')) {
        cancelled ??= action;
      }
    }
    return cancelled == null ? null : _ActivityEvent(session, cancelled);
  }
}

// Sorted starts form half-open intervals. A start without an end is a point,
// not an assumed duration; keep the farthest end for nested intervals.
void _markConflicts(List<_AgendaEvent> events) {
  _ActivityEvent? previous;
  DateTime? latestEnd, lastStart;
  for (final event in events.whereType<_ActivityEvent>()) {
    if (event.cancelled || event.time.isEmpty) continue;
    final start = DateTime.parse('${event.date}T${event.time}:00+08:00');
    final action = event.opening;
    final day = action.endDate.isEmpty ? event.date : action.endDate;
    final end = action.endTime.isEmpty
        ? start
        : DateTime.parse('${day}T${action.endTime}:00+08:00');
    if (previous != null &&
        (start.isBefore(latestEnd!) || start == lastStart)) {
      previous.conflict = event.conflict = true;
    }
    if (latestEnd == null ||
        !end.isBefore(latestEnd) ||
        !start.isBefore(latestEnd)) {
      previous = event;
      latestEnd = end.isAfter(start) ? end : start;
    }
    lastStart = start;
  }
}

class _CalendarSnapshot {
  const _CalendarSnapshot(
    this.result,
    this.start,
    this.end, {
    required this.week,
    required this.updatedAt,
    this.cached = false,
  });
  final CalendarResult result;
  final DateTime start, end, updatedAt;
  final bool week, cached;
}

class _CalendarScreenState extends State<CalendarScreen>
    with WidgetsBindingObserver {
  // Store civil dates independently of the system time zone. Only the clock
  // and the next midnight alarm refer to a local instant.
  late DateTime _anchor;
  late String _today;
  late Duration _offset;
  Timer? _midnight;
  bool _followingToday = true;
  bool _showDeadlines = true, _showPublished = true, _showActivities = true;
  bool get _deadlineOnly =>
      _showDeadlines && !_showPublished && !_showActivities;
  bool _subscribedOnly = false;
  String? _selectedDay;
  late ScheduleApi _schedule;
  int _activitySequence = 0;
  bool _activitiesLoading = false;
  String? _activityError;
  ScheduleResult? _sessions;
  DateTime? _sessionsStart, _sessionsEnd;
  bool _week = false;
  bool _loading = false;
  bool _exporting = false;
  String? _error, _cacheError;
  int _sequence = 0;
  _CalendarSnapshot? _snapshot;

  DateTime get _start => _week
      ? DateTime.utc(
          _anchor.year,
          _anchor.month,
          _anchor.day - _anchor.weekday + 1,
        )
      : DateTime.utc(_anchor.year, _anchor.month);
  DateTime get _end => _week
      ? DateTime.utc(_start.year, _start.month, _start.day + 6)
      : DateTime.utc(_anchor.year, _anchor.month + 1, 0);

  String _isoWeek(DateTime date) {
    final utc = DateTime.utc(date.year, date.month, date.day);
    final thursday = utc.add(Duration(days: 4 - utc.weekday));
    final first = DateTime.utc(thursday.year, 1, 1);
    final number = ((thursday.difference(first).inDays + 1) / 7).ceil();
    return '${thursday.year}-W${number.toString().padLeft(2, '0')}';
  }

  String _rangeText(DateTime start, DateTime end) =>
      '${dateOnly(start)} — ${dateOnly(end)}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.services.settings.addListener(_settingsChanged);
    _schedule = widget.scheduleApi ?? ScheduleApi(widget.services.repository);
    _syncClock(initial: true);
    _load();
  }

  void _settingsChanged() {
    setState(() {});
  }

  void _syncClock({bool initial = false}) {
    final now = widget.clock();
    final changed =
        initial || _today != dateOnly(now) || _offset != now.timeZoneOffset;
    _today = dateOnly(now);
    _offset = now.timeZoneOffset;
    _midnight?.cancel();
    final nextMidnight = now.isUtc
        ? DateTime.utc(now.year, now.month, now.day + 1)
        : DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(nextMidnight.difference(now), _syncClock);
    if (!changed) return;
    if (_followingToday) {
      _anchor = DateTime.utc(now.year, now.month, now.day);
      if (_selectedDay != null) _selectedDay = _today;
    }
    if (!initial) unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _syncClock();
  }

  @override
  void didUpdateWidget(CalendarScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.services.settings != widget.services.settings) {
      oldWidget.services.settings.removeListener(_settingsChanged);
      widget.services.settings.addListener(_settingsChanged);
    }
    final repositoryChanged =
        widget.services.repository != oldWidget.services.repository;
    if (repositoryChanged || widget.scheduleApi != oldWidget.scheduleApi) {
      if (oldWidget.scheduleApi == null) _schedule.close();
      _schedule = widget.scheduleApi ?? ScheduleApi(widget.services.repository);
      _sessions = null;
      if (repositoryChanged) {
        _snapshot = null;
        _load();
      } else if (_showActivities) {
        _loadActivities();
      }
    }
  }

  @override
  void dispose() {
    _sequence++;
    if (widget.scheduleApi == null) _schedule.close();
    WidgetsBinding.instance.removeObserver(this);
    widget.services.settings.removeListener(_settingsChanged);
    _midnight?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final notices = _loadNotices();
    if (_showActivities) await _loadActivities();
    await notices;
  }

  void _toggleActivities(bool enabled) {
    setState(() {
      _showActivities = enabled;
      if (!enabled) {
        _activitySequence++;
        _activitiesLoading = false;
        _activityError = null;
      }
    });
    if (enabled) _loadActivities();
  }

  Future<void> _loadActivities() async {
    const cap = 500;
    final request = ++_activitySequence;
    final start = _start, end = _end;
    final from = dateOnly(start), to = dateOnly(end);
    bool current() => mounted && request == _activitySequence;
    setState(() {
      _activitiesLoading = true;
      _activityError = null;
      if (_sessionsStart != start || _sessionsEnd != end) _sessions = null;
    });
    try {
      final items = <ScheduleSession>[];
      final ids = <String>{};
      int? total;
      do {
        final limit = (cap - items.length).clamp(1, 100);
        final page = await _schedule.sessions(
          from: from,
          to: to,
          limit: limit,
          offset: items.length,
        );
        if (!current()) return;
        total ??= page.total;
        if (page.total != total ||
            page.items.length > limit ||
            items.length + page.items.length > total ||
            (items.length < total && page.items.isEmpty) ||
            page.items.any((item) => !ids.add(item.id))) {
          throw const DataValidationException('场次列表有变');
        }
        items.addAll(page.items);
      } while (items.length < total && items.length < cap);
      _sessions = ScheduleResult(items, total);
      _sessionsStart = start;
      _sessionsEnd = end;
    } catch (_) {
      if (!current()) return;
      _activityError = _sessions?.items.isNotEmpty == true
          ? '活动刷新失败，正在显示原有活动。'
          : '活动暂未加载，当前日历与导出不含活动。';
    } finally {
      if (current()) setState(() => _activitiesLoading = false);
    }
  }

  Future<void> _loadNotices() async {
    final request = ++_sequence;
    final start = _start;
    final end = _end;
    final week = _week;
    final repository = widget.services.repository;
    final month = week ? null : dateOnly(start).substring(0, 7);
    final isoWeek = week ? _isoWeek(start) : null;
    bool current() => mounted && request == _sequence;

    setState(() {
      _loading = true;
      _error = null;
      _cacheError = null;
    });
    try {
      try {
        final cached = await repository.cachedCalendar(
          month: month,
          week: isoWeek,
        );
        if (!current()) return;
        final shown = _snapshot;
        if (cached != null &&
            (shown == null ||
                shown.start != start ||
                shown.end != end ||
                cached.savedAt.isAfter(shown.updatedAt))) {
          setState(() {
            _snapshot = _CalendarSnapshot(
              cached.value,
              start,
              end,
              week: week,
              updatedAt: cached.savedAt,
              cached: true,
            );
          });
        }
      } catch (error) {
        if (!current()) return;
        _cacheError = '无法读取本机日历。';
      }
      final result = await repository.calendar(month: month, week: isoWeek);
      if (!current()) return;
      setState(() {
        _snapshot = _CalendarSnapshot(
          result,
          start,
          end,
          week: week,
          updatedAt: DateTime.now(),
        );
      });
    } catch (error) {
      if (current()) setState(() => _error = '这段时间的日程加载失败，请重试。');
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  void _move(int delta) {
    setState(() {
      _followingToday = false;
      _selectedDay = null;
      _anchor = _week
          ? DateTime.utc(_anchor.year, _anchor.month, _anchor.day + 7 * delta)
          : DateTime.utc(_anchor.year, _anchor.month + delta, 1);
    });
    _load();
  }

  List<_AgendaEvent> _events(
    CalendarResult? notices,
    ScheduleResult? sessions,
    String start,
    String end,
  ) {
    bool visible(String date) =>
        date.compareTo(start) >= 0 && date.compareTo(end) <= 0;
    final events = <_AgendaEvent>[];
    final p = widget.services.settings.value;
    final subscriptions = _subscribedOnly && p.subscriptionMode == 'custom'
        ? p.subscribedDepts.toSet()
        : null;
    final catalog = widget.services.repository.liveSourceIds;
    final sourceIds = {
      if (subscriptions != null)
        for (final source in subscriptions) ?catalog[source],
    };
    bool subscribed(String source, String? id) =>
        subscriptions == null ||
        subscriptions.contains(source) ||
        sourceIds.contains(id);
    if (notices != null && (_showPublished || _showDeadlines)) {
      for (final entry in notices.entries) {
        if (!subscribed(entry.source, entry.sourceId) ||
            p.blacklistKeywords.any(entry.title.contains)) {
          continue;
        }
        final shown = _showPublished
            ? _showDeadlines
                  ? entry
                  : CalendarEntry(
                      id: entry.id,
                      title: entry.title,
                      source: entry.source,
                      sourceId: entry.sourceId,
                      publishDate: entry.publishDate,
                      revision: entry.revision,
                      updatedAt: entry.updatedAt,
                      contentType: entry.contentType,
                    )
            : entry.deadlinesOnly();
        for (final event in shown.events()) {
          if (visible(event.date)) events.add(_NoticeEvent(shown, event));
        }
      }
    }
    if (sessions != null) {
      for (final session in sessions.items) {
        if (p.blacklistKeywords.any(session.title.contains) ||
            (!subscribed(session.source, session.sourceId) &&
                !session.sources.any(
                  (s) => subscribed(s.source, s.sourceId),
                ))) {
          continue;
        }
        final event = _ActivityEvent.fromSession(session);
        if (event != null && visible(event.date)) events.add(event);
      }
    }
    events.sort((a, b) {
      final date = a.date.compareTo(b.date);
      if (date != 0) return date;
      if (a.time.isEmpty != b.time.isEmpty) return a.time.isEmpty ? 1 : -1;
      final time = a.time.compareTo(b.time);
      if (time != 0) return time;
      if (a.time.isEmpty) {
        if ((a is _ActivityEvent) != (b is _ActivityEvent)) {
          return a is _ActivityEvent ? -1 : 1;
        }
        if (a is _NoticeEvent &&
            b is _NoticeEvent &&
            a.deadline != b.deadline) {
          return a.deadline ? -1 : 1;
        }
      }
      return a.title.compareTo(b.title);
    });
    _markConflicts(events);
    return events;
  }

  String _sessionLink(
    ScheduleSession session,
  ) => Uri.parse(widget.services.actions.webBaseUrl)
      .replace(
        fragment:
            '/detail/${Uri.encodeComponent(session.noticeId)}?session=${session.id}',
      )
      .toString();

  Future<void> _subscribe(ScheduleSession session) async {
    try {
      await widget.services.actions.copy(
        _schedule.sessionFeedUrl(session.id).toString(),
      );
      if (mounted) showMessage(context, '已复制本场订阅地址，请粘贴到日历的订阅功能中。');
    } catch (_) {
      if (mounted) showMessage(context, '复制订阅地址失败，请重试。', error: true);
    }
  }

  Future<void> _export(Future<void> Function() save) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      await save();
    } catch (_) {
      if (mounted) showMessage(context, '日历导出失败，请重试。', error: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportRange(
    List<_AgendaEvent> events,
    String start,
    String end,
  ) {
    final notices = <String, CalendarEntry>{};
    final sessions = <ScheduleOpening>[];
    for (final event in events) {
      switch (event) {
        case _NoticeEvent():
          notices[event.notice.id] = event.notice;
        case _ActivityEvent():
          sessions.add((session: event.session, opening: event.opening));
      }
    }
    return widget.services.actions.exportCalendar(
      notices.values.toList(),
      rangeStart: start,
      rangeEnd: end,
      sessions: sessions,
      sessionLink: _sessionLink,
    );
  }

  Widget _activityCard(_ActivityEvent event) {
    final session = event.session;
    final action = event.opening;
    final theme = Theme.of(context);
    final online = session.mode == '线上';
    final place = [
      if (session.mode.isNotEmpty) session.mode,
      if (!online &&
          (session.campus.isEmpty ||
              !session.location.contains(session.campus)))
        session.campus.isEmpty ? '校区未注明' : session.campus,
      if (online)
        session.location.isEmpty ? '平台待核对' : '平台：${session.location}'
      else
        session.location.isEmpty ? '地点待核对' : session.location,
    ].join(' · ');
    final registration = registrationState(
      session,
      beijingMinute(widget.clock()),
    );
    final limited = session.actions.any((item) => item.capacityLimited);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '活动 · ${event.slot}',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            if (event.cancelled || event.conflict)
              Text(
                event.cancelled ? '已取消' : '时间冲突 · 与其他活动时段重叠',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            const SizedBox(height: 4),
            Text(session.title, style: theme.textTheme.titleMedium),
            Text(session.source, style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            Text(place),
            if (session.organizer.isNotEmpty) Text('主办方：${session.organizer}'),
            if (session.speaker.isNotEmpty) Text('报告人：${session.speaker}'),
            if (!event.cancelled)
              Text(
                '报名：${registration.isEmpty ? '待核对' : registration}${limited ? ' · 名额有限' : ''}',
              ),
            if (action.previousDate.isNotEmpty)
              Text(
                '原定 ${action.previousDate} ${action.previousTime}，现为 ${action.date} ${event.slot}',
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (!event.cancelled)
                  FilledButton.tonal(
                    onPressed: _exporting
                        ? null
                        : () => _export(
                            () => widget.services.actions.exportSession((
                              session: session,
                              opening: action,
                            ), link: _sessionLink(session)),
                          ),
                    child: const Text('加入日历'),
                  ),
                TextButton(
                  onPressed: () => _subscribe(session),
                  child: const Text('订阅此场'),
                ),
                TextButton(
                  onPressed: () => openNoticeDetail(
                    context,
                    widget.services,
                    session.noticeId,
                    sessionId: session.id,
                    actionId: action.id,
                  ),
                  child: Text(
                    session.sources.length > 1
                        ? '查看依据（${session.sources.length} 个来源）'
                        : '查看依据',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  final _timelineKey = GlobalKey();

  void _selectDay(DateTime day) {
    setState(() {
      _selectedDay = dateOnly(day);
      _anchor = day;
      _followingToday = _selectedDay == _today;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final panel = _timelineKey.currentContext;
      if (panel != null) Scrollable.ensureVisible(panel);
    });
  }

  Widget _dateGrid(DateTime first, DateTime last, List<_AgendaEvent> events) {
    final count = _week ? 7 : last.day;
    final offset = first.weekday - 1;
    final cells = ((offset + count + 6) ~/ 7) * 7;
    final counts = <String, int>{};
    for (final event in events) {
      counts.update(event.date, (value) => value + 1, ifAbsent: () => 1);
    }
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    final grid = Column(
      children: [
        Row(
          children: [
            for (final day in weekdays)
              Expanded(child: Center(child: Text(day))),
          ],
        ),
        const SizedBox(height: 8),
        GridView.builder(
          primary: false,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            // Leave room for both scaled lines even when the day is busy.
            mainAxisExtent: 20 + MediaQuery.textScalerOf(context).scale(42),
          ),
          itemCount: cells,
          itemBuilder: (context, index) {
            final day = index - offset + 1;
            if (day < 1 || day > count) return const SizedBox.shrink();
            final dayDate = first.add(Duration(days: day - 1));
            final date = dateOnly(dayDate);
            final number = counts[date] ?? 0;
            final today = date == _today;
            final selected = _selectedDay == date;
            return Semantics(
              label: '$date${today ? '，今天' : ''}，$number 项日程',
              selected: selected,
              button: true,
              child: InkWell(
                onTap: () => _selectDay(dayDate),
                borderRadius: BorderRadius.circular(12),
                child: ExcludeSemantics(
                  child: Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: today
                          ? Theme.of(context).colorScheme.primaryContainer
                          : null,
                      border: selected
                          ? Border.all(
                              color: Theme.of(context).colorScheme.primary,
                              width: 2,
                            )
                          : null,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '${dayDate.day}',
                            maxLines: 1,
                            style: TextStyle(
                              fontWeight: today
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                        if (number > 0)
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '$number 项',
                              style: Theme.of(context).textTheme.labelSmall,
                              maxLines: 1,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: LayoutBuilder(
          builder: (_, constraints) {
            const minimum = 7 * 44.0;
            if (constraints.maxWidth >= minimum) return grid;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: minimum, child: grid),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sessions = _showActivities ? _sessions : null;
    final cached = _snapshot;
    final stale =
        cached != null && (cached.start != _start || cached.end != _end);
    // Never mix activities for the requested month with a previous month's notices.
    final snapshot = stale && sessions?.items.isNotEmpty == true
        ? null
        : cached;
    final oldRange = snapshot != null && stale;
    final start = dateOnly(snapshot?.start ?? _start);
    final end = dateOnly(snapshot?.end ?? _end);
    final visible = _events(snapshot?.result, sessions, start, end);
    final selected = oldRange ? null : _selectedDay;
    final events = selected == null
        ? visible
        : visible.where((e) => e.date == selected).toList();
    final activityTruncated =
        sessions != null && sessions.items.length < sessions.total;
    final noticeTruncated =
        (_showPublished || _showDeadlines) &&
        snapshot?.result.truncated == true;
    final busy = _loading || _activitiesLoading;
    final published = <String, int>{},
        deadlines = <String, int>{},
        activities = <String, int>{};
    for (final event in events) {
      if (event is _ActivityEvent) {
        activities[event.date] = (activities[event.date] ?? 0) + 1;
      } else if (event is _NoticeEvent) {
        if (event.published) {
          published[event.date] = (published[event.date] ?? 0) + 1;
        }
        if (event.deadline) {
          deadlines[event.date] = (deadlines[event.date] ?? 0) + 1;
        }
      }
    }
    return Scaffold(
      body: _PageBody(
        child: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverList.list(
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('月视图')),
                            ButtonSegment(value: true, label: Text('周议程')),
                          ],
                          selected: {_week},
                          onSelectionChanged: (selection) {
                            setState(() {
                              _week = selection.first;
                              _selectedDay = null;
                            });
                            _load();
                          },
                        ),
                        OutlinedButton.icon(
                          onPressed:
                              busy ||
                                  _exporting ||
                                  noticeTruncated ||
                                  activityTruncated ||
                                  visible.isEmpty
                              ? null
                              : () => _export(
                                  () => _exportRange(visible, start, end),
                                ),
                          icon: const Icon(Icons.ios_share),
                          label: Text(_exporting ? '正在导出…' : '导出日历（ICS）'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        IconButton(
                          tooltip: _week ? '上一周' : '上一月',
                          onPressed: () => _move(-1),
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              _week
                                  ? _rangeText(_start, _end)
                                  : '${_start.year}年${_start.month}月',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: _week ? '下一周' : '下一月',
                          onPressed: () => _move(1),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.center,
                      child: TextButton(
                        onPressed: () {
                          _followingToday = true;
                          _syncClock(initial: true);
                          _selectedDay = _today;
                          _load();
                        },
                        child: const Text('回到今天'),
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilterChip(
                          label: const Text('活动'),
                          selected: _showActivities,
                          onSelected: _toggleActivities,
                        ),
                        FilterChip(
                          label: const Text('截止'),
                          selected: _showDeadlines,
                          onSelected: (value) =>
                              setState(() => _showDeadlines = value),
                        ),
                        FilterChip(
                          label: const Text('发布'),
                          selected: _showPublished,
                          onSelected: (value) =>
                              setState(() => _showPublished = value),
                        ),
                        FilterChip(
                          label: const Text('仅截止'),
                          selected: _deadlineOnly,
                          onSelected: (value) {
                            _showDeadlines = true;
                            _showPublished = !value;
                            _toggleActivities(!value);
                          },
                        ),
                        FilterChip(
                          label: const Text('仅订阅来源'),
                          selected: _subscribedOnly,
                          onSelected: (value) =>
                              setState(() => _subscribedOnly = value),
                        ),
                      ],
                    ),
                    if (busy)
                      LinearProgressIndicator(
                        semanticsLabel: _loading ? '正在加载日历' : '正在加载活动',
                      ),
                    if (_activityError != null)
                      ErrorNotice(
                        message: _activityError!,
                        onRetry: _loadActivities,
                      ),
                    if (activityTruncated)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '已加载 ${sessions.items.length} 场活动，共 ${sessions.total} 场。活动不完整，暂不能导出。请切换到周议程或关闭活动图层。',
                        ),
                      ),
                    if (_error != null)
                      ErrorNotice(
                        message: '$_error',
                        onRetry: _loading ? null : _load,
                      ),
                    if (_error != null && _cacheError != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(_cacheError!),
                      ),
                    if (oldRange)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '显示上次加载的日程：${_rangeText(snapshot.start, snapshot.end)}'
                          '（更新于 ${_localTimestamp(snapshot.updatedAt.toLocal())}）。'
                          '导出范围以此为准。',
                        ),
                      ),
                    if (snapshot != null &&
                        (snapshot.cached || _error != null) &&
                        !oldRange)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '上次更新：${_localTimestamp(snapshot.updatedAt.toLocal())}',
                        ),
                      ),
                    if (noticeTruncated && snapshot != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '已加载 ${snapshot.result.entries.length} 条，共 ${snapshot.result.total} 条。'
                          '日程不完整，暂不能导出。',
                        ),
                      ),
                    if (snapshot != null || sessions != null) ...[
                      if (!oldRange) _dateGrid(_start, _end, visible),
                      const SizedBox(height: 16),
                      Wrap(
                        key: _timelineKey,
                        spacing: 12,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              selected != null
                                  ? '当日时间轴'
                                  : (snapshot?.week ?? _week)
                                  ? '本周时间轴'
                                  : '本月时间轴',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          if (selected != null)
                            TextButton(
                              onPressed: () =>
                                  setState(() => _selectedDay = null),
                              child: Text(_week ? '查看整周' : '查看整月'),
                            ),
                        ],
                      ),
                      Text(
                        '${selected == null ? '' : '$selected · '}${events.length} 项日程${_deadlineOnly ? ' · 仅显示截止事项' : ''}',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 16),
                      if (events.isEmpty &&
                          !busy &&
                          !noticeTruncated &&
                          !activityTruncated)
                        EmptyNotice(
                          icon: Icons.event_available_outlined,
                          title: '暂无日程',
                          message:
                              _showActivities ||
                                  _showDeadlines ||
                                  _showPublished
                              ? '试试其他日期。'
                              : '请先选择日历图层。',
                        ),
                    ] else if (!busy && _error == null)
                      const EmptyNotice(
                        icon: Icons.calendar_month_outlined,
                        title: '尚未加载日历',
                      ),
                  ],
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                sliver: SliverList.builder(
                  itemCount: events.length,
                  itemBuilder: (context, index) {
                    final event = events[index];
                    final date = event.date;
                    final first = index == 0 || events[index - 1].date != date;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (first)
                          Semantics(
                            header: true,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(
                                '$date · 周${const ['一', '二', '三', '四', '五', '六', '日'][parseDateOnly(date).weekday - 1]}'
                                '${_showActivities ? ' · 活动 ${activities[date] ?? 0}' : ''}'
                                '${_showPublished ? ' · 发布 ${published[date] ?? 0}' : ''}'
                                '${_showDeadlines ? ' · 截止 ${deadlines[date] ?? 0}' : ''}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                          ),
                        if (first || events[index - 1].group != event.group)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              event.group,
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                          ),
                        if (event is _ActivityEvent)
                          _activityCard(event)
                        else if (event is _NoticeEvent)
                          Card(
                            child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              leading: Icon(
                                event.deadline
                                    ? Icons.alarm_outlined
                                    : Icons.article_outlined,
                                color: event.deadline
                                    ? Theme.of(context).colorScheme.secondary
                                    : Theme.of(context).colorScheme.primary,
                              ),
                              title: Text(event.notice.title),
                              subtitle: Text(
                                '${event.deadline
                                    ? event.published
                                          ? '发布并截止'
                                          : '截止'
                                    : '发布'} · ${event.notice.source}'
                                '${event.stage == null ? '' : '\n${event.stage!.description}'}',
                              ),
                              trailing: IconButton(
                                tooltip: '添加到系统日历',
                                icon: const Icon(
                                  Icons.event_available_outlined,
                                ),
                                onPressed: () => perform(
                                  context,
                                  () =>
                                      widget.services.actions.addCalendarEvent(
                                        event.notice,
                                        date: event.date,
                                        occurrenceId: event.stage?.occurrenceId,
                                      ),
                                ),
                              ),
                              onTap: () => openNoticeDetail(
                                context,
                                widget.services,
                                event.notice.id,
                                sessionId: event.stage?.sessionId,
                                actionId: event.stage?.occurrenceId,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
