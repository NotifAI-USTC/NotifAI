import 'models.dart';

/// Campus preferences sync independently of cloud settings: the role, starred
/// sources and explicitly saved searches. Personal tasks are never included.

const campusRoles = {'', '本科生', '研究生', '新生', '暂不设置'};

const campusFilterKeys = {
  'mode',
  'exact',
  'literal',
  'date',
  'from',
  'to',
  'after',
  'before',
  'campus',
  'preferCampus',
  'category',
  'subject',
  'format',
  'registration',
  'audience',
  'stage',
  'channel',
  'sourceId',
  'unread',
  'starred',
  'followed',
  'deadlineFrom',
  'deadlineTo',
  'year',
  'keyword',
};

const _flagKeys = {'unread', 'starred', 'followed', 'exact', 'literal'};
const _dateKeys = {'date', 'from', 'to', 'deadlineFrom', 'deadlineTo'};
final _searchId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$');
final _clock = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
final _year = RegExp(r'^\d{4}$');

const _invalid = DataValidationException('校园偏好数据无效');

String _filterText(Object? value, int limit) {
  if (value is! String ||
      value.length > limit ||
      value.toLowerCase().contains('calendar-feeds/private/') ||
      value.runes.any((unit) => unit < 32 || (unit >= 127 && unit <= 159))) {
    throw _invalid;
  }
  return value;
}

void _validateQuery(Map<String, String> query) {
  if (!const {'all', 'activities', 'notices'}.contains(query['mode'])) {
    throw _invalid;
  }
  for (final entry in query.entries) {
    if (!campusFilterKeys.contains(entry.key)) throw _invalid;
    if (_flagKeys.contains(entry.key) && entry.value != '1') throw _invalid;
    if (_dateKeys.contains(entry.key)) {
      try {
        parseDateOnly(entry.value);
      } on DataValidationException {
        throw _invalid;
      }
    }
    if (const {'after', 'before'}.contains(entry.key) &&
        !_clock.hasMatch(entry.value)) {
      throw _invalid;
    }
    if (entry.key == 'year' && !_year.hasMatch(entry.value)) throw _invalid;
    if (entry.key == 'sourceId' && !isValidSourceId(entry.value)) {
      throw _invalid;
    }
  }
  for (final (start, end) in const [
    ('from', 'to'),
    ('deadlineFrom', 'deadlineTo'),
    ('after', 'before'),
  ]) {
    final left = query[start];
    final right = query[end];
    if (left != null &&
        right != null &&
        (left.compareTo(right) > 0 || (start == 'after' && left == right))) {
      throw _invalid;
    }
  }
}

class CampusSavedSearch {
  const CampusSavedSearch({
    required this.id,
    required this.label,
    required this.query,
    this.weekday,
  });

  final String id, label;
  final Map<String, String> query;

  /// 1 (Monday) to 7 (Sunday) when the rule repeats weekly.
  final int? weekday;

  factory CampusSavedSearch.fromJson(Object? value) {
    final r = validatedRecord(value);
    if (!const {'id', 'label', 'query'}.every(r.containsKey) ||
        r.keys.any(
          (key) =>
              key != 'weekday' && !const {'id', 'label', 'query'}.contains(key),
        )) {
      throw _invalid;
    }
    final raw = r['query'];
    if (raw is! Map || raw.length > campusFilterKeys.length) throw _invalid;
    final query = <String, String>{};
    for (final entry in raw.entries) {
      if (entry.key is! String) throw _invalid;
      query[entry.key as String] = _filterText(entry.value, 160);
    }
    final weekday = r['weekday'];
    if (weekday != null && (weekday is! int || weekday < 1 || weekday > 7)) {
      throw _invalid;
    }
    final id = r['id'];
    if (id is! String || !_searchId.hasMatch(id)) throw _invalid;
    final search = CampusSavedSearch(
      id: id,
      label: _filterText(r['label'], 80),
      query: query,
      weekday: weekday as int?,
    );
    _validateQuery(search.query);
    return search;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'query': query,
    'weekday': weekday,
  };
}

class CampusPreferences {
  const CampusPreferences({
    required this.role,
    required this.starredSources,
    required this.searches,
  });

  final String role;
  final List<String> starredSources;
  final List<CampusSavedSearch> searches;

  static const maxStarredSources = 500;
  static const maxSearches = 50;

  factory CampusPreferences.fromJson(Object? value) {
    final r = validatedRecord(value);
    if (!const {'role', 'starredSources', 'searches'}.every(r.containsKey) ||
        r.length != 3) {
      throw _invalid;
    }
    final role = r['role'];
    final starred = r['starredSources'];
    final searches = r['searches'];
    if (role is! String ||
        !campusRoles.contains(role) ||
        starred is! List ||
        starred.length > maxStarredSources ||
        searches is! List ||
        searches.length > maxSearches) {
      throw _invalid;
    }
    final sources = <String>[];
    for (final source in starred) {
      if (!isValidSourceId(source) || sources.contains(source)) throw _invalid;
      sources.add(source as String);
    }
    final rules = <CampusSavedSearch>[];
    final ids = <String>{};
    for (final rule in searches) {
      final search = CampusSavedSearch.fromJson(rule);
      if (!ids.add(search.id)) throw _invalid;
      rules.add(search);
    }
    return CampusPreferences(
      role: role,
      starredSources: sources,
      searches: rules,
    );
  }

  Map<String, Object> toJson() => {
    'role': role,
    'starredSources': starredSources,
    'searches': [for (final search in searches) search.toJson()],
  };
}

class CampusSnapshot {
  const CampusSnapshot({required this.revision, required this.preferences});

  final int revision;
  final CampusPreferences? preferences;
}
