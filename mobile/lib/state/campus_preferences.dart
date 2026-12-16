import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/account_api.dart' show AccountApiException;
import '../data/campus_preferences.dart';
import '../data/local_store.dart';
import '../data/models.dart';
import 'account.dart';
import 'campus_feed.dart';
import 'user_settings.dart';

const _storagePrefix = 'notifai-campus:v1:';
const _emptyPreferences = CampusPreferences(
  role: '',
  starredSources: [],
  searches: [],
);

/// The roles a reader may pick, in the order the web page offers them.
const campusRoleChoices = ['本科生', '研究生', '新生', '暂不设置'];

const _roleByIdentity = {
  'freshman': '新生',
  'undergraduate': '本科生',
  'postgraduate': '研究生',
  'custom': '暂不设置',
};

/// The label is limited by code units, and a truncated surrogate pair would
/// make the whole rule unportable.
String _cloudLabel(String label) {
  final buffer = StringBuffer();
  var length = 0;
  for (final unit in label.runes) {
    final size = unit > 0xFFFF ? 2 : 1;
    if (length + size > 80) break;
    buffer.writeCharCode(unit);
    length += size;
  }
  return buffer.toString().trimRight();
}

/// Only the filters the campus document accepts may travel; a rule keeps its
/// own richer filters on this device.
CampusSavedSearch? _toCloud(String id, CampusRule rule) {
  final query = <String, String>{
    for (final entry in rule.query.entries)
      if (campusFilterKeys.contains(entry.key)) entry.key: entry.value,
  };
  if (!query.containsKey('mode')) return null;
  try {
    return CampusSavedSearch.fromJson({
      'id': id,
      'label': _cloudLabel(rule.label),
      'query': query,
      'weekday': rule.weekday,
    });
  } on DataValidationException {
    return null;
  }
}

SavedCampusRule? _toLocal(CampusSavedSearch search) {
  try {
    return (
      id: validatedOccurrenceId(search.id),
      rule: CampusRule.fromJson(<String, dynamic>{
        'query': <String, dynamic>{...search.query},
        'weekday': search.weekday,
      }),
    );
  } on DataValidationException {
    return null;
  }
}

/// Object key order is not a difference; compare the sorted documents.
String _canonical(Object? value) => jsonEncode(switch (value) {
  Map<Object?, Object?> map => {
    for (final key in map.keys.map((key) => '$key').toList()..sort())
      key: _canonical(map[key]),
  },
  List<Object?> list => [for (final item in list) _canonical(item)],
  _ => value,
});

/// The campus role, starred sources and saved searches. They live in their own
/// document: a device may opt in to syncing them, and they never travel with
/// the ordinary cloud settings. Browsing history and personal tasks stay here.
class CampusPreferencesController extends ChangeNotifier {
  CampusPreferencesController({
    required LocalStore store,
    required UserSettings settings,
    AccountController? account,
  }) : _store = store,
       _settings = settings,
       _account = account {
    _settings.addListener(_onEnvironment);
    _account?.addListener(_onEnvironment);
    _rules = CampusRules(store, settings, account).changes
      ..addListener(_onRules);
    unawaited(_restore(_ownerNow));
  }

  final LocalStore _store;
  final UserSettings _settings;
  final AccountController? _account;
  late final ValueNotifier<int> _rules;

  String? _owner;
  String _role = '';
  List<CampusSavedSearch> _searches = const [];
  List<CampusSavedSearch> _unrepresented = const [];
  Set<String> _stars = const {};
  bool _syncEnabled = false;
  bool _dirty = false;
  bool _readOnly = false;
  bool _syncing = false;

  /// Adoptions in flight, so a cancelled one cannot release the next one's
  /// guard on the shared rule and star stores.
  int _adopting = 0;
  bool _wasAvailable = false;
  bool _disposed = false;
  int _revision = 0;
  int _sequence = 0;
  int _syncToken = 0;
  CampusSnapshot? _conflict;
  String? _syncError, _error, _storageError;
  bool _searchesLoaded = false;
  bool _deferred = false;
  bool _stored = false;
  Future<void> _writes = Future<void>.value();

  /// The owner is the profile whose document is loaded. An account request in
  /// flight is still the same owner: only a profile switch changes it.
  String? get _ownerNow {
    if (!_settings.profileReady) return null;
    final user = _account?.user;
    if (user == null) return _settings.accountMode ? null : 'guest';
    return _settings.accountMode && _settings.accountId == user.id
        ? user.id
        : null;
  }

  String get role => _role;
  Set<String> get starredSources => _settings.starredSources;
  List<CampusSavedSearch> get searches => List.unmodifiable(_searches);
  bool get syncEnabled => _syncEnabled;
  bool get syncing => _syncing;
  String? get syncError => _syncError;
  String? get error => _error ?? _storageError;
  CampusSnapshot? get conflict => _conflict;

  /// A device can only sync while a verified account owns this profile.
  bool get syncAvailable =>
      _owner != null && _owner != 'guest' && _account?.user?.id == _owner;

  /// What this device would send, including rules it cannot replay locally.
  CampusPreferences get preferences => CampusPreferences(
    role: _role,
    starredSources: [..._settings.starredSources],
    searches: [..._searches],
  );

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void _cancelSync() {
    _syncToken++;
    _syncing = false;
  }

  void _onEnvironment() {
    final owner = _ownerNow;
    if (owner != _owner) {
      unawaited(_restore(owner));
      return;
    }
    if (_adopting > 0) return;
    // A wizard finished after this device loaded its document still chooses
    // the guest's role, until the reader picks one here.
    if (!_stored && _role.isEmpty && !_dirty && owner == 'guest') {
      unawaited(_migrateGuestRole());
    }
    final stars = _settings.starredSources;
    if (!setEquals(stars, _stars)) {
      _stars = stars;
      _dirty = true;
      unawaited(_persist());
      _emit();
      if (_conflict == null && _syncError == null) {
        unawaited(_sync(refresh: false));
      }
    }
    final available = syncAvailable;
    if (available && !_wasAvailable && _syncEnabled) unawaited(_sync());
    _wasAvailable = available;
    if (_deferred && available && _account?.busy != true) {
      _deferred = false;
      unawaited(_sync());
    }
  }

  void _onRules() {
    if (_owner == null || _adopting > 0) return;
    unawaited(_reloadSearches());
  }

  Future<void> _migrateGuestRole() async {
    final sequence = _sequence;
    try {
      final identity = await _store.read(onboardingIdentityStorageKey);
      if (sequence != _sequence || _stored || _role.isNotEmpty || _dirty) {
        return;
      }
      if (identity is String && _roleByIdentity.containsKey(identity)) {
        _role = _roleByIdentity[identity]!;
        _emit();
      }
    } on Exception {
      // An unreadable wizard choice simply leaves the role unset.
    }
  }

  Future<void> _reloadSearches() async {
    final sequence = _sequence;
    final List<CampusSavedSearch> searches;
    try {
      searches = await _readSearches();
    } on CampusSaveFailure {
      return;
    } on Exception {
      if (sequence != _sequence) return;
      _searchesLoaded = false;
      _error = '本机保存的搜索无法读取，已保留原数据。';
      _emit();
      return;
    }
    if (sequence != _sequence) return;
    _searchesLoaded = true;
    if (_canonical(searches) == _canonical(_searches)) return;
    _searches = searches;
    _dirty = true;
    _emit();
    await _persist();
    if (sequence != _sequence) return;
    if (_conflict == null && _syncError == null) {
      unawaited(_sync(refresh: false));
    }
  }

  Future<List<CampusSavedSearch>> _readSearches() async {
    final saved = await CampusRules(_store, _settings, _account).read();
    final mapped = <CampusSavedSearch>[];
    for (final entry in saved) {
      final search = _toCloud(entry.id, entry.rule);
      if (search != null) mapped.add(search);
    }
    final ids = {for (final search in mapped) search.id};
    return List.unmodifiable([
      ...mapped,
      for (final search in _unrepresented)
        if (!ids.contains(search.id)) search,
    ]);
  }

  Future<void> _restore(String? owner) async {
    final sequence = ++_sequence;
    _cancelSync();
    _owner = owner;
    _role = '';
    _searches = const [];
    _unrepresented = const [];
    _revision = 0;
    _dirty = false;
    _syncEnabled = false;
    _conflict = null;
    _syncError = _error = _storageError = null;
    _readOnly = false;
    _stars = _settings.starredSources;
    _wasAvailable = false;
    _stored = false;
    _searchesLoaded = false;
    _deferred = false;
    _emit();
    if (owner == null) return;
    final Object? raw;
    try {
      raw = await _store.read('$_storagePrefix$owner');
    } on Exception {
      if (sequence != _sequence) return;
      _readOnly = true;
      _storageError = '无法读取本机校园偏好，原数据未覆盖。新修改仅在当前页面有效。';
      _emit();
      return;
    }
    if (sequence != _sequence) return;
    if (raw == null) {
      // Never infer a role from the wizard's unselected default, and never
      // copy the wizard's guest choice into a signed-in account.
      if (owner == 'guest' && _settings.onboarded) await _migrateGuestRole();
    } else {
      try {
        final row = validatedRecord(raw);
        final revision = row['revision'];
        final role = row['role'];
        final preserved = row['unrepresented'];
        final enabled = row['enabled'];
        final dirty = row['dirty'];
        if (row['schemaVersion'] != 1 ||
            row['owner'] != owner ||
            enabled is! bool ||
            dirty is! bool ||
            revision is! int ||
            revision < 0 ||
            role is! String ||
            !campusRoles.contains(role) ||
            preserved is! List) {
          throw const DataValidationException('校园偏好数据无效');
        }
        final seen = <String>{};
        final kept = <CampusSavedSearch>[];
        for (final entry in preserved) {
          final search = CampusSavedSearch.fromJson(entry);
          if (seen.add(search.id)) kept.add(search);
        }
        _unrepresented = List.unmodifiable(kept);
        _role = role;
        _revision = revision;
        _dirty = dirty;
        _syncEnabled = owner != 'guest' && enabled;
        _stored = true;
      } on Exception {
        // Unreadable or future snapshots must survive a later write unchanged.
        _unrepresented = const [];
        _readOnly = true;
        _storageError = '无法读取本机校园偏好，原数据未覆盖。新修改仅在当前页面有效。';
        _emit();
        return;
      }
    }
    List<CampusSavedSearch>? searches;
    var unreadable = false;
    try {
      searches = await _readSearches();
    } on CampusSaveFailure {
      // The profile is still settling; a later change re-reads the rules.
    } on Exception {
      unreadable = true;
    }
    // A profile switch during the read has already reset this state; the late
    // result belongs to the previous owner and must not land here.
    if (sequence != _sequence) return;
    if (searches != null) {
      _searches = searches;
      _searchesLoaded = true;
    }
    if (unreadable) _error = '本机保存的搜索无法读取，已保留原数据。';
    _wasAvailable = syncAvailable;
    _emit();
    if (_syncEnabled && syncAvailable) unawaited(_sync());
  }

  Future<void> _persist() {
    final owner = _owner;
    if (_readOnly || owner == null) return Future<void>.value();
    final document = <String, dynamic>{
      'schemaVersion': 1,
      'owner': owner,
      'enabled': _syncEnabled,
      'revision': _revision,
      'dirty': _dirty,
      'role': _role,
      'unrepresented': [for (final search in _unrepresented) search.toJson()],
    };
    final write = _writes = _writes.then((_) async {
      if (owner != _owner) return;
      try {
        await _store.write('$_storagePrefix$owner', document);
        _storageError = null;
        _stored = true;
      } on Exception {
        _storageError = '校园偏好未能写入本机，请检查设备存储空间。';
      }
      _emit();
    });
    return write;
  }

  /// The document this device would send, or null when it is out of bounds.
  CampusPreferences? _document() {
    try {
      return CampusPreferences.fromJson({
        'role': _role,
        'starredSources': [..._settings.starredSources],
        'searches': [for (final search in _searches) search.toJson()],
      });
    } on DataValidationException {
      return null;
    }
  }

  Future<void> _adopt(CampusSnapshot remote, int token) async {
    final preferences = remote.preferences ?? _emptyPreferences;
    _role = preferences.role;
    _revision = remote.revision;
    _dirty = false;
    final rules = <SavedCampusRule>[];
    final unrepresented = <CampusSavedSearch>[];
    for (final search in preferences.searches) {
      final local = _toLocal(search);
      if (local == null) {
        unrepresented.add(search);
      } else {
        rules.add(local);
      }
    }
    _unrepresented = List.unmodifiable(unrepresented);
    _adopting++;
    try {
      await _settings.replaceSourceStars(preferences.starredSources);
      if (token != _syncToken) return;
      await CampusRules(_store, _settings, _account).adopt(rules);
      if (token != _syncToken) return;
      _stars = _settings.starredSources;
      final searches = await _readSearches();
      if (token != _syncToken) return;
      _searches = searches;
      _searchesLoaded = true;
      _conflict = null;
      await _persist();
    } on Exception {
      // Keep both versions visible rather than pushing a half-applied mix.
      if (token == _syncToken) _conflict = remote;
      rethrow;
    } finally {
      _adopting--;
    }
  }

  Future<void> _sync({bool refresh = true, CampusSnapshot? useRemote}) async {
    final account = _account;
    final owner = _owner;
    if (account == null ||
        owner == null ||
        owner == 'guest' ||
        !syncAvailable ||
        !_syncEnabled ||
        _syncing) {
      return;
    }
    if (account.busy) {
      _deferred = true;
      return;
    }
    final token = ++_syncToken;
    _syncing = true;
    _syncError = null;
    _emit();
    try {
      if (refresh) {
        final remote = await account.campusPreferences();
        if (token != _syncToken) return;
        final adopted = remote.preferences ?? _emptyPreferences;
        final local = preferences;
        // Stars and rules saved before this device ever synced are unsent too:
        // adopting an untouched cloud document would silently drop them.
        final unsent =
            _dirty ||
            (_revision == 0 &&
                _canonical(local.toJson()) !=
                    _canonical(_emptyPreferences.toJson()));
        if ((!unsent && remote.revision >= _revision) ||
            (useRemote != null &&
                useRemote.revision == remote.revision &&
                identical(useRemote, _conflict)) ||
            _canonical(adopted.toJson()) == _canonical(local.toJson())) {
          await _adopt(remote, token);
          return;
        }
        if (remote.revision != _revision) {
          // A restored account may predate this device's last successful save:
          // a lower revision is a conflict too, not an instruction to clear it.
          _dirty = true;
          _conflict = remote;
          await _persist();
          return;
        }
        if (unsent) _dirty = true;
      }
      while (_dirty) {
        if (!_searchesLoaded) {
          _syncError = '本机保存的搜索暂时无法读取，未上传。请稍后重试。';
          return;
        }
        final pending = _document();
        if (pending == null) {
          _syncError = '校园偏好超出可同步的范围，请先移除部分星标或搜索。';
          return;
        }
        final CampusSnapshot result;
        try {
          result = await account.saveCampusPreferences(_revision, pending);
        } on AccountApiException catch (error) {
          if (error.code != 'REVISION_CONFLICT') rethrow;
          if (token != _syncToken) return;
          final newer = await account.campusPreferences();
          if (token != _syncToken) return;
          _conflict = newer;
          return;
        }
        if (token != _syncToken) return;
        _revision = result.revision;
        // An edit during the request must be sent against the new revision.
        _dirty =
            _canonical(_document()?.toJson()) != _canonical(pending.toJson());
        await _persist();
      }
    } on AccountApiException catch (error) {
      if (error.code == 'ACCOUNT_CHANGED') unawaited(account.checkSession());
      // A cancelled run belongs to the previous owner or to the previous
      // toggle; its failure says nothing about the current one.
      if (token == _syncToken) {
        _syncError = '未能同步校园偏好，已保留本机版本。检查网络或账号后重试。';
      }
    } on Exception {
      if (token == _syncToken) {
        _syncError = '未能同步校园偏好，已保留本机版本。检查网络或账号后重试。';
      }
    } finally {
      if (token == _syncToken) {
        _syncing = false;
        _emit();
      }
    }
  }

  Future<void> _edit(String role) async {
    if (_owner == null) {
      _error = '账号状态确认中，请稍后再试。';
      _emit();
      return;
    }
    _error = null;
    if (_conflict != null && _syncing) _cancelSync();
    _role = role;
    _dirty = true;
    _emit();
    await _persist();
    if (_conflict == null && _syncError == null) await _sync(refresh: false);
  }

  Future<void> setRole(String role) {
    if (role != '' && !campusRoles.contains(role)) {
      _error = '请选择有效身份。';
      _emit();
      return Future<void>.value();
    }
    return _edit(role);
  }

  Future<void> toggleSource(String sourceId) async {
    if (!isValidSourceId(sourceId)) {
      _error = '来源标识无效，请刷新来源目录。';
      _emit();
      return;
    }
    try {
      await _settings.toggleSourceStar(sourceId);
      _error = null;
      _emit();
    } on FormatException catch (error) {
      _error = error.message;
      _emit();
    }
  }

  Future<void> setSyncEnabled(bool enabled) async {
    if (_account?.user == null ||
        _owner == null ||
        (enabled && !syncAvailable)) {
      return;
    }
    _cancelSync();
    _syncEnabled = enabled;
    _syncError = null;
    _conflict = null;
    await _persist();
    _emit();
    if (enabled) await _sync();
  }

  Future<void> resolveConflict(String choice) async {
    final remote = _conflict;
    if (remote == null || _syncing || !syncAvailable) return;
    if (choice == 'remote') {
      await _sync(useRemote: remote);
      return;
    }
    _revision = remote.revision;
    _conflict = null;
    await _persist();
    _emit();
    await _sync(refresh: false);
  }

  Future<void> refresh() => _sync();

  @override
  void dispose() {
    _disposed = true;
    _sequence++;
    _syncToken++;
    _settings.removeListener(_onEnvironment);
    _account?.removeListener(_onEnvironment);
    _rules.removeListener(_onRules);
    super.dispose();
  }
}
