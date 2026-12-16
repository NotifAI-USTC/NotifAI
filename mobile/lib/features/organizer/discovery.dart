part of '../organizer.dart';

class DiscoveryScreen extends StatelessWidget {
  const DiscoveryScreen({
    super.key,
    required this.services,
    this.relatedId,
    this.api,
    this.feedApi,
    this.sourceId,
  });
  final AppServices services;
  final DiscoveryApi? api;
  final CampusFeedApi? feedApi;
  final String? relatedId, sourceId;

  @override
  Widget build(BuildContext context) {
    if (relatedId != null) {
      return _KnowledgeScreen(
        services: services,
        relatedId: relatedId,
        api: api,
      );
    }
    return ListenableBuilder(
      listenable: services.settings,
      builder: (context, _) => _CampusWorkspace(
        key: ValueKey((
          services,
          services.settings.profileVersion,
          services.settings.profileReady,
          sourceId,
        )),
        screen: this,
      ),
    );
  }
}

class _CampusWorkspace extends StatefulWidget {
  const _CampusWorkspace({super.key, required this.screen});
  final DiscoveryScreen screen;
  @override
  State<_CampusWorkspace> createState() => _CampusWorkspaceState();
}

class _CampusWorkspaceState extends State<_CampusWorkspace> {
  AppServices get services => widget.screen.services;
  UserSettings get settings => services.settings;
  final _query = TextEditingController();
  final _headings = {
    for (final group in CampusGroup.values) group: GlobalKey(),
  };
  late final _feed = CampusFeed(
    widget.screen.feedApi ?? CampusFeedApi(services.repository),
    scope: _scope,
  );
  Map<String, String> _sources = const {};
  bool _sourceError = false;
  bool _loadingSources = false;
  CampusRules get _rules =>
      CampusRules(services.store, settings, services.account);

  @override
  void initState() {
    super.initState();
    _sources = services.repository.liveSourceIds;
    final source = widget.screen.sourceId;
    _feed.load(
      source == null
          ? const CampusQuery()
          : CampusQuery(mode: 'notices', filters: {'sourceId': source}),
    );
    if (settings.value.subscriptionMode == 'custom' && _sources.isEmpty) {
      _loadSources();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _feed.dispose();
    if (widget.screen.feedApi == null) _feed.api.close();
    super.dispose();
  }

  CampusScope _scope() {
    final p = settings.value;
    return (
      followed: p.subscriptionMode == 'custom'
          ? {
              for (final name in p.subscribedDepts)
                ?_sources[normalizeSource(name)],
            }.toList()
          : const <String>[],
      starred: settings.starredSources.toList(),
      blocked: p.blacklistKeywords,
      read: p.readIds,
    );
  }

  Future<void> _loadSources() async {
    if (_loadingSources) return;
    _loadingSources = true;
    final previous = _scope().followed;
    var failed = false;
    final repo = services.repository;
    List<SourceItem> sources;
    try {
      sources = await repo.sources();
    } on Exception {
      failed = true;
      try {
        sources = (await repo.cachedSources())?.value ?? const [];
      } on Exception {
        sources = const [];
      }
    } finally {
      _loadingSources = false;
    }
    if (!mounted) return;
    setState(() {
      _sources = {
        for (final item in sources)
          if (item.id != null) item.name: item.id!,
      };
      _sourceError = failed;
    });
    if (!listEquals(previous, _scope().followed)) await _feed.retry();
  }

  void _fresh(String mode, [String text = '']) {
    _query.text = text;
    FocusScope.of(context).unfocus();
    _feed.fresh(mode, text);
  }

  void _submit({String? target, Map<String, String> changes = const {}}) {
    FocusScope.of(context).unfocus();
    _feed.submit(_query.text, changes: changes, target: target);
  }

  void _amend(Map<String, String> changes) {
    _feed.amend(changes);
    _query.text = _feed.last.text;
  }

  Future<void> _page(CampusGroup group, int delta) async {
    await _feed.paginate(group, delta);
    if (!mounted || _feed.loading) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final heading = _headings[_feed.error == null ? group : CampusGroup.items]
          ?.currentContext;
      if (heading != null) Scrollable.ensureVisible(heading);
    });
  }

  Future<void> _filters() async {
    if (_sources.isEmpty) await _loadSources();
    if (!mounted) return;
    final changes = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _CampusFilters(
        mode: _feed.mode,
        initial: _feed.filters,
        sources: _sources,
        identity: services.campusPreferences?.role ?? '',
      ),
    );
    if (mounted && changes != null) _submit(changes: changes);
  }

  Future<void> _subscription() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SubscriptionScreen(services: services),
      ),
    );
    if (!mounted) return;
    _sources = services.repository.liveSourceIds;
    if (settings.value.subscriptionMode == 'custom' && _sources.isEmpty) {
      await _loadSources();
      if (!mounted) return;
    }
    await _feed.retry();
  }

  void _knowledge(DiscoveryMode mode, {CampusQuery? fallback}) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _KnowledgeScreen(
          services: services,
          api: widget.screen.api,
          mode: mode,
          fallback: fallback,
        ),
      ),
    );
  }

  Widget _services() => PopupMenuButton<String>(
    tooltip: '更多服务',
    icon: const Icon(Icons.apps_outlined),
    itemBuilder: (_) => [
      for (final mode in DiscoveryMode.values)
        PopupMenuItem(
          value: mode.name,
          child: Text(mode == DiscoveryMode.search ? '知识检索' : mode.label),
        ),
      const PopupMenuItem(value: 'sources', child: Text('来源状态')),
      const PopupMenuItem(value: 'feeds', child: Text('智能订阅')),
    ],
    onSelected: (value) {
      if (value == 'sources') {
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (route) => SourceStatusScreen(
              services: services,
              onOpenNotices: (id) {
                Navigator.pop(route);
                _query.clear();
                _feed.load(
                  CampusQuery(mode: 'notices', filters: {'sourceId': id}),
                );
              },
            ),
          ),
        );
      } else if (value == 'feeds') {
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => FeedsScreen(services: services),
          ),
        );
      } else {
        _knowledge(DiscoveryMode.values.byName(value));
      }
    },
  );

  Widget _scopeMenu() {
    final p = settings.value;
    final label = [
      if (_feed.filters['followed'] == '1') '仅关注来源',
      if (_feed.filters['starred'] == '1') '仅星标来源',
      if (_feed.filters['followed'] != '1' && _feed.filters['starred'] != '1')
        '全校公开信息',
      if (p.blacklistKeywords.isNotEmpty) '${p.blacklistKeywords.length} 个屏蔽词',
    ].join(' · ');
    final order = switch (_feed.mode) {
      'activities' => '按开场时间',
      'notices' => '关注来源优先，再按发布日',
      _ => '活动按开场，通知按发布日',
    };
    return PopupMenuButton<String>(
      tooltip: '信息范围与排序',
      itemBuilder: (_) => [
        PopupMenuItem(enabled: false, child: Text('$order · 北京时间')),
        const PopupMenuItem(value: 'manage', child: Text('订阅与屏蔽')),
      ],
      onSelected: (_) => _subscription(),
      child: _MenuLabel(label),
    );
  }

  Widget _chip(String key, String label, String target) {
    final selected = _feed.filters[key] == label;
    return FilterChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) =>
          _submit(target: target, changes: {key: selected ? '' : label}),
    );
  }

  Widget _panel() {
    const examples = ['周五下午三点后，东区的 AI 讲座', '本科生还可以申请的奖学金', '去年大研结题是什么时候'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final mode in campusModes.entries)
              ChoiceChip(
                label: Text(mode.value),
                selected: mode.key == _feed.mode,
                onSelected: (_) => _fresh(mode.key),
              ),
            PopupMenuButton<String>(
              tooltip: '搜索示例',
              itemBuilder: (_) => [
                for (final text in examples)
                  PopupMenuItem(value: text, child: Text(text)),
              ],
              onSelected: (value) => _fresh('search', value),
              child: const _MenuLabel('搜索示例'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _query,
          maxLength: 160,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: '搜活动和通知',
            hintText: '例如：周五东区的讲座',
            helperText: '搜索词会发送到服务器，请勿输入个人隐私信息。',
            helperMaxLines: 3,
            counterText: '',
            suffixIcon: IconButton(
              tooltip: '搜索',
              onPressed: _submit,
              icon: const Icon(Icons.search),
            ),
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        if (_feed.mode != 'notices')
          Wrap(
            spacing: 8,
            children: [
              for (final name in activityCategories)
                _chip('category', name, 'activities'),
            ],
          ),
        if (_feed.mode != 'activities')
          Wrap(
            spacing: 8,
            children: [
              for (final name in noticeCategories)
                _chip('category', name, 'notices'),
            ],
          ),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: _filters,
              icon: const Icon(Icons.tune),
              label: const Text('更多筛选'),
            ),
            if (_feed.mode != 'activities')
              for (final stage in campusOptions['stage']!)
                _chip('stage', stage, 'notices'),
            TextButton(onPressed: _saved, child: const Text('已保存')),
            if (_feed.last.text.isNotEmpty || _feed.filters.isNotEmpty)
              TextButton(
                onPressed: () => _fresh(_feed.mode),
                child: const Text('清空条件'),
              ),
            _scopeMenu(),
          ],
        ),
        if (_sourceError)
          ErrorNotice(message: '来源目录暂不可用，仅使用本机记录。', onRetry: _loadSources),
        if (_feed.loading)
          const LinearProgressIndicator(semanticsLabel: '正在检索'),
        if (_feed.error case final error?) ...[
          ErrorNotice(
            message: '$error${_feed.result == null ? '' : '下方保留上次结果。'}',
            onRetry: _feed.retry,
          ),
          if (_feed.last.text.isNotEmpty) ...[
            const Text('知识检索只保留关键词、来源和对象。'),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () =>
                    _knowledge(DiscoveryMode.search, fallback: _feed.last),
                child: const Text('改用知识检索'),
              ),
            ),
          ],
        ],
      ],
    );
  }

  String? _sourceName(CampusResult result) => _sources.entries
      .where((e) => e.value == result.filters['sourceId'])
      .firstOrNull
      ?.key;

  Future<void> _save(CampusResult result, bool exact) async {
    final rules = _rules;
    final single = CampusRule.fromResult(result, exact: exact);
    final date = result.filters['date'];
    final weekly = date == null || date.isEmpty
        ? null
        : CampusRule.fromResult(result, exact: exact, weekly: true);
    final selected = await showDialog<CampusRule>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('保存当前条件'),
        content: Text(
          '${single.describe(source: _sourceName(result))}\n\n保存在本设备。打开时按最新关注、星标和屏蔽设置查询。${weekly == null ? '' : '每周重复会查询含今天在内最近的对应星期。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (weekly != null)
            TextButton(
              onPressed: () => Navigator.pop(context, weekly),
              child: Text('每周${campusWeekdays[weekly.weekday!]}'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, single),
            child: Text(weekly == null ? '确认保存' : '仅这一天'),
          ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    try {
      await rules.save(selected);
      if (mounted) showMessage(context, '已保存：${selected.label}');
    } catch (error) {
      if (mounted) {
        showMessage(context, switch (error) {
          CampusSaveFailure.duplicate => '已保存相同搜索。',
          CampusSaveFailure.full => '最多保存 50 条，请先移除旧搜索。',
          _ => '未能保存，请检查本机存储和账号状态。',
        }, error: true);
      }
    }
  }

  Future<void> _saved() async {
    final rules = _rules;
    List<SavedCampusRule> entries;
    try {
      entries = await rules.read();
    } catch (_) {
      if (mounted) {
        showMessage(context, '无法读取已保存的搜索，请检查本机存储和账号状态。', error: true);
      }
      return;
    }
    if (!mounted) return;
    final selected = await showModalBottomSheet<CampusRule>(
      context: context,
      useSafeArea: true,
      builder: (_) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(title: Text('已保存的搜索'), subtitle: Text('打开时重新检索。')),
              if (entries.isEmpty) const ListTile(title: Text('暂无已保存的搜索')),
              for (final entry in entries)
                ListTile(
                  title: Text(entry.rule.label),
                  onTap: () => Navigator.pop(context, entry.rule),
                  trailing: IconButton(
                    tooltip: '移除保存的搜索：${entry.rule.label}',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      try {
                        final next = await rules.remove(entry.id);
                        if (context.mounted) update(() => entries = next);
                      } catch (_) {
                        if (context.mounted) {
                          showMessage(context, '移除失败，请重试。', error: true);
                        }
                      }
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted && selected != null && rules.available) {
      final query = selected.replay();
      _query.text = query.text;
      _feed.load(query);
    }
  }

  Future<void> _share(CampusResult result, bool exact) async {
    final rule = CampusRule.fromResult(result, exact: exact);
    final blocked = settings.value.blacklistKeywords;
    final link = rule.publicLink(services.actions.webBaseUrl, blocked);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('预览公开范围'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(rule.public(blocked).describe(source: _sourceName(result))),
            const SizedBox(height: 12),
            const Text('链接不含身份、关注、星标、已读和屏蔽词；复制前请核对关键词。'),
            const SizedBox(height: 12),
            SelectableText(link),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () async {
              try {
                await services.actions.copy(link);
                if (!context.mounted) return;
                showMessage(context, '已复制公开搜索链接。');
                Navigator.pop(context);
              } catch (_) {
                if (context.mounted) {
                  showMessage(context, '复制失败，请手动复制上方链接。', error: true);
                }
              }
            },
            child: const Text('复制公开链接'),
          ),
        ],
      ),
    );
  }

  Widget _conditions(CampusResult result) {
    final submitted = _feed.submitted!;
    final enabled = !_feed.loading && _feed.error == null;
    final year = beijingDay().substring(0, 4);
    final source = _sourceName(result);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (submitted.q.isNotEmpty)
          Text('“${submitted.q}” · ${campusModes[result.mode]}'),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: enabled && _rules.available
                  ? () => _save(result, submitted.exact)
                  : null,
              icon: const Icon(Icons.bookmark_add_outlined),
              label: const Text('保存搜索'),
            ),
            TextButton.icon(
              onPressed: enabled ? () => _share(result, submitted.exact) : null,
              icon: const Icon(Icons.share_outlined),
              label: const Text('分享搜索'),
            ),
          ],
        ),
        if (result.truncated) const Text('仅统计已检索的候选，缩小范围可看到更多。'),
        if (result.literal && !submitted.literal) const Text('未能解析这句话，已按原句检索。'),
        Wrap(
          spacing: 8,
          children: [
            for (final e in result.filters.entries)
              if (e.value.isNotEmpty)
                InputChip(
                  label: Text(
                    campusCondition(e.key, e.value, source: source),
                    overflow: TextOverflow.ellipsis,
                  ),
                  deleteButtonTooltipMessage: '移除${campusFilterLabels[e.key]}',
                  onDeleted: enabled ? () => _amend({e.key: ''}) : null,
                ),
            if ((submitted.q.isNotEmpty ||
                    result.filters.containsKey('keyword')) &&
                (!result.literal || submitted.literal))
              TextButton(
                onPressed: enabled
                    ? () => _feed.matching(literal: !result.literal)
                    : null,
                child: Text(result.literal ? '解析条件' : '按原句检索'),
              ),
            if (!result.literal && result.filters.containsKey('keyword'))
              TextButton(
                onPressed: enabled
                    ? () => _feed.matching(exact: !submitted.exact)
                    : null,
                child: Text(submitted.exact ? '包含同义词' : '只看原词'),
              ),
            if (result.filters.containsKey('year') &&
                result.filters['year'] != year)
              TextButton(
                onPressed: enabled ? () => _amend({'year': year}) : null,
                child: const Text('对照今年'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _empty(CampusResult result) {
    final suggestions = <String, Map<String, String>>{};
    for (final key
        in result.suggestions.isEmpty
            ? result.filters.keys
            : result.suggestions) {
      if (key == 'after' || key == 'before') {
        suggestions['查看整天'] = const {'after': '', 'before': ''};
      } else if (const {'date', 'from', 'to'}.contains(key)) {
        suggestions['查看其他日期'] = const {'date': '', 'from': '', 'to': ''};
      } else {
        suggestions['不限${campusFilterLabels[key]}'] = {key: ''};
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('暂未找到完全符合条件的结果，请更换关键词或放宽条件。'),
        Wrap(
          children: [
            for (final e in suggestions.entries)
              TextButton(onPressed: () => _amend(e.value), child: Text(e.key)),
          ],
        ),
      ],
    );
  }

  List<Widget> _results(CampusResult result) {
    final unit = result.mode == 'activities' ? '场' : '条';
    return [
      SliverToBoxAdapter(child: _conditions(result)),
      for (final group in CampusGroup.values) ...[
        if (result.groups[group] case final page?) ...[
          SliverToBoxAdapter(
            key: _headings[group],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Semantics(
                header: true,
                liveRegion: true,
                child: Text(
                  '${group.label} ${page.total} $unit',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
          ),
          if (group == CampusGroup.items &&
              page.total == 0 &&
              !_feed.loading &&
              _feed.error == null)
            SliverToBoxAdapter(child: _empty(result)),
          SliverList.builder(
            itemCount: page.hits.length,
            itemBuilder: (_, index) {
              final hit = page.hits[index];
              return _CampusCard(
                key: ValueKey(hit.key),
                hit: hit,
                services: services,
                onStar: () async {
                  try {
                    await settings.toggleSourceStar(hit.sourceId);
                    if (mounted) await _feed.retry();
                  } catch (_) {
                    if (mounted) showMessage(context, '未能更新星标来源。', error: true);
                  }
                },
              );
            },
          ),
          if (page.offset > 0 || page.total > campusPageSize)
            SliverToBoxAdapter(
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: _feed.loading || page.offset == 0
                        ? null
                        : () => _page(group, -1),
                    child: const Text('上一页'),
                  ),
                  Text('第 ${page.offset ~/ campusPageSize + 1} 页'),
                  TextButton(
                    onPressed:
                        _feed.loading ||
                            page.offset + campusPageSize >= page.total
                        ? null
                        : () => _page(group, 1),
                    child: const Text('下一页'),
                  ),
                ],
              ),
            ),
        ],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: adaptivePageBar(
      context,
      title: const Text('校园发现'),
      actions: [_services()],
    ),
    body: _PageBody(
      child: ListenableBuilder(
        listenable: _feed,
        builder: (context, _) => RefreshIndicator(
          onRefresh: _feed.retry,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.all(16),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(child: _panel()),
                    if (_feed.result case final result?) ..._results(result),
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

class _CampusFilters extends StatefulWidget {
  const _CampusFilters({
    required this.mode,
    required this.initial,
    required this.sources,
    required this.identity,
  });
  final String mode, identity;
  final Map<String, String> initial, sources;
  @override
  State<_CampusFilters> createState() => _CampusFiltersState();
}

class _CampusFiltersState extends State<_CampusFilters> {
  late final _draft = {...widget.initial};
  late final _audience = TextEditingController(text: _draft['audience']);
  String? _error;
  static const _campuses = ['东校区', '西校区', '中校区', '南校区', '北校区', '高新校区'];
  static const _registration = [
    '尚未开放',
    '报名期内',
    '尚未到截止日',
    '报名已截止',
    '无需报名',
    '长期有效',
    '待核对',
  ];

  @override
  void dispose() {
    _audience.dispose();
    super.dispose();
  }

  void _apply() {
    try {
      final fields = campusFilters(_draft);
      Navigator.pop(context, {
        for (final e in fields.entries)
          if ((widget.initial[e.key] ?? '') != e.value) e.key: e.value,
      });
    } on DataValidationException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Widget _field(String key, {String? label, String? hint, int max = 160}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextFormField(
          key: ValueKey(key),
          initialValue: key == 'audience' ? null : _draft[key],
          controller: key == 'audience' ? _audience : null,
          decoration: InputDecoration(
            labelText: label ?? campusFilterLabels[key],
            hintText: hint,
            counterText: '',
          ),
          maxLength: max,
          onChanged: (value) => _draft[key] = value,
        ),
      );

  Widget _select(String key, List<String> options) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: DropdownButtonFormField<String>(
      initialValue: _draft[key] ?? '',
      isExpanded: true,
      decoration: InputDecoration(labelText: campusFilterLabels[key]),
      items: [
        for (final value in {'', ...options, ?_draft[key]})
          DropdownMenuItem(
            value: value,
            child: Text(value.isEmpty ? '不限' : value),
          ),
      ],
      onChanged: (value) => _draft[key] = value ?? '',
    ),
  );

  @override
  Widget build(BuildContext context) {
    final role = widget.identity == '暂不设置' ? '' : widget.identity;
    final names = {
      for (final entry in widget.sources.entries) entry.value: entry.key,
    };
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Column(
          children: [
            ListTile(
              title: const Text('更多筛选'),
              trailing: IconButton(
                tooltip: '关闭',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Section(
                      '来源与对象',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownMenu<String>(
                            label: const Text('来源'),
                            expandedInsets: EdgeInsets.zero,
                            enableFilter: true,
                            initialSelection: _draft['sourceId'] ?? '',
                            menuHeight: 320,
                            dropdownMenuEntries: [
                              for (final id in {
                                '',
                                ...names.keys,
                                ?_draft['sourceId'],
                              })
                                DropdownMenuEntry(
                                  value: id,
                                  label: id.isEmpty ? '全部来源' : names[id] ?? id,
                                ),
                            ],
                            onSelected: (value) =>
                                _draft['sourceId'] = value ?? '',
                          ),
                          const SizedBox(height: 12),
                          _field('audience'),
                          if (role.isNotEmpty)
                            TextButton(
                              onPressed: () {
                                _audience.text = role;
                                _draft['audience'] = role;
                              },
                              child: Text('使用身份：$role'),
                            ),
                          if (_draft.containsKey('keyword'))
                            _field('keyword', label: '解析后的关键词'),
                          for (final key in campusToggles)
                            CheckboxListTile(
                              title: Text(campusFilterLabels[key]!),
                              value: _draft[key] == '1',
                              onChanged: (value) => setState(
                                () => _draft[key] = value == true ? '1' : '',
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (widget.mode != 'notices')
                      _Section(
                        '活动条件',
                        description: '优先校区不排除其他校区。',
                        child: Column(
                          children: [
                            _select('campus', _campuses),
                            _select('preferCampus', _campuses),
                            _select('format', campusOptions['format']!),
                            _select('registration', _registration),
                            _field('subject'),
                            for (final key in const ['after', 'before'])
                              _field(
                                key,
                                label: '开场${campusFilterLabels[key]}',
                                hint: 'HH:mm',
                                max: 5,
                              ),
                          ],
                        ),
                      ),
                    if (widget.mode != 'activities')
                      _Section(
                        '通知条件',
                        child: Column(
                          children: [
                            _select('channel', campusOptions['channel']!),
                            _select('stage', campusOptions['stage']!),
                          ],
                        ),
                      ),
                    _Section(
                      '日期范围',
                      description: '按北京时间；活动看开场，通知看发布，含首尾两天。',
                      child: Column(
                        children: [
                          for (final key in campusDates)
                            if (widget.mode != 'activities' ||
                                !key.startsWith('deadline'))
                              _field(key, hint: 'YYYY-MM-DD', max: 10),
                          _field('year', hint: 'YYYY', max: 4),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            FilledButton(onPressed: _apply, child: const Text('应用筛选')),
          ],
        ),
      ),
    );
  }
}

class _CampusCard extends StatelessWidget {
  const _CampusCard({
    super.key,
    required this.hit,
    required this.services,
    required this.onStar,
  });
  final CampusHit hit;
  final AppServices services;
  final VoidCallback onStar;

  Widget _origin(BuildContext context, String url) => TextButton(
    onPressed: () =>
        perform(context, () => services.actions.openUrl(url, trusted: true)),
    child: const Text('原文'),
  );

  @override
  Widget build(BuildContext context) {
    final session = hit.session;
    final event = hit.activity ? session : null;
    final action = hit.action;
    final now = beijingMinute();
    final status = statusLabels[session?.status] ?? '';
    final origin = session?.originUrl.isNotEmpty == true
        ? session!.originUrl
        : hit.url;
    final extra =
        session?.sources.where((s) => s.noticeId != hit.id).toList() ??
        const <ScheduleOrigin>[];
    final settings = services.settings;
    final starred = settings.starredSources.contains(hit.sourceId);
    final audience = [
      action?.audience,
      session?.audience,
      hit.audience,
    ].whereType<String>().where((s) => s.isNotEmpty).firstOrNull;
    final theme = Theme.of(context);
    final signups =
        event?.actions
            .where((a) => a.kind == 'registration' && a.status == 'active')
            .toList() ??
        const <ScheduleAction>[];
    final registration = event == null || event.status != 'active'
        ? ''
        : registrationState(event, now);
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (event != null && event.cover.isNotEmpty)
              InkWell(
                onTap: () => perform(
                  context,
                  () => services.actions.openUrl(event.cover, trusted: true),
                ),
                child: Image.network(
                  event.cover,
                  height: 180,
                  width: double.infinity,
                  fit: BoxFit.contain,
                  semanticLabel: '${event.title}海报，打开原图',
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    [
                      hit.source,
                      publishDateLabel(hit.date),
                      if (hit.updated) '已更新',
                      if (settings.value.readIds.contains(hit.id)) '已读',
                    ].join(' · '),
                    style: theme.textTheme.labelMedium,
                  ),
                ),
                IconButton(
                  tooltip: starred ? '取消星标来源' : '星标来源',
                  onPressed: onStar,
                  icon: Icon(starred ? Icons.star : Icons.star_outline),
                ),
              ],
            ),
            Text(
              '${status.isEmpty ? '' : '【$status】'}${event?.title ?? hit.title}',
              style: theme.textTheme.titleMedium,
            ),
            Text(
              [
                hit.category,
                hit.channel,
                if (hit.contentType != null) contentTypeNames[hit.contentType]!,
                if (audience != null) '对象：$audience',
              ].where((s) => s.isNotEmpty).join(' · '),
            ),
            if (event != null) ...[
              Text(
                action != null && scheduleActionable(action)
                    ? '开场 ${actionTime(action)}${action.time.isEmpty ? ' · 具体时刻待核对' : ''}'
                    : '开场时间待核对',
                style: theme.textTheme.titleSmall,
              ),
              Text(
                [
                  if (event.mode.isNotEmpty) event.mode,
                  if (event.mode != '线上' &&
                      (event.campus.isEmpty ||
                          !event.location.contains(event.campus)))
                    event.campus.isEmpty ? '校区未注明' : event.campus,
                  event.location.isNotEmpty
                      ? event.location
                      : event.mode == '线上'
                      ? '平台未注明'
                      : '场地未注明',
                ].join(' · '),
              ),
              if (event.organizer.isNotEmpty) Text('主办：${event.organizer}'),
              if (event.speaker.isNotEmpty) Text('主讲：${event.speaker}'),
              if (event.status == 'active')
                Text(
                  [
                    registration.isEmpty || registration == '待核对'
                        ? '报名状态待核对'
                        : registration,
                    if (signups.length == 1 &&
                        scheduleActionable(signups.single))
                      '报名截止 ${actionTime(signups.single)}',
                    if (signups.any((e) => e.capacityLimited)) '名额有限',
                  ].join(' · '),
                ),
            ] else ...[
              if (hit.summary.isNotEmpty)
                Text(hit.summary, maxLines: 4, overflow: TextOverflow.ellipsis),
              if (hit.stage.isNotEmpty ||
                  action != null ||
                  hit.deadline != null)
                Text(
                  [
                    if (hit.stage.isNotEmpty) hit.stage,
                    if (action != null) ...[
                      action.label,
                      scheduleActionable(action)
                          ? '截止 ${actionTime(action)}'
                          : verificationLabels[action.verification]!,
                      deadlineState(action, now),
                    ] else if (hit.deadline != null)
                      '截止：${hit.deadline}',
                  ].where((s) => s.isNotEmpty).join(' · '),
                ),
              if (hit.places.isNotEmpty) Text('提及：${hit.places.join('、')}'),
            ],
            if (hit.missing.isNotEmpty)
              Text(
                '待核对：${hit.missing.join('、')}',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            if (extra.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('另有 ${extra.length} 个来源'),
                children: [
                  for (final source in extra)
                    ListTile(
                      title: Text(source.source),
                      onTap: () =>
                          _openNotice(context, services, source.noticeId),
                      trailing: source.originUrl.isEmpty
                          ? null
                          : _origin(context, source.originUrl),
                    ),
                ],
              ),
            if (hit.reasons.isNotEmpty || hit.snippet.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('匹配说明'),
                children: [
                  if (hit.reasons.isNotEmpty) Text(hit.reasons.join(' · ')),
                  if (hit.snippet.isNotEmpty)
                    SelectableText(
                      '${matchFieldNames[hit.field] ?? '原文'}摘录：${hit.snippet}',
                    ),
                ],
              ),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    useSafeArea: true,
                    builder: (_) =>
                        _CampusPreview(hit: hit, services: services),
                  ),
                  child: const Text('预览详情'),
                ),
                TextButton(
                  onPressed: () => openNoticeDetail(
                    context,
                    services,
                    hit.id,
                    sessionId: session?.id,
                    actionId: action?.id,
                  ),
                  child: const Text('完整详情'),
                ),
                if (session != null &&
                    action != null &&
                    scheduleActionable(action))
                  TextButton(
                    onPressed: () =>
                        createActionTask(context, services, session, action),
                    child: Text(event != null ? '加入日历' : '加入待办'),
                  ),
                if (event != null &&
                    signups.length == 1 &&
                    scheduleActionable(signups.single) &&
                    deadlineState(signups.single, now) != '已截止')
                  TextButton(
                    onPressed: () => createActionTask(
                      context,
                      services,
                      event,
                      signups.single,
                    ),
                    child: const Text('报名提醒'),
                  ),
                if (event != null)
                  IconButton(
                    tooltip: '复制本场链接',
                    icon: const Icon(Icons.link),
                    onPressed: () async {
                      try {
                        await services.actions.copy(
                          '${services.actions.webBaseUrl}#/detail/${event.noticeId}?session=${event.id}',
                        );
                        if (context.mounted) showMessage(context, '已复制本场链接。');
                      } catch (_) {
                        if (context.mounted) {
                          showMessage(context, '无法复制本场链接。', error: true);
                        }
                      }
                    },
                  ),
                if (origin != null) _origin(context, origin),
                if (event != null && event.status == 'active')
                  TextButton(
                    onPressed: () => openNoticeDetail(
                      context,
                      services,
                      hit.id,
                      sessionId: event.id,
                      actionId: signups.singleOrNull?.id,
                    ),
                    child: Text(event.registration == '无需报名' ? '参与方式' : '查看报名'),
                  ),
                if (event != null &&
                    action != null &&
                    scheduleActionable(action))
                  TextButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => FeedsScreen(
                          services: services,
                          sessionId: event.id,
                        ),
                      ),
                    ),
                    child: const Text('订阅本场'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CampusPreview extends StatefulWidget {
  const _CampusPreview({required this.hit, required this.services});
  final CampusHit hit;
  final AppServices services;
  @override
  State<_CampusPreview> createState() => _CampusPreviewState();
}

class _CampusPreviewState extends State<_CampusPreview> {
  late var _detail = _load();
  Future<({Notice notice, String body})> _load() async {
    final services = widget.services;
    final version = services.settings.profileVersion;
    final notice = await services.repository.detail(widget.hit.id);
    final clean = sanitizeNoticeContent(notice.cleanContent, notice.originUrl);
    final body = html.parseFragment(clean.html).text?.trim() ?? '';
    if (mounted && version == services.settings.profileVersion) {
      try {
        await services.settings.markRead(notice.id);
      } catch (_) {
        if (mounted) showMessage(context, '未能标记为已读。', error: true);
      }
    }
    return (notice: notice, body: body);
  }

  @override
  Widget build(BuildContext context) {
    final hit = widget.hit;
    final services = widget.services;
    return SafeArea(
      child: FractionallySizedBox(
        heightFactor: .85,
        child: Column(
          children: [
            ListTile(
              title: Text(
                hit.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${hit.source} · 发布：${publishDateLabel(hit.date)}',
              ),
              trailing: IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ),
            const Divider(),
            Expanded(
              child: FutureBuilder(
                future: _detail,
                builder: (context, snapshot) {
                  final notice = snapshot.data?.notice;
                  final summary = notice?.aiSummary.isNotEmpty == true
                      ? notice!.aiSummary
                      : hit.summary;
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text('摘要：${summary.isEmpty ? '暂无摘要' : summary}'),
                      const SizedBox(height: 12),
                      if (snapshot.hasError)
                        ErrorNotice(
                          message: '未能载入正文，请重试或打开原文。',
                          onRetry: () => setState(() => _detail = _load()),
                        )
                      else if (notice == null)
                        const LinearProgressIndicator(semanticsLabel: '正在加载正文')
                      else ...[
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: () =>
                                  createPersonalTask(context, services, notice),
                              child: const Text('编辑待办'),
                            ),
                            TextButton(
                              onPressed: () => perform(
                                context,
                                () => services.actions.shareNotice(notice),
                              ),
                              child: const Text('分享通知'),
                            ),
                          ],
                        ),
                        SelectableText(
                          snapshot.data!.body.isEmpty
                              ? '正文暂不可用。'
                              : snapshot.data!.body,
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
            Wrap(
              children: [
                if (hit.url != null)
                  TextButton(
                    onPressed: () => perform(
                      context,
                      () => services.actions.openUrl(hit.url!, trusted: true),
                    ),
                    child: const Text('原文'),
                  ),
                TextButton(
                  onPressed: () => openNoticeDetail(
                    context,
                    services,
                    hit.id,
                    sessionId: hit.session?.id,
                    actionId: hit.action?.id,
                  ),
                  child: const Text('完整详情'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MenuLabel extends StatelessWidget {
  const _MenuLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: Text(text)),
        const Icon(Icons.arrow_drop_down),
      ],
    ),
  );
}

class _KnowledgeScreen extends StatefulWidget {
  const _KnowledgeScreen({
    required this.services,
    this.relatedId,
    this.api,
    this.mode = DiscoveryMode.search,
    this.fallback,
  });
  final AppServices services;
  final DiscoveryApi? api;
  final DiscoveryMode mode;
  final CampusQuery? fallback;
  final String? relatedId;
  @override
  State<_KnowledgeScreen> createState() => _KnowledgeScreenState();
}

class _KnowledgeScreenState extends State<_KnowledgeScreen> {
  late final _query = TextEditingController(text: widget.fallback?.text);
  late final _api = widget.api ?? DiscoveryApi(widget.services.repository);
  DiscoveryMode get _mode => widget.mode;
  DiscoveryResult? _result;
  String? _error;
  bool _busy = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    if (widget.relatedId != null ||
        widget.fallback != null ||
        _mode != DiscoveryMode.search) {
      _search();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    if (widget.api == null) _api.close();
    super.dispose();
  }

  Future<void> _search() async {
    final seq = ++_request;
    final id = widget.relatedId;
    if (id == null) FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final result = id == null
          ? await _api.search(
              _mode,
              _query.text,
              sourceId: widget.fallback?.filters['sourceId'] ?? '',
              audience: widget.fallback?.filters['audience'] ?? '',
            )
          : await _api.related(id);
      if (mounted && seq == _request) setState(() => _result = result);
    } catch (error) {
      if (mounted && seq == _request) {
        setState(
          () => _error = error is ApiException
              ? error.message
              : '暂时无法读取发现结果，请检查网络或稍后重试。',
        );
      }
    } finally {
      if (mounted && seq == _request) setState(() => _busy = false);
    }
  }

  Widget _official(String url) => TextButton(
    onPressed: () => perform(
      context,
      () => widget.services.actions.openUrl(url, trusted: true),
    ),
    child: const Text('查看官网'),
  );

  Widget _hit(DiscoveryHit hit) => Card.outlined(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${hit.source} · ${publishDateLabel(hit.date)}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 8),
          Text(hit.title, style: Theme.of(context).textTheme.titleMedium),
          if (hit.deadline != null) Text('截止线索：${hit.deadline}'),
          if (hit.audience.isNotEmpty) Text('对象：${hit.audience}'),
          if (hit.places.isNotEmpty) Text('提及地点：${hit.places.join('、')}'),
          if (hit.reasons.isNotEmpty)
            Text(
              hit.reasons.join(' · '),
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
          if (hit.snippet.isNotEmpty)
            SelectableText(
              '${matchFieldNames[hit.field] ?? '原文'}摘录：${hit.snippet}',
            ),
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => _openNotice(context, widget.services, hit.id),
                child: const Text('通知详情'),
              ),
              if (widget.relatedId == null)
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DiscoveryScreen(
                        services: widget.services,
                        relatedId: hit.id,
                        api: _api,
                      ),
                    ),
                  ),
                  child: const Text('查看关联'),
                ),
              if (hit.url case final url?) _official(url),
            ],
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final related = widget.relatedId != null;
    return Scaffold(
      appBar: adaptivePageBar(
        context,
        title: Text(
          related
              ? '关联通知'
              : _mode == DiscoveryMode.search
              ? '知识检索'
              : _mode.label,
        ),
      ),
      body: _PageBody(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!related) ...[
              const Text('搜索词会发送到服务器，请勿输入个人隐私信息。'),
              if (widget.fallback case final fallback?) ...[
                const Text('知识检索只保留关键词、来源和对象。'),
                for (final key in const ['sourceId', 'audience'])
                  if (fallback.filters[key]?.isNotEmpty == true)
                    Text(campusCondition(key, fallback.filters[key]!)),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _query,
                maxLength: _mode == DiscoveryMode.search ? 160 : 80,
                decoration: InputDecoration(
                  labelText: _mode == DiscoveryMode.search
                      ? '检索词'
                      : '关键词（留空查看目录）',
                  suffixIcon: IconButton(
                    tooltip: '提交检索',
                    onPressed: _busy ? null : _search,
                    icon: const Icon(Icons.search),
                  ),
                ),
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search,
                onChanged: (_) => setState(() {
                  _request++;
                  _busy = false;
                  _result = null;
                  _error = null;
                }),
              ),
            ],
            Text(
              related
                  ? '关联通知可能适用不同政策，今年的安排请以新通知为准。'
                  : '报名资格和截止时间请以原文为准。文中提到的地点不一定是举办地。',
            ),
            if (_busy) const LinearProgressIndicator(semanticsLabel: '正在检索'),
            if (_error != null) ErrorNotice(message: _error!, onRetry: _search),
            if (_result case final result?) ...[
              if (result.truncated) const Text('只显示了部分结果，请缩小搜索范围。'),
              for (final note in result.notes) Text(note),
              if (result.groups.isEmpty)
                const EmptyNotice(icon: Icons.search_off, title: '没有匹配结果'),
              for (final group in result.groups) ...[
                const SizedBox(height: 20),
                Semantics(
                  header: true,
                  child: Text(
                    group.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (group.url case final url?) _official(url),
                if (group.hits.isEmpty) const Text('暂无记录'),
                for (final hit in group.hits) _hit(hit),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
