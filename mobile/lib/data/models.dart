import 'dart:convert';

const Map<String, String> categoryNames = {
  'course_selection': '选课通知',
  'exam': '考试安排',
  'scholarship': '奖学金',
  'academic_lecture': '学术讲座',
  'campus_event': '校园活动',
  'enrollment': '招生信息',
  'course_info': '教学安排',
  'graduation': '毕业相关',
  'internship_job': '实习就业',
  'library': '图书馆通知',
  'admin': '行政通知',
  'research': '科研通知',
  'competition': '竞赛通知',
  'abroad': '国际交流',
  'party': '党建团学',
  'logistics': '后勤服务',
  'other': '其他通知',
};
const Map<String, String> contentTypeNames = {
  'news': '新闻',
  'notice': '通知/公告',
  'public_notice': '公示',
  'other': '其他',
};

class DataValidationException implements Exception {
  const DataValidationException(this.message);
  final String message;
  @override
  String toString() => '通知数据无效：$message';
}

const sourceAliases = {
  '计算机科学与技术学院': '计算机学院',
  '招生办公室': '本科招生网',
  '国际合作与交流部': '国际合作交流',
};

String normalizeSource(String source) => sourceAliases[source] ?? source;

const trustedNoticeHosts = ['ustc.edu.cn', 'ustclug.org'];

bool isTrustedNoticeHost(String host) {
  final value = host.toLowerCase();
  return trustedNoticeHosts.any(
    (domain) => value == domain || value.endsWith('.$domain'),
  );
}

String publishDateLabel(String? value) =>
    value == null || value.isEmpty ? '未知' : value;

int comparePublishDates(String? a, String? b) {
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return a.compareTo(b);
}

bool isValidNoticeId(Object? value) =>
    value is String &&
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$').hasMatch(value);
String validatedNoticeId(Object? value) {
  if (!isValidNoticeId(value)) {
    throw const DataValidationException('通知 ID 格式无效');
  }
  return value as String;
}

Map<String, dynamic> validatedRecord(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const DataValidationException('必须是对象');
  }
  return value;
}

String _text(Object? value, String field, int max) {
  if (value is! String || value.isEmpty || value.length > max) {
    throw DataValidationException('$field 长度或类型无效');
  }
  return value;
}

String _optionalText(Object? value, int max) => value is! String
    ? ''
    : value.length > max
    ? value.substring(0, max)
    : value;
int validatedCount(Object? value, {int max = 9007199254740991}) {
  if (value is! num ||
      !value.isFinite ||
      value != value.truncateToDouble() ||
      value < 0 ||
      value > max) {
    throw const DataValidationException('计数必须是有效非负整数');
  }
  return value.toInt();
}

DateTime parseDateOnly(String value) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (match == null) {
    throw const DataValidationException('日期必须使用 YYYY-MM-DD 格式');
  }
  final y = int.parse(match[1]!);
  final m = int.parse(match[2]!);
  final d = int.parse(match[3]!);
  final result = DateTime(y, m, d);
  if (y < 2000 ||
      y > 2100 ||
      result.year != y ||
      result.month != m ||
      result.day != d) {
    throw const DataValidationException('日期无效，年份须在 2000 到 2100 之间');
  }
  return result;
}

String dateOnly(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
String _date(Object? value) {
  if (value is! String) throw const DataValidationException('日期必须是字符串');
  final input = value.trim();
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}(?:$|[T\s])').hasMatch(input)) {
    throw const DataValidationException('日期格式无效');
  }
  return dateOnly(parseDateOnly(input.substring(0, 10)));
}

String? _optionalDate(Object? value) {
  if (value == null) return null;
  if (value is! String) {
    throw const DataValidationException('publishDate 必须是字符串或 null');
  }
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  return _date(trimmed);
}

int remainingDays(String deadline, {DateTime? now, bool beijing = false}) {
  final end = parseDateOnly(deadline);
  final instant = now ?? DateTime.now();
  final today = beijing
      ? instant.toUtc().add(const Duration(hours: 8))
      : instant.toLocal();
  return DateTime.utc(
    end.year,
    end.month,
    end.day,
  ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
}

String deadlineLabel(String deadline, {bool beijing = false}) {
  final days = remainingDays(deadline, beijing: beijing);
  return days < 0
      ? '已过期'
      : days == 0
      ? '今天截止'
      : '剩 $days 天';
}

String? validatedTimestamp(Object? value) {
  if (value == null) return null;
  if (value is! String ||
      value.length > 100 ||
      !RegExp(
        r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d{1,9})?)?(?:Z|[+-]\d{2}:?\d{2})?$',
      ).hasMatch(value)) {
    throw const DataValidationException('必须是 ISO8601 时间字符串或 null');
  }
  final y = int.parse(value.substring(0, 4));
  final m = int.parse(value.substring(5, 7));
  final d = int.parse(value.substring(8, 10));
  final date = DateTime.utc(y, m, d);
  final h = int.parse(value.substring(11, 13));
  final minute = int.parse(value.substring(14, 16));
  final seconds = value.length >= 19 && value[16] == ':'
      ? int.parse(value.substring(17, 19))
      : 0;
  final zone = RegExp(r'[+-](\d{2}):?(\d{2})$').firstMatch(value);
  if (date.year != y ||
      date.month != m ||
      date.day != d ||
      h > 23 ||
      minute > 59 ||
      seconds > 59 ||
      (zone != null &&
          (int.parse(zone[1]!) > 23 || int.parse(zone[2]!) > 59)) ||
      DateTime.tryParse(value) == null) {
    throw const DataValidationException('ISO8601 时间无效');
  }
  return value;
}

String? _contentType(Object? value) {
  if (value == null) return null;
  if (value is! String || !contentTypeNames.containsKey(value)) {
    throw const DataValidationException('不支持的内容类型');
  }
  return value;
}

// Uri normalization discards an empty user-info component, so inspect the
// original authority before parsing. An @ in the path/query is not user-info.
bool hasRawUrlCredentials(String value) =>
    RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://[^/?#]*@').hasMatch(value.trim());

bool isValidHttpUri(Uri uri) {
  try {
    if (!uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.port < 1 ||
        uri.port > 65535) {
      return false;
    }
    final host = uri.host;
    if (host.startsWith('[') && host.endsWith(']')) {
      return RegExp(r'^\[[0-9a-fA-F:.]+\]$').hasMatch(host);
    }
    if (host.isEmpty || host.length > 253) return false;
    return host
        .split('.')
        .every(
          (label) =>
              label.isNotEmpty &&
              label.length <= 63 &&
              !label.startsWith('-') &&
              !label.endsWith('-') &&
              !RegExp(r'[\s/\\:@?#%\[\]]').hasMatch(label),
        );
  } on FormatException {
    return false;
  }
}

String _url(Object? value, {bool trusted = false}) {
  final text = _text(value, '网址', 4096);
  final uri = hasRawUrlCredentials(text) ? null : Uri.tryParse(text);
  if (uri == null ||
      !isValidHttpUri(uri) ||
      (trusted && (uri.scheme != 'https' || !isTrustedNoticeHost(uri.host)))) {
    throw DataValidationException(
      trusted ? '原文必须是无凭据的中国科大或 LUG HTTPS 地址' : '附件必须是无凭据的 HTTP(S) 地址',
    );
  }
  return uri.toString();
}

String _originUrl(Object? value) {
  if (value == null) return '';
  if (value is! String) {
    throw const DataValidationException('原文网址必须是字符串');
  }
  if (value.trim().isEmpty) return '';
  return _url(value, trusted: true);
}

class NoticeAttachment {
  const NoticeAttachment({required this.name, required this.url});
  final String name, url;
  factory NoticeAttachment.fromJson(Object? json) {
    final r = validatedRecord(json);
    return NoticeAttachment(
      name: _text(r['name'], '附件名', 500),
      url: _url(r['url']),
    );
  }
  Map<String, dynamic> toJson() => {'name': name, 'url': url};
}

final _sourceIdPattern = RegExp(
  r'^(?:[A-Za-z0-9_.-]{1,200}|partner:(?:official|api):[a-z][a-z0-9_-]{0,47}:[a-z][a-z0-9_-]{0,47})$',
);

bool isValidSourceId(Object? value) =>
    value is String && _sourceIdPattern.hasMatch(value);

String? validatedSourceId(Object? value) {
  if (value == null) return null;
  if (!isValidSourceId(value)) {
    throw const DataValidationException('来源 ID 格式无效');
  }
  return value as String;
}

String? _sourceId(Object? value) => validatedSourceId(value);

String? _choice(Object? value, Set<String> choices) {
  if (value == null) return null;
  if (value is! String || !choices.contains(value)) {
    throw const DataValidationException('不支持的通知字段值');
  }
  return value;
}

const matchFieldNames = {
  'title': '标题',
  'source': '来源',
  'aiSummary': '摘要',
  'cleanContent': '正文',
};
const noticeSortNames = {
  'latest': '最新发布',
  'relevance': '相关度',
  'deadline': '截止日期',
};

String validatedOccurrenceId(Object? value) {
  if (value is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(value)) {
    throw const DataValidationException('截止事项 ID 无效');
  }
  return value;
}

String? validatedDeadlineTime(Object? value) {
  if (value == null) return null;
  if (value is! String ||
      !RegExp(r'^(?:(?:[01]\d|2[0-3]):[0-5]\d|24:00)$').hasMatch(value)) {
    throw const DataValidationException('截止时刻必须是 HH:mm');
  }
  return value;
}

String validatedDeadlineText(Object? value) {
  if (value is! String || value.trim().isEmpty || value.runes.length > 320) {
    throw const DataValidationException('截止事项名称或对象无效');
  }
  return value;
}

/// A Beijing civil date is not an instant unless the source supplies a time.
class DeadlineOccurrence {
  const DeadlineOccurrence({
    required this.occurrenceId,
    required this.label,
    required this.date,
    this.time,
    this.audience,
    this.before = false,
    this.sessionId,
  });
  final bool before;
  final String? sessionId;
  final String occurrenceId, label, date;
  final String? time, audience;
  String get description => [
    label,
    ?audience,
    before && time == null ? '$date前' : date,
    if (time != null) '$time 北京时间',
  ].join(' · ');
  DateTime? get instant =>
      time == null ? null : DateTime.parse('${date}T$time:00+08:00');

  factory DeadlineOccurrence.fromJson(Object? value) {
    final r = validatedRecord(value);
    const keys = {'occurrenceId', 'label', 'date', 'time', 'audience'};
    if (!keys.every(r.containsKey) ||
        r.keys.any(
          (key) => !keys.contains(key) && key != 'before' && key != 'sessionId',
        ) ||
        (r.containsKey('before') && r['before'] is! bool)) {
      throw const DataValidationException('截止事项字段无效');
    }
    final date = _text(r['date'], '截止日期', 10);
    parseDateOnly(date);
    return DeadlineOccurrence(
      occurrenceId: validatedOccurrenceId(r['occurrenceId']),
      before: r['before'] == true,
      sessionId: r['sessionId'] == null
          ? null
          : validatedOccurrenceId(r['sessionId']),
      label: validatedDeadlineText(r['label']),
      date: date,
      time: validatedDeadlineTime(r['time']),
      audience: r['audience'] == null
          ? null
          : validatedDeadlineText(r['audience']),
    );
  }

  Map<String, dynamic> toJson() => {
    'occurrenceId': occurrenceId,
    'label': label,
    if (before) 'before': true,
    'sessionId': ?sessionId,
    'date': date,
    'time': time,
    'audience': audience,
  };
}

// Keep absence distinct from a complete empty projection, even through cache
// round trips. A legacy server cannot confirm deletion of a specific stage.
List<DeadlineOccurrence>? _parseDeadlines(Map<String, dynamic> row) {
  if (!row.containsKey('deadlineOccurrences')) return null;
  final raw = row['deadlineOccurrences'];
  if (raw is! List || raw.length > 20) {
    throw const DataValidationException('截止事项必须是至多 20 项的数组');
  }
  final ids = <String>{};
  final result = <DeadlineOccurrence>[];
  for (final item in raw) {
    final occurrence = DeadlineOccurrence.fromJson(item);
    if (!ids.add(occurrence.occurrenceId)) {
      throw const DataValidationException('截止事项 ID 重复');
    }
    result.add(occurrence);
  }
  return result;
}

class Notice {
  Notice({
    required this.id,
    required this.title,
    required this.source,
    required this.publishDate,
    this.aiSummary = '',
    this.targetAudience = '',
    this.coreAction = '',
    required this.originUrl,
    this.cleanContent = '',
    this.deadline,
    List<DeadlineOccurrence>? deadlineOccurrences,
    this.contentType,
    this.firstSeen,
    this.lastCrawl,
    this.sourceId,
    this.canonicalId,
    this.analysisStatus,
    this.analysisDetails,
    this.revision,
    this.metadataUpdatedAt,
    this.contentUpdatedAt,
    this.analysisUpdatedAt,
    this.matchField,
    this.matchSnippet,
    List<String> categories = const [],
    List<NoticeAttachment> attachments = const [],
  }) : categories = List.unmodifiable(categories),
       attachments = List.unmodifiable(attachments),
       hasDeadlineProjection = deadlineOccurrences != null,
       deadlineOccurrences = deadlineOccurrences == null
           ? const []
           : List.unmodifiable(deadlineOccurrences);
  final List<DeadlineOccurrence> deadlineOccurrences;
  final bool hasDeadlineProjection;
  bool get hasDeadline => deadlineOccurrences.isNotEmpty || deadline != null;
  DeadlineOccurrence? occurrence(String id) =>
      deadlineOccurrences.where((item) => item.occurrenceId == id).firstOrNull;
  final String id,
      title,
      source,
      aiSummary,
      targetAudience,
      coreAction,
      originUrl,
      cleanContent;
  final String? publishDate, deadline, contentType, firstSeen, lastCrawl;
  final int? revision;
  final Map<String, dynamic>? analysisDetails;
  final String? sourceId,
      canonicalId,
      analysisStatus,
      metadataUpdatedAt,
      contentUpdatedAt,
      analysisUpdatedAt,
      matchField,
      matchSnippet;
  final List<String> categories;
  final List<NoticeAttachment> attachments;
  factory Notice.fromJson(Object? json) {
    final r = validatedRecord(json);
    final rawCategories = r['categories'];
    if (rawCategories is! List ||
        rawCategories.length > 3 ||
        rawCategories.any(
          (c) => c is! String || !categoryNames.containsKey(c),
        ) ||
        rawCategories.toSet().length != rawCategories.length) {
      throw const DataValidationException('分类必须是至多 3 项且不重复的有效分类数组');
    }
    final rawAttachments = r['attachments'] ?? const [];
    if (rawAttachments is! List || rawAttachments.length > 50) {
      throw const DataValidationException('附件必须是至多 50 项的数组');
    }
    return Notice(
      id: validatedNoticeId(r['id']),
      title: _text(r['title'], '标题', 500),
      source: normalizeSource(_text(r['source'], '来源', 200)),
      publishDate: _optionalDate(r['publishDate']),
      categories: rawCategories.cast<String>(),
      contentType: _contentType(r['contentType']),
      aiSummary: _optionalText(r['aiSummary'], 10000),
      deadline: r['deadline'] == null ? null : _date(r['deadline']),
      deadlineOccurrences: _parseDeadlines(r),
      targetAudience: _optionalText(r['targetAudience'], 2000),
      coreAction: _optionalText(r['coreAction'], 2000),
      originUrl: _originUrl(r['originUrl']),
      cleanContent: _optionalText(r['cleanContent'], 500000),
      attachments: rawAttachments.map(NoticeAttachment.fromJson).toList(),
      firstSeen: validatedTimestamp(r['firstSeen']),
      lastCrawl: validatedTimestamp(r['lastCrawl']),
      sourceId: _sourceId(r['sourceId']),
      canonicalId: r['canonicalId'] == null
          ? null
          : validatedNoticeId(r['canonicalId']),
      analysisDetails: r['analysisDetails'] == null
          ? null
          : Map.unmodifiable(validatedRecord(r['analysisDetails'])),
      analysisStatus: _choice(r['analysisStatus'], const {
        'pending',
        'failed',
        'unavailable',
        'completed',
        'needs_review',
      }),
      revision: r['revision'] == null ? null : validatedCount(r['revision']),
      metadataUpdatedAt: validatedTimestamp(r['metadataUpdatedAt']),
      contentUpdatedAt: validatedTimestamp(r['contentUpdatedAt']),
      analysisUpdatedAt: validatedTimestamp(r['analysisUpdatedAt']),
      matchField: _choice(r['matchField'], matchFieldNames.keys.toSet()),
      matchSnippet: r['matchSnippet'] == null
          ? null
          : _text(r['matchSnippet'], '命中片段', 2048),
    );
  }
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'source': source,
    'publishDate': publishDate,
    'categories': categories,
    'contentType': contentType,
    'aiSummary': aiSummary,
    'deadline': deadline,
    if (hasDeadlineProjection)
      'deadlineOccurrences': deadlineOccurrences
          .map((item) => item.toJson())
          .toList(),
    'targetAudience': targetAudience,
    'coreAction': coreAction,
    'originUrl': originUrl,
    'cleanContent': cleanContent,
    'attachments': attachments.map((a) => a.toJson()).toList(),
    'firstSeen': firstSeen,
    'lastCrawl': lastCrawl,
    if (sourceId != null) 'sourceId': sourceId,
    if (canonicalId != null) 'canonicalId': canonicalId,
    if (analysisStatus != null) 'analysisStatus': analysisStatus,
    if (analysisDetails != null) 'analysisDetails': analysisDetails,
    if (revision != null) 'revision': revision,
    if (metadataUpdatedAt != null) 'metadataUpdatedAt': metadataUpdatedAt,
    if (contentUpdatedAt != null) 'contentUpdatedAt': contentUpdatedAt,
    if (analysisUpdatedAt != null) 'analysisUpdatedAt': analysisUpdatedAt,
    if (matchField != null) 'matchField': matchField,
    if (matchSnippet != null) 'matchSnippet': matchSnippet,
  };
}

class ValidatedRows<T> {
  const ValidatedRows(this.items, this.rawItemCount);
  final List<T> items;
  final int rawItemCount;
  int get invalidItemCount => rawItemCount - items.length;
}

ValidatedRows<T> validatedRows<T>(
  Object? value,
  T Function(Object?) parse,
  String Function(T) id, {
  int max = 1000,
}) {
  if (value is! List || value.length > max) {
    throw DataValidationException('items 必须是至多 $max 项的数组');
  }
  final items = <T>[];
  final seen = <String>{};
  for (final raw in value) {
    T parsed;
    try {
      parsed = parse(raw);
    } on DataValidationException {
      continue;
    }
    if (!seen.add(id(parsed))) throw const DataValidationException('存在重复通知 ID');
    items.add(parsed);
  }
  return ValidatedRows(List.unmodifiable(items), value.length);
}

class NoticePage {
  NoticePage({
    required List<Notice> items,
    required this.total,
    this.nextCursor,
    this.snapshot,
    this.invalidItemCount = 0,
    int? rawItemCount,
  }) : items = List.unmodifiable(items),
       rawItemCount = rawItemCount ?? items.length + invalidItemCount;
  final List<Notice> items;
  final int? total;
  final int invalidItemCount, rawItemCount;
  final String? nextCursor, snapshot;
  factory NoticePage.fromJson(Object? json) {
    final r = validatedRecord(json);
    final rows = validatedRows(r['items'], Notice.fromJson, (n) => n.id);
    final total = r.containsKey('total') && r['total'] == null
        ? null
        : validatedCount(r['total'], max: 10000000);
    if (total != null && total < rows.items.length) {
      throw const DataValidationException('总数小于实际通知数量');
    }
    final cursor = r['nextCursor'] == null
        ? null
        : _text(r['nextCursor'], '翻页光标', 4096);
    return NoticePage(
      items: rows.items,
      total: total,
      nextCursor: cursor,
      snapshot: validatedTimestamp(r['snapshot']),
      invalidItemCount: rows.invalidItemCount,
      rawItemCount: rows.rawItemCount,
    );
  }
  Map<String, dynamic> toJson() => {
    'items': items.map((n) => n.toJson()).toList(),
    'total': total,
    'nextCursor': nextCursor,
    if (snapshot != null) 'snapshot': snapshot,
  };
}

final _atomSourceId = RegExp(r'^[A-Za-z0-9_]{1,200}$');

class SourceItem {
  const SourceItem({
    required this.name,
    required this.group,
    required this.noticeCount,
    this.id,
  });
  final String name, group;
  final String? id;
  final int noticeCount;
  factory SourceItem.fromJson(Object? json) {
    final r = validatedRecord(json);
    final id = r['id'];
    return SourceItem(
      name: normalizeSource(_text(r['name'], '来源名', 200)),
      group: _text(r['group'], '来源分组', 200),
      noticeCount: validatedCount(r['noticeCount']),
      id: id is String && _atomSourceId.hasMatch(id) ? id : null,
    );
  }
  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'name': name,
    'group': group,
    'noticeCount': noticeCount,
  };
}

class CategoryItem {
  const CategoryItem({
    required this.key,
    required this.name,
    required this.description,
    required this.noticeCount,
  });
  final String key, name, description;
  final int noticeCount;
  factory CategoryItem.fromJson(Object? json) {
    final r = validatedRecord(json);
    if (!categoryNames.containsKey(r['key'])) {
      throw const DataValidationException('不支持的分类 key');
    }
    return CategoryItem(
      key: r['key'] as String,
      name: _text(r['name'], '分类名称', 200),
      description: _text(r['description'], '分类描述', 2000),
      noticeCount: validatedCount(r['noticeCount']),
    );
  }
  Map<String, dynamic> toJson() => {
    'key': key,
    'name': name,
    'description': description,
    'noticeCount': noticeCount,
  };
}

class CalendarEntry {
  const CalendarEntry({
    required this.id,
    required this.title,
    required this.source,
    required this.publishDate,
    this.deadline,
    this._deadlineOccurrences = const [],
    this.contentType,
    this.sourceId,
    this.revision,
    this.updatedAt,
  });
  final String id, title, source;
  final String? publishDate, deadline, contentType, sourceId, updatedAt;
  final int? revision;
  final List<DeadlineOccurrence> _deadlineOccurrences;
  List<DeadlineOccurrence> get deadlineOccurrences => _deadlineOccurrences;

  // Publish once, unless a visible deadline on that day already represents it.
  // Never merge two deadlines, even when their date and minute coincide.
  Iterable<CalendarEvent> events({bool deadlineOnly = false}) sync* {
    var publication = deadlineOnly ? null : publishDate;
    final stages = deadlineOccurrences;
    if (stages.isNotEmpty) {
      for (final occurrence in stages) {
        final published = publication == occurrence.date;
        if (published) publication = null;
        yield CalendarEvent(
          occurrence.date,
          published: published,
          deadline: true,
          occurrence: occurrence,
        );
      }
    } else if (deadline case final day?) {
      final published = publication == day;
      if (published) publication = null;
      yield CalendarEvent(day, published: published, deadline: true);
    }
    if (publication != null) {
      yield CalendarEvent(publication, published: true, deadline: false);
    }
  }

  CalendarEntry deadlinesOnly({DeadlineOccurrence? selected}) => CalendarEntry(
    id: id,
    title: title,
    source: source,
    sourceId: sourceId,
    publishDate: null,
    deadline: selected?.date ?? deadline,
    deadlineOccurrences: selected == null ? deadlineOccurrences : [selected],
    revision: revision,
    updatedAt: updatedAt,
    contentType: contentType,
  );
  factory CalendarEntry.fromJson(Object? json) {
    final r = validatedRecord(json);
    return CalendarEntry(
      id: validatedNoticeId(r['id']),
      sourceId: _sourceId(r['sourceId']),
      revision: r['revision'] == null ? null : validatedCount(r['revision']),
      updatedAt: validatedTimestamp(r['updatedAt']),
      title: _text(r['title'], '标题', 500),
      source: normalizeSource(_text(r['source'], '来源', 200)),
      publishDate: _optionalDate(r['publishDate']),
      deadline: r['deadline'] == null ? null : _date(r['deadline']),
      deadlineOccurrences: List.unmodifiable(_parseDeadlines(r) ?? const []),
      contentType: _contentType(r['contentType']),
    );
  }
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'source': source,
    'publishDate': publishDate,
    'deadline': deadline,
    if (_deadlineOccurrences.isNotEmpty)
      'deadlineOccurrences': _deadlineOccurrences
          .map((item) => item.toJson())
          .toList(),
    'contentType': contentType,
    if (sourceId != null) 'sourceId': sourceId,
    if (revision != null) 'revision': revision,
    if (updatedAt != null) 'updatedAt': updatedAt,
  };
}

class CalendarEvent {
  const CalendarEvent(
    this.date, {
    required this.published,
    required this.deadline,
    this.occurrence,
  });
  final String date;
  final bool published, deadline;
  final DeadlineOccurrence? occurrence;
}

class DeadlineEntry extends CalendarEntry {
  const DeadlineEntry({
    required super.id,
    required super.title,
    required super.source,
    required super.publishDate,
    required String deadline,
    super.contentType,
    super.sourceId,
    super.revision,
    super.updatedAt,
    this.aiSummary = '',
    this.targetAudience = '',
    this.occurrenceId,
    this.deadlineLabel,
    this.deadlineTime,
    this.before = false,
    this.sessionId,
  }) : super(deadline: deadline);
  final bool before;
  final String? sessionId;
  final String aiSummary, targetAudience;
  final String? occurrenceId, deadlineLabel, deadlineTime;
  String get key => occurrenceId == null ? id : '$id:$occurrenceId';

  @override
  List<DeadlineOccurrence> get deadlineOccurrences => [
    if (occurrenceId case final stageId?)
      DeadlineOccurrence(
        occurrenceId: stageId,
        label: deadlineLabel ?? '截止事项',
        before: before,
        sessionId: sessionId,
        date: deadline,
        time: deadlineTime,
        audience: targetAudience.isEmpty ? null : targetAudience,
      ),
  ];

  static int compare(DeadlineEntry a, DeadlineEntry b) {
    final day = a.deadline.compareTo(b.deadline);
    if (day != 0) return day;
    final time = (a.deadlineTime ?? '24:00').compareTo(
      b.deadlineTime ?? '24:00',
    );
    if (time != 0) return time;
    final notice = a.id.compareTo(b.id);
    if (notice != 0) return notice;
    return (a.occurrenceId ?? '').compareTo(b.occurrenceId ?? '');
  }

  @override
  String get deadline => super.deadline!;
  factory DeadlineEntry.fromJson(Object? json) {
    final r = validatedRecord(json);
    final entry = CalendarEntry.fromJson(r);
    final id = r['occurrenceId'] == null
        ? null
        : validatedOccurrenceId(r['occurrenceId']);
    final label = r['deadlineLabel'] == null
        ? null
        : validatedDeadlineText(r['deadlineLabel']);
    final time = validatedDeadlineTime(r['deadlineTime']);
    if (id == null && (label != null || time != null)) {
      throw const DataValidationException('截止阶段信息不完整');
    }
    if (id != null) parseDateOnly(_text(r['deadline'], '截止日期', 10));
    return DeadlineEntry(
      occurrenceId: id,
      before: r['before'] == true,
      sessionId: r['sessionId'] == null
          ? null
          : validatedOccurrenceId(r['sessionId']),
      deadlineLabel: label,
      deadlineTime: time,
      id: entry.id,
      title: entry.title,
      source: entry.source,
      publishDate: entry.publishDate,
      deadline: _date(r['deadline']),
      contentType: entry.contentType,
      sourceId: entry.sourceId,
      revision: entry.revision,
      updatedAt: entry.updatedAt,
      aiSummary: _optionalText(r['aiSummary'], 10000),
      targetAudience: _optionalText(r['targetAudience'], 2000),
    );
  }
  @override
  Map<String, dynamic> toJson() => {
    ...super.toJson(),
    if (occurrenceId != null) ...{
      'occurrenceId': occurrenceId,
      'deadlineLabel': deadlineLabel,
      if (before) 'before': true,
      'sessionId': ?sessionId,
      'deadlineTime': deadlineTime,
    },
    'aiSummary': aiSummary,
    'targetAudience': targetAudience,
  };
}

class CalendarResult {
  const CalendarResult({
    required this.entries,
    required this.total,
    required this.truncated,
    this.nextCursor,
  });
  final List<CalendarEntry> entries;
  final int total;
  final bool truncated;
  final String? nextCursor;
  factory CalendarResult.fromJson(Object? json, {int max = 500}) {
    final r = validatedRecord(json);
    final rows = validatedRows(
      r['items'],
      CalendarEntry.fromJson,
      (n) => n.id,
      max: max,
    );
    final total = r['total'] == null
        ? rows.items.length
        : validatedCount(r['total'], max: 10000000);
    if (total < rows.items.length) {
      throw const DataValidationException('日历总数小于实际通知数量');
    }
    if (r['truncated'] != null && r['truncated'] is! bool) {
      throw const DataValidationException('日历截断标记必须是布尔值');
    }
    return CalendarResult(
      entries: rows.items,
      total: total,
      truncated:
          r['truncated'] == true ||
          rows.invalidItemCount != 0 ||
          r['nextCursor'] != null,
      nextCursor: r['nextCursor'] == null
          ? null
          : _text(r['nextCursor'], '日历光标', 4096),
    );
  }
}

class Stats {
  const Stats({
    required this.total,
    required this.sourceCount,
    required this.last7DaysDdl,
    required this.last24hNew,
    this.lastCrawlAt,
  });
  final int total, sourceCount, last7DaysDdl, last24hNew;
  final String? lastCrawlAt;
  factory Stats.fromJson(Object? json) {
    final r = validatedRecord(json);
    int count(String key) {
      try {
        return validatedCount(r[key]);
      } on DataValidationException {
        return 0;
      }
    }

    String? crawl;
    if (r['lastCrawlAt'] != null) {
      final value = r['lastCrawlAt'];
      if (value is! String || value.length > 100) {
        throw const DataValidationException('最近抓取时间必须是字符串');
      }
      try {
        crawl = validatedTimestamp(value);
      } on DataValidationException {
        crawl = null;
      }
    }
    return Stats(
      total: count('total'),
      sourceCount: count('sourceCount'),
      last7DaysDdl: count('last7DaysDdl'),
      last24hNew: count('last24hNew'),
      lastCrawlAt: crawl,
    );
  }
}

const _unchanged = Object();

class NoticeQuery {
  NoticeQuery({
    this.keyword,
    String? source,
    this.contentType,
    this.dateFrom,
    this.dateTo,
    this.rangeFrom,
    this.rangeTo,
    List<String> sources = const [],
    List<String> sourceIds = const [],
    this.sort = 'latest',
    this.includeUnanalyzed = false,
    this.includeTotal = true,
    this.includeSnippet = false,
    this.synonyms = false,
    this.snapshot,
    List<String> categories = const [],
    List<String> excludeIds = const [],
    this.hasDeadline,
    this.cursor,
    this.page = 1,
    this.pageSize = 15,
    this.light = true,
  }) : source = source == null ? null : normalizeSource(source),
       sources = List.unmodifiable(sources.map(normalizeSource)),
       sourceIds = List.unmodifiable(sourceIds),
       categories = List.unmodifiable(categories),
       excludeIds = List.unmodifiable(excludeIds);
  final String? keyword, source, contentType, dateFrom, dateTo, cursor;
  final String? rangeFrom, rangeTo;
  final List<String> sources, sourceIds, categories, excludeIds;
  final String? snapshot;
  final String sort;
  final bool includeTotal, includeSnippet, includeUnanalyzed, synonyms;
  final bool? hasDeadline;
  final int page, pageSize;
  final bool light;
  Map<String, dynamic> toParameters() {
    if (page < 1 || page > 2147483647 || pageSize < 1 || pageSize > 1000) {
      throw const DataValidationException('page 或 pageSize 超出有效范围');
    }
    if (sources.length > 2000 ||
        sourceIds.length > 2000 ||
        categories.length > 17 ||
        excludeIds.length > 500) {
      throw const DataValidationException('查询数组长度超限');
    }
    final params = <String, dynamic>{
      'page': '$page',
      'pageSize': '$pageSize',
      'light': '$light',
    };
    if (!noticeSortNames.containsKey(sort)) {
      throw const DataValidationException('排序方式无效');
    }
    if (sort != 'latest') params['sort'] = sort;
    if (snapshot != null) params['snapshot'] = validatedTimestamp(snapshot);
    if (includeUnanalyzed) params['includeUnanalyzed'] = 'true';
    if (!includeTotal) params['includeTotal'] = 'false';
    if (includeSnippet) params['includeSnippet'] = 'true';
    if (synonyms) params['synonyms'] = 'true';
    if (keyword != null) params['keyword'] = _text(keyword, '关键词', 512);
    if (sourceIds.isNotEmpty) {
      params['sourceIds[]'] = sourceIds
          .map((id) => _sourceId(id)!)
          .toSet()
          .toList();
    }
    if (source != null) {
      params['source'] = normalizeSource(_text(source, '来源', 200));
    }
    if (contentType != null) params['contentType'] = _contentType(contentType)!;
    if (dateFrom != null) params['dateFrom'] = _date(dateFrom);
    if (dateTo != null) params['dateTo'] = _date(dateTo);
    if (dateFrom != null &&
        dateTo != null &&
        (params['dateFrom'] as String).compareTo(params['dateTo'] as String) >
            0) {
      throw const DataValidationException('起始日期不能晚于结束日期');
    }
    if (rangeFrom != null || rangeTo != null) {
      if (pageSize > 500) {
        throw const DataValidationException('日历范围查询每页最多 500 条');
      }
      if (rangeFrom != null) params['rangeFrom'] = _date(rangeFrom);
      if (rangeTo != null) params['rangeTo'] = _date(rangeTo);
      if (rangeFrom != null &&
          rangeTo != null &&
          rangeFrom!.compareTo(rangeTo!) > 0) {
        throw const DataValidationException('起始日期不能晚于结束日期');
      }
    }
    if (cursor != null) params['cursor'] = _text(cursor, '光标', 4096);
    if (hasDeadline != null) params['hasDeadline'] = '$hasDeadline';
    if (sources.isNotEmpty) {
      params['sources[]'] = sources
          .map((s) => normalizeSource(_text(s, '来源', 200)))
          .toSet()
          .toList();
    }
    if (categories.any((c) => !categoryNames.containsKey(c))) {
      throw const DataValidationException('查询分类无效');
    }
    if (categories.isNotEmpty) {
      params['categories[]'] = categories.toSet().toList();
    }
    final ids = excludeIds
        .where((id) => id.isNotEmpty)
        .map(validatedNoticeId)
        .toSet()
        .toList();
    if (ids.isNotEmpty) params['excludeIds[]'] = ids;
    return params;
  }

  String get cacheKey {
    final params = toParameters()
      ..remove('page')
      ..remove('cursor');
    for (final key in [
      'sources[]',
      'sourceIds[]',
      'categories[]',
      'excludeIds[]',
    ]) {
      if (params[key] is List<String>) (params[key] as List<String>).sort();
    }
    return jsonEncode(params);
  }

  NoticeQuery copyWith({
    Object? keyword = _unchanged,
    Object? source = _unchanged,
    Object? contentType = _unchanged,
    Object? dateFrom = _unchanged,
    Object? dateTo = _unchanged,
    Object? rangeFrom = _unchanged,
    Object? rangeTo = _unchanged,
    List<String>? sources,
    List<String>? sourceIds,
    String? sort,
    bool? synonyms,
    bool? includeSnippet,
    bool? includeTotal,
    bool? includeUnanalyzed,
    Object? snapshot = _unchanged,
    List<String>? categories,
    List<String>? excludeIds,
    Object? hasDeadline = _unchanged,
    Object? cursor = _unchanged,
    int? page,
    int? pageSize,
    bool? light,
  }) => NoticeQuery(
    keyword: identical(keyword, _unchanged) ? this.keyword : keyword as String?,
    source: identical(source, _unchanged) ? this.source : source as String?,
    contentType: identical(contentType, _unchanged)
        ? this.contentType
        : contentType as String?,
    dateFrom: identical(dateFrom, _unchanged)
        ? this.dateFrom
        : dateFrom as String?,
    dateTo: identical(dateTo, _unchanged) ? this.dateTo : dateTo as String?,
    rangeFrom: identical(rangeFrom, _unchanged)
        ? this.rangeFrom
        : rangeFrom as String?,
    rangeTo: identical(rangeTo, _unchanged) ? this.rangeTo : rangeTo as String?,
    sources: sources ?? this.sources,
    sourceIds: sourceIds ?? this.sourceIds,
    sort: sort ?? this.sort,
    synonyms: synonyms ?? this.synonyms,
    includeSnippet: includeSnippet ?? this.includeSnippet,
    includeTotal: includeTotal ?? this.includeTotal,
    includeUnanalyzed: includeUnanalyzed ?? this.includeUnanalyzed,
    snapshot: identical(snapshot, _unchanged)
        ? this.snapshot
        : snapshot as String?,
    categories: categories ?? this.categories,
    excludeIds: excludeIds ?? this.excludeIds,
    hasDeadline: identical(hasDeadline, _unchanged)
        ? this.hasDeadline
        : hasDeadline as bool?,
    cursor: identical(cursor, _unchanged) ? this.cursor : cursor as String?,
    page: page ?? this.page,
    pageSize: pageSize ?? this.pageSize,
    light: light ?? this.light,
  );
}
