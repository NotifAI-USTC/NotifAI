import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/models.dart';
import '../data/notice_repository.dart';
import 'recommendations.dart';
import 'user_settings.dart';

enum FeedScope { following, all, discover }

class FeedFilters {
  const FeedFilters({
    this.keyword = '',
    this.source,
    this.sourceId,
    this.allSources = false,
    this.synonyms = false,
    this.sort = 'latest',
    this.contentType,
    this.categories = const [],
    this.dateFrom,
    this.dateTo,
    this.hasDeadline,
    this.isRead,
    this.isStarred,
    this.tags = const [],
  });
  final String keyword, sort;
  final bool allSources, synonyms;
  final String? source, sourceId, contentType, dateFrom, dateTo;
  final List<String> categories, tags;
  final bool? hasDeadline, isRead, isStarred;

  bool get hasConstraints =>
      source != null ||
      sourceId != null ||
      allSources ||
      synonyms ||
      sort != 'latest' ||
      contentType != null ||
      categories.isNotEmpty ||
      dateFrom != null ||
      dateTo != null ||
      hasDeadline != null ||
      isRead != null ||
      isStarred != null ||
      tags.isNotEmpty;
}

class NoticeFeed extends ChangeNotifier {
  NoticeFeed(this.repository, this.settings, {this.recommendations}) {
    _availableSources = repository.liveSourceNames;
    _preferenceKey = _preferencesKey();
    settings.addListener(_onPreferences);
    if (recommendations != null) {
      recommendations!.addListener(_recommendationsChanged);
      _recommendationsChanged();
    }
  }
  final NoticeRepository repository;
  final UserSettings settings;
  final RecommendationController? recommendations;
  final List<Notice> _items = [];
  FeedFilters? filters;
  FeedScope scope = FeedScope.following;
  bool _ignoreHidden = false;
  bool get ignoringHidden => _ignoreHidden;
  String? _snapshot;
  String keyword = '';
  String? error, cacheMessage;
  String? feedbackError;
  bool loading = false, finished = false, scanPaused = false;
  int total = 0, invalidItemCount = 0;
  int _generation = 0, _nextPage = 1;
  String? _cursor;
  bool _cursorMode = false, _disposed = false;
  late String _preferenceKey;
  Set<String>? _availableSources;
  Set<String> _hiddenReadIds = const {};
  List<Notice> _recommendationItems = const [];
  bool _feedbackEnabled = false;
  List<Notice> get loaded => List.unmodifiable(_items);
  bool get isBrowsingDefault =>
      scope == FeedScope.following && filters == null && keyword.trim().isEmpty;
  bool get discovering =>
      scope == FeedScope.discover && filters == null && keyword.trim().isEmpty;
  bool get useRecommendations => isBrowsingDefault || discovering;
  bool get followsSubscriptions =>
      scope == FeedScope.following && filters?.allSources != true;
  bool get emptySubscription =>
      followsSubscriptions && subscribedSources?.isEmpty == true;

  Future<void> switchScope(FeedScope next, {bool clearHidden = false}) async {
    scope = next;
    _ignoreHidden = clearHidden;
    await apply(null);
  }

  // null means all sources; an empty custom intersection means no results.
  List<String>? get subscribedSources {
    final preferences = settings.value;
    if (preferences.subscriptionMode != 'custom') return null;
    final known = _availableSources;
    return known == null
        ? preferences.subscribedDepts
        : preferences.subscribedDepts.where(known.contains).toList();
  }

  bool applyLiveSourceCatalog() {
    final known = repository.liveSourceNames;
    if (known == null || identical(_availableSources, known)) return false;
    _availableSources = known;
    final key = _preferencesKey();
    if (key == _preferenceKey) return false;
    _preferenceKey = key;
    return true;
  }

  String _preferencesKey() {
    final p = settings.value;
    return jsonEncode([
      settings.profileVersion,
      subscribedSources,
      if (subscribedSources case final sources?)
        [for (final name in sources) repository.liveSourceIds[name]],
      p.categoryMode,
      p.subscribedCategories,
      p.blacklistKeywords,
      if (filters?.isRead == false) p.readIds,
      if (filters?.isStarred == false) p.starredIds,
    ]);
  }

  void _onPreferences() {
    final key = _preferencesKey();
    if (key != _preferenceKey) {
      _preferenceKey = key;
      refresh();
    } else {
      _notify();
    }
  }

  void _recommendationsChanged() {
    final controller = recommendations!;
    final enabled = controller.enabled;
    final items = controller.items;
    final justEnabled = enabled && !_feedbackEnabled;
    final itemsChanged = !identical(items, _recommendationItems);
    _feedbackEnabled = enabled;
    _recommendationItems = items;
    if (!enabled) {
      feedbackError = null;
    } else if (justEnabled || itemsChanged) {
      // Candidate cards may be absent from the ordinary page refresh.
      unawaited(
        _loadFeedback([
          if (justEnabled) ..._items,
          ...items,
        ], force: itemsChanged),
      );
    }
    _notify();
  }

  Future<void> _loadFeedback(
    Iterable<Notice> items, {
    bool force = false,
  }) async {
    final controller = recommendations;
    if (controller == null || !controller.enabled || items.isEmpty) return;
    final generation = _generation;
    try {
      await controller.loadFeedback(
        items.map((notice) => notice.id),
        force: force,
      );
    } catch (_) {
      if (_current(generation) && controller.enabled) {
        feedbackError = '未能同步兴趣标记，请重试。';
        _notify();
      }
    }
  }

  Future<void> retryFeedback() async {
    feedbackError = null;
    _notify();
    await _loadFeedback([..._items, ..._recommendationItems], force: true);
  }

  NoticeQuery get query {
    final p = settings.value;
    final f = filters;
    final inherited =
        followsSubscriptions &&
        p.categoryMode == 'custom' &&
        (f?.categories.isEmpty ?? true);
    final term = keyword.trim();
    final single = f?.source != null || f?.sourceId != null;
    // The API unions source, sources and sourceIds. An explicit selection must
    // never be widened by appending all subscribed sources.
    final names = followsSubscriptions && !single
        ? subscribedSources ?? const <String>[]
        : const <String>[];
    final ids = repository.liveSourceIds;
    final selectedId = f?.sourceId ?? ids[f?.source];
    return NoticeQuery(
      keyword: term.isEmpty ? null : term,
      includeSnippet: term.isNotEmpty,
      synonyms: term.isNotEmpty && f?.synonyms == true,
      sort: f?.sort ?? 'latest',
      includeTotal: false,
      source: f?.source,
      sourceIds: [
        ?selectedId,
        for (final name in names) ?ids[name],
      ],
      contentType: f?.contentType,
      categories: inherited
          ? p.subscribedCategories
          : f?.categories ?? const [],
      includeUnanalyzed: inherited,
      sources: names,
      dateFrom: filters?.dateFrom,
      dateTo: filters?.dateTo,
      hasDeadline: filters?.hasDeadline,
      excludeIds: {
        if (filters?.isRead == false) ...p.readIds,
        if (filters?.isStarred == false) ...p.starredIds,
      }.take(500).toList(),
    );
  }

  bool _hiddenOnDefault(String id) =>
      _hiddenReadIds.contains(id) ||
      (recommendations?.isDismissedForFeed(id) == true && useRecommendations);

  bool _blacklisted(Notice n) {
    final words = settings.value.blacklistKeywords;
    if (_ignoreHidden || words.isEmpty) return false;
    final text = '${n.title} ${normalizeSource(n.source)} ${n.aiSummary}'
        .toLowerCase();
    return words.any((word) => text.contains(word.toLowerCase()));
  }

  bool _matches(Notice n, NoticeQuery q) {
    if (_hiddenOnDefault(n.id)) return false;
    final p = settings.value;
    // The server searches full content; light responses omit that content, so
    // keyword matches cannot be rechecked against only the visible fields.
    final name = normalizeSource(n.source);
    return ((q.source == null && q.sources.isEmpty && q.sourceIds.isEmpty) ||
            name == q.source ||
            q.sources.contains(name) ||
            q.sourceIds.contains(n.sourceId)) &&
        (q.categories.isEmpty ||
            (q.includeUnanalyzed && n.categories.isEmpty) ||
            n.categories.any(q.categories.contains)) &&
        (q.contentType == null || n.contentType == q.contentType) &&
        (q.dateFrom == null ||
            (n.publishDate != null &&
                n.publishDate!.compareTo(q.dateFrom!) >= 0)) &&
        (q.dateTo == null ||
            (n.publishDate != null &&
                n.publishDate!.compareTo(q.dateTo!) <= 0)) &&
        (q.hasDeadline == null || (n.deadline != null) == q.hasDeadline) &&
        (filters?.isRead == null ||
            p.readIds.contains(n.id) == filters!.isRead) &&
        (filters?.isStarred == null ||
            p.starredIds.contains(n.id) == filters!.isStarred) &&
        !_blacklisted(n) &&
        ((filters?.tags.isEmpty ?? true) ||
            filters!.tags.any(
              (p.customTags[n.id] ?? const <String>[]).contains,
            ));
  }

  List<Notice> get visible {
    final q = query;
    final featured = useRecommendations && _feedbackEnabled
        ? [
            for (final item in _recommendationItems)
              if (discovering
                  ? !_hiddenOnDefault(item.id) && !_blacklisted(item)
                  : !emptySubscription && _matches(item, q))
                item,
          ]
        : const <Notice>[];
    final featuredIds = featured.isEmpty
        ? const <String>{}
        : {for (final item in featured) item.id};
    final entries = [
      ...featured,
      if (!emptySubscription && !discovering)
        for (final item in _items)
          if (!featuredIds.contains(item.id) && _matches(item, q)) item,
    ];
    if (!isBrowsingDefault || settings.value.pinnedIds.isEmpty) return entries;
    final order = {for (var i = 0; i < entries.length; i++) entries[i].id: i};
    final pins = {
      for (var i = 0; i < settings.value.pinnedIds.length; i++)
        settings.value.pinnedIds[i]: i,
    };
    entries.sort((a, b) {
      final aPin = pins[a.id], bPin = pins[b.id];
      if (aPin != null || bPin != null) {
        return (bPin ?? -1).compareTo(aPin ?? -1);
      }
      return order[a.id]!.compareTo(order[b.id]!);
    });
    return entries;
  }

  Future<void> search(String text) async {
    if (scope == FeedScope.discover && text.trim().isNotEmpty) {
      scope = FeedScope.all;
    }
    keyword = text;
    await refresh(useCache: true, clear: true);
  }

  Future<void> apply(FeedFilters? next) async {
    if (next != null &&
        (next.hasConstraints || next.keyword.trim().isNotEmpty)) {
      scope = next.allSources ? FeedScope.all : FeedScope.following;
    }
    filters = next?.hasConstraints == true ? next : null;
    keyword = next?.keyword ?? '';
    _preferenceKey = _preferencesKey();
    await refresh(useCache: true, clear: true);
  }

  Future<void> refresh({bool useCache = false, bool clear = false}) async {
    final generation = ++_generation;
    // Keep cards marked read during this load visible until the next refresh.
    _hiddenReadIds = isBrowsingDefault
        ? settings.value.readIds.toSet()
        : const {};
    feedbackError = null;
    if (useRecommendations) {
      recommendations?.beginFeedRefresh();
      if (recommendations case final controller?) {
        unawaited(Future.microtask(controller.refreshRecommendations));
      }
    }
    if (discovering || emptySubscription) {
      // Omitting sources[] would otherwise request every source.
      _items.clear();
      total = invalidItemCount = 0;
      loading = scanPaused = false;
      finished = true;
      error = cacheMessage = null;
      _notify();
      return;
    }
    final q = query;
    loading = true;
    error = null;
    scanPaused = false;
    if (clear) {
      _items.clear();
      total = invalidItemCount = 0;
      finished = false;
      _cursor = _snapshot = null;
      _cursorMode = false;
      _nextPage = 1;
      cacheMessage = null;
    }
    _notify();
    if (useCache && _items.isEmpty) {
      try {
        var cached = await repository.cachedFeed(q);
        if (cached == null && q.sources.isNotEmpty && q.sourceIds.isEmpty) {
          // A cold offline start has no live IDs. Recover the identical query
          // key from the last catalog without excluding any saved source.
          final catalog = await repository.cachedSources();
          if (!_current(generation)) return;
          if (catalog != null) {
            final names = q.sources.toSet();
            final ids = [
              for (final item in catalog.value)
                if (names.contains(item.name)) ?item.id,
            ];
            if (ids.isNotEmpty) {
              cached = await repository.cachedFeed(q.copyWith(sourceIds: ids));
            }
          }
        }
        if (cached == null &&
            q.sort == 'latest' &&
            !q.synonyms &&
            q.sourceIds.isEmpty) {
          // Older snapshots requested a count, did not ask for snippets and
          // may not include the unclassified rows. They are still useful offline.
          cached = await repository.cachedFeed(
            q.copyWith(
              includeTotal: true,
              includeSnippet: false,
              includeUnanalyzed: false,
            ),
          );
        }
        if (!_current(generation)) return;
        if (cached != null) {
          _items.addAll(cached.value.items);
          unawaited(_loadFeedback(cached.value.items));
          total = cached.value.total ?? cached.value.items.length;
          invalidItemCount = cached.value.invalidItemCount;
          cacheMessage =
              '显示${cached.stale ? '较旧的' : ''}本地缓存（${cached.savedAt.toLocal().toString().substring(0, 16)}）。';
          _notify();
        }
      } catch (e) {
        if (_current(generation)) error = '缓存读取失败：$e';
      }
    }
    await _fetch(q, generation, replacing: true);
  }

  Future<void> loadMore() async {
    if (loading || finished) return;
    loading = true;
    error = null;
    scanPaused = false;
    _notify();
    await _fetch(query, _generation, replacing: false);
  }

  bool _mayFilterLocally(NoticeQuery q) {
    if (_hiddenReadIds.isNotEmpty) return true;
    if (isBrowsingDefault && _feedbackEnabled) return true;
    final f = filters;
    final preferences = settings.value;
    if (!_ignoreHidden && preferences.blacklistKeywords.isNotEmpty) return true;
    if (f == null) return false;
    if (f.isRead == true || f.isStarred == true || f.tags.isNotEmpty) {
      return true;
    }
    // excludeIds is capped at 500 server-side; larger stores can still need
    // local filtering for read/starred "not" queries.
    return q.excludeIds.length >= 500 &&
        (f.isRead == false || f.isStarred == false);
  }

  Future<void> _fetch(
    NoticeQuery q,
    int generation, {
    required bool replacing,
  }) async {
    var page = replacing ? 1 : _nextPage;
    var cursor = replacing ? null : _cursor;
    var cursorMode = replacing ? false : _cursorMode;
    var snapshot = replacing ? null : _snapshot;
    final batch = <Notice>[];
    var invalid = replacing ? 0 : invalidItemCount;
    var done = false;
    int? count;
    final needsScan = _mayFilterLocally(q);
    final cursors = <String>{?cursor};
    try {
      for (var attempt = 0; attempt < 5; attempt++) {
        final response = await repository.list(
          q.copyWith(page: page, cursor: cursor, snapshot: snapshot),
        );
        if (!_current(generation)) return;
        count = response.total;
        if (snapshot != null &&
            response.snapshot != null &&
            snapshot != response.snapshot) {
          throw const ApiException('分页快照已变更，请刷新');
        }
        snapshot ??= response.snapshot;
        invalid += response.invalidItemCount;
        cursorMode =
            cursorMode ||
            response.nextCursor != null ||
            snapshot != null ||
            count == null;
        if (response.nextCursor != null && !cursors.add(response.nextCursor!)) {
          throw const ApiException('服务端返回重复分页游标，请重试');
        }
        batch.addAll(response.items);
        cursor = response.nextCursor;
        done =
            response.rawItemCount == 0 ||
            (cursorMode ? cursor == null : page * q.pageSize >= count);
        page++;
        if (done || batch.any((n) => _matches(n, q)) || !needsScan) break;
      }
      if (!_current(generation)) return;
      final merged = <String, Notice>{
        if (!replacing)
          for (final item in _items) item.id: item,
        for (final item in batch) item.id: item,
      };
      _items
        ..clear()
        ..addAll(merged.values);
      unawaited(_loadFeedback(batch, force: replacing && isBrowsingDefault));
      _nextPage = page;
      _cursor = cursor;
      _cursorMode = cursorMode;
      _snapshot = snapshot;
      total = count ?? _items.length;
      invalidItemCount = invalid;
      finished = done;
      scanPaused = needsScan && !done && !batch.any((n) => _matches(n, q));
      cacheMessage = null;
      error = null;
      // Persist a safe first-page snapshot. Pagination resumes from the server on
      // restart, never by treating a cached aggregate as a complete result set.
      try {
        await repository.saveFeed(
          q,
          NoticePage(
            items: _items.take(500).toList(),
            total: count,
            nextCursor: _cursor,
            snapshot: snapshot,
            invalidItemCount: invalid,
          ),
        );
      } catch (e) {
        if (_current(generation)) cacheMessage = '通知已更新，但离线缓存保存失败：$e';
      }
    } catch (e) {
      if (_current(generation)) {
        error = '$e${_items.isNotEmpty ? '；当前保留已加载数据。' : ''}';
      }
    } finally {
      if (_current(generation)) {
        loading = false;
        _notify();
      }
    }
  }

  bool _current(int generation) => !_disposed && generation == _generation;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    recommendations?.removeListener(_recommendationsChanged);
    _generation++;
    settings.removeListener(_onPreferences);
    super.dispose();
  }
}
