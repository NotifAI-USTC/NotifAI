import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/account_api.dart';
import '../data/campus_preferences.dart';
import '../data/local_store.dart';
import 'cloud_merge.dart';
import 'recommendations.dart';
import 'user_settings.dart';

enum AccountStatus {
  guest,
  checking,
  unavailable,
  loading,
  synced,
  saving,
  dirty,
  conflict,
}

typedef AccountSession = ({String userId, String token});
typedef OidcFlow = ({Uri browserUrl, String proof});

final _oidcReturnLink = Uri.parse('notifai://auth/complete');
const _maxRevision = 9007199254740991;
const _draftWriteNotice = '无法保存本机偏好草稿，请检查设备存储后重试。';
const _draftCleanupNotice = '无法清除本机偏好草稿，重启后将重新检查。';

class _CloudDraft {
  _CloudDraft(this.value, this.key, this.revision, {this.base});

  final UserPreferences value;
  final String key;
  final int revision;

  /// Last cloud version this device acknowledged before the draft. Without it
  /// a conflict cannot tell local additions from changes the cloud already had.
  final UserPreferences? base;
}

/// This link carries no credential, and only asks the active flow to check.
bool isOidcReturnLink(Uri uri) => uri == _oidcReturnLink;

class AccountController extends ChangeNotifier {
  AccountController({
    required this._api,
    required this._settings,
    required this._readSession,
    required this._writeSession,
    required this._openBrowser,
    LocalStore? draftStore,
    String? draftNamespace,
  }) : assert(draftStore == null || (draftNamespace?.isNotEmpty ?? false)),
       _draftStore = draftStore,
       _draftPrefix = draftNamespace == null || draftNamespace.isEmpty
           ? null
           : 'account-cloud-draft.v1:${Uri.encodeComponent(draftNamespace)}:' {
    recommendations = RecommendationController(
      _api,
      settings: _settings,
      onIdentityFailure: (session, error) {
        if (_session == session) unawaited(_identityFailure(error));
      },
    );
    _settings.addListener(_settingsChanged);
  }

  final AccountApi _api;
  late final RecommendationController recommendations;
  final UserSettings _settings;
  final Future<AccountSession?> Function() _readSession;
  final Future<void> Function(AccountSession?) _writeSession;
  final Future<void> Function(String) _openBrowser;
  final LocalStore? _draftStore;
  final String? _draftPrefix;
  final _oidcBrowserReturns = StreamController<void>.broadcast();

  Stream<void> get oidcBrowserReturns => _oidcBrowserReturns.stream;

  void notifyOidcBrowserReturn() {
    if (!_disposed) _oidcBrowserReturns.add(null);
  }

  AccountSession? _session;

  /// The verified session and endpoints, for the few requests outside
  /// [AccountApi].
  AccountSession? get session => _session;
  AccountApi get api => _api;

  AccountUser? _user;
  AccountStatus _status = AccountStatus.guest;
  Timer? _timer;
  bool _busy = false;
  bool _retiring = false;
  bool _sending = false;
  bool _disposed = false;
  bool _applyingCloud = false;
  int _revision = 0;
  String _baseline = '';
  UserPreferences? _base;
  _CloudDraft? _draft;
  Future<bool> _draftWrites = Future<bool>.value(true);
  Future<bool>? _draftWrite;
  UserPreferences? _importCandidate;
  CloudSnapshot? _conflict;
  DeleteChallenge? _deletion;
  String? _notice;

  AccountUser? get user => _user;
  AccountStatus get status => _status;
  bool get busy => _busy || _sending || _retiring;
  bool get hasImportCandidate =>
      _settings.profileReady &&
      _importCandidate != null &&
      _revision == 0 &&
      _draft == null;
  bool get canOverwrite =>
      _conflict != null && status == AccountStatus.conflict;
  bool get hasUnsynced => _draft != null;
  String? get notice => _notice;

  /// The three versions a conflict must be decided from, or null when the
  /// cloud version has not been read yet or the baseline is unknown.
  CloudConflict? get conflict {
    final remote = _conflict;
    final pending = _draft;
    final base = _base;
    if (remote == null ||
        pending == null ||
        base == null ||
        _status != AccountStatus.conflict) {
      return null;
    }
    return CloudConflict(
      base: base,
      local: pending.value,
      remote: remote.settings ?? UserPreferences.defaults(),
      revision: remote.revision,
    );
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  Future<({_CloudDraft draft, List<String>? legacyImportantIds})?> _readDraft(
    String userId,
  ) async {
    final store = _draftStore;
    final prefix = _draftPrefix;
    if (store == null || prefix == null) return null;
    await _draftWrites;
    try {
      final raw = await store.read('$prefix$userId');
      if (raw is! Map<String, dynamic> ||
          raw.length < 2 ||
          raw.length > 3 ||
          !raw.keys.every(const {'revision', 'settings', 'base'}.contains)) {
        return null;
      }
      final revision = raw['revision'];
      final settings = raw['settings'];
      if (revision is! int ||
          revision < 0 ||
          revision > _maxRevision ||
          settings is! String ||
          !boundedCloudSettings(settings)) {
        return null;
      }
      final decoded = jsonDecode(settings);
      if (decoded is! Map<String, dynamic>) return null;
      // Only the private draft reader accepts this retired wire field.
      final legacy = decoded.remove('importantIds');
      final value = parseCloudSettings(decoded);
      return (
        draft: _CloudDraft(
          value,
          cloudSettingsKey(value),
          revision,
          base: _readBase(raw['base']),
        ),
        legacyImportantIds: legacy is List
            ? UserPreferences.fromJson({'importantIds': legacy}).importantIds
            : null,
      );
    } on FormatException {
      return null;
    } on AccountApiException {
      return null;
    }
  }

  /// A draft written before baselines were stored keeps its edits; only the
  /// three-way merge is unavailable for it.
  UserPreferences? _readBase(Object? raw) {
    if (raw is! String || !boundedCloudSettings(raw)) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return parseCloudSettings(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<bool>? _persistDraft(AccountSession session, _CloudDraft? draft) {
    final store = _draftStore;
    final prefix = _draftPrefix;
    if (store == null || prefix == null) return null;
    // Serialize inserts and deletes. Even if the controller is disposed while
    // a write is queued, the newest edit must follow any earlier cleanup.
    final write = _draftWrites = _draftWrites.then((_) async {
      try {
        if (draft != null && !boundedCloudSettings(draft.key)) return false;
        await store.write(
          '$prefix${session.userId}',
          draft == null
              ? null
              : {
                  'revision': draft.revision,
                  'settings': draft.key,
                  if (draft.base != null) 'base': cloudSettingsKey(draft.base!),
                },
        );
        return true;
      } catch (_) {
        return false;
      }
    });
    _draftWrite = write;
    unawaited(
      write.then((saved) {
        if (_disposed || _session != session || _draftWrite != write) return;
        if (saved) {
          _draftWrite = null;
          if (_notice != _draftWriteNotice && _notice != _draftCleanupNotice) {
            return;
          }
          _notice = null;
        } else {
          _notice = draft == null ? _draftCleanupNotice : _draftWriteNotice;
        }
        _emit();
      }),
    );
    return write;
  }

  void _setDraft(AccountSession session, _CloudDraft draft) {
    _draft = draft;
    _persistDraft(session, draft);
  }

  bool _finishDraft(_CloudDraft draft) {
    if (!identical(_draft, draft)) return false;
    _timer?.cancel();
    _timer = null;
    _draft = null;
    _status = AccountStatus.synced;
    return true;
  }

  Future<bool>? _clearDraft(AccountSession session, _CloudDraft draft) =>
      _finishDraft(draft) ? _persistDraft(session, null) : null;

  void _rememberGuestPreferences() {
    _importCandidate = null;
    if (_settings.accountMode || _settings.readOnly) return;
    final candidate = _settings.value;
    if (cloudSettingsKey(candidate) !=
        cloudSettingsKey(UserPreferences.defaults())) {
      _importCandidate = candidate;
    }
  }

  Future<T> _run<T>(Future<T> Function() action) async {
    if (busy || _disposed) throw const AccountApiException('ACCOUNT_CHANGED');
    _busy = true;
    _emit();
    try {
      return await action();
    } finally {
      _busy = false;
      _emit();
      if (_status == AccountStatus.saving) unawaited(_flush());
    }
  }

  Future<AccountCapabilities> getCapabilities() => _api.getCapabilities();

  Future<OidcFlow> beginOidc() async {
    _requireGuest();
    final flow = await _api.startOidc();
    _requireGuest();
    return flow;
  }

  Future<void> openOidcInBrowser(Uri url) => _openBrowser(url.toString());

  Future<void> finishOidc(String proof, {String? nickname}) => _run(() async {
    _requireGuest();
    final result = await _api.redeemOidc(proof, nickname: nickname);
    await _establish(result, importGuest: false);
  });

  void _requireGuest() {
    if (_disposed || _settings.accountMode || _session != null) {
      throw const AccountApiException('ACCOUNT_CHANGED');
    }
  }

  /// Only local secure storage gates bootstrap; remote checks run independently
  /// of the public notice feed. Never show guest preferences for a saved login.
  Future<void> initialize() async {
    try {
      _session = await _readSession();
    } catch (_) {
      _notice = '无法读取登录信息，已使用游客设置。请重新连接。';
      _status = AccountStatus.unavailable;
      _emit();
      return;
    }
    if (_disposed || _session == null) return;
    _rememberGuestPreferences();
    _status = AccountStatus.checking;
    await _settings.switchProfile(account: true);
    if (!_disposed) unawaited(restore());
  }

  Future<void> restore() => _run(() async {
    if (_settings.profileReady && _user != null) return;
    _notice = null;
    try {
      final session = _session ??= await _readSession();
      if (_disposed) return;
      if (session == null) {
        _status = AccountStatus.guest;
        return;
      }
      _status = AccountStatus.checking;
      if (!_settings.accountMode) {
        _rememberGuestPreferences();
        await _settings.switchProfile(account: true);
      }
      _emit();
      final current = await _api.getSession(session.token);
      if (_disposed) return;
      if (current == null || current.id != session.userId) {
        await _retire('登录已失效，请重新登录。');
        return;
      }
      _user = current;
      if (current.username == null) _importCandidate = null;
      await _loadCloud(session);
    } catch (_) {
      if (_disposed) return;
      _status = AccountStatus.unavailable;
      _notice = _settings.accountMode
          ? '无法确认登录状态或读取账号设置，仍可浏览通知。'
          : '无法读取登录信息，已使用游客设置。请重新连接。';
    }
  });

  Future<void> signIn(String username, String password) => _run(() async {
    _requireGuest();
    final result = await _api.login(username, password);
    await _establish(result, importGuest: true);
  });

  Future<void> _establish(
    ({AccountUser user, String token}) result, {
    required bool importGuest,
  }) async {
    if (_disposed) return;
    if (importGuest) {
      _rememberGuestPreferences();
    } else {
      _importCandidate = null;
    }
    final session = (userId: result.user.id, token: result.token);
    _session = session;
    _user = result.user;
    _notice = null;
    _status = AccountStatus.loading;
    await _settings.switchProfile(account: true);
    try {
      await _writeSession(session);
    } catch (_) {
      _notice = '登录信息未能保存，重启后可能需要重新登录。';
    }
    if (_disposed || _session != session) return;
    try {
      await _loadCloud(session);
    } catch (_) {
      if (_disposed) return;
      _status = AccountStatus.unavailable;
      _notice = '已登录，但账号设置加载失败。仍可浏览通知，请稍后重试。';
    }
  }

  Future<void> _loadCloud(AccountSession session) async {
    _status = AccountStatus.loading;
    _emit();
    try {
      final snapshot = await _api.getSettings(session.token, session.userId);
      if (_disposed || _session != session) return;
      final saved = await _readDraft(session.userId);
      if (_disposed || _session != session) return;
      final stored = saved?.draft;
      _observe(snapshot);
      _draft = stored;
      _draftWrite = null;
      // Migrate local data durably before acknowledging or rewriting a draft.
      await _settings.switchProfile(
        account: true,
        accountId: session.userId,
        cloud: stored?.value ?? snapshot.settings,
        legacyImportantIds: saved?.legacyImportantIds,
      );
      if (_disposed || _session != session) return;
      recommendations.updateSession(session);
      if (!identical(_draft, stored)) return;
      if (stored == null) {
        _status = AccountStatus.synced;
      } else if (stored.key == _baseline) {
        await _clearDraft(session, stored);
      } else {
        if (saved?.legacyImportantIds != null) {
          await _persistDraft(session, stored);
          if (_disposed || _session != session) return;
        }
        if (stored.revision == snapshot.revision) {
          _status = AccountStatus.saving;
        } else {
          _status = AccountStatus.conflict;
          _conflict = snapshot;
          // The draft was made against an older acknowledged version. That
          // version, not the one just read, is the merge baseline. A draft
          // written before baselines were stored has none, and the version
          // just read must never be mistaken for one.
          final base = stored.base;
          _base = base;
          _baseline = base == null ? '' : cloudSettingsKey(base);
        }
      }
    } on AccountApiException catch (error) {
      if (!_disposed && _session == session && !await _identityFailure(error)) {
        rethrow;
      }
    }
  }

  void _observe(CloudSnapshot snapshot, {String? key}) {
    final base = snapshot.settings ?? UserPreferences.defaults();
    _revision = snapshot.revision;
    _base = base;
    _baseline = key ?? cloudSettingsKey(base);
    if (_revision != 0) _importCandidate = null;
    _conflict = null;
  }

  Future<T> _withSession<T>(
    Future<T> Function(String token, String userId) request, {
    String? owner,
  }) async {
    final session = _session;
    if (session == null ||
        _user?.id != session.userId ||
        (owner != null && owner != session.userId) ||
        !_settings.profileReady ||
        _settings.accountId != session.userId) {
      throw const AccountApiException('ACCOUNT_CHANGED');
    }
    final T result;
    try {
      result = await request(session.token, session.userId);
    } on AccountApiException catch (error) {
      if (!_disposed && _session == session) await _identityFailure(error);
      rethrow;
    }
    if (_disposed ||
        _session != session ||
        _settings.accountId != session.userId) {
      throw const AccountApiException('ACCOUNT_CHANGED');
    }
    return result;
  }

  Future<Object?> calendarFeeds(
    String owner, {
    Map<String, dynamic>? create,
    String? revokeId,
  }) => _run(
    () => _withSession(
      (token, userId) =>
          _api.calendarFeeds(token, userId, create: create, revokeId: revokeId),
      owner: owner,
    ),
  );

  Future<CampusSnapshot> campusPreferences() =>
      _run(() => _withSession(_api.getCampusPreferences));

  Future<CampusSnapshot> saveCampusPreferences(
    int revision,
    CampusPreferences preferences,
  ) => _run(
    () => _withSession(
      (token, userId) =>
          _api.putCampusPreferences(token, userId, revision, preferences),
    ),
  );

  Future<List<DeviceSession>> listSessions() =>
      _run(() => _withSession(_api.listSessions));

  Future<int> revokeOthers() => _run(() => _withSession(_api.revokeOthers));

  Future<Uint8List> exportAccount() =>
      _run(() => _withSession(_api.exportAccount));

  Future<DateTime> beginDelete() => _run(() async {
    _deletion = null;
    if (hasUnsynced) throw const AccountApiException('ACCOUNT_UNSYNCED');
    final proof = await _withSession(_api.getDeleteChallenge);
    if (hasUnsynced) throw const AccountApiException('ACCOUNT_UNSYNCED');
    if (!proof.expiresAt.isAfter(DateTime.now())) {
      throw const AccountApiException('DELETE_CONFIRMATION_REQUIRED');
    }
    _deletion = proof;
    return proof.expiresAt;
  });

  void cancelDelete() => _deletion = null;

  Future<void> deleteSelf(String confirmation) => _run(() async {
    final proof = _deletion;
    _deletion = null;
    if (hasUnsynced) throw const AccountApiException('ACCOUNT_UNSYNCED');
    final session = _session;
    if (proof == null ||
        session == null ||
        confirmation != 'DELETE' ||
        !proof.expiresAt.isAfter(DateTime.now())) {
      throw const AccountApiException('DELETE_CONFIRMATION_REQUIRED');
    }
    await _withSession(
      (token, userId) => _api.deleteAccount(token, userId, proof.challenge),
    );
    // The server has committed the deletion. Retire the session even if local
    // cleanup fails, and serialize removal after any queued draft writes.
    final removal = _persistDraft(session, null);
    await _retire(null);
    final draftCleared = removal == null || await removal;
    _notice = draftCleared && _notice == null
        ? '账号已删除，已切换到游客模式。'
        : '账号已删除，但本机数据未能完全清除，请检查设备存储。';
  });

  Future<void> signOut() => _run(() async {
    final session = _session;
    if (session == null) return;
    recommendations.updateSession(null);
    try {
      await _api.logout(session.token, session.userId);
    } on AccountApiException catch (error) {
      if (error.code != 'AUTH_REQUIRED' && error.code != 'ACCOUNT_CHANGED') {
        if (_user?.id == session.userId) recommendations.updateSession(session);
        rethrow;
      }
    }
    if (!_disposed) await _retire(null);
  });

  Future<void> signOutLocally() => _run(() async {
    if (_session == null && _status != AccountStatus.unavailable) return;
    // A local exit must never drop the only copy of an unsynced edit.
    final session = _session;
    final draft = _draft;
    if (session != null && draft != null && _settings.profileReady) {
      final write = _draftWrite ?? _persistDraft(session, draft);
      if (write == null || !await write) throw StateError(_draftWriteNotice);
    }
    if (_disposed || _session != session) return;
    await _writeSession(null);
    if (!_disposed && _session == session) {
      await _retire('已退出本机，服务器上的登录仍有效。账号草稿和游客设置已保留。', sessionCleared: true);
    }
  });

  Future<bool> _identityFailure(AccountApiException error) async {
    if (error.code != 'AUTH_REQUIRED' && error.code != 'ACCOUNT_CHANGED') {
      return false;
    }
    await _retire(
      hasUnsynced && (_draftStore == null || _draftPrefix == null)
          ? '登录已失效，未同步的账号偏好已丢弃。'
          : '登录已失效，请重新登录。',
    );
    return true;
  }

  Future<void> _retire(String? notice, {bool sessionCleared = false}) async {
    _retiring = true;
    _timer?.cancel();
    _timer = null;
    _session = null;
    _user = null;
    _deletion = null;
    _revision = 0;
    _baseline = '';
    _base = null;
    _draft = null;
    _draftWrite = null;
    _conflict = null;
    _importCandidate = null;
    _notice = notice;
    _status = AccountStatus.guest;
    recommendations.updateSession(null);
    _emit();
    try {
      if (!sessionCleared) await _writeSession(null);
    } catch (_) {
      _notice = '无法清除系统安全存储中的会话，请检查设备存储。';
    }
    if (!_disposed) {
      try {
        await _settings.switchProfile(account: false);
      } finally {
        _retiring = false;
        _emit();
      }
    }
  }

  Future<void> checkSession() async {
    final session = _session;
    if (_disposed ||
        session == null ||
        _user == null ||
        busy ||
        !_settings.profileReady) {
      return;
    }
    _busy = true;
    try {
      final current = await _api.getSession(session.token);
      if (!_disposed && _session == session && current?.id != session.userId) {
        await _identityFailure(const AccountApiException('AUTH_REQUIRED'));
      }
    } on AccountApiException {
      // Going offline must not discard a draft or switch to guest preferences.
    } finally {
      _busy = false;
      _emit();
      if (_status == AccountStatus.saving) unawaited(_flush());
    }
  }

  void _settingsChanged() {
    final session = _session;
    if (_disposed ||
        _applyingCloud ||
        session == null ||
        !_settings.profileReady ||
        _settings.accountId != session.userId) {
      return;
    }
    final value = _settings.value;
    final key = cloudSettingsKey(value);
    final current = _draft;
    if (key == current?.key || (current == null && key == _baseline)) return;
    final stopped =
        _status == AccountStatus.dirty || _status == AccountStatus.conflict;
    if (!_sending && !stopped && key == _baseline) {
      if (current == null) return;
      _clearDraft(session, current);
    } else {
      _setDraft(
        session,
        _CloudDraft(value, key, current?.revision ?? _revision, base: _base),
      );
      if (!stopped) {
        _status = AccountStatus.saving;
        _timer?.cancel();
        _timer = Timer(const Duration(milliseconds: 300), () {
          _timer = null;
          unawaited(_flush());
        });
      }
    }
    _emit();
  }

  Future<void> _flush() async {
    final pending = _draft;
    final session = _session;
    if (_disposed ||
        busy ||
        _timer != null ||
        pending == null ||
        session == null ||
        _status != AccountStatus.saving) {
      return;
    }
    _sending = true;
    _emit();
    try {
      final write = _draftWrite;
      final persisted = write == null || await write;
      if (_disposed || _session != session || !identical(_draft, pending)) {
        return;
      }
      if (!persisted) {
        _status = AccountStatus.dirty;
        return;
      }
      final result = await _api.putSettings(
        session.token,
        session.userId,
        pending.revision,
        pending.value,
      );
      if (_disposed || _session != session) return;
      if (result.settings == null ||
          cloudSettingsKey(result.settings!) != pending.key) {
        throw const AccountApiException('INVALID_RESPONSE');
      }
      _observe(result, key: pending.key);
      final latest = _draft;
      if (identical(latest, pending)) {
        await _clearDraft(session, pending);
      } else if (latest != null) {
        // A newer edit may have arrived while PUT was in flight. Only this
        // confirmed write allows rebasing it, and it needs its own acknowledgement.
        _setDraft(
          session,
          _CloudDraft(latest.value, latest.key, result.revision, base: _base),
        );
      }
    } on AccountApiException catch (error) {
      if (_disposed || _session != session) return;
      if (await _identityFailure(error) || _disposed || _session != session) {
        return;
      }
      _timer?.cancel();
      _timer = null;
      if (error.code == 'REVISION_CONFLICT') {
        _status = AccountStatus.conflict;
        _conflict = null;
        _emit();
        await _readConflict(session);
      } else {
        _status = AccountStatus.dirty;
        _conflict = null;
      }
    } catch (_) {
      if (_disposed || _session != session) return;
      _timer?.cancel();
      _timer = null;
      _status = AccountStatus.dirty;
      _conflict = null;
    } finally {
      _sending = false;
      _emit();
      if (_status == AccountStatus.saving) unawaited(_flush());
    }
  }

  Future<void> importLocal() async {
    final candidate = _importCandidate;
    if (candidate == null || !hasImportCandidate) return;
    await _run(() => _settings.replaceCloud(candidate));
    _timer?.cancel();
    _timer = null;
    await _flush();
  }

  Future<void> retrySave() async {
    final session = _session;
    final pending = _draft;
    if (busy ||
        _status != AccountStatus.dirty ||
        session == null ||
        pending == null) {
      return;
    }
    if (_draftWrite != null) _persistDraft(session, pending);
    _status = AccountStatus.saving;
    await _flush();
  }

  Future<void> _readConflict(AccountSession session) async {
    try {
      final snapshot = await _api.getSettings(session.token, session.userId);
      if (_disposed || _session != session) return;
      final pending = _draft;
      final key = cloudSettingsKey(
        snapshot.settings ?? UserPreferences.defaults(),
      );
      if (pending != null && pending.key == key) {
        _observe(snapshot, key: key);
        await _clearDraft(session, pending);
      } else {
        _conflict = snapshot;
      }
    } on AccountApiException catch (error) {
      if (!_disposed && _session == session) {
        _conflict = null;
        await _identityFailure(error);
      }
    }
  }

  Future<void> refreshConflict() => _run(() async {
    final session = _session;
    if (_status == AccountStatus.conflict && session != null) {
      await _readConflict(session);
    }
  });

  Future<void> useCloudVersion() => _run(() async {
    final session = _session;
    final pending = _draft;
    if (_status != AccountStatus.conflict ||
        session == null ||
        pending == null) {
      return;
    }
    final expected = _settings.value;
    CloudSnapshot snapshot;
    try {
      snapshot = await _api.getSettings(session.token, session.userId);
    } on AccountApiException catch (error) {
      if (!_disposed && _session == session && !await _identityFailure(error)) {
        rethrow;
      }
      return;
    }
    if (_disposed || _session != session) return;
    const changed = '偏好在读取云端版本时已更改，请重试';
    if (!identical(_draft, pending) || !identical(_settings.value, expected)) {
      throw StateError(changed);
    }
    final reviewed = _conflict;
    if (reviewed != null && reviewed.revision != snapshot.revision) {
      // The cloud moved while the user was reviewing. Refresh the preview and
      // make them confirm against the version they can now see.
      _conflict = snapshot;
      _emit();
      throw const AccountApiException('REVISION_CONFLICT');
    }
    // Do not discard the in-memory version if its durable backup cannot be
    // removed; otherwise it could be unexpectedly restored on the next launch.
    final removal = _persistDraft(session, null);
    if (removal != null && !await removal) {
      throw StateError(_draftCleanupNotice);
    }
    if (_disposed || _session != session) return;
    if (!identical(_draft, pending)) throw StateError(changed);
    _applyingCloud = true;
    try {
      await _settings.replaceCloud(snapshot.settings, expected: expected);
      if (_disposed || _session != session) return;
      _importCandidate = null;
      _observe(snapshot);
      _finishDraft(pending);
    } catch (_) {
      if (!_disposed && _session == session && identical(_draft, pending)) {
        await _persistDraft(session, pending);
      }
      rethrow;
    } finally {
      _applyingCloud = false;
      _settingsChanged();
    }
  });

  Future<void> overwriteCloud() async {
    final session = _session;
    final pending = _draft;
    if (busy || !canOverwrite || session == null || pending == null) return;
    final conflict = _conflict!;
    _observe(conflict);
    _setDraft(
      session,
      _CloudDraft(pending.value, pending.key, conflict.revision, base: _base),
    );
    _status = AccountStatus.saving;
    await _flush();
  }

  /// Applies the merge the user reviewed. Returns false when the cloud version
  /// or the local draft changed since [reviewed] was shown, or when the plan
  /// cannot be applied; the preview must then be read and confirmed again.
  Future<bool> mergeConflict(CloudConflict reviewed, {MergeSide? side}) async {
    final session = _session;
    final observed = _conflict;
    final versions = conflict;
    if (busy ||
        session == null ||
        observed == null ||
        versions == null ||
        reviewed.revision != observed.revision ||
        cloudSettingsKey(reviewed.local) != cloudSettingsKey(versions.local)) {
      return false;
    }
    final merged = planCloudMerge(
      base: versions.base,
      local: versions.local,
      remote: versions.remote,
      side: side,
    ).settings;
    if (merged == null) return false;
    final expected = _settings.value;
    _applyingCloud = true;
    try {
      await _settings.replaceCloud(merged, expected: expected);
    } finally {
      _applyingCloud = false;
    }
    if (_disposed || _session != session) return false;
    // Advance the merge base before retrying. A second 412 must rebase against
    // the version just reviewed, not the original or the unacknowledged PUT.
    _observe(observed);
    _setDraft(
      session,
      _CloudDraft(
        merged,
        cloudSettingsKey(merged),
        observed.revision,
        base: _base,
      ),
    );
    _status = AccountStatus.saving;
    _timer?.cancel();
    _timer = null;
    _emit();
    await _flush();
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _deletion = null;
    _timer?.cancel();
    _settings.removeListener(_settingsChanged);
    unawaited(_oidcBrowserReturns.close());
    recommendations.dispose();
    _api.dispose();
    super.dispose();
  }
}
