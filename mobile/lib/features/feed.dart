import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_repository.dart';
import '../data/personal_workspace.dart';
import '../features/personal_tasks.dart';
import '../state/notice_feed.dart';
import '../ui/common.dart';
import '../ui/deadline_notice_bar.dart';
import '../ui/harmony_design.dart';
import '../ui/home_notice_card.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({
    super.key,
    required this.services,
    this.todayOccurrenceIds = const {},
    this.openTask,
  });
  final Set<String> todayOccurrenceIds;
  final AppServices services;

  /// Opens one personal item. Defaults to the personal task list.
  final Future<void> Function(BuildContext, PersonalTask)? openTask;
  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  late final NoticeFeed feed;

  /// One listener for every profile generation: the notifier belongs to the
  /// store, while each read must bind to the profile that is active now.
  late final Listenable _taskChanges = PersonalWorkspace(
    widget.services.store,
    widget.services.settings,
  ).taskChanges;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce, _clockTimer;
  static const _ddlPageSize = 10;
  List<DeadlineEntry> _deadlines = [];
  bool _ddlFailed = false, _ddlMore = false, _ddlIncomplete = false;
  int _ddlPage = 0;
  Future<void>? _ddlRequest;
  int _ddlGeneration = 0;
  String _sourceKey = '';
  List<PersonalTask> _tasks = const [];
  String? _taskError;
  int _taskGeneration = 0;
  int? _taskProfile;

  @override
  void initState() {
    super.initState();
    feed = NoticeFeed(
      widget.services.repository,
      widget.services.settings,
      recommendations: widget.services.recommendations,
    );
    _scroll.addListener(_loadNearEnd);
    widget.services.settings.addListener(_settingsChanged);
    _taskChanges.addListener(_reloadTasks);
    _taskProfile = widget.services.settings.profileVersion;
    unawaited(feed.refresh(useCache: true));
    unawaited(_loadOverview());
    unawaited(_loadSourceCatalog());
    unawaited(_loadTasks());
    _scheduleClock();
  }

  Future<void> _loadTasks() {
    final workspace = PersonalWorkspace(
      widget.services.store,
      widget.services.settings,
    );
    if (!workspace.active) return Future<void>.value();
    final sequence = ++_taskGeneration;
    return workspace.tasks().then(
      (tasks) {
        if (!mounted || sequence != _taskGeneration || !workspace.active) {
          return;
        }
        setState(() {
          _tasks = tasks;
          _taskError = null;
        });
      },
      onError: (Object _) {
        if (!mounted || sequence != _taskGeneration) return;
        setState(() => _taskError = '读取个人待办失败');
      },
    );
  }

  void _reloadTasks() {
    if (!mounted) return;
    unawaited(_loadTasks());
  }

  void _openTask(PersonalTask task) {
    final open = widget.openTask;
    if (open != null) {
      unawaited(open(context, task));
      return;
    }
    _openTasks();
  }

  void _openTasks() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonalTasksScreen(services: widget.services),
      ),
    );
  }

  void _scheduleClock() {
    final now = DateTime.now();
    final day = DeadlineWindow(now).today;
    _clockTimer = Timer(
      Duration(milliseconds: 60000 - now.millisecondsSinceEpoch % 60000),
      () {
        if (DeadlineWindow(DateTime.now()).today != day) {
          unawaited(_loadOverview());
        } else if (feed.isBrowsingDefault && _deadlines.isNotEmpty) {
          setState(() {});
        }
        unawaited(feed.updateDeadlineClock());
        _scheduleClock();
      },
    );
  }

  void _loadNearEnd() {
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 500 &&
        feed.error == null &&
        !feed.scanPaused) {
      unawaited(feed.loadMore());
    }
  }

  void _settingsChanged() {
    if (_overviewKey(feed.subscribedSources) != _sourceKey) {
      unawaited(_loadOverview());
      if (widget.services.repository.liveSourceNames == null) {
        unawaited(_loadSourceCatalog());
      }
    }
    if (_taskProfile != widget.services.settings.profileVersion) {
      _taskProfile = widget.services.settings.profileVersion;
      unawaited(_loadTasks());
    }
  }

  Future<void> _loadSourceCatalog() async {
    if (feed.subscribedSources == null) return;
    try {
      await widget.services.repository.sources();
    } on ApiException {
      // A failed refresh is not evidence that any saved source disappeared.
      return;
    }
    if (!mounted || !feed.applyLiveSourceCatalog()) return;
    await Future.wait([feed.refresh(useCache: true), _loadOverview()]);
  }

  String _overviewKey(List<String>? sources) => jsonEncode([
    sources,
    if (sources != null)
      for (final name in sources)
        widget.services.repository.liveSourceIds[name],
  ]);

  Future<void> _loadOverview({bool more = false}) {
    final sources = feed.subscribedSources;
    final key = _overviewKey(sources);
    final pending = _ddlRequest;
    if (key == _sourceKey && pending != null) return pending;
    if (key != _sourceKey) {
      _sourceKey = key;
      _deadlines = [];
      _ddlPage = 0;
      _ddlMore = _ddlIncomplete = false;
    }
    final sequence = ++_ddlGeneration;
    final page = more ? _ddlPage + 1 : 1;
    final request = _fetchOverview(sources, sequence, page).whenComplete(() {
      if (mounted && sequence == _ddlGeneration) {
        setState(() => _ddlRequest = null);
      }
    });
    setState(() {
      _ddlFailed = false;
      _ddlRequest = request;
    });
    return request;
  }

  Future<void> _fetchOverview(
    List<String>? sources,
    int sequence,
    int page,
  ) async {
    if (sources?.isEmpty == true) return;
    final repository = widget.services.repository;
    final ids = [
      if (sources != null)
        for (final name in sources) ?repository.liveSourceIds[name],
    ];
    final useIds = ids.isNotEmpty && ids.length == sources?.length;
    try {
      final result = await repository.deadlines(
        days: 7,
        sources: useIds ? const [] : sources ?? const [],
        sourceIds: useIds ? ids : const [],
        page: page,
        pageSize: _ddlPageSize,
      );
      if (!mounted || sequence != _ddlGeneration) return;
      _deadlines = page == 1 ? result.items : [..._deadlines, ...result.items];
      _ddlPage = page;
      _ddlMore = page * _ddlPageSize < result.total;
      _ddlIncomplete = result.incomplete || (page > 1 && _ddlIncomplete);
    } on Exception {
      if (mounted && sequence == _ddlGeneration) _ddlFailed = true;
    }
  }

  Future<void> _refresh() => Future.wait([
    feed.refresh(useCache: true),
    _loadOverview(),
    _loadSourceCatalog(),
  ]);
  @override
  void dispose() {
    _ddlGeneration++;
    _taskGeneration++;
    _debounce?.cancel();
    _clockTimer?.cancel();
    widget.services.settings.removeListener(_settingsChanged);
    _taskChanges.removeListener(_reloadTasks);
    feed.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _filter() async {
    FocusScope.of(context).unfocus();
    final result = await Navigator.push<FeedFilters>(
      context,
      MaterialPageRoute(
        builder: (_) => _FilterScreen(
          services: widget.services,
          filters:
              feed.filters ??
              FeedFilters(
                allSources:
                    feed.scope != FeedScope.following ||
                    feed.subscribedSources != null ||
                    widget.services.settings.visibleCategoryMode == 'custom',
              ),
          keyword: _search.text,
          readFilter: feed.readFilter,
        ),
      ),
    );
    if (!mounted || result == null) return;
    _debounce?.cancel();
    _search.text = result.keyword;
    feed.applyLiveSourceCatalog();
    await feed.apply(result);
    _scrollToTop();
  }

  void _switch(FeedScope scope, {bool clear = false}) {
    _debounce?.cancel();
    _search.clear();
    FocusScope.of(context).unfocus();
    unawaited(feed.switchScope(scope, clearHidden: clear));
    _scrollToTop();
  }

  Widget _scopes() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: SegmentedButton<FeedScope>(
      expandedInsets: EdgeInsets.zero,
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: FeedScope.following, label: Text('关注')),
        ButtonSegment(value: FeedScope.all, label: Text('全部')),
        ButtonSegment(value: FeedScope.discover, label: Text('发现')),
      ],
      selected: {feed.scope},
      onSelectionChanged: (values) => _switch(values.single),
    ),
  );

  Widget _quickFilters() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    child: Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final filter in FeedQuickFilter.values)
          FilterChip(
            label: Text(switch (filter) {
              FeedQuickFilter.unread => '未读',
              FeedQuickFilter.sourceStars => '星标来源',
              FeedQuickFilter.updated => '已更新',
              FeedQuickFilter.upcoming => '7 天内截止',
            }),
            selected: feed.selected(filter),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
            onSelected:
                filter == FeedQuickFilter.upcoming &&
                    feed.filters?.hasDeadline == false
                ? null
                : (_) {
                    unawaited(feed.toggleQuickFilter(filter));
                    _scrollToTop();
                  },
          ),
        if (feed.hasQuickFilters ||
            feed.filters != null ||
            feed.keyword.isNotEmpty)
          TextButton.icon(
            onPressed: () => _switch(feed.scope),
            icon: const Icon(Icons.close),
            label: const Text('清除筛选'),
          ),
      ],
    ),
  );

  Widget _filterSummary() {
    final p = widget.services.settings.value;
    final f = feed.filters;
    final query = feed.query;
    final reasons = [
      if (feed.discovering)
        widget.services.recommendations?.enabled == true
            ? widget.services.recommendations!.strict
                  ? '仅推荐订阅范围内的通知'
                  : '根据兴趣推荐，可包含未关注的来源'
            : '登录后，在“我的”开启个性化通知推荐。',
      if (feed.ignoringHidden) '已暂停筛选和关键词屏蔽，切换栏目后恢复',
      if (query.source != null)
        query.source!
      else if (query.sources.isNotEmpty)
        '关注 ${query.sources.length} 个来源'
      else if (f?.allSources == true || feed.scope == FeedScope.all)
        '全部来源',
      if (query.categories.isNotEmpty)
        '${query.categories.map((key) => categoryNames[key]).join('、')}${query.includeUnanalyzed ? '（含未分类）' : ''}',
      if (query.contentType != null) contentTypeNames[query.contentType]!,
      if (query.dateFrom != null) '${query.dateFrom} 至 ${query.dateTo}',
      if (f?.hasDeadline != null) f!.hasDeadline! ? '有截止日期' : '无截止日期',
      if (feed.readFilter == true) '已读',
      if (f?.isStarred != null) f!.isStarred! ? '已收藏' : '未收藏',
      if (f != null && f.tags.isNotEmpty) '任一标签：${f.tags.join('、')}',
      if (query.synonyms) '含同义词',
      if (query.sort != 'latest') noticeSortNames[query.sort]!,
      if (feed.isBrowsingDefault && p.readIds.isNotEmpty) '刷新后隐藏已读',
      if (!feed.ignoringHidden && p.blacklistKeywords.isNotEmpty)
        '已屏蔽 ${p.blacklistKeywords.length} 个关键词',
    ];
    if (reasons.isEmpty && feed.keyword.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: Text(
              reasons.isEmpty ? '按关键词搜索' : reasons.join(' · '),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          if (!feed.discovering &&
              (feed.ignoringHidden || p.blacklistKeywords.isNotEmpty))
            TextButton(
              onPressed: () => feed.ignoringHidden
                  ? _switch(FeedScope.following)
                  : _switch(FeedScope.all, clear: true),
              child: Text(feed.ignoringHidden ? '恢复关注' : '暂停屏蔽'),
            ),
        ],
      ),
    );
  }

  Widget _result(Notice notice, bool recommended) {
    final card = HomeNoticeCard(
      notice: notice,
      services: widget.services,
      recommended: recommended,
    );
    final field = matchFieldNames[notice.matchField];
    final snippet = notice.matchSnippet;
    return KeyedSubtree(
      key: ValueKey(notice.id),
      child: feed.keyword.trim().isEmpty || (field == null && snippet == null)
          ? card
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Text(
                    snippet == null
                        ? '匹配${field ?? '关键词'}'
                        : '${field ?? '匹配内容'}：$snippet',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
                card,
              ],
            ),
    );
  }

  void _scrollToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _searchFor(String text) {
    _debounce?.cancel();
    unawaited(feed.search(text));
    _scrollToTop();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: ListenableBuilder(
            listenable: feed,
            builder: (context, _) {
              final visible = feed.visible;
              final p = widget.services.settings.value;
              final recommendation = widget.services.recommendations;
              final recommendedIds =
                  feed.useRecommendations &&
                      recommendation?.enabled == true &&
                      recommendation!.items.isNotEmpty
                  ? {
                      for (final item in recommendation.items)
                        if (!p.pinnedIds.contains(item.id)) item.id,
                    }
                  : const <String>{};
              final feedbackIndices = recommendation?.enabled == true
                  ? {for (var i = 0; i < visible.length; i++) visible[i].id: i}
                  : null;
              final activeSources = feed.subscribedSources?.toSet();
              final sourceIds = {
                if (activeSources != null)
                  for (final name in activeSources)
                    ?widget.services.repository.liveSourceIds[name],
              };
              final deadlines = _deadlines
                  .where(
                    (entry) =>
                        (activeSources == null ||
                            activeSources.contains(entry.source) ||
                            sourceIds.contains(entry.sourceId)) &&
                        !p.blacklistKeywords.any(
                          (word) =>
                              '${entry.title} ${entry.source} ${entry.aiSummary}'
                                  .toLowerCase()
                                  .contains(word.toLowerCase()),
                        ),
                  )
                  .toList();
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: ValueListenableBuilder(
                            valueListenable: _search,
                            builder: (context, value, _) => TextField(
                              controller: _search,
                              maxLength: 200,
                              textInputAction: TextInputAction.search,
                              decoration: InputDecoration(
                                labelText: '搜索通知',
                                counterText: '',
                                filled: true,
                                border: const OutlineInputBorder(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(24),
                                  ),
                                  borderSide: BorderSide.none,
                                ),
                                prefixIcon: const Icon(Icons.search),
                                suffixIcon: value.text.isNotEmpty
                                    ? IconButton(
                                        tooltip: '清空搜索',
                                        icon: const Icon(Icons.close),
                                        onPressed: () {
                                          _search.clear();
                                          _searchFor('');
                                        },
                                      )
                                    : null,
                              ),
                              onChanged: (text) {
                                _debounce?.cancel();
                                _debounce = Timer(
                                  const Duration(milliseconds: 350),
                                  () => _searchFor(text),
                                );
                              },
                              onSubmitted: _searchFor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          tooltip: '高级搜索',
                          isSelected: feed.filters != null,
                          onPressed: _filter,
                          icon: const Icon(Icons.tune),
                        ),
                      ],
                    ),
                  ),
                  if (feed.filters != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: InputChip(
                          label: const Text('高级筛选已启用'),
                          onPressed: _filter,
                          onDeleted: () {
                            _debounce?.cancel();
                            unawaited(
                              feed.apply(FeedFilters(keyword: _search.text)),
                            );
                            _scrollToTop();
                          },
                          deleteButtonTooltipMessage: '清除高级筛选',
                        ),
                      ),
                    ),
                  if (feed.loading && visible.isNotEmpty)
                    const LinearProgressIndicator(semanticsLabel: '正在更新通知'),
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: _refresh,
                      child: CustomScrollView(
                        controller: _scroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverToBoxAdapter(child: _scopes()),
                          SliverToBoxAdapter(child: _quickFilters()),
                          SliverToBoxAdapter(child: _filterSummary()),
                          if (feed.isBrowsingDefault)
                            SliverToBoxAdapter(
                              child: HomeTodayCard(
                                services: widget.services,
                                tasks: _tasks,
                                error: _taskError,
                                onRetry: _loadTasks,
                                onOpenTask: _openTask,
                                onOpenTasks: _openTasks,
                              ),
                            ),
                          if (feed.isBrowsingDefault)
                            SliverToBoxAdapter(
                              child: DeadlineNoticeBar(
                                notices: deadlines,
                                todayOccurrenceIds: {
                                  ...widget.todayOccurrenceIds,
                                  ...todayTaskOccurrenceIds(
                                    _tasks,
                                    DateTime.now(),
                                  ),
                                },
                                starredSources:
                                    widget.services.settings.starredSources,
                                services: widget.services,
                                onOpenTask: _openTask,
                                incomplete: _ddlIncomplete,
                                loading: _ddlRequest != null,
                                onLoadMore: _ddlMore
                                    ? () => _loadOverview(more: true)
                                    : null,
                                onRefresh: _loadOverview,
                                onOpen: (id) => openNoticeDetail(
                                  context,
                                  widget.services,
                                  id,
                                ),
                              ),
                            ),
                          if (feed.isBrowsingDefault &&
                              _ddlFailed &&
                              feed.error == null)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Semantics(
                                  liveRegion: true,
                                  child: ListTile(
                                    title: Text(
                                      deadlines.isEmpty
                                          ? '近期截止通知暂不可用'
                                          : '近期截止通知未更新，显示上次结果',
                                    ),
                                    trailing: IconButton(
                                      tooltip: '重试加载近期截止通知',
                                      icon: const Icon(Icons.refresh),
                                      onPressed: _loadOverview,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (feed.cacheMessage != null)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text(
                                  feed.cacheMessage!,
                                  semanticsLabel: feed.cacheMessage,
                                ),
                              ),
                            ),
                          if (feed.error != null)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: ErrorNotice(
                                  message: _ddlFailed && feed.isBrowsingDefault
                                      ? '${feed.error}\n近期截止通知也未更新。'
                                      : feed.error!,
                                  onRetry: feed.loading ? null : _refresh,
                                ),
                              ),
                            ),
                          if (feed.invalidItemCount > 0)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text(
                                  '有 ${feed.invalidItemCount} 条通知无法显示。',
                                ),
                              ),
                            ),
                          if ((feed.useRecommendations
                                  ? recommendation?.listError
                                  : null)
                              case final message?)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: ErrorNotice(
                                  message: message,
                                  onRetry:
                                      recommendation!.refreshRecommendations,
                                ),
                              ),
                            ),
                          if (feed.feedbackError case final message?)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: ErrorNotice(
                                  message: message,
                                  onRetry: feed.retryFeedback,
                                ),
                              ),
                            ),
                          if (feed.loading && visible.isEmpty)
                            const SliverToBoxAdapter(child: LoadingView()),
                          SliverList.builder(
                            itemCount: visible.length,
                            findChildIndexCallback: feedbackIndices == null
                                ? null
                                : (key) =>
                                      feedbackIndices[(key as ValueKey<String>)
                                          .value],
                            itemBuilder: (context, index) => _result(
                              visible[index],
                              recommendedIds.contains(visible[index].id),
                            ),
                          ),
                          if (!feed.loading &&
                              visible.isEmpty &&
                              feed.error == null)
                            SliverToBoxAdapter(
                              child: EmptyNotice(
                                icon: Icons.inbox_outlined,
                                title: feed.finished ? '没有匹配的通知' : '暂未找到匹配的通知',
                                message: feed.emptySourceStars
                                    ? '还没有星标来源，点击通知来源旁的星标即可添加。'
                                    : feed.discovering
                                    ? '可切换到全部，按时间浏览公开通知。'
                                    : feed.emptySubscription
                                    ? '订阅的来源暂不可用，请到“订阅管理”调整。'
                                    : !feed.finished
                                    ? '可以继续查找。'
                                    : feed.isBrowsingDefault
                                    ? '已读通知可通过搜索或“我的 → 已读通知”查看。'
                                    : '试试调整来源、分类或关键词。',
                              ),
                            ),
                          if (!feed.finished &&
                              !feed.loading &&
                              feed.error == null)
                            SliverToBoxAdapter(
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: OutlinedButton.icon(
                                    onPressed: feed.loadMore,
                                    icon: const Icon(Icons.expand_more),
                                    label: Text(
                                      feed.scanPaused ? '继续查找' : '加载更多',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (feed.loading && visible.isNotEmpty)
                            const SliverToBoxAdapter(child: LoadingView()),
                          if (feed.finished && visible.isNotEmpty)
                            const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: Center(child: Text('没有更多通知了')),
                              ),
                            ),
                          const SliverToBoxAdapter(child: SizedBox(height: 24)),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _FilterScreen extends StatefulWidget {
  const _FilterScreen({
    required this.services,
    required this.filters,
    required this.keyword,
    required this.readFilter,
  });
  final AppServices services;
  final FeedFilters filters;
  final bool? readFilter;
  final String keyword;
  @override
  State<_FilterScreen> createState() => _FilterScreenState();
}

class _FilterScreenState extends State<_FilterScreen> {
  static const _historyLimit = 10;
  static const _keywordLimit = 200;

  late final TextEditingController _keyword = TextEditingController(
    text: widget.keyword,
  );
  late final TextEditingController _tags = TextEditingController(
    text: widget.filters.tags.join('，'),
  );
  late bool _allSources = widget.filters.allSources;
  late bool _synonyms = widget.filters.synonyms;
  late String _sort = widget.filters.sort;
  late String? _source = widget.filters.source,
      _type = widget.filters.contentType;
  late final Set<String> _categories = widget.filters.categories.toSet();
  late bool? _deadline = widget.filters.hasDeadline,
      _read = widget.readFilter,
      _starred = widget.filters.isStarred;
  late String? _from = widget.filters.dateFrom, _to = widget.filters.dateTo;
  List<SourceItem> _sources = [];
  List<CategoryItem> _catalog = [];
  String? _error;
  bool _loading = true;
  late final String? _historyKey = widget.services.settings.profileReady
      ? 'search-history.v1:${widget.services.settings.accountId ?? 'guest'}'
      : null;
  late Future<List<String>> _history;
  bool _writingHistory = false;
  int _resetVersion = 0;

  @override
  void initState() {
    super.initState();
    _history = _readHistory();
    unawaited(_load());
  }

  Future<List<String>> _readHistory() async {
    final key = _historyKey;
    if (key == null) return const [];
    final Object? stored;
    try {
      stored = await widget.services.store.read(key);
    } on FormatException {
      return const [];
    }
    if (stored is! List) return const [];
    final terms = <String>{};
    for (final candidate in stored.whereType<String>()) {
      final term = candidate.trim();
      if (term.isEmpty || term.length > _keywordLimit) continue;
      terms.add(term);
      if (terms.length == _historyLimit) break;
    }
    return terms.toList();
  }

  Future<void> _clearHistory() async {
    setState(() => _writingHistory = true);
    await perform(context, () async {
      await widget.services.store.write(_historyKey!, null);
      if (mounted) setState(() => _history = Future.value(const []));
    });
    if (mounted) setState(() => _writingHistory = false);
  }

  void _resetDraft() {
    _keyword.clear();
    _tags.clear();
    setState(() {
      _source = _type = _from = _to = null;
      _sort = 'latest';
      _allSources = _synonyms = false;
      _deadline = _read = _starred = null;
      _categories.clear();
      _resetVersion++;
    });
  }

  Future<void> _submit() async {
    if (_writingHistory) return;
    final keyword = _keyword.text.trim();
    if (keyword.length > _keywordLimit) {
      showMessage(context, '关键词不能超过 200 个字符。', error: true);
      return;
    }
    final filters = FeedFilters(
      keyword: keyword,
      source: _source,
      sourceId:
          _sources.where((item) => item.name == _source).firstOrNull?.id ??
          (widget.filters.source == _source ? widget.filters.sourceId : null),
      allSources: _allSources,
      sort: _sort,
      synonyms: _synonyms,
      contentType: _type,
      categories: _categories.toList(),
      dateFrom: _from,
      dateTo: _to,
      hasDeadline: _deadline,
      isRead: _read,
      isStarred: _starred,
      tags: _tags.text
          .split(RegExp('[,，]'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList(),
    );
    final key = _historyKey;
    if (keyword.isNotEmpty && key != null) {
      setState(() => _writingHistory = true);
      try {
        final history = await _history;
        if (history.isEmpty || history.first != keyword) {
          await widget.services.store.write(
            key,
            [
              keyword,
              ...history.where((term) => term != keyword),
            ].take(_historyLimit).toList(),
          );
        }
      } catch (_) {
        if (mounted) showMessage(context, '搜索历史未能保存。', error: true);
      } finally {
        if (mounted) setState(() => _writingHistory = false);
      }
    }
    if (mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, filters);
    }
  }

  Widget _keywordField() => ValueListenableBuilder(
    valueListenable: _keyword,
    builder: (context, value, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _keyword,
          maxLength: _keywordLimit,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: '关键词',
            suffixIcon: value.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清空关键词',
                    onPressed: _keyword.clear,
                    icon: const Icon(Icons.close),
                  ),
          ),
        ),
        FutureBuilder<List<String>>(
          future: _history,
          builder: (context, snapshot) {
            if (value.text.trim().isNotEmpty) return const SizedBox.shrink();
            if (snapshot.hasError) return const Text('搜索历史暂不可用。');
            final history = snapshot.data;
            if (history == null || history.isEmpty) {
              return const SizedBox.shrink();
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        '搜索历史',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    TextButton(
                      onPressed: _writingHistory ? null : _clearHistory,
                      child: const Text('清空搜索历史'),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final term in history)
                      ActionChip(
                        label: Text(
                          term,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: _writingHistory
                            ? null
                            : () => _keyword.value = TextEditingValue(
                                text: term,
                                selection: TextSelection.collapsed(
                                  offset: term.length,
                                ),
                              ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ],
    ),
  );

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final repository = widget.services.repository;
    final (sourcesFailed, categoriesFailed) = await (
      _loadCatalog(
        repository.sources,
        repository.cachedSources,
        _sources,
        (items) => _sources = items,
      ),
      _loadCatalog(
        repository.categories,
        repository.cachedCategories,
        _catalog,
        (items) => _catalog = items,
      ),
    ).wait;
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = switch ((sourcesFailed, categoriesFailed)) {
        (true, true) => '来源和分类更新失败，可继续使用已有选项。',
        (true, false) => '来源更新失败，仍可按分类筛选。',
        (false, true) => '分类更新失败，仍可按来源筛选。',
        (false, false) => null,
      };
    });
  }

  Future<bool> _loadCatalog<T>(
    Future<List<T>> Function() fetch,
    Future<CachedValue<List<T>>?> Function() cache,
    List<T> current,
    ValueChanged<List<T>> update,
  ) async {
    try {
      final items = await fetch();
      if (mounted) setState(() => update(items));
      return false;
    } on Exception {
      if (current.isEmpty) {
        try {
          final snapshot = await cache();
          if (mounted && snapshot != null) {
            setState(() => update(snapshot.value));
          }
        } on Exception {
          // A broken cache for this catalog must not discard the other catalog.
        }
      }
      return true;
    }
  }

  @override
  void dispose() {
    _keyword.dispose();
    _tags.dispose();
    super.dispose();
  }

  Future<void> _chooseDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100, 12, 31),
      initialDateRange: _from != null && _to != null
          ? DateTimeRange(
              start: parseDateOnly(_from!),
              end: parseDateOnly(_to!),
            )
          : null,
      helpText: '选择发布日期范围',
    );
    if (range != null && mounted) {
      setState(() {
        _from = dateOnly(range.start);
        _to = dateOnly(range.end);
      });
    }
  }

  Widget _triState(String label, bool? value, ValueChanged<bool?> changed) =>
      DropdownButtonFormField<String>(
        key: ValueKey((label, _resetVersion)),
        initialValue: value == null
            ? 'any'
            : value
            ? 'yes'
            : 'no',
        decoration: InputDecoration(labelText: label),
        items: const [
          DropdownMenuItem(value: 'any', child: Text('不限')),
          DropdownMenuItem(value: 'yes', child: Text('是')),
          DropdownMenuItem(value: 'no', child: Text('否')),
        ],
        onChanged: (v) => changed(v == 'any' ? null : v == 'yes'),
      );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: adaptivePageBar(
      context,
      title: const Text('高级搜索'),
      actions: [
        TextButton(
          onPressed: _writingHistory ? null : _resetDraft,
          child: const Text('重置'),
        ),
      ],
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    _keywordField(),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('搜索全部来源'),
                      value: _allSources,
                      onChanged: (value) => setState(() {
                        _allSources = value;
                        if (!value) _source = null;
                      }),
                    ),
                    const SizedBox(height: 16),
                    if (_loading)
                      const LinearProgressIndicator(semanticsLabel: '正在加载筛选目录'),
                    if (_error != null)
                      ErrorNotice(message: _error!, onRetry: _load),
                    DropdownButtonFormField<String>(
                      key: ValueKey(('来源', _resetVersion, _allSources)),
                      initialValue: _source ?? '',
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '来源'),
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(_allSources ? '全部来源' : '全部订阅来源'),
                        ),
                        for (final name in {
                          ..._sources.map((source) => source.name),
                          ?_source,
                        })
                          DropdownMenuItem(
                            value: name,
                            child: Text(name, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (value) => setState(() {
                        _source = value == '' ? null : value;
                        if (_source != null) _allSources = true;
                      }),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      key: ValueKey(('内容类型', _resetVersion)),
                      initialValue: _type ?? '',
                      decoration: const InputDecoration(labelText: '内容类型'),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('全部（含未分析）'),
                        ),
                        for (final type in contentTypeNames.entries)
                          DropdownMenuItem(
                            value: type.key,
                            child: Text(type.value),
                          ),
                      ],
                      onChanged: (value) =>
                          setState(() => _type = value == '' ? null : value),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      '通知分类',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Text('匹配任一所选分类。不选时沿用当前范围的分类设置。'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final category in _catalog)
                          FilterChip(
                            label: Text(category.name),
                            selected: _categories.contains(category.key),
                            onSelected: (checked) => setState(() {
                              if (checked) {
                                _categories.add(category.key);
                              } else {
                                _categories.remove(category.key);
                              }
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('搜索同义词'),
                      subtitle: const Text('例如：推免、推荐免试'),
                      value: _synonyms,
                      onChanged: (value) => setState(() => _synonyms = value),
                    ),
                    DropdownButtonFormField<String>(
                      key: ValueKey(('排序', _resetVersion)),
                      initialValue: _sort,
                      decoration: const InputDecoration(labelText: '排序'),
                      items: [
                        for (final option in noticeSortNames.entries)
                          DropdownMenuItem(
                            value: option.key,
                            child: Text(option.value),
                          ),
                      ],
                      onChanged: (value) => _sort = value!,
                    ),
                    const SizedBox(height: 16),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('发布日期范围'),
                      subtitle: Text(_from == null ? '不限' : '$_from 至 $_to'),
                      onTap: _chooseDates,
                      trailing: _from == null
                          ? const Icon(Icons.date_range)
                          : IconButton(
                              tooltip: '清除日期范围',
                              onPressed: () => setState(() {
                                _from = null;
                                _to = null;
                              }),
                              icon: const Icon(Icons.clear),
                            ),
                    ),
                    const SizedBox(height: 16),
                    _triState('有截止日期', _deadline, (value) => _deadline = value),
                    const SizedBox(height: 16),
                    _triState('已读', _read, (value) => _read = value),
                    const SizedBox(height: 16),
                    _triState('已收藏', _starred, (value) => _starred = value),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _tags,
                      maxLength: 1000,
                      decoration: const InputDecoration(
                        labelText: '标签筛选',
                        helperText: '用逗号分隔，匹配任一标签即可。',
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: FilledButton.icon(
                    icon: const Icon(Icons.search),
                    label: const Text('搜索'),
                    onPressed: _writingHistory ? null : _submit,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
