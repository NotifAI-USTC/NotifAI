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
  final Map<String, Notice> _notices = {};
  final Set<String> _loadedIds = {};
  final ScrollController _scroll = ScrollController();
  List<String> _allIds = [];
  List<String> _visibleIds = [];
  String? _folder;
  String? _error;
  String? _cacheMessage;
  List<String> _unavailable = [];
  bool _loading = false;
  int _sequence = 0;
  int? _profileVersion;
  Timer? _loadTimer;

  UserSettings get _settings => widget.services.settings;

  List<String> get _sourceIds => widget.important
      ? _settings.value.importantIds
      : widget.readHistory
      ? _settings.value.readIds.reversed.toList()
      : _settings.value.starredIds;

  List<String> _computeVisible() {
    final preferences = _settings.value;
    return _sourceIds
        .where(
          (id) =>
              widget.important ||
              widget.readHistory ||
              _folder == null ||
              (preferences.starredFolderMap[id] ?? 'default') == _folder,
        )
        .toList();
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
    _loadTimer?.cancel();
    _scroll.dispose();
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

  void _settingsChanged({bool debounce = true}) {
    if (_profileVersion != _settings.profileVersion || !_settings.profileReady) {
      _profileVersion = _settings.profileVersion;
      _sequence++;
      _loadTimer?.cancel();
      _loadedIds.clear();
      _notices.clear();
      _visibleIds = [];
      _allIds = [];
      _folder = null;
      _unavailable = [];
      _loading = false;
      _error = _cacheMessage = null;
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

  void _updateWindow(List<String> next, {bool debounce = false}) {
    _sequence++;
    final previous = _visibleIds.toSet();
    final current = next.toSet();
    for (final id in previous.difference(current)) {
      _notices.remove(id);
      _loadedIds.remove(id);
    }
    _visibleIds = next;
    if (_loadedIds.isEmpty && next.isNotEmpty) {
      _loadedIds.addAll(next.take(_pageSize));
    } else {
      _loadedIds.addAll(current.difference(previous).take(_pageSize));
    }
    _notices.removeWhere((id, _) => !_loadedIds.contains(id));
    _unavailable = _unavailable.where(_loadedIds.contains).toList();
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
      _loadedIds.clear();
      _notices.clear();
      _unavailable = [];
    });
    _updateWindow(_computeVisible());
  }

  void _scrollChanged() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 300) {
      _loadNextPage();
    }
  }

  Future<void> _loadNextPage() async {
    if (_loading) return;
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
    bool current() => mounted && request == _sequence && _settings.profileReady &&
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
          if (errors.isEmpty) errors.add('读取离线缓存失败：$error');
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
      final chunk = query.sublist(start, end > query.length ? query.length : end);
      try {
        final result = await repository.batch(chunk, light: true);
        if (!current()) return;
        updated += result.updateSummaries(_notices);
        missing += result.missing.length;
        unknown += result.unknown.length;
        setState(() {});
      } catch (error) {
        if (!current()) return;
        errors.add('加载通知失败：$error');
      }
    }
    if (unknown > 0) errors.add('$unknown 条通知返回不完整，暂时无法核对。');
    setState(() {
      _loading = false;
      _error = errors.isEmpty ? null : errors.join('\n');
      _unavailable = ids.where((id) => !_notices.containsKey(id)).toList();
      final preserved = _notices.length - updated;
      final messages = [
        if (missing > 0) '$missing 条通知已从服务端移除，原有记录仍保留。',
        if (preserved > 0)
          '保留 $preserved 条本地内容，可能不是最新${staleCount > 0 ? '，其中 $staleCount 条缓存超过30天' : ''}。',
      ];
      _cacheMessage = messages.isEmpty ? null : messages.join('\n');
    });
  }

  List<Notice> get _visible => _visibleIds
      .where(_loadedIds.contains)
      .map((id) => _notices[id])
      .whereType<Notice>()
      .toList();

  Widget _header() {
    final preferences = _settings.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.readHistory)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text('${_allIds.length} 条已读记录 · 本机缓存可离线查看'),
          ),
        if (!widget.important && !widget.readHistory) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('全部目录'),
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
        if (_unavailable.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${_unavailable.length} 条通知暂不可用且没有离线详情，原有记录仍保留。'),
                TextButton.icon(
                  onPressed: _loading ? null : _refresh,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试加载通知'),
                ),
              ],
            ),
          ),
        if (_allIds.isEmpty)
          EmptyNotice(
            icon: widget.important
                ? Icons.flag_outlined
                : widget.readHistory
                ? Icons.history
                : Icons.bookmark_border,
            title: widget.important
                ? '还没有重要截止事项'
                : widget.readHistory
                ? '还没有阅读记录'
                : '还没有收藏',
            message: widget.important
                ? '在通知卡片或详情中标记“重要”，即可在这里集中查看。'
                : widget.readHistory
                ? '打开通知详情后会记录已读状态。'
                : '收藏感兴趣的通知，方便之后查找；已加载的详情可离线阅读。',
          )
        else if (_visible.isEmpty && !_loading)
          EmptyNotice(
            icon: Icons.folder_open_outlined,
            title: _folder != null ? '这个目录暂时没有可显示的收藏' : '暂时无法显示通知',
            message: _folder != null
                ? '可以切换其他目录，或在收藏操作中调整归属。'
                : '记录没有被删除，请重试加载。',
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
    final hasMore = _unloadedCount > 0;
    if (widget.important) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          for (final notice in visible)
            NoticeCard(
              notice: notice,
              services: widget.services,
            ),
          if (hasMore)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: OutlinedButton(
                onPressed: _loading ? null : _loadNextPage,
                child: Text('继续加载重要事项（还有 $_unloadedCount 条）'),
              ),
            ),
          if (_allIds.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _loading ? null : _refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('刷新重要事项'),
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
          return NoticeCard(
            notice: notice,
            services: widget.services,
          );
        },
      ),
    );
  }
}

