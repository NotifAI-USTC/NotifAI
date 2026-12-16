import 'dart:math';

import 'package:flutter/foundation.dart' show mapEquals;

import '../data/feeds_api.dart';
import '../data/local_store.dart';
import '../data/models.dart';
import 'account.dart';
import 'user_settings.dart';

/// A stored login is not a guest while its identity is being checked.
String? savedSearchOwner(UserSettings settings, AccountController? account) {
  if (!settings.profileReady || account?.busy == true) return null;
  final status = account?.status ?? AccountStatus.guest;
  if (!settings.accountMode) {
    return status == AccountStatus.guest && account?.user == null
        ? 'guest'
        : null;
  }
  final id = settings.accountId;
  if (id == null ||
      account?.user?.id != id ||
      !RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
      !const {
        AccountStatus.synced,
        AccountStatus.saving,
        AccountStatus.dirty,
        AccountStatus.conflict,
      }.contains(status)) {
    return null;
  }
  return id;
}

typedef SavedSearch = ({String id, SearchRule search});

enum SearchSaveFailure implements Exception { duplicate, full }

/// Serialize read/modify/write across pages using the same store. The caller
/// must open a fresh workspace after switching profiles, even on re-login.
class SavedSearches {
  SavedSearches(this._store, this._settings, {AccountController? account})
    : _account = account,
      _version = _settings.profileVersion,
      _owner = savedSearchOwner(_settings, account);

  final LocalStore _store;
  final UserSettings _settings;
  final AccountController? _account;
  final int _version;
  final String? _owner;
  static const limit = 40;
  static final _tails = Expando<Future<void>>();
  String get _key =>
      'saved-searches.v1:${_owner == 'guest' ? 'guest' : 'account:$_owner'}';

  void _check() {
    if (_owner == null ||
        _settings.profileVersion != _version ||
        savedSearchOwner(_settings, _account) != _owner) {
      throw StateError('账号已切换或尚未就绪');
    }
  }

  Future<List<SavedSearch>> _update([
    bool Function(List<SavedSearch>)? change,
  ]) {
    final operation = (_tails[_store] ?? Future<void>.value()).then((_) async {
      _check();
      final raw = await _store.read(_key);
      _check();
      final items = <SavedSearch>[];
      if (raw != null) {
        final data = validatedRecord(raw);
        final rows = data['items'];
        if (data['version'] != 1 ||
            data.length != 2 ||
            rows is! List ||
            rows.length > limit) {
          throw const DataValidationException('本机搜索数据无效');
        }
        final ids = <String>{};
        for (final value in rows) {
          final row = validatedRecord(value);
          final id = validatedOccurrenceId(row['id']);
          if (row.length != 2 || !ids.add(id)) {
            throw const DataValidationException('本机搜索记录无效');
          }
          items.add((id: id, search: SearchRule.fromJson(row['search'])));
        }
      }
      if (change != null && change(items)) {
        await _store.write(
          _key,
          items.isEmpty
              ? null
              : {
                  'version': 1,
                  'items': [
                    for (final item in items)
                      {'id': item.id, 'search': item.search.toJson()},
                  ],
                },
        );
        _check();
      }
      return items;
    });
    _tails[_store] = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<List<SavedSearch>> read() => _update();

  Future<List<SavedSearch>> save(SearchRule search) => _update((items) {
    final query = search.toJson();
    if (items.any((item) => mapEquals(item.search.toJson(), query))) {
      throw SearchSaveFailure.duplicate;
    }
    if (items.length >= limit) throw SearchSaveFailure.full;
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    items.insert(0, (id: id, search: search));
    return true;
  });

  Future<List<SavedSearch>> remove(String id) => _update((items) {
    final index = items.indexWhere((item) => item.id == id);
    if (index == -1) return false;
    items.removeAt(index);
    return true;
  });
}
