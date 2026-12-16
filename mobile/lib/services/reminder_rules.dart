import '../data/models.dart';
import '../data/notice_analysis.dart';
import '../data/personal_workspace.dart';
import '../data/schedule_api.dart';

/// A whole day expires at the next Beijing midnight, except for “日前”.
bool taskDateExpired(
  String date,
  String? time,
  DateTime now, {
  bool before = false,
}) {
  final minute = CampusDue.beijing(now).toIso8601String();
  final day = date.compareTo(minute.substring(0, 10));
  return day < 0 ||
      day == 0 &&
          (time == null || time.isEmpty
              ? before
              : time.compareTo(minute.substring(11, 16)) <= 0);
}

bool _officialExpired(PersonalTask task, DateTime now) {
  final action = task.latest;
  return action != null &&
      task.confirmed &&
      taskDateExpired(action.date, action.time, now, before: action.before);
}

bool taskOverdue(PersonalTask task, DateTime now) {
  final personal = task.personalDate;
  return task.active &&
      (_officialExpired(task, now) ||
          personal != null &&
              taskDateExpired(personal.date, personal.time, now));
}

/// Official dates are Beijing civil dates. Convert only once, before taking
/// the offset, so a device's timezone and daylight-saving rules cannot alter it.
DateTime? automaticReminder(PersonalTask task) {
  final point = task.latest;
  if (!task.autoRemind ||
      task.actionId == null ||
      task.cancelled ||
      task.personalConfirm ||
      point == null ||
      !scheduleActionable(point)) {
    return null;
  }
  final time = point.time.isEmpty ? '09:00' : point.time;
  final start = DateTime.parse('${point.date}T$time:00+08:00');
  return start.subtract(
    Duration(hours: point.kind == 'event' && point.time.isNotEmpty ? 1 : 24),
  );
}

DateTime? taskReminderTime(PersonalTask task) {
  if (!task.active || task.actionId != null && !task.confirmed) return null;
  return task.snoozedUntil ?? task.remindAt ?? automaticReminder(task);
}

bool lateReminder(PersonalTask task) {
  if (task.cancelled) return false;
  final personal = task.personalDate;
  bool late(DateTime? when) =>
      when != null &&
      (_officialExpired(task, when) ||
          personal != null &&
              taskDateExpired(personal.date, personal.time, when));
  return late(task.remindAt) || late(task.snoozedUntil);
}

bool taskReminderDue(PersonalTask task, DateTime now) {
  final when = taskReminderTime(task);
  if (when == null ||
      when.isAfter(now) ||
      task.notifiedAt?.isAtSameMomentAs(when) == true) {
    return false;
  }
  return task.snoozedUntil != null ||
      task.remindAt != null ||
      !_officialExpired(task, now);
}

PersonalTask markTaskNotified(PersonalTask task, DateTime now) {
  final when = taskReminderTime(task);
  if (task.snoozedUntil != null) {
    final original = task.remindAt ?? automaticReminder(task);
    if (original != null && original.isAfter(now)) {
      return task.copyWith(snoozedUntil: () => null, notifiedAt: () => null);
    }
  }
  return task.copyWith(notifiedAt: () => when);
}

const maxReminderPlans = 60;
const reminderHorizon = Duration(days: 60);

enum ReminderRegistration { pending, registered, failed }

class ReminderPlan {
  const ReminderPlan({
    required this.id,
    required this.title,
    required this.when,
    required this.deadline,
    required this.notificationId,
    this.lastCrawl,
    this.revision,
    this.occurrenceId,
    this.deadlineTime,
    this.deadlineLabel,
    this.audience,
    this.registration = ReminderRegistration.pending,
    this.failure,
    this.deadlineUnchecked = false,
  });

  final String id;
  final String title;
  final DateTime when;
  final String deadline;
  final int notificationId;
  final String? lastCrawl;
  final int? revision;
  final String? occurrenceId, deadlineTime, deadlineLabel, audience;
  (String, String?) get key => (id, occurrenceId);
  String get deadlineDescription => [
    ?deadlineLabel,
    ?audience,
    deadline,
    if (deadlineTime != null) '$deadlineTime 北京时间',
  ].join(' · ');

  ReminderPlan verified(Notice notice, DeadlineOccurrence? stage) =>
      ReminderPlan(
        id: id,
        title: notice.title,
        when: when,
        deadline: deadline,
        notificationId: notificationId,
        lastCrawl: notice.lastCrawl ?? lastCrawl,
        revision: notice.revision ?? revision,
        occurrenceId: stage?.occurrenceId,
        deadlineTime: stage?.time,
        deadlineLabel: stage?.label,
        audience: stage?.audience,
      );

  // Registration is an observation of this device, never restored from disk.
  final ReminderRegistration registration;
  final String? failure;
  final bool deadlineUnchecked;
  bool get needsRetry =>
      registration != ReminderRegistration.registered || deadlineUnchecked;
  String get statusLabel => switch (registration) {
    ReminderRegistration.pending => '提醒待确认',
    ReminderRegistration.failed => '提醒设置失败，请重试',
    ReminderRegistration.registered =>
      deadlineUnchecked ? '已设置提醒 · 截止日期待确认' : '已设置提醒',
  };

  ReminderPlan withRegistration(
    ReminderRegistration status, {
    Object? error,
    bool deadlineUnchecked = false,
  }) => ReminderPlan(
    id: id,
    title: title,
    when: when,
    deadline: deadline,
    notificationId: notificationId,
    lastCrawl: lastCrawl,
    revision: revision,
    occurrenceId: occurrenceId,
    deadlineTime: deadlineTime,
    deadlineLabel: deadlineLabel,
    audience: audience,
    registration: status,
    failure: error?.toString(),
    deadlineUnchecked: deadlineUnchecked,
  );

  factory ReminderPlan.fromJson(Object? value) {
    if (value is! Map ||
        !isValidNoticeId(value['id']) ||
        value['title'] is! String ||
        (value['title'] as String).isEmpty ||
        value['deadline'] is! String ||
        value['when'] is! String ||
        value['notificationId'] is! int ||
        (value['notificationId'] as int) < 100 ||
        (value['notificationId'] as int) > 2147483646) {
      throw const FormatException('本地提醒计划格式损坏');
    }
    final rawWhen = value['when'] as String;
    final when = DateTime.tryParse(rawWhen);
    if (when == null ||
        !rawWhen.endsWith('Z') ||
        when.toUtc().toIso8601String() != rawWhen) {
      throw const FormatException('本地提醒时间无效');
    }
    final deadline = value['deadline'] as String;
    parseDateOnly(deadline);
    final occurrenceId = value['occurrenceId'] == null
        ? null
        : validatedOccurrenceId(value['occurrenceId']);
    final deadlineTime = validatedDeadlineTime(value['deadlineTime']);
    final label = value['deadlineLabel'] == null
        ? null
        : validatedDeadlineText(value['deadlineLabel']);
    final audience = value['audience'] == null
        ? null
        : validatedDeadlineText(value['audience']);
    if (occurrenceId == null &&
        (deadlineTime != null || label != null || audience != null)) {
      throw const FormatException('本地提醒截止事项缺少 ID');
    }
    return ReminderPlan(
      occurrenceId: occurrenceId,
      deadlineTime: deadlineTime,
      deadlineLabel: label,
      audience: audience,
      revision: value['revision'] == null
          ? null
          : validatedCount(value['revision']),
      id: value['id'] as String,
      title: value['title'] as String,
      when: when.toLocal(),
      deadline: deadline,
      notificationId: value['notificationId'] as int,
      lastCrawl: validatedTimestamp(value['lastCrawl']),
    );
  }

  Map<String, Object> toJson() => {
    'id': id,
    'title': title,
    'when': when.toUtc().toIso8601String(),
    'deadline': deadline,
    'notificationId': notificationId,
    'lastCrawl': ?lastCrawl,
    'revision': ?revision,
    'occurrenceId': ?occurrenceId,
    'deadlineTime': ?deadlineTime,
    'deadlineLabel': ?deadlineLabel,
    'audience': ?audience,
  };
}

/// Last eligible instant; an unspecified time stays a civil day. Legacy plans
/// use the device's local day. Structured dates and minutes are Beijing time.
DateTime reminderLimit(
  String deadline, {
  String? time,
  bool structured = false,
}) {
  final day = parseDateOnly(deadline);
  if (time != null) {
    validatedDeadlineTime(time);
    return DateTime.parse('${deadline}T$time:00+08:00');
  }
  final next = structured
      ? DateTime.utc(
          day.year,
          day.month,
          day.day + 1,
        ).subtract(const Duration(hours: 8))
      : DateTime(day.year, day.month, day.day + 1);
  return next.subtract(const Duration(microseconds: 1));
}

String? reminderTimeRejection({
  required String? deadline,
  String? deadlineTime,
  bool structured = false,
  required DateTime when,
  required DateTime now,
}) {
  if (deadline == null) return '该通知没有已知截止日期，不能安排截止提醒';
  DateTime date;
  try {
    date = reminderLimit(deadline, time: deadlineTime, structured: structured);
  } on DataValidationException {
    return '通知截止日期无效';
  }
  if (!when.isAfter(now)) return '提醒时间必须晚于当前时间';
  if (when.isAfter(now.add(reminderHorizon))) return '仅支持安排未来 60 天内的本地提醒';
  if (when.isAfter(date)) {
    return deadlineTime == null ? '提醒时间不能晚于截止日期' : '提醒时间不能晚于截止时刻（北京时间）';
  }
  return null;
}

/// This decision needs neither cached notice data nor a network request, so
/// broken detail storage cannot prevent a privacy or permission cancellation.
bool shouldKeepLocalReminder(
  ReminderPlan plan, {
  required bool notificationEnabled,
  required bool permissionGranted,
  required Set<String> importantIds,
  required DateTime now,
}) =>
    notificationEnabled &&
    permissionGranted &&
    importantIds.contains(plan.id) &&
    reminderTimeRejection(
          deadline: plan.deadline,
          deadlineTime: plan.deadlineTime,
          structured: plan.occurrenceId != null,
          when: plan.when,
          now: now,
        ) ==
        null;

bool shouldKeepReminder(
  ReminderPlan plan, {
  required bool notificationEnabled,
  required Set<String> importantIds,
  required String? currentDeadline,
  required DateTime now,
}) =>
    shouldKeepLocalReminder(
      plan,
      notificationEnabled: notificationEnabled,
      permissionGranted: true,
      importantIds: importantIds,
      now: now,
    ) &&
    currentDeadline == plan.deadline;

/// Automatic reminders for subscribed notices whose confirmed deadline falls
/// today or tomorrow. The scan runs only while the application is in front.
const ddlReminderStorageKey = 'ddl-reminders.v1';
const ddlReminderInterval = Duration(minutes: 30);
const ddlReminderWindowDays = 1;
const ddlReminderPageSize = 50;
const ddlReminderMaxPages = 10;

/// Room for one whole scan, so the next round cannot evict unchecked records.
const ddlReminderTrackingLimit =
    ddlReminderPageSize * ddlReminderMaxPages * (ddlReminderWindowDays + 1);

String ddlReminderDayAfter(String day, int days) =>
    dateOnly(parseDateOnly(day).add(Duration(days: days)));

/// The same account, action, date and minute is only reminded once.
String ddlReminderKey(DeadlineEntry entry) =>
    '${entry.key}${entry.deadlineTime == null ? '' : ':${entry.deadlineTime}'}'
    ':${entry.deadline}';

/// The key ends with its deadline date, so earlier days drop out on load.
bool ddlReminderKeyCurrent(String key, String day) =>
    key.length >= 10 &&
    key.length <= 256 &&
    key.substring(key.length - 10).compareTo(day) >= 0;

Set<String> decodeDdlReminderKeys(Object? raw, String day) {
  if (raw is! List) return const {};
  final start = raw.length > ddlReminderTrackingLimit
      ? raw.length - ddlReminderTrackingLimit
      : 0;
  return {
    for (final key in raw.skip(start))
      if (key is String && ddlReminderKeyCurrent(key, day)) key,
  };
}

/// Only a confirmed action that is still ahead may be reminded. The legacy
/// primary date alone is not a verified action, and an action the reader
/// already follows personally uses the personal schedule instead.
bool ddlReminderEligible(
  DeadlineEntry entry, {
  required String day,
  required String through,
  required String minute,
  required Set<String> personalActionIds,
}) {
  final id = entry.occurrenceId;
  if (id == null || id.isEmpty || personalActionIds.contains(id)) return false;
  if (entry.deadline.compareTo(day) < 0 ||
      entry.deadline.compareTo(through) > 0) {
    return false;
  }
  if (entry.deadline == day) {
    final time = entry.deadlineTime;
    if (time == null ? entry.before : time.compareTo(minute) <= 0) return false;
  }
  return true;
}

bool ddlReminderBlocked(DeadlineEntry entry, Iterable<String> keywords) {
  final text =
      '${entry.title} ${normalizeSource(entry.source)} '
              '${entry.aiSummary}'
          .toLowerCase();
  return keywords.any(
    (word) => word.isNotEmpty && text.contains(word.toLowerCase()),
  );
}

String ddlReminderTitle(DeadlineEntry entry) => [
  ?entry.deadlineTime,
  ?entry.deadlineLabel,
  if (entry.occurrenceId != null && entry.targetAudience.isNotEmpty)
    entry.targetAudience,
  entry.title,
].whereType<String>().where((part) => part.isNotEmpty).join(' · ');

String ddlReminderBody(DeadlineEntry entry) =>
    '${ddlReminderTitle(entry)}\n截止日期：${entry.deadline}'
    '${entry.before ? '前' : ''}'
    '${entry.deadlineTime != null ? '（北京时间）' : '，具体时刻未注明'}';

String ddlReminderMessage(List<DeadlineEntry> entries) => entries.length == 1
    ? '订阅截止提醒：${entries.single.title}'
    : '有 ${entries.length} 项订阅通知今明截止，请查看近期截止';
