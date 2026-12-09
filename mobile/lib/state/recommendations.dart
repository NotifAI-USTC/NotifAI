import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/account_api.dart';
import '../data/models.dart';

typedef RecommendationSession = ({String userId, String token});

class _AccountScope {
  _AccountScope(this.session);

  final RecommendationSession session;
  RecommendationPreferences? preferences;
  String? settingsError;
  Future<void>? settingsLoad;
  Future<void>? settingsChange;
  int settingsReadVersion = 0;
  _ConsentScope consent = _ConsentScope();

  bool get enabled =>
      settingsChange == null &&
      preferences?.available == true &&
      preferences?.enabled == true;

  void invalidateSettingsRead() {
    settingsReadVersion++;
    settingsLoad = null;
  }
}

class _ConsentScope {
  List<Notice> items = const [];
  String? listError;
  Future<void>? listLoad;
  int generation = 0;
  int feedRefresh = 0;
  final interests = <String, RecommendationInterest>{};
  final loaded = <String>{};
  final loading = <String, _FeedbackQuery>{};
  final writing = <String>{};
  final retained = <String>{};

  void invalidatePending() {
    generation++;
    listLoad = null;
    loading.clear();
    writing.clear();
  }
}

class _FeedbackQuery {
  final ids = <String>[];
  late final Future<void> done;
}

class RecommendationController extends ChangeNotifier {
  RecommendationController(this._api, {required this._onIdentityFailure});

  final AccountApi _api;
  final void Function(RecommendationSession, AccountApiException)
  _onIdentityFailure;
  _AccountScope? _account;
  bool _disposed = false;

  bool get signedIn => _account != null;
  RecommendationPreferences? get preferences => _account?.preferences;
  bool get enabled => _account?.enabled ?? false;
  bool get settingsBusy =>
      _account?.settingsLoad != null || _account?.settingsChange != null;
  String? get settingsError => _account?.settingsError;
  List<Notice> get items => enabled ? _account!.consent.items : const [];
  String? get listError => enabled ? _account!.consent.listError : null;

  RecommendationInterest? interest(String id) =>
      enabled ? _account!.consent.interests[id] : null;
  bool savingFeedback(String id) =>
      _account?.consent.writing.contains(id) ?? false;
  bool isDismissedForFeed(String id) =>
      interest(id) == RecommendationInterest.notInterested &&
      !_account!.consent.retained.contains(id);

  void beginFeedRefresh() {
    final consent = _account?.consent;
    if (consent == null) return;
    consent.feedRefresh++;
    consent.retained.clear();
  }

  /// The owning account controller supplies only verified, current sessions.
  void updateSession(RecommendationSession? session) {
    if (_disposed || _account?.session == session) return;
    _account = session == null ? null : _AccountScope(session);
    notifyListeners();
  }

  bool _current(_AccountScope account, _ConsentScope consent, int generation) =>
      _account == account &&
      account.consent == consent &&
      consent.generation == generation;

  void _handleIdentityError(_AccountScope account, AccountApiException error) {
    if (_account == account &&
        (error.code == 'AUTH_REQUIRED' || error.code == 'ACCOUNT_CHANGED')) {
      _onIdentityFailure(account.session, error);
    }
  }

  void _setPreferences(_AccountScope account, RecommendationPreferences value) {
    if (!value.available || !value.enabled) account.consent = _ConsentScope();
    account.preferences = value;
  }

  Future<void> loadSettings({bool force = false}) async {
    final account = _account;
    if (account == null) return;
    final pending = account.settingsChange ?? account.settingsLoad;
    if (pending != null) return pending;
    if (!force && account.preferences != null) return;
    account.settingsError = null;
    final load = account.settingsLoad = _readSettings(account);
    notifyListeners();
    return load;
  }

  Future<void> _readSettings(_AccountScope account) async {
    final version = account.settingsReadVersion;
    final (:token, :userId) = account.session;
    try {
      final value = await _api.getRecommendationSettings(token, userId);
      if (_account == account && account.settingsReadVersion == version) {
        _setPreferences(account, value);
      }
    } on AccountApiException catch (error) {
      _handleIdentityError(account, error);
      if (_account == account && account.settingsReadVersion == version) {
        account.settingsError = '暂时无法加载个性化推荐设置，请重试。';
      }
    } finally {
      if (_account == account && account.settingsReadVersion == version) {
        account.settingsLoad = null;
        notifyListeners();
      }
    }
  }

  Future<void> setEnabled(bool enabled) async {
    final account = _account;
    if (account == null) return;
    final pending = account.settingsChange;
    if (pending != null) return pending;
    if (account.preferences?.enabled == enabled) return;
    account.invalidateSettingsRead();
    account.settingsError = null;
    // Stop using results from the old consent before the request leaves the app.
    account.consent.invalidatePending();
    final change = account.settingsChange = _writeSettings(account, enabled);
    notifyListeners();
    return change;
  }

  Future<void> _writeSettings(_AccountScope account, bool enabled) async {
    final (:token, :userId) = account.session;
    try {
      final value = await _api.putRecommendationSettings(
        token,
        userId,
        enabled,
      );
      if (_account == account) _setPreferences(account, value);
    } on AccountApiException catch (error) {
      _handleIdentityError(account, error);
      if (_account != account) return;
      if (error.code == 'RECOMMENDATIONS_UNAVAILABLE') {
        _setPreferences(account, (
          available: false,
          enabled: account.preferences?.enabled ?? false,
        ));
      } else {
        account.settingsError = '未能更新个性化推荐设置，请重试。';
      }
    } finally {
      if (_account == account) {
        account.settingsChange = null;
        notifyListeners();
      }
    }
  }

  // A disabled data endpoint does not distinguish a changed opt-in from an
  // unavailable engine. Hide all data now and re-read the actual preferences.
  void _observeDisabled(_AccountScope account) {
    account.invalidateSettingsRead();
    account.consent = _ConsentScope();
    account.preferences = null;
    unawaited(loadSettings());
  }

  Future<void> refreshRecommendations() async {
    final account = _account;
    if (account == null) return;
    final version = account.settingsReadVersion;
    await loadSettings(force: true);
    if (_account != account ||
        account.settingsReadVersion != version ||
        !account.enabled) {
      return;
    }
    return loadRecommendations();
  }

  /// Load candidates after an explicit opt-in confirmed the new settings.
  Future<void> loadRecommendations() async {
    final account = _account;
    if (account == null || !account.enabled) return;
    final consent = account.consent;
    final pending = consent.listLoad;
    if (pending != null) return pending;
    final changed = consent.listError != null;
    consent.listError = null;
    final load = consent.listLoad = _readList(account, consent);
    if (changed) notifyListeners();
    return load;
  }

  Future<void> _readList(_AccountScope account, _ConsentScope consent) async {
    final generation = consent.generation;
    final (:token, :userId) = account.session;
    try {
      final result = await _api.getRecommendations(token, userId);
      if (!_current(account, consent, generation)) return;
      if (result.source == null) {
        _observeDisabled(account);
      } else {
        consent.items = result.items;
      }
    } on AccountApiException catch (error) {
      _handleIdentityError(account, error);
      if (_current(account, consent, generation)) {
        consent.listError = '暂时无法加载推荐公告，请重试。';
      }
    } finally {
      if (_current(account, consent, generation)) {
        consent.listLoad = null;
        notifyListeners();
      }
    }
  }

  Future<void> loadFeedback(Iterable<String> ids, {bool force = false}) async {
    final account = _account;
    if (account == null || !account.enabled) return;
    final consent = account.consent;
    Set<_FeedbackQuery>? queries;
    _FeedbackQuery? batch;
    for (final id in ids) {
      if (!force && consent.loaded.contains(id)) continue;
      final pending = consent.loading[id];
      if (pending != null) {
        (queries ??= {}).add(pending);
        continue;
      }
      final query = batch ??= _FeedbackQuery();
      consent.loading[id] = query;
      query.ids.add(id);
      if (query.ids.length == recommendationFeedbackBatchSize) {
        query.done = _queryFeedback(account, consent, query);
        (queries ??= {}).add(query);
        batch = null;
      }
    }
    if (batch != null) {
      batch.done = _queryFeedback(account, consent, batch);
      (queries ??= {}).add(batch);
    }
    if (queries == null) return;
    if (queries.length == 1) return queries.single.done;
    await Future.wait(queries.map((query) => query.done));
  }

  Future<void> _queryFeedback(
    _AccountScope account,
    _ConsentScope consent,
    _FeedbackQuery query,
  ) async {
    final ids = query.ids;
    final generation = consent.generation;
    final (:token, :userId) = account.session;
    var changed = false;
    try {
      final result = await _api.queryRecommendationFeedback(token, userId, ids);
      if (!_current(account, consent, generation)) return;
      if (!result.enabled) {
        _observeDisabled(account);
        return;
      }
      for (final id in ids) {
        // A confirmed PUT removes its ID from this request, even for undo.
        if (consent.loading[id] != query) continue;
        consent.loaded.add(id);
        final value = result.items[id];
        if (consent.interests[id] != value) changed = true;
        if (value != RecommendationInterest.notInterested) {
          consent.retained.remove(id);
        }
        if (value == null) {
          consent.interests.remove(id);
        } else {
          consent.interests[id] = value;
        }
      }
    } on AccountApiException catch (error) {
      _handleIdentityError(account, error);
      if (_current(account, consent, generation) &&
          ids.any((id) => consent.loading[id] == query)) {
        throw StateError('暂时无法加载推荐反馈，请重试。');
      }
    } finally {
      if (_current(account, consent, generation)) {
        for (final id in ids) {
          if (consent.loading[id] == query) consent.loading.remove(id);
        }
        if (changed) notifyListeners();
      }
    }
  }

  Future<void> saveFeedback(
    String id,
    RecommendationInterest? interest, {
    RecommendationReasons? reasons,
  }) async {
    final account = _account;
    if (account == null || !account.enabled) {
      throw StateError('未能保存推荐反馈。');
    }
    final consent = account.consent;
    if (!consent.writing.add(id)) throw StateError('未能保存推荐反馈。');
    final generation = consent.generation;
    final feedRefresh = consent.feedRefresh;
    final (:token, :userId) = account.session;
    final request = _api.putRecommendationFeedback(
      token,
      userId,
      id,
      interest,
      reasons: reasons,
    );
    notifyListeners();
    try {
      await request;
      if (!_current(account, consent, generation)) {
        throw StateError('未能保存推荐反馈。');
      }
      consent.loaded.add(id);
      consent.loading.remove(id);
      if (interest == RecommendationInterest.notInterested &&
          consent.feedRefresh == feedRefresh) {
        consent.retained.add(id);
      } else {
        consent.retained.remove(id);
      }
      if (interest == null) {
        consent.interests.remove(id);
      } else {
        consent.interests[id] = interest;
      }
    } on AccountApiException catch (error) {
      _handleIdentityError(account, error);
      if (_current(account, consent, generation) &&
          error.code == 'RECOMMENDATIONS_DISABLED') {
        _observeDisabled(account);
      }
      throw StateError('未能保存推荐反馈，请重试。');
    } finally {
      if (_current(account, consent, generation)) {
        consent.writing.remove(id);
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _account = null;
    super.dispose();
  }
}
