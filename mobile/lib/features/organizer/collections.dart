part of '../organizer.dart';

class FavoritesScreen extends StatelessWidget {
  const FavoritesScreen({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: _PageBody(child: SavedNotices(services: services)),
  );
}

class SavedNotices extends StatefulWidget {
  const SavedNotices({
    super.key,
    required this.services,
    this.important = false,
    this.readHistory = false,
  });
  final AppServices services;
  final bool important;
  final bool readHistory;

  @override
  State<SavedNotices> createState() => _SavedNoticesState();
}

class _SavedNoticesState extends State<SavedNotices> {
  static const int _pageSize = 50;

  /// One explicit scan round covers at most four pages.
  static const int _scanPages = 4;

  final Map<String, Notice> _notices = {};
  final Set<String> _loadedIds = {};
  final ScrollController _scroll = ScrollController();
  List<String> _allIds = [];
  List<String> _visibleIds = [];
  String? _folder;
  String? _error;
  String? _cacheMessage;
  List<String> _unavailable = [];
  final Set<String> _missingIds = {};
  bool _loading = false;
  int _sequence = 0;
  int? _profileVersion;
  Timer? _loadTimer;
  final _search = TextEditingController();
  final _selected = <String>{};
  bool _organizing = false;
  bool _busy = false;

  // Local-only workspace: archived ids, manual order and private notes.
  FavoritesWorkspace _favorites = const FavoritesWorkspace();
  bool _favoritesLoaded = false;
  String? _favoritesError;
  bool _showArchived = false;

  // Cross-page scan shared by search, the due filter and the export preview.
  String _mode = 'list';
  final Map<String, Notice> _index = {};
  String _query = '';
  int _scanned = 0;
  int _stale = 0;
  bool _scanning = false;
  int _scanToken = 0;

  // Offline pack state of the current page.
  Map<String, OfflineState> _packStates = const {};
  Set<String> _packMissing = const {};
  String? _packStatus;
  bool _packBusy = false;
  bool _packOnline = false;
  bool _packStop = false;
  String? _message;

  UserSettings get _settings => widget.services.settings;

  PersonalWorkspace get _workspace =>
      PersonalWorkspace(widget.services.store, _settings);

  bool get _isFavorites => !widget.important && !widget.readHistory;

  List<String> get _sourceIds => widget.important
      ? _settings.value.importantIds
      : widget.readHistory
      ? _settings.value.readIds.reversed.toList()
      : _settings.value.starredIds;

  Map<String, int> get _pinnedRank => {
    for (var i = 0; i < _settings.value.pinnedIds.length; i++)
      _settings.value.pinnedIds[i]: i + 1,
  };

  String get _folderName => _folder == null
      ? '全部'
      : _settings.value.folders
                .where((folder) => folder.id == _folder)
                .firstOrNull
                ?.name ??
            '全部';

  /// Cloud pins win; the local ranking only orders the rest.
  int _priority(String a, String b) {
    final pinnedA = _pinnedRank[a] ?? 0;
    final pinnedB = _pinnedRank[b] ?? 0;
    if (pinnedA != pinnedB) return pinnedB.compareTo(pinnedA);
    final rank = _favorites.rank;
    return (rank[a] ?? rank.length).compareTo(rank[b] ?? rank.length);
  }

  List<String> _stableSort(List<String> ids) {
    final indexed = [for (var i = 0; i < ids.length; i++) (i, ids[i])];
    indexed.sort((a, b) {
      final order = _priority(a.$2, b.$2);
      return order != 0 ? order : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  /// Every favorite, newest first, with pins and the local ranking applied.
  List<String> _rankedAllIds() {
    final ids = _settings.value.starredIds.reversed.toList();
    if (_pinnedRank.isEmpty && _favorites.order.isEmpty) return ids;
    return _stableSort(ids);
  }

  List<String> _computeVisible() {
    final preferences = _settings.value;
    final ids = _sourceIds.where((id) {
      if (!_isFavorites) return true;
      if (_favorites.archived.contains(id) != _showArchived) return false;
      if (_folder == null) return true;
      return (preferences.starredFolderMap[id] ?? 'default') == _folder;
    }).toList();
    if (!_isFavorites) return ids;
    final reversed = ids.reversed.toList();
    if (_pinnedRank.isEmpty && _favorites.order.isEmpty) return reversed;
    return _stableSort(reversed);
  }

  @override
  void initState() {
    super.initState();
    _settings.addListener(_settingsChanged);
    _scroll.addListener(_scrollChanged);
    _settingsChanged(debounce: false);
  }

  @override
  void dispose() {
    _sequence++;
    _scanToken++;
    _loadTimer?.cancel();
    _scroll.dispose();
    _search.dispose();
    _settings.removeListener(_settingsChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(SavedNotices oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.services != widget.services ||
        oldWidget.important != widget.important ||
        oldWidget.readHistory != widget.readHistory) {
      oldWidget.services.settings.removeListener(_settingsChanged);
      _settings.addListener(_settingsChanged);
      _profileVersion = null;
      _settingsChanged(debounce: false);
    }
  }

  void _resetScan() {
    _scanToken++;
    _scanning = false;
    _mode = 'list';
    _scanned = 0;
    _stale = 0;
    _query = '';
    _index.clear();
  }

  void _settingsChanged({bool debounce = true}) {
    if (_profileVersion != _settings.profileVersion ||
        !_settings.profileReady) {
      _profileVersion = _settings.profileVersion;
      _sequence++;
      _loadTimer?.cancel();
      _loadedIds.clear();
      _notices.clear();
      _visibleIds = [];
      _allIds = [];
      _folder = null;
      _search.clear();
      _selected.clear();
      _organizing = _busy = false;
      _unavailable = [];
      _missingIds.clear();
      _loading = false;
      _error = _cacheMessage = null;
      _resetScan();
      _favorites = const FavoritesWorkspace();
      _favoritesLoaded = false;
      _favoritesError = null;
      _showArchived = false;
      _packStates = const {};
      _packMissing = const {};
      _packStatus = null;
      _packBusy = _packOnline = _packStop = false;
      _message = null;
      debounce = false;
      if (!_settings.profileReady) {
        setState(() {});
        return;
      }
    }
    final folderMissing =
        _folder != null &&
        !_settings.value.folders.any((folder) => folder.id == _folder);
    if (folderMissing) _folder = null;
    final ids = _sourceIds;
    if (_isFavorites && !_favoritesLoaded) {
      _favoritesLoaded = true;
      unawaited(_loadFavorites());
    }
    final visible = _computeVisible();
    if (folderMissing ||
        _visibleIds.isEmpty && visible.isNotEmpty ||
        !listEquals(ids, _allIds)) {
      _allIds = [...ids];
      _updateWindow(visible, debounce: debounce);
    } else if (!listEquals(visible, _visibleIds)) {
      _updateWindow(visible, debounce: debounce);
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadFavorites() async {
    final workspace = _workspace;
    if (!workspace.active) return;
    try {
      final data = await workspace.favorites();
      if (!mounted || !workspace.active) return;
      setState(() {
        _favorites = data;
        _favoritesError = null;
      });
      final visible = _computeVisible();
      if (!listEquals(visible, _visibleIds)) {
        _updateWindow(visible, debounce: true);
      }
    } catch (_) {
      if (!mounted || !workspace.active) return;
      setState(() => _favoritesError = '无法读取本机备注、顺序和归档，请检查本机存储。');
    }
  }

  void _updateWindow(List<String> next, {bool debounce = false}) {
    _sequence++;
    _resetScan();
    final previous = _visibleIds.toSet();
    final current = next.toSet();
    for (final id in previous.difference(current)) {
      _notices.remove(id);
      _loadedIds.remove(id);
    }
    _visibleIds = next;
    _selected.retainAll(current);
    if (_loadedIds.isEmpty && next.isNotEmpty) {
      _loadedIds.addAll(next.take(_pageSize));
    } else {
      _loadedIds.addAll(current.difference(previous).take(_pageSize));
    }
    _notices.removeWhere((id, _) => !_loadedIds.contains(id));
    _unavailable = _unavailable.where(_loadedIds.contains).toList();
    _missingIds.removeWhere((id) => !_loadedIds.contains(id));
    if (mounted) setState(() {});
    if (debounce) {
      _loadTimer?.cancel();
      _loadTimer = Timer(const Duration(milliseconds: 250), () {
        if (mounted) _loadWindow();
      });
    } else {
      _loadWindow();
    }
  }

  void _selectFolder(String? folder) {
    setState(() {
      _folder = folder;
      _selected.clear();
      _loadedIds.clear();
      _notices.clear();
      _unavailable = [];
      _message = null;
    });
    _updateWindow(_computeVisible());
  }

  void _toggleArchived() {
    setState(() {
      _showArchived = !_showArchived;
      _selected.clear();
      _loadedIds.clear();
      _notices.clear();
      _unavailable = [];
      _message = null;
    });
    _updateWindow(_computeVisible());
  }

  void _scrollChanged() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 300) {
      _loadNextPage();
    }
  }

  Future<void> _loadNextPage() async {
    if (_loading || _mode != 'list') return;
    final next = _visibleIds
        .where((id) => !_loadedIds.contains(id))
        .take(_pageSize)
        .toList();
    if (next.isEmpty) return;
    _loadedIds.addAll(next);
    setState(() {});
    await _loadWindow();
  }

  int get _unloadedCount =>
      _visibleIds.where((id) => !_loadedIds.contains(id)).length;

  Future<void> _refresh() => _loadWindow(refresh: true);

  Future<void> _loadWindow({bool refresh = false}) async {
    _loadTimer?.cancel();
    if (!_settings.profileReady) return;
    if (_loadedIds.isEmpty) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
          _unavailable = [];
          _cacheMessage = null;
        });
      }
      return;
    }
    final request = ++_sequence;
    bool current() =>
        mounted &&
        request == _sequence &&
        _settings.profileReady &&
        _profileVersion == _settings.profileVersion;
    final repository = widget.services.repository;
    final ids = _visibleIds.where(_loadedIds.contains).toList();
    final unavailable = _unavailable.toSet();
    setState(() {
      _loading = true;
      _error = null;
    });
    final errors = <String>{};
    var staleCount = 0;
    final query = <String>[];
    for (final id in ids) {
      if (!_notices.containsKey(id) && !unavailable.contains(id)) {
        try {
          final cached = await repository.cachedNotice(id);
          if (!current()) return;
          if (cached != null) {
            _notices[id] = cached.value;
            if (cached.metadata.stale) staleCount++;
          }
        } catch (error) {
          if (!current()) return;
          if (errors.isEmpty) errors.add('无法读取离线通知。');
        }
      }
      // Pagination only requests new uncached items. A user refresh must
      // verify the whole loaded window, even when all rows are on disk.
      if (refresh || !_notices.containsKey(id) && !unavailable.contains(id)) {
        query.add(id);
      }
    }
    if (!current()) return;
    if (_notices.isNotEmpty && query.isNotEmpty) {
      setState(() => _cacheMessage = '正在更新通知，暂时显示本地内容…');
    }
    var updated = 0;
    var missing = 0;
    var unknown = 0;
    final limit = repository.batchSizeLimit;
    for (var start = 0; start < query.length; start += limit) {
      final end = start + limit;
      final chunk = query.sublist(
        start,
        end > query.length ? query.length : end,
      );
      try {
        final result = await repository.batch(chunk, light: true);
        if (!current()) return;
        updated += result.updateSummaries(_notices);
        missing += result.missing.length;
        unknown += result.unknown.length;
        _missingIds
          ..removeAll(chunk)
          ..addAll(result.missing);
        setState(() {});
      } catch (error) {
        if (!current()) return;
        errors.add('通知加载失败，请重试。');
      }
    }
    if (unknown > 0) errors.add('有 $unknown 条通知暂时无法更新。');
    setState(() {
      _loading = false;
      _error = errors.isEmpty ? null : errors.join('\n');
      _unavailable = ids.where((id) => !_notices.containsKey(id)).toList();
      final preserved = _notices.length - updated;
      final messages = [
        if (missing > 0) '$missing 条通知已下线，记录仍保留。',
        if (preserved > 0)
          '显示 $preserved 条本地记录，可能已过时。${staleCount > 0 ? '其中 $staleCount 条已超过 30 天未更新。' : ''}',
      ];
      _cacheMessage = messages.isEmpty ? null : messages.join('\n');
    });
    unawaited(_refreshPackStates());
  }

  /// Displayed cards: the loaded window, or the scan matches.
  List<Notice> get _visible {
    if (_mode != 'list') return _matches;
    final cards = _visibleIds
        .where(_loadedIds.contains)
        .map((id) => _notices[id])
        .whereType<Notice>()
        .toList();
    if (!_isFavorites) {
      final tags = _settings.value.customTags;
      return cards
          .where(
            (notice) =>
                matchesSaved(notice, _search.text, tags[notice.id] ?? const []),
          )
          .toList();
    }
    final indexed = [for (var i = 0; i < cards.length; i++) (i, cards[i])];
    indexed.sort((a, b) {
      final byPriority = _priority(a.$2.id, b.$2.id);
      if (byPriority != 0) return byPriority;
      final byDate = comparePublishDates(b.$2.publishDate, a.$2.publishDate);
      if (byDate != 0) return byDate;
      final byId = a.$2.id.compareTo(b.$2.id);
      return byId != 0 ? byId : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  List<Notice> get _matches {
    final result = <Notice>[];
    final due = <(Notice, DeadlinePoint)>[];
    final today = beijingDay();
    for (final id in _visibleIds) {
      final card = _index[id];
      if (card == null) continue;
      if (_mode == 'due') {
        final point = urgentDeadlinePoint(card, today: today);
        if (point != null) due.add((card, point));
        continue;
      }
      if (_mode == 'search' && _query.isNotEmpty) {
        final tags = _settings.value.customTags[id] ?? const [];
        if (!matchesSaved(
          card,
          _query,
          tags,
          note: _favorites.note(noticeNoteKey(id)),
        )) {
          continue;
        }
      }
      result.add(card);
    }
    if (_mode != 'due') return result;
    due.sort((a, b) => compareDeadlinePoints(a.$2, b.$2));
    return [for (final entry in due) entry.$1];
  }

  /// Ids that were requested but have no card: they may be gone or offline.
  List<String> get _actionableIds {
    if (_mode == 'list') return _unavailable;
    return _visibleIds
        .take(_scanned)
        .where((id) => !_index.containsKey(id))
        .toList();
  }

  List<String> get _pageIds => [
    for (final notice in _visible) notice.id,
    ..._actionableIds,
  ];

  int get _cachedCount => _packStates.values
      .where(
        (state) =>
            state == OfflineState.cached || state == OfflineState.outdated,
      )
      .length;

  Future<void> _refreshPackStates() async {
    if (!_isFavorites) return;
    final workspace = _workspace;
    if (!workspace.active) return;
    final cards = {for (final notice in _visible) notice.id: notice};
    try {
      final states = await workspace.offlineStates(_pageIds, cards: cards);
      if (!mounted || !workspace.active) return;
      setState(() => _packStates = states);
    } catch (_) {
      // A failed inspection keeps the previous state instead of hiding cards.
    }
  }

  Future<void> _startScan(String mode) async {
    if (_busy || _packBusy || _visibleIds.isEmpty) return;
    _resetScan();
    setState(() {
      _mode = mode;
      _query = _search.text.trim().toLowerCase();
      _selected.clear();
      _message = null;
    });
    await _scan();
  }

  void _cancelScan() {
    _scanToken++;
    if (mounted) setState(() => _scanning = false);
  }

  void _exitScan() {
    setState(() {
      _resetScan();
      _selected.clear();
    });
  }

  Future<void> _scan() async {
    if (_scanning || _mode == 'list') return;
    final token = ++_scanToken;
    final ids = _visibleIds;
    final stop = _scanned + _pageSize * _scanPages;
    final end = stop > ids.length ? ids.length : stop;
    setState(() => _scanning = true);
    try {
      while (_scanned < end) {
        final page = ids.skip(_scanned).take(_pageSize).toList();
        if (page.isEmpty) break;
        try {
          final result = await widget.services.repository.batch(
            page,
            light: true,
          );
          if (token != _scanToken || !mounted) return;
          final allowed = page.toSet();
          for (final notice in result.found) {
            if (allowed.contains(notice.id)) {
              _index[notice.id] = lightFavoriteCard(notice);
            }
          }
        } catch (_) {
          if (token != _scanToken || !mounted) return;
          // Failed pages stay visible in the unloaded count.
        }
        for (final id in page.where((id) => !_index.containsKey(id))) {
          if (token != _scanToken || !mounted) return;
          try {
            final cached = await widget.services.repository.cachedNotice(id);
            if (cached == null || cached.value.id != id) continue;
            _index[id] = lightFavoriteCard(cached.value);
            _stale++;
          } catch (_) {
            // An unreadable cache row is not evidence of removal.
          }
        }
        if (token != _scanToken || !mounted) return;
        _scanned += page.length;
        setState(() {});
      }
    } finally {
      if (token == _scanToken && mounted) {
        setState(() => _scanning = false);
        unawaited(_refreshPackStates());
      }
    }
  }

  Future<void> _editNote(String key) async {
    final text = await _askNote(context, _favorites.note(key));
    if (text == null || !mounted) return;
    final workspace = _workspace;
    await perform(context, () async {
      final data = await workspace.setFavoriteNote(key, text);
      if (mounted && workspace.active) setState(() => _favorites = data);
    });
  }

  Future<void> _adjustOrder(String id, int to) async {
    if (_mode != 'list' || _busy || _packBusy) return;
    if (_pinnedRank.containsKey(id)) return;
    final order = [for (final notice in _visible) notice.id];
    final from = order.indexOf(id);
    if (from < 0 || to < 0 || to >= order.length || from == to) return;
    if (_pinnedRank.containsKey(order[to])) return;
    order.removeAt(from);
    order.insert(to, id);
    final displayed = order.toSet();
    var next = 0;
    final ids = [
      for (final item in _rankedAllIds())
        displayed.contains(item) ? order[next++] : item,
    ];
    final workspace = _workspace;
    await perform(context, () async {
      final data = await workspace.reorderFavorites(ids);
      if (!mounted || !workspace.active) return;
      setState(() {
        _favorites = data;
        _message = '已移到本页第 ${to + 1} 位';
      });
    });
  }

  Future<void> _exportFolder(String kind) async {
    final cards = _matches;
    if (cards.isEmpty) return;
    final actions = widget.services.actions;
    await perform(context, () async {
      if (kind == 'md') {
        final text = favoritesMarkdown(
          _folderName,
          cards,
          detailUrl: actions.noticeUrl,
        );
        await exportFavoritesMarkdown(text);
        if (mounted) setState(() => _message = '已请求导出 ${cards.length} 条收藏');
        return;
      }
      final plan = favoritesIcsPlan(cards, detailUrl: actions.noticeUrl);
      if (plan.events.isEmpty) {
        if (mounted) setState(() => _message = '暂无有效日期，未生成日历。');
        return;
      }
      await actions.exportEvents(
        plan.events,
        fileName: 'notifai-favorites.ics',
      );
      if (mounted) {
        setState(
          () => _message =
              '已请求导出 ${plan.events.length} 项日历，跳过 ${plan.skipped} 条无日期通知',
        );
      }
    });
  }

  Future<void> _runPack({required bool online}) async {
    if (_packBusy || _busy) return;
    final ids = _selected.isNotEmpty ? _selected.toList() : _pageIds;
    if (ids.isEmpty) return;
    final workspace = _workspace;
    setState(() {
      _packBusy = true;
      _packOnline = online;
      _packStop = false;
      _packStatus = '正在保存正文：0 / ${ids.length}';
    });
    try {
      await perform(context, () async {
        if (!online) {
          final count = await workspace.download(
            widget.services.repository,
            ids.toSet(),
          );
          if (!mounted || !workspace.active) return;
          setState(
            () => _packStatus = count == ids.length
                ? '已保存 $count 条通知。'
                : '已保存 $count 条，另有 ${ids.length - count} 条未能保存。',
          );
          return;
        }
        final targets = ids.take(offlineRunLimit).toList();
        final result = await workspace.refreshOffline(
          widget.services.repository,
          targets,
          onProgress: (done, total) {
            if (mounted) {
              setState(() => _packStatus = '正在更新正文：$done / $total');
            }
          },
          isStopped: () => _packStop,
        );
        if (!mounted || !workspace.active) return;
        setState(() {
          _packMissing = result.missing;
          _packStatus = result.stopped
              ? '操作已停止，已完成的更改保留。'
              : '正文保存：成功 ${result.saved} 条，失败 ${result.failed} 条';
        });
      });
    } finally {
      if (mounted && workspace.active) {
        setState(() {
          _packBusy = false;
          _packOnline = false;
          _packStop = false;
        });
        unawaited(_refreshPackStates());
      }
    }
  }

  void _stopPack() {
    setState(() {
      _packStop = true;
      _packStatus = '操作已停止，已完成的更改保留。';
    });
  }

  Future<void> _batch(String action) async {
    if (_busy || _packBusy) return;
    final ids = {..._selected};
    if (ids.isEmpty) return;
    final workspace = _workspace;
    setState(() => _busy = true);
    try {
      await perform(context, () async {
        if (action == 'export') {
          final rows = _visible.where((n) => ids.contains(n.id)).toList();
          await _exportSelected(context, workspace, rows);
          return;
        }
        if (action == 'download') {
          final count = await workspace.download(
            widget.services.repository,
            ids,
          );
          if (mounted) {
            showMessage(
              context,
              count == ids.length
                  ? '已保存 $count 条通知。'
                  : '已保存 $count 条，另有 ${ids.length - count} 条未能保存。',
            );
          }
          return;
        }
        if (action == 'archive' || action == 'restore') {
          final data = await workspace.archiveFavorites(
            ids,
            archived: action == 'archive',
          );
          if (!mounted || !workspace.active) return;
          setState(() {
            _favorites = data;
            _selected.clear();
            _message =
                '已${action == 'archive' ? '归档' : '恢复'} ${ids.length} 条收藏';
          });
          _updateWindow(_computeVisible());
          return;
        }
        final remove = action == 'remove';
        if (!await _confirm(
              context,
              remove ? '取消 ${ids.length} 条收藏？' : '移动 ${ids.length} 条收藏？',
              '账号模式下此操作会同步。不影响已保存的离线副本。',
            ) ||
            !mounted ||
            !workspace.active) {
          return;
        }
        final current = _settings.value;
        final folders = {...current.starredFolderMap};
        if (remove) {
          folders.removeWhere((id, _) => ids.contains(id));
        } else {
          final folderId = action.substring('folder:'.length);
          if (!current.folders.any((f) => f.id == folderId)) {
            throw StateError('收藏夹已删除');
          }
          for (final id in current.starredIds.where(ids.contains)) {
            folders[id] = folderId;
          }
        }
        await _settings.update(
          current.copyWith(
            starredFolderMap: folders,
            starredIds: remove
                ? current.starredIds.where((id) => !ids.contains(id)).toList()
                : current.starredIds,
          ),
        );
        if (mounted && workspace.active) {
          setState(() {
            _selected.clear();
            _organizing = false;
            _message = '已${remove ? '取消收藏' : '移动'} ${ids.length} 条收藏';
          });
        }
      });
    } finally {
      if (mounted && workspace.active) setState(() => _busy = false);
    }
  }

  Widget _preview() {
    final total = _visibleIds.length;
    final unloaded = _scanned - _index.length;
    final title = switch (_mode) {
      'due' => '未来 7 天截止',
      'export' => '导出预览',
      _ => '搜索结果',
    };
    final exportReady = !_scanning && _matches.isNotEmpty && _scanned >= total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$title：${_matches.length} 条 · 已检索 $_scanned/$total'
          '${_stale > 0 ? ' · 缓存 $_stale 条' : ''}'
          '${unloaded > 0 ? ' · $unloaded 条未加载，可能已失效或网络不可用' : ''}',
        ),
        Wrap(
          spacing: 8,
          children: [
            if (_scanning)
              TextButton(onPressed: _cancelScan, child: const Text('停止检索'))
            else if (_scanned < total)
              TextButton(onPressed: _scan, child: const Text('继续检索')),
            TextButton(onPressed: _exitScan, child: const Text('退出预览')),
          ],
        ),
        if (_mode == 'export') ...[
          const Text('仅导出已加载通知，不含私密备注。日历优先使用截止日，无截止日时使用发布日期。'),
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: exportReady ? () => _exportFolder('ics') : null,
                child: const Text('导出 ICS'),
              ),
              TextButton(
                onPressed: exportReady ? () => _exportFolder('md') : null,
                child: const Text('导出 Markdown'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _organizer() {
    final ids = _pageIds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('批量整理', style: Theme.of(context).textTheme.titleMedium),
        const Text('归档、排序和备注只保存在本机。置顶优先，可拖动或用按钮调整本页顺序。'),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: _busy || _scanning || ids.isEmpty
                  ? null
                  : () => setState(() {
                      if (_selected.isNotEmpty &&
                          _selected.length == ids.length) {
                        _selected.clear();
                      } else {
                        _selected
                          ..clear()
                          ..addAll(ids);
                      }
                    }),
              child: Text(
                _selected.isNotEmpty && _selected.length == ids.length
                    ? '取消全选'
                    : '全选本页',
              ),
            ),
            PopupMenuButton<String>(
              enabled: !_busy && !_packBusy && _selected.isNotEmpty,
              onSelected: _batch,
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'download', child: Text('保存到离线包')),
                const PopupMenuItem(value: 'export', child: Text('导出所选')),
                if (!_settings.readOnly) ...[
                  for (final folder in _settings.value.folders)
                    PopupMenuItem(
                      value: 'folder:${folder.id}',
                      child: Text('移至 ${folder.name}'),
                    ),
                  PopupMenuItem(
                    value: _showArchived ? 'restore' : 'archive',
                    child: Text(_showArchived ? '恢复归档' : '批量归档'),
                  ),
                  const PopupMenuItem(value: 'remove', child: Text('取消收藏')),
                ],
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text('操作（${_selected.length}）'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('离线阅读', style: Theme.of(context).textTheme.titleMedium),
        Text(
          '本页已缓存正文 $_cachedCount/${ids.length}。每次最多保存 $offlineRunLimit 条，'
          '可翻页继续。不含远程图片和附件。',
        ),
        Wrap(
          spacing: 8,
          children: [
            if (_packBusy && _packOnline)
              TextButton(onPressed: _stopPack, child: const Text('停止操作'))
            else ...[
              TextButton(
                onPressed: _busy || _scanning || _loading || ids.isEmpty
                    ? null
                    : () => _runPack(online: false),
                child: Text(_selected.isNotEmpty ? '保存所选离线包' : '保存本页离线包'),
              ),
              TextButton(
                onPressed: _busy || _scanning || _loading || ids.isEmpty
                    ? null
                    : () => _runPack(online: true),
                child: const Text('联网更新'),
              ),
            ],
          ],
        ),
        if (_packStatus != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(_packStatus!),
          ),
      ],
    );
  }

  Widget _tools() {
    final folderNote = _favorites.note(folderNoteKey(_folder));
    final canScan = !_busy && !_packBusy && _visibleIds.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: TextField(
                controller: _search,
                enabled: !_busy && !_packBusy,
                onSubmitted: (_) {
                  if (canScan) _startScan('search');
                },
                decoration: InputDecoration(
                  labelText: '收藏夹内搜索',
                  hintText: '标题、来源、摘要、事项、标签或备注',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() {
                            _search.clear();
                            if (_mode == 'search') _exitScan();
                          }),
                        ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: canScan ? () => _startScan('search') : null,
              child: const Text('搜索'),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton.icon(
              onPressed: canScan
                  ? () => _mode == 'due' ? _exitScan() : _startScan('due')
                  : null,
              icon: const Icon(Icons.event_available_outlined),
              label: Text(_mode == 'due' ? '退出截止筛选' : '未来 7 天截止'),
            ),
            TextButton.icon(
              onPressed: _busy || _packBusy ? null : _toggleArchived,
              icon: const Icon(Icons.archive_outlined),
              label: Text(_showArchived ? '返回未归档' : '已归档'),
            ),
            TextButton.icon(
              onPressed: _busy ? null : () => _editNote(folderNoteKey(_folder)),
              icon: const Icon(Icons.edit_note),
              label: const Text('收藏夹备注'),
            ),
            TextButton.icon(
              onPressed: canScan ? () => _startScan('export') : null,
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('导出收藏夹'),
            ),
            TextButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _OfflineScreen(widget.services),
                ),
              ),
              icon: const Icon(Icons.offline_pin_outlined),
              label: const Text('离线收藏包'),
            ),
            TextButton(
              onPressed: _busy || _packBusy
                  ? null
                  : () => setState(() {
                      _organizing = !_organizing;
                      _selected.clear();
                    }),
              child: Text(_organizing ? '结束整理' : '批量整理与离线'),
            ),
          ],
        ),
        if (folderNote.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(folderNote),
          ),
        if (_mode != 'list')
          Padding(padding: const EdgeInsets.only(top: 12), child: _preview()),
        if (_organizing)
          Padding(padding: const EdgeInsets.only(top: 12), child: _organizer()),
        if (_busy) const LinearProgressIndicator(),
      ],
    );
  }

  Widget _unavailableRows() {
    final ids = _actionableIds;
    if (ids.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('以下通知可能已失效或网络不可用，请重试后再整理。'),
          for (final id in ids)
            Row(
              children: [
                if (_organizing)
                  Checkbox(
                    value: _selected.contains(id),
                    semanticLabel: '选择 $id',
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(id);
                            } else {
                              _selected.remove(id);
                            }
                          }),
                  ),
                Expanded(child: Text(id)),
                TextButton(
                  onPressed: () => _openNotice(context, widget.services, id),
                  child: const Text('查看详情'),
                ),
                TextButton(
                  onPressed: _busy || _settings.readOnly
                      ? null
                      : () => perform(context, () => _settings.unfavorite(id)),
                  child: const Text('取消收藏'),
                ),
              ],
            ),
          TextButton.icon(
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
            label: const Text('重试加载通知'),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    final preferences = _settings.value;
    final visible = _visible;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.readHistory)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text('${_allIds.length} 条已读记录 · 本机缓存可离线查看'),
          ),
        if (_isFavorites) ...[
          _tools(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('全部收藏夹'),
                selected: _folder == null,
                onSelected: (_) => _selectFolder(null),
              ),
              for (final folder in preferences.folders)
                ChoiceChip(
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 240),
                    child: Text(folder.name),
                  ),
                  selected: _folder == folder.id,
                  onSelected: (_) => _selectFolder(folder.id),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '${_showArchived ? '已归档' : '未归档'} · '
            '${_mode == 'list' ? _visibleIds.length : _matches.length} 条',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (_message != null || _packStatus != null)
            Text([?_message, ?_packStatus].join(' ')),
          if (_packBusy) const Text('切换收藏夹会停止操作，已完成的更改会保留。'),
          if (_favoritesError != null)
            Text(
              _favoritesError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
        if (_loading)
          const LinearProgressIndicator(semanticsLabel: '正在更新已保存通知'),
        if (_error != null)
          ErrorNotice(message: _error!, onRetry: _loading ? null : _refresh),
        if (_cacheMessage != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(_cacheMessage!),
          ),
        if (_isFavorites) _unavailableRows(),
        if (_allIds.isEmpty)
          EmptyNotice(
            icon: widget.important
                ? Icons.flag_outlined
                : widget.readHistory
                ? Icons.history
                : Icons.bookmark_border,
            title: widget.important
                ? '还没有重要通知'
                : widget.readHistory
                ? '还没有阅读记录'
                : '还没有收藏',
            message: widget.important
                ? '在通知详情中选择“标记重要”。'
                : widget.readHistory
                ? '打开通知详情后会记录已读状态。'
                : '点击通知上的星标即可收藏。',
          )
        else if (_mode != 'list' && visible.isEmpty)
          Text(
            _scanning
                ? '正在检索…'
                : _scanned > _index.length
                ? '部分收藏未加载，已加载的通知中暂无匹配项'
                : _scanned < _visibleIds.length
                ? '暂未找到匹配的通知，可继续检索'
                : '暂无匹配的通知',
          )
        else if (!_isFavorites &&
            _search.text.isNotEmpty &&
            visible.isEmpty &&
            !_loading)
          const Text('已加载的收藏中没有匹配项。')
        else if (visible.isEmpty && !_loading)
          EmptyNotice(
            icon: Icons.folder_open_outlined,
            title: _folder != null ? '这个收藏夹暂无收藏' : '暂时无法显示通知',
            message: _folder != null ? '试试其他收藏夹。' : '请稍后重试。',
          ),
      ],
    );
  }

  Widget _favoriteItem(Notice notice, int index, List<Notice> visible) {
    final state = _packStates[notice.id];
    final note = _favorites.note(noticeNoteKey(notice.id));
    final pinned = _pinnedRank.containsKey(notice.id);
    final canReorder =
        _organizing && _mode == 'list' && !pinned && !_busy && !_packBusy;
    final base = NoticeCard(notice: notice, services: widget.services);
    final card = !canReorder
        ? base
        : DragTarget<String>(
            onWillAcceptWithDetails: (details) =>
                details.data != notice.id &&
                !_pinnedRank.containsKey(notice.id),
            onAcceptWithDetails: (details) => _adjustOrder(details.data, index),
            builder: (context, candidate, rejected) => Draggable<String>(
              data: notice.id,
              feedback: Material(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(notice.title),
                  ),
                ),
              ),
              child: base,
            ),
          );
    final gone =
        _missingIds.contains(notice.id) || _packMissing.contains(notice.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(state?.label ?? '检查缓存中'),
              if (gone)
                Text(
                  '原通知可能已失效',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              TextButton.icon(
                onPressed: _busy
                    ? null
                    : () => _editNote(noticeNoteKey(notice.id)),
                icon: const Icon(Icons.edit_note),
                label: const Text('备注'),
              ),
              if (_organizing) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      value: _selected.contains(notice.id),
                      semanticLabel: '选择 ${notice.title}',
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                              if (value == true) {
                                _selected.add(notice.id);
                              } else {
                                _selected.remove(notice.id);
                              }
                            }),
                    ),
                    const Text('选择'),
                  ],
                ),
                if (canReorder) ...[
                  IconButton(
                    tooltip: '上移 ${notice.title}',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    icon: const Icon(Icons.arrow_upward),
                    onPressed:
                        index == 0 ||
                            _pinnedRank.containsKey(visible[index - 1].id)
                        ? null
                        : () => _adjustOrder(notice.id, index - 1),
                  ),
                  IconButton(
                    tooltip: '下移 ${notice.title}',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    icon: const Icon(Icons.arrow_downward),
                    onPressed: index == visible.length - 1
                        ? null
                        : () => _adjustOrder(notice.id, index + 1),
                  ),
                ],
              ],
            ],
          ),
        ),
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(note),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_settings.profileReady) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Text('账号偏好尚未加载，请在“我的”中核对登录状态后重试。'),
      );
    }
    final visible = _visible;
    final hasMore = _mode == 'list' && _unloadedCount > 0;
    if (widget.important) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          for (final notice in visible)
            NoticeCard(notice: notice, services: widget.services),
          if (hasMore)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: OutlinedButton(
                onPressed: _loading ? null : _loadNextPage,
                child: Text('继续加载重要通知（还有 $_unloadedCount 条）'),
              ),
            ),
          if (_allIds.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _loading ? null : _refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('刷新重要通知'),
              ),
            ),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        itemCount: visible.length + 1 + (hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == 0) return _header();
          if (index > visible.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: OutlinedButton(
                onPressed: _loading ? null : _loadNextPage,
                child: Text('继续加载（还有 $_unloadedCount 条）'),
              ),
            );
          }
          final notice = visible[index - 1];
          if (!_isFavorites) {
            return NoticeCard(notice: notice, services: widget.services);
          }
          return _favoriteItem(notice, index - 1, visible);
        },
      ),
    );
  }
}

Future<String?> _askNote(BuildContext context, String initial) =>
    showDialog<String>(
      context: context,
      builder: (context) => _NoteDialog(initial: initial),
    );

class _NoteDialog extends StatefulWidget {
  const _NoteDialog({required this.initial});
  final String initial;

  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('编辑本机备注'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: favoriteNoteLimit,
      minLines: 3,
      maxLines: 6,
      decoration: const InputDecoration(
        labelText: '私密备注',
        helperText: '仅存本机，不会同步、分享或导出。清空后保存即可删除。',
        helperMaxLines: 3,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('保存备注'),
      ),
    ],
  );
}
