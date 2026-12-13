import '../data/models.dart';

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
    ReminderRegistration.pending => '系统提醒待核对',
    ReminderRegistration.failed => '系统提醒注册失败：$failure',
    ReminderRegistration.registered =>
      deadlineUnchecked ? '系统提醒已注册 · 截止日期待核对' : '系统提醒已注册',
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
