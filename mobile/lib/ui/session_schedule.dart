import '../data/schedule_api.dart';

const statusLabels = {
  'active': '',
  'cancelled': '已取消',
  'withdrawn': '已撤回',
  'superseded': '已被新版替代',
};

const verificationLabels = {
  'explicit': '原文明确',
  'verified': '已人工核验',
  'inferred': '推断日期，待核对',
  'conflict': '日期冲突，待核对',
  'legacy': '旧版日期，待核对',
  'unknown': '时间待核对',
};

// ignore: constant_identifier_names
const UNKNOWN_AUDIENCE = '适用对象未注明';

String beijingMinute([DateTime? now]) => (now ?? DateTime.now())
    .toUtc()
    .add(const Duration(hours: 8))
    .toIso8601String()
    .substring(0, 16);

String beijingDay([DateTime? now]) => beijingMinute(now).substring(0, 10);

String _moment(String date, String time) => time.isEmpty ? date : '$date $time';

String actionTime(ScheduleAction action) {
  if (action.date.isEmpty) return '时间待核对';
  final date = _moment(action.date, action.time);
  if (action.kind == 'event') {
    final endDay = action.endDate.isEmpty ? action.date : action.endDate;
    if (action.endTime.isEmpty && endDay == action.date) return date;
    final end = _moment(endDay, action.endTime);
    return end == date ? date : '$date 至 $end';
  }
  final start = _moment(action.startDate, action.startTime);
  final range = action.startDate.isNotEmpty && start != date ? '$start 至 ' : '';
  return '$range$date${action.before ? '前' : ''}';
}

/// [now] is a Beijing civil minute, YYYY-MM-DDTHH:mm. A missing clock time
/// is not midnight: only an explicit “日前” excludes the named day.
String deadlineState(ScheduleAction action, String now) {
  if (!scheduleActionable(action) ||
      !const {'registration', 'submission', 'window'}.contains(action.kind)) {
    return '';
  }
  final today = now.substring(0, 10);
  final day = action.date.compareTo(today);
  if (day < 0) return '已截止';
  if (day == 0) {
    if (action.time.isEmpty) {
      return action.before ? '已截止' : '今日截止，具体时刻未注明';
    }
    return action.time.compareTo(now.substring(11)) <= 0 ? '已截止' : '今日截止';
  }
  if (action.startDate.isNotEmpty &&
      '${action.startDate}T${action.startTime}'.compareTo(now) > 0) {
    return '尚未开放';
  }
  return '';
}

String registrationState(ScheduleSession session, String now) {
  final status = session.registration;
  if (status == '无需报名' || status == '长期有效') return status;
  const priority = ['报名期内', '尚未到截止日', '今日截止', '尚未开放', '今日截止，具体时刻未注明', '待核对'];
  var best = priority.length;
  var hasEntry = false;
  for (final action in session.actions) {
    if (action.kind != 'registration' || action.status != 'active') continue;
    hasEntry = true;
    var state = scheduleActionable(action) ? deadlineState(action, now) : '待核对';
    if (state == '已截止') continue;
    if (state.isEmpty) {
      state = action.startDate.isNotEmpty || action.evidence.contains('即日起')
          ? '报名期内'
          : '尚未到截止日';
    }
    final rank = priority.indexOf(state);
    if (rank == 0) return state;
    if (rank < best) best = rank;
  }
  if (!hasEntry) return session.category.isNotEmpty ? status : '';
  return best == priority.length ? '报名已截止' : priority[best];
}

typedef ActionGroup = ({
  String audience,
  List<ScheduleAction> actions,
  bool other,
  bool unknown,
  int priority,
});

final _students = RegExp('学生|本科生|研究生|新生|博士生|硕士生|申请人|同学');
final _graduates = RegExp('研究生|硕士生|博士生');
final _staff = RegExp('学院|院系|单位|秘书|教务|导师|教师|辅导员|管理员|教职工');

// A preference only changes presentation, never a person's eligibility.
bool _otherRole(String audience, String role) {
  if (!_students.hasMatch(audience)) return _staff.hasMatch(audience);
  if (audience.contains(role)) return false;
  return switch (role) {
    '本科生' => _graduates.hasMatch(audience),
    '研究生' => audience.contains('本科生'),
    _ => false,
  };
}

List<ActionGroup> groupActions(
  ScheduleSession session,
  String role,
  String? selectedActionId, {
  Iterable<ScheduleAction>? actions,
}) {
  final groups = <String, List<ScheduleAction>>{};
  for (final action in actions ?? session.actions) {
    final audience = action.audience.isNotEmpty
        ? action.audience
        : session.audience.isNotEmpty
        ? session.audience
        : UNKNOWN_AUDIENCE;
    final members = groups[audience] ??= [];
    if (action.id == selectedActionId) {
      members.insert(0, action);
    } else {
      members.add(action);
    }
  }
  // Preserve source order within each priority, including mixed-role groups.
  final ordered = List.generate(4, (_) => <ActionGroup>[]);
  for (final entry in groups.entries) {
    final audience = entry.key;
    final other = _otherRole(audience, role);
    final priority = entry.value.first.id == selectedActionId
        ? 0
        : other
        ? 3
        : role.isNotEmpty && audience.contains(role)
        ? 1
        : 2;
    ordered[priority].add((
      audience: audience,
      actions: entry.value,
      other: other,
      unknown: audience == UNKNOWN_AUDIENCE,
      priority: priority,
    ));
  }
  return [for (final bucket in ordered) ...bucket];
}
