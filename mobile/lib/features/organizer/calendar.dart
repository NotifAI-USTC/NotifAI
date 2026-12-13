part of '../organizer.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({
    super.key,
    required this.services,
    this.clock = DateTime.now,
  });
  final AppServices services;
  final DateTime Function() clock;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _AgendaEvent {
  const _AgendaEvent(
    this.notice,
    this.date, {
    required this.deadline,
    required this.published,
  });
  final CalendarEntry notice;
  final String date;
  final bool deadline;
  final bool published;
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
  bool _deadlineOnly = false, _subscribedOnly = false;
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
    _syncClock(initial: true);
    _load();
  }

  void _settingsChanged() {
    if (_subscribedOnly) setState(() {});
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
    if (_followingToday) _anchor = DateTime.utc(now.year, now.month, now.day);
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
    if (widget.services.repository != oldWidget.services.repository) {
      _snapshot = null;
      _load();
    }
  }

  @override
  void dispose() {
    _sequence++;
    WidgetsBinding.instance.removeObserver(this);
    widget.services.settings.removeListener(_settingsChanged);
    _midnight?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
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
        _cacheError = '本地日历缓存不可用：$error';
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
      if (current()) setState(() => _error = '$error');
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  void _move(int delta) {
    setState(() {
      _followingToday = false;
      _anchor = _week
          ? DateTime.utc(_anchor.year, _anchor.month, _anchor.day + 7 * delta)
          : DateTime.utc(_anchor.year, _anchor.month + delta, 1);
    });
    _load();
  }

  List<_AgendaEvent> _events(_CalendarSnapshot snapshot) {
    final start = dateOnly(snapshot.start);
    final end = dateOnly(snapshot.end);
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
    for (final entry in snapshot.result.entries) {
      if (subscriptions != null &&
          !subscriptions.contains(entry.source) &&
          !sourceIds.contains(entry.sourceId)) {
        continue;
      }
      final publishDate = entry.publishDate;
      final deadline = entry.deadline;
      if (!_deadlineOnly && publishDate != null && visible(publishDate)) {
        events.add(
          _AgendaEvent(
            entry,
            publishDate,
            deadline: deadline == publishDate,
            published: true,
          ),
        );
      }
      if (deadline != null &&
          (_deadlineOnly || deadline != publishDate) &&
          visible(deadline)) {
        events.add(
          _AgendaEvent(entry, deadline, deadline: true, published: false),
        );
      }
    }
    events.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      if (a.deadline != b.deadline) return a.deadline ? -1 : 1;
      return a.notice.title.compareTo(b.notice.title);
    });
    return events;
  }

  Future<void> _export(List<_AgendaEvent> events) async {
    final snapshot = _snapshot;
    if (snapshot == null || snapshot.result.truncated || _exporting) return;
    setState(() => _exporting = true);
    try {
      final entries = {
        for (final event in events) event.notice.id: event.notice,
      };
      await widget.services.actions.exportCalendar(
        [
          for (final entry in entries.values)
            if (!_deadlineOnly)
              entry
            else
              CalendarEntry(
                id: entry.id,
                source: entry.source,
                title: entry.title,
                sourceId: entry.sourceId,
                publishDate: null,
                deadline: entry.deadline,
                revision: entry.revision,
                updatedAt: entry.updatedAt,
                contentType: entry.contentType,
              ),
        ],
        rangeStart: dateOnly(snapshot.start),
        rangeEnd: dateOnly(snapshot.end),
      );
    } catch (error) {
      if (mounted) showMessage(context, '$error', error: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _monthGrid(_CalendarSnapshot snapshot, List<_AgendaEvent> events) {
    final first = snapshot.start;
    final count = snapshot.end.day;
    final offset = first.weekday - 1;
    final cells = ((offset + count + 6) ~/ 7) * 7;
    final counts = <String, int>{};
    for (final event in events) {
      counts.update(event.date, (value) => value + 1, ifAbsent: () => 1);
    }
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                for (final day in weekdays)
                  Expanded(child: Center(child: Text(day))),
              ],
            ),
            const SizedBox(height: 8),
            GridView.builder(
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
                final date = dateOnly(DateTime(first.year, first.month, day));
                final number = counts[date] ?? 0;
                final today = date == _today;
                return Semantics(
                  label: '$date${today ? '，今天' : ''}，$number 项日程',
                  excludeSemantics: true,
                  child: Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: today
                          ? Theme.of(context).colorScheme.primaryContainer
                          : null,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$day',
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
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final events = snapshot == null ? <_AgendaEvent>[] : _events(snapshot);
    final oldRange =
        snapshot != null && (snapshot.start != _start || snapshot.end != _end);
    final published = <String, int>{}, deadlines = <String, int>{};
    for (final event in events) {
      if (event.published) {
        published[event.date] = (published[event.date] ?? 0) + 1;
      }
      if (event.deadline) {
        deadlines[event.date] = (deadlines[event.date] ?? 0) + 1;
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
                            setState(() => _week = selection.first);
                            _load();
                          },
                        ),
                        OutlinedButton.icon(
                          onPressed:
                              snapshot == null ||
                                  _loading ||
                                  _exporting ||
                                  snapshot.result.truncated ||
                                  events.isEmpty
                              ? null
                              : () => _export(events),
                          icon: const Icon(Icons.ios_share),
                          label: Text(_exporting ? '正在导出…' : '导出可见范围 ICS'),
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
                          _load();
                        },
                        child: const Text('回到今天'),
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilterChip(
                          label: const Text('仅截止'),
                          selected: _deadlineOnly,
                          onSelected: (value) =>
                              setState(() => _deadlineOnly = value),
                        ),
                        FilterChip(
                          label: const Text('仅订阅来源'),
                          selected: _subscribedOnly,
                          onSelected: (value) =>
                              setState(() => _subscribedOnly = value),
                        ),
                      ],
                    ),
                    if (_loading)
                      const LinearProgressIndicator(semanticsLabel: '正在加载日历'),
                    if (_error != null)
                      ErrorNotice(
                        message: '无法加载当前范围通知：$_error',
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
                          '以下仍显示上次成功内容：${_rangeText(snapshot.start, snapshot.end)}'
                          '（更新于 ${_localTimestamp(snapshot.updatedAt.toLocal())}）。'
                          '导出仅包含下方实际显示的日期范围。',
                        ),
                      ),
                    if (snapshot != null &&
                        (snapshot.cached || _error != null) &&
                        !oldRange)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '以下显示上次成功加载的内容 · ${_localTimestamp(snapshot.updatedAt.toLocal())}',
                        ),
                      ),
                    if (snapshot != null && snapshot.result.truncated)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '日历数据已截断，仅加载 ${snapshot.result.entries.length} 条（共 ${snapshot.result.total} 条）。'
                          '旧版服务或无效条目可能导致内容不完整，暂不能导出。',
                        ),
                      ),
                    if (snapshot != null) ...[
                      if (!_week &&
                          !oldRange &&
                          MediaQuery.textScalerOf(context).scale(14) <= 21)
                        _monthGrid(snapshot, events),
                      const SizedBox(height: 16),
                      Text(
                        '${events.length} 项日程 · ${_deadlineOnly ? '仅显示截止事项' : '发布与截止分开标识，同日合并'}',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 16),
                      if (events.isEmpty && !snapshot.result.truncated)
                        const EmptyNotice(
                          icon: Icons.event_available_outlined,
                          title: '这个范围没有日程',
                          message: '可以切换其他月份或周，查看发布与截止事项。',
                        ),
                    ] else if (!_loading && _error == null)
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
                                '${_deadlineOnly ? '' : ' · 发布 ${published[date] ?? 0}'} · 截止 ${deadlines[date] ?? 0}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                          ),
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
                                  : '发布'} · ${event.notice.source}',
                            ),
                            trailing: IconButton(
                              tooltip: '添加到系统日历',
                              icon: const Icon(Icons.event_available_outlined),
                              onPressed: () => perform(
                                context,
                                () => widget.services.actions.addCalendarEvent(
                                  event.notice,
                                  date: event.date,
                                ),
                              ),
                            ),
                            onTap: () => _openNotice(
                              context,
                              widget.services,
                              event.notice.id,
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
