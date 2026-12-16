import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/account_api.dart';
import '../data/models.dart';
import 'user_settings.dart';

typedef RecommendationSession = ({String userId, String token});

class _AccountScope {
  _AccountScope(this.session);

  final RecommendationSession session;
  RecommendationPreferences? preferences;
  String? settingsError;
  Future<void>? settingsLoad;
  Future<void>? settingsChange;
  int settingsReadVersion = 0;
  bool savingMode = false;

  /// An opt-out the server has not confirmed yet: recommendations stay paused.
  bool revoking = false;
  _ConsentScope consent = _ConsentScope();

  bool get enabled =>
      settingsChange == null &&
      !revoking &&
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
  Map<String, RecommendationReason> reasons = const {};
  int listVersion = 0;
  int feedRefresh = 0;
  final interests = <String, RecommendationInterest>{};
  final loaded = <String>{};
  final loading = <String, _FeedbackQuery>{};
  final writing = <String>{};
  final retained = <String>{};
}

class _FeedbackQuery {
  final ids = <String>[];
  late final Future<void> done;
}

class RecommendationController extends ChangeNotifier {
  RecommendationController(
    this._api, {
    required this._settings,
    required this._onIdentityFailure,
  });

  final UserSettings _settings;

  final AccountApi _api;
  final void Function(RecommendationSession, AccountApiException)
  _onIdentityFailure;
  _AccountScope? _account;
  bool _disposed = false;

  bool get signedIn => _account != null;
  RecommendationPreferences? get preferences => _account?.preferences;
  bool get enabled => _account?.enabled ?? false;
  bool get strict => _settings.strictRecommendations;
  bool get savingMode => _account?.savingMode ?? false;
  RecommendationReason? reason(String id) =>
      enabled ? _account!.consent.reasons[id] : null;
  bool get settingsBusy =>
      _account?.settingsLoad != null || _account?.settingsChange != null;
  String? get settingsError => _account?.settingsError;

  /// True until the server confirms a requested opt-out.
  bool get revokePending => _account?.revoking ?? false;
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

  bool _current(_AccountScope account, _ConsentScope consent) =>
      _account == account && account.consent == consent;

  void _handleIdentityError(_AccountScope account, AccountApiException error) {
    if (_account == account &&
        (error.code == 'AUTH_REQUIRED' || error.code == 'ACCOUNT_CHANGED')) {
      _onIdentityFailure(account.session, error);
    }
  }

  void _setPreferences(_AccountScope account, RecommendationPreferences value) {
    if (!value.available ||
        !value.enabled ||
        value.generation != account.preferences?.generation) {
      account.consent = _ConsentScope();
    }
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
        _verifyRevocation(account, value);
      }
    } on AccountApiException catch (error) {
      if (_account != account || account.settingsReadVersion != version) return;
      _handleIdentityError(account, error);
      account.settingsError = account.revoking
          ? '无法确认推荐是否已关闭。已隐藏推荐和反馈，请重试核实。'
          : '暂时无法加载个性化推荐设置，请重试。';
    } finally {
      if (_account == account && account.settingsReadVersion == version) {
        account.settingsLoad = null;
        notifyListeners();
      }
    }
  }

  /// A pending opt-out is only settled by the server: a lost response or a
  /// re-read that still reports "enabled" keeps recommendations paused.
  void _verifyRevocation(
    _AccountScope account,
    RecommendationPreferences value,
  ) {
    if (!account.revoking) return;
    if (value.enabled) {
      account.settingsError = '推荐仍处于开启状态，请重试关闭。推荐和反馈已暂停。';
    } else {
      account.revoking = false;
      account.settingsError = null;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    final account = _account;
    if (account == null) return;
    final pending = account.settingsChange;
    if (pending != null) return pending;
    final preferences = account.preferences;
    if (preferences == null) return loadSettings();
    if (preferences.enabled == enabled) return;
    // Cloud preferences may be unavailable; withdrawing consent still works.
    if (enabled && !preferences.available) return;
    account.invalidateSettingsRead();
    account.settingsError = null;
    // Retire the scope itself: even a failed opt-out cannot bring data back.
    account.consent = _ConsentScope();
    account.revoking = !enabled;
    final change = account.settingsChange = _writeSettings(
      account,
      enabled,
      preferences.generation,
    );
    notifyListeners();
    return change;
  }

  Future<void> _writeSettings(
    _AccountScope account,
    bool enabled,
    String generation,
  ) async {
    final (:token, :userId) = account.session;
    try {
      final value = await _api.putRecommendationSettings(
        token,
        userId,
        enabled,
        generation: generation,
      );
      if (_account == account) {
        account.revoking = false;
        _setPreferences(account, value);
      }
    } on AccountApiException catch (error) {
      _handleIdentityError(account, error);
      if (_account != account) return;
      // A timeout can occur after the server commits. Re-read once, never
      // replay a change against a new generation (including an ABA toggle).
      account.preferences = null;
      notifyListeners();
      await _readSettings(account);
      if (_account != account) return;
      if (account.preferences == null) {
        account.settingsError = account.revoking
            ? '无法确认推荐是否已关闭。已隐藏推荐和反馈，请重试核实。'
            : '无法确认推荐设置，推荐和反馈已暂停。请重试。';
      } else if (!account.revoking && account.preferences!.enabled != enabled) {
        account.settingsError = enabled ? '推荐尚未开启，请重新选择。' : '推荐仍已开启，请再次确认关闭。';
      }
    } finally {
      if (_account == account) {
        account.settingsChange = null;
        notifyListeners();
      }
    }
  }

  bool _stale(AccountApiException error) => const {
    'RECOMMENDATION_GENERATION_CONFLICT',
    'INVALID_RECOMMENDATION_GENERATION',
    'RECOMMENDATION_GENERATION_REQUIRED',
    'RECOMMENDATIONS_DISABLED',
  }.contains(error.code);

  Future<void> _recheck(_AccountScope account) {
    account.invalidateSettingsRead();
    account.consent = _ConsentScope();
    account.preferences = null;
    return loadSettings();
  }

  Future<void> setStrict(bool value) async {
    final account = _account;
    if (account == null ||
        !account.enabled ||
        account.savingMode ||
        value == strict) {
      return;
    }
    account.savingMode = true;
    notifyListeners();
    final consent = account.consent;
    try {
      await _settings.setStrictRecommendations(value);
      if (!_current(account, consent)) return;
      consent.listVersion++;
      consent.listLoad = null;
      consent.items = const [];
      consent.reasons = const {};
    } finally {
      account.savingMode = false;
      if (_account == account) notifyListeners();
    }
    await loadRecommendations();
  }

  Future<void> refreshRecommendations() async {
    final account = _account;
    if (account == null || account.settingsChange != null) return;
    final version = account.settingsReadVersion;
    await loadSettings(force: true);
    if (_account != account ||
        account.settingsReadVersion != version ||
        account.settingsError != null ||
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
    final version = consent.listVersion;
    bool current() =>
        _current(account, consent) && consent.listVersion == version;
    final (:token, :userId) = account.session;
    try {
      final result = await _api.getRecommendations(
        token,
        userId,
        generation: account.preferences!.generation,
        mode: strict ? RecommendationMode.strict : RecommendationMode.discover,
      );
      if (!current()) return;
      if (result.source == null) {
        await _recheck(account);
      } else {
        consent.items = result.items;
        consent.reasons = result.reasons;
      }
    } on AccountApiException catch (error) {
      if (!current()) return;
      _handleIdentityError(account, error);
      if (_stale(error)) {
        await _recheck(account);
      } else {
        consent.listError = '推荐通知加载失败，请重试。';
      }
    } finally {
      if (current()) {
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
    final (:token, :userId) = account.session;
    var changed = false;
    try {
      final result = await _api.queryRecommendationFeedback(
        token,
        userId,
        ids,
        generation: account.preferences!.generation,
      );
      if (!_current(account, consent)) return;
      if (!result.enabled) {
        await _recheck(account);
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
      if (!_current(account, consent)) return;
      _handleIdentityError(account, error);
      if (_stale(error)) {
        await _recheck(account);
      } else if (_current(account, consent) &&
          ids.any((id) => consent.loading[id] == query)) {
        throw StateError('暂时无法加载推荐反馈，请重试。');
      }
    } finally {
      if (_current(account, consent)) {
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
    final feedRefresh = consent.feedRefresh;
    final (:token, :userId) = account.session;
    final request = _api.putRecommendationFeedback(
      token,
      userId,
      id,
      interest,
      generation: account.preferences!.generation,
      reasons: reasons,
    );
    notifyListeners();
    try {
      await request;
      if (!_current(account, consent)) {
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
      if (_current(account, consent)) {
        _handleIdentityError(account, error);
        if (_stale(error)) await _recheck(account);
      }
      throw StateError('未能保存推荐反馈，请重试。');
    } finally {
      if (_current(account, consent)) {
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
