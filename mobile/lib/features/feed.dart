import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_repository.dart';
import '../state/notice_feed.dart';
import '../ui/common.dart';
import '../ui/deadline_notice_bar.dart';
import '../ui/harmony_design.dart';
import '../ui/home_notice_card.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({super.key, required this.services});
  final AppServices services;
  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  late final NoticeFeed feed;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  List<DeadlineEntry> _deadlines = [];
  bool _ddlFailed = false;
  Future<void>? _ddlRequest;
  int _ddlGeneration = 0;
  String _sourceKey = '';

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
    unawaited(feed.refresh(useCache: true));
    unawaited(_loadOverview());
    unawaited(_loadSourceCatalog());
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
    if (jsonEncode(feed.subscribedSources) != _sourceKey) {
      unawaited(_loadOverview());
      if (widget.services.repository.liveSourceNames == null) {
        unawaited(_loadSourceCatalog());
      }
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

  Future<void> _loadOverview() {
    final sources = feed.subscribedSources;
    final key = jsonEncode(sources);
    final pending = _ddlRequest;
    if (key == _sourceKey && pending != null) return pending;
    _sourceKey = key;
    final sequence = ++_ddlGeneration;
    final request = _fetchOverview(sources, sequence).whenComplete(() {
      if (sequence == _ddlGeneration) _ddlRequest = null;
    });
    _ddlRequest = request;
    return request;
  }

  Future<void> _fetchOverview(List<String>? sources, int sequence) async {
    if (_ddlFailed) setState(() => _ddlFailed = false);
    if (sources?.isEmpty == true) {
      setState(() {
        _deadlines = [];
      });
      return;
    }
    final repository = widget.services.repository;
    try {
      final entries = await repository.deadlines(
        days: 3,
        sources: sources ?? const [],
        sourceIds: [
          if (sources != null)
            for (final name in sources) ?repository.liveSourceIds[name],
        ],
        pageSize: 10,
      );
      if (mounted && sequence == _ddlGeneration) {
        setState(() {
          _deadlines = entries;
        });
      }
    } on Exception {
      if (mounted && sequence == _ddlGeneration) {
        setState(() => _ddlFailed = true);
      }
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
    _debounce?.cancel();
    widget.services.settings.removeListener(_settingsChanged);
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
                    widget.services.settings.value.categoryMode == 'custom',
              ),
          keyword: _search.text,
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
            : '发现仅在登录并开启个性化通知推荐后可用。',
      if (feed.ignoringHidden) '已临时清除筛选和关键词屏蔽，切换栏目即可恢复',
      if (query.source != null)
        query.source!
      else if (query.sources.isNotEmpty)
        '关注 ${query.sources.length} 个来源'
      else if (f?.allSources == true || feed.scope == FeedScope.all)
        '跨订阅搜索全部通知',
      if (query.categories.isNotEmpty)
        '${query.categories.map((key) => categoryNames[key]).join('、')}${query.includeUnanalyzed ? '（含未分类）' : ''}',
      if (query.contentType != null) contentTypeNames[query.contentType]!,
      if (query.dateFrom != null) '${query.dateFrom} 至 ${query.dateTo}',
      if (query.hasDeadline != null) query.hasDeadline! ? '有截止日期' : '无截止日期',
      if (f?.isRead != null) f!.isRead! ? '已读' : '未读',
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
          if (!feed.discovering)
            TextButton(
              onPressed: () => feed.ignoringHidden
                  ? _switch(FeedScope.following)
                  : _switch(FeedScope.all, clear: true),
              child: Text(feed.ignoringHidden ? '恢复关注' : '临时清除'),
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
                    '${field ?? '关键词'}命中${snippet == null ? '' : '：$snippet'}',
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
                          SliverToBoxAdapter(child: _filterSummary()),
                          if (feed.isBrowsingDefault)
                            SliverToBoxAdapter(
                              child: DeadlineNoticeBar(
                                notices: deadlines,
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
                                  '已安全跳过 ${feed.invalidItemCount} 条格式异常通知。',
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
                                title: feed.finished
                                    ? '没有匹配的通知'
                                    : '已扫描的数据暂无匹配项',
                                message: feed.discovering
                                    ? '可切换到全部，按时间浏览公开通知。'
                                    : feed.emptySubscription
                                    ? '已订阅的来源当前均不可用，可在订阅管理中调整。'
                                    : !feed.finished
                                    ? '本地筛选可能需要继续读取后续页面。'
                                    : feed.isBrowsingDefault
                                    ? '首页刷新时隐藏已读通知，你仍可以搜索或在已读历史中查看。'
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
                                      feed.scanPaused ? '继续查找匹配通知' : '加载更多',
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
  });
  final AppServices services;
  final FeedFilters filters;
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
      _read = widget.filters.isRead,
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
        (true, true) => '来源和分类目录暂未更新，仍可使用已加载的筛选项。',
        (true, false) => '来源目录暂未更新，仍可按分类筛选。',
        (false, true) => '分类目录暂未更新，仍可按来源筛选。',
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
                      title: const Text('搜索全部通知（跨订阅）'),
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
                    const Text('多选为“或”；不选表示全部，临时覆盖长期分类偏好。'),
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
                    _triState(
                      '具有截止日期',
                      _deadline,
                      (value) => _deadline = value,
                    ),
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
