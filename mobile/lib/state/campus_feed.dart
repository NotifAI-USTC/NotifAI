import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/campus_feed_api.dart';
import '../data/local_store.dart';

// The organizer screens are parts of one library and cannot import on their
// own; they reach the campus preference types through this module.
export '../data/campus_preferences.dart'
    show CampusPreferences, CampusSavedSearch, CampusSnapshot;
export 'campus_preferences.dart'
    show CampusPreferencesController, campusRoleChoices;
import '../data/models.dart';
import '../ui/session_schedule.dart' show beijingDay;
import 'account.dart';
import 'saved_searches.dart' show savedSearchOwner;
import 'user_settings.dart';

class CampusQuery {
  const CampusQuery({
    this.mode = 'all',
    this.q = '',
    this.filters = const {},
    this.literal = false,
    this.exact = false,
    this.offsets = const {},
  });
  final String mode, q;
  final Map<String, String> filters;
  final bool literal, exact;
  final Map<String, int> offsets;
  String get text => q.isNotEmpty ? q : filters['keyword'] ?? '';
}

typedef CampusScope = ({
  List<String> followed,
  List<String> starred,
  List<String> blocked,
  List<String> read,
});

/// The submitted overrides and the server's interpretation are different:
/// paging replays the former; chips and saved rules describe the latter.
class CampusFeed extends ChangeNotifier {
  CampusFeed(this.api, {this.scope});
  final CampusFeedApi api;
  final CampusScope Function()? scope;
  CampusQuery last = const CampusQuery();
  CampusQuery? submitted;
  CampusResult? result;
  bool loading = false;
  String? error;
  int _request = 0;

  String get mode =>
      (loading || error != null ? null : result?.mode) ??
      (last.mode == 'search' ? 'all' : last.mode);
  Map<String, String> get filters =>
      loading || error != null ? last.filters : result?.filters ?? last.filters;

  Future<void> load(CampusQuery query) async {
    final request = ++_request;
    last = query;
    error = null;
    loading = true;
    notifyListeners();
    try {
      final profile = scope?.call();
      if ((profile?.blocked.length ?? 0) > 100) {
        error = '屏蔽词超过 100 个，请在订阅与屏蔽中调整。';
        return;
      }
      if ((profile?.followed.length ?? 0) > 500 ||
          (profile?.starred.length ?? 0) > 500) {
        error = '关注或星标来源超过 500 个，请调整后重试。';
        return;
      }
      final data = await api.feed(
        mode: query.mode,
        q: query.q,
        filters: query.filters,
        literal: query.literal,
        exact: query.exact,
        offsets: query.offsets,
        followed: profile?.followed ?? const [],
        starred: profile?.starred ?? const [],
        blocked: profile?.blocked ?? const [],
        read: profile?.read ?? const [],
      );
      if (request != _request) return;
      result = data;
      submitted = query;
    } on Exception {
      if (request == _request) error = '暂时无法加载校园发现，请检查网络或调整条件后重试。';
    } finally {
      if (request == _request) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> retry() => load(last);
  Future<void> fresh([String mode = 'all', String q = '']) =>
      load(CampusQuery(mode: mode, q: q));
  Future<void> clear() => fresh(mode);

  Future<void> submit(
    String text, {
    Map<String, String> changes = const {},
    String? target,
  }) {
    final q = text.trim();
    final changed = q != last.text;
    // An explicit removal only suppresses inference for the current sentence.
    final next = {
      for (final entry in last.filters.entries)
        if (!changed || (entry.key != 'keyword' && entry.value.isNotEmpty))
          entry.key: entry.value,
      ...changes,
    };
    return load(
      CampusQuery(
        mode:
            target ??
            (changed && mode == 'all' && q.isNotEmpty ? 'search' : last.mode),
        q: changed ? q : last.q,
        filters: next,
        literal: !changed && last.literal,
        exact: last.exact,
      ),
    );
  }

  Future<void> amend(Map<String, String> changes) =>
      submit(last.text, changes: changes, target: mode);
  Future<void> remove(String key) => amend({key: ''});
  Future<void> matching({bool? literal, bool? exact}) {
    final next = {...last.filters};
    if (last.q.isNotEmpty && literal != null && literal != last.literal) {
      next.remove('keyword');
    }
    return load(
      CampusQuery(
        mode: last.mode,
        q: last.q,
        filters: next,
        literal: literal ?? last.literal,
        exact: exact ?? last.exact,
      ),
    );
  }

  Future<void> paginate(CampusGroup group, int direction) async {
    final prior = submitted;
    final page = result?.groups[group];
    if (loading || prior == null || page == null) return;
    final offset = page.offset + direction * campusPageSize;
    if (offset < 0 || (direction > 0 && offset >= page.total)) return;
    await load(
      CampusQuery(
        mode: prior.mode,
        q: prior.q,
        filters: prior.filters,
        literal: prior.literal,
        exact: prior.exact,
        offsets: {...prior.offsets, group.offsetKey: offset},
      ),
    );
  }

  @override
  void dispose() {
    _request++;
    super.dispose();
  }
}

String campusCondition(String key, String value, {String? source}) {
  final label = campusFilterLabels[key]!;
  if (campusToggles.contains(key)) return label;
  return '$label：${key == 'sourceId' ? source ?? value : value}';
}

const campusWeekdays = ['', '一', '二', '三', '四', '五', '六', '日'];
final _personal = RegExp(
  r'本科|研究生|硕士|博士|新生|毕业生|留学生|年级|\d{2}[级届]|[大研][一二三四]|教职工|辅导员',
);

/// Only resolved filters are persisted. Neither private lists nor the original
/// sentence belong in a replayable rule or a public URL.
class CampusRule {
  CampusRule._(this.query, this.weekday);
  final Map<String, String> query;
  final int? weekday;

  factory CampusRule.fromResult(
    CampusResult result, {
    required bool exact,
    bool weekly = false,
  }) {
    final query = {
      'mode': result.mode,
      for (final key in campusFilterLabels.keys)
        if (result.filters[key]?.isNotEmpty == true) key: result.filters[key]!,
      if (result.literal) 'literal': '1',
      if (exact) 'exact': '1',
    };
    final date = weekly ? query.remove('date') : null;
    return CampusRule._(
      Map.unmodifiable(query),
      date == null ? null : parseDateOnly(date).weekday,
    );
  }

  factory CampusRule.fromJson(Object? value) {
    final row = validatedRecord(value);
    final raw = validatedRecord(row['query']);
    final weekday = row['weekday'];
    if (!campusModes.containsKey(raw['mode']) ||
        (weekday != null &&
            (weekday is! int ||
                weekday < 1 ||
                weekday > 7 ||
                raw.containsKey('date')))) {
      throw const DataValidationException('保存的校园搜索无效');
    }
    for (final flag in const ['exact', 'literal']) {
      if (raw.containsKey(flag) && raw[flag] != '1') {
        throw const DataValidationException('搜索方式无效');
      }
    }
    campusFilters(
      {...raw}..removeWhere(
        (key, _) => const {'mode', 'exact', 'literal'}.contains(key),
      ),
    );
    return CampusRule._(Map<String, String>.unmodifiable(raw), weekday as int?);
  }

  String describe({String? source}) => [
    campusModes[query['mode']],
    if (weekday != null) '每周${campusWeekdays[weekday!]}',
    for (final key in campusFilterLabels.keys)
      if (query.containsKey(key))
        campusCondition(key, query[key]!, source: source),
    if (query.containsKey('literal')) '整句匹配',
    if (query.containsKey('exact')) '只看原词',
  ].join(' · ');

  String get label =>
      String.fromCharCodes(describe().runes.take(80)).trimRight();

  CampusQuery replay({String? today}) {
    final filters = {
      for (final key in campusFilterLabels.keys)
        if (query.containsKey(key)) key: query[key]!,
    };
    if (weekday != null) {
      final day = DateTime.parse('${today ?? beijingDay()}T00:00:00Z');
      filters['date'] = dateOnly(
        day.add(Duration(days: (weekday! - day.weekday) % 7)),
      );
    }
    return CampusQuery(
      mode: query['mode']!,
      filters: filters,
      exact: query['exact'] == '1',
      literal: query['literal'] == '1',
    );
  }

  CampusRule public(Iterable<String> blocked) {
    final safe = {...query}
      ..removeWhere(
        (key, _) => key == 'audience' || campusToggles.contains(key),
      );
    final audience = query['audience'];
    for (final key in const ['keyword', 'subject']) {
      final value = safe[key];
      if (value == null) continue;
      if (_personal.hasMatch(value) ||
          (audience != null && value.contains(audience)) ||
          blocked.any(
            (word) => value.toLowerCase().contains(word.toLowerCase()),
          )) {
        safe.remove(key);
      }
    }
    return CampusRule._(Map.unmodifiable(safe), null);
  }

  String publicLink(String base, Iterable<String> blocked) =>
      '$base#/discover?${Uri(queryParameters: public(blocked).query).query}';
}

typedef SavedCampusRule = ({String id, CampusRule rule});

enum CampusSaveFailure implements Exception { duplicate, full, unavailable }

class CampusRules {
  CampusRules(this.store, this.settings, this.account)
    : _version = settings.profileVersion,
      _owner = savedSearchOwner(settings, account);
  final LocalStore store;
  final UserSettings settings;
  final AccountController? account;
  final int _version;
  final String? _owner;
  static final _writes = Expando<Future<void>>();
  static final _signals = Expando<ValueNotifier<int>>();

  /// Bumped after every persisted change, on any owner, so observers that keep
  /// a copy of these rules can re-read them.
  ValueNotifier<int> get changes => _signals[store] ??= ValueNotifier(0);

  bool get available =>
      _owner != null &&
      settings.profileVersion == _version &&
      savedSearchOwner(settings, account) == _owner;
  String get _key =>
      'campus-searches.v1:${_owner == 'guest' ? 'guest' : 'account:$_owner'}';
  void _check() {
    if (!available) throw CampusSaveFailure.unavailable;
  }

  Future<List<SavedCampusRule>> read() async {
    _check();
    final data = await store.read(_key);
    _check();
    if (data == null) return [];
    if (data is! List || data.length > 50) {
      throw const DataValidationException('已保存的校园搜索无效');
    }
    final ids = <String>{};
    final rules = <SavedCampusRule>[];
    for (final row in data) {
      final rule = CampusRule.fromJson(row);
      final id = validatedOccurrenceId(row['id']);
      if (!ids.add(id)) throw const DataValidationException('校园搜索重复');
      rules.add((id: id, rule: rule));
    }
    return rules;
  }

  Future<List<SavedCampusRule>> _edit(
    void Function(List<SavedCampusRule>) change,
  ) {
    final job = (_writes[store] ?? Future<void>.value()).then((_) async {
      final rules = await read();
      _check();
      change(rules);
      await store.write(_key, [
        for (final entry in rules)
          {
            'id': entry.id,
            'query': entry.rule.query,
            if (entry.rule.weekday != null) 'weekday': entry.rule.weekday,
          },
      ]);
      _check();
      changes.value++;
      return rules;
    });
    _writes[store] = job.then<void>((_) {}, onError: (Object _) {});
    return job;
  }

  Future<List<SavedCampusRule>> save(CampusRule rule) => _edit((rules) {
    if (rules.any(
      (e) =>
          e.rule.weekday == rule.weekday && mapEquals(e.rule.query, rule.query),
    )) {
      throw CampusSaveFailure.duplicate;
    }
    if (rules.length >= 50) throw CampusSaveFailure.full;
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    rules.insert(0, (id: id, rule: rule));
  });
  Future<List<SavedCampusRule>> remove(String id) =>
      _edit((rules) => rules.removeWhere((e) => e.id == id));

  /// Replace this device's rules with a version adopted from another device.
  Future<List<SavedCampusRule>> adopt(Iterable<SavedCampusRule> adopted) =>
      _edit((rules) {
        final next = adopted.toList();
        final ids = <String>{};
        for (final entry in next) {
          validatedOccurrenceId(entry.id);
          if (!ids.add(entry.id)) {
            throw const DataValidationException('校园搜索重复');
          }
        }
        if (next.length > 50) {
          throw const DataValidationException('已保存的校园搜索无效');
        }
        rules
          ..clear()
          ..addAll(next);
      });
}
