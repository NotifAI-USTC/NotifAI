import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as timezone_data;
import 'package:timezone/timezone.dart' as tz;

import '../data/local_store.dart';
import '../data/models.dart';
import '../data/notice_repository.dart';
import '../data/personal_workspace.dart';
import '../data/schedule_api.dart';
import '../state/user_settings.dart';
import '../ui/session_schedule.dart';
import 'reminder_rules.dart';
import 'runtime_platform.dart';

export 'reminder_rules.dart' show ReminderPlan, ReminderRegistration;

class ReminderException implements Exception {
  const ReminderException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ReminderService extends ChangeNotifier {
  ReminderService(this._store, this._repository, this._settings)
    : _harmony = isHarmonyOS;

  @visibleForTesting
  ReminderService.harmony(this._store, this._repository, this._settings)
    : _harmony = true;

  final bool _harmony;

  final LocalStore _store;
  final NoticeRepository _repository;
  final UserSettings _settings;
  late final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static const _harmonyChannel = MethodChannel('notifai/reminders');
  final ValueNotifier<String?> openedNotice = ValueNotifier(null);
  static const _storageKey = 'reminders.v1';
  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'notifai_deadlines',
      '截止日期提醒',
      channelDescription: '在这台设备上接收已设置的截止提醒。',
      importance: Importance.high,
      priority: Priority.high,
      visibility: NotificationVisibility.private,
      icon: 'ic_stat_notifai',
    ),
    iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
  );

  final List<ReminderPlan> _plans = [];
  Future<void> _tail = Future<void>.value();
  bool _ready = false;
  bool _listening = false;
  bool _disposed = false;
  bool _permissionGranted = false;
  String? _lastError;
  bool? _observedEnabled;
  List<String> _observedImportant = const [];
  int? _observedProfileVersion;
  String? _loadedKey;

  String? get _requestedKey {
    if (!_settings.profileReady) return null;
    final id = _settings.accountId;
    return id == null ? _storageKey : '$_storageKey:account:$id';
  }

  String? get _error => _lastError;
  set _error(String? value) {
    if (_lastError == value) return;
    _lastError = value;
    _emit();
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  bool get supported =>
      !kIsWeb &&
      (_harmony ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  bool get permissionGranted => _permissionGranted;
  String? get error => _error;
  List<ReminderPlan> get plans =>
      _loadedKey != null && _loadedKey == _requestedKey
      ? List.unmodifiable(_plans)
      : const [];

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) async {
      if (_disposed) throw const ReminderException('提醒服务已关闭');
      try {
        return await action();
      } catch (error) {
        _error = error.toString();
        rethrow;
      }
    });
    // One failed operation must not poison later cancellations or retries.
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> initialize() => _serial(() async {
    if (!supported) {
      _error = '本地定时提醒仅支持 Android、iOS 和 HarmonyOS';
      return;
    }
    if (!_ready) await _initializePlatform();
    if (!_disposed) await _reconcile();
  });

  Future<void> _initializePlatform() async {
    if (!_listening) {
      _observeSettings();
      _settings.addListener(_settingsChanged);
      _listening = true;
    }
    if (!_harmony) {
      await _updateTimezone(initialize: true);
      if (_disposed) return;
      final initialized = await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_notifai'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (response) =>
            _openPayload(response.payload),
      );
      if (initialized != true) {
        throw const ReminderException('无法启动提醒，请重试。');
      }
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (_disposed) return;
      if (launch?.didNotificationLaunchApp == true) {
        // Keep this value until the root navigator has mounted and consumed it.
        _openPayload(launch?.notificationResponse?.payload);
      }
    }
    _ready = true;
    _error = null;
  }

  void _openPayload(String? payload) {
    if (!_disposed && payload != null && isValidNoticeId(payload)) {
      openedNotice.value = payload;
    }
  }

  void _observeSettings() {
    _observedEnabled = _settings.value.notificationEnabled;
    _observedImportant = _settings.value.importantIds;
    _observedProfileVersion = _settings.profileVersion;
  }

  void _settingsChanged() {
    final preferences = _settings.value;
    if (_observedProfileVersion == _settings.profileVersion &&
        _observedEnabled == preferences.notificationEnabled &&
        listEquals(_observedImportant, preferences.importantIds)) {
      return;
    }
    if (_observedProfileVersion != _settings.profileVersion) {
      _lastError = null;
      _emit();
    }
    _observeSettings();
    // reconcile contains its own background error reporting; a settings save
    // never becomes an unhandled asynchronous platform exception.
    unawaited(reconcile());
  }

  Future<void> _activateProfile() async {
    final key = _requestedKey;
    // Unverified credentials are not a logout. Neither enumerate nor cancel
    // system reminders until a real account or guest profile is selected.
    if (key == null || key == _loadedKey) return;
    // There is only one active OS schedule. Preserve inactive profiles on
    // disk, but never reconcile their plans against another profile's marks.
    if (_loadedKey != null) {
      final failures = <String>[];
      await _clearUnexpectedSystemPlans({}, failures);
      if (key != _requestedKey) return;
      if (failures.isNotEmpty) throw ReminderException(failures.join('\n'));
    }
    _loadedKey = null;
    _plans.clear();
    _emit();
    final raw = await _store.read(key);
    if (key != _requestedKey) return;
    if (raw != null) {
      if (raw is! Map ||
          raw['version'] != 1 ||
          raw['plans'] is! List ||
          (raw['plans'] as List).length > maxReminderPlans) {
        throw const ReminderException('无法读取提醒，原记录已保留。');
      }
      final ids = <(String, String?)>{};
      final systemIds = <int>{};
      final restored = <ReminderPlan>[];
      for (final item in raw['plans'] as List) {
        final plan = ReminderPlan.fromJson(item);
        if (!ids.add(plan.key) || !systemIds.add(plan.notificationId)) {
          throw const ReminderException('提醒记录有重复，原记录已保留。');
        }
        restored.add(plan);
      }
      _plans.addAll(restored);
    }
    _loadedKey = key;
    _emit();
  }

  Future<void> _forProfile(Future<void> Function() action) {
    final version = _settings.profileVersion;
    return _serial(() async {
      _requireReady();
      if (version != _settings.profileVersion || !_settings.profileReady) {
        throw const ReminderException('账号偏好尚未加载或已切换，请重试');
      }
      await _activateProfile();
      if (version != _settings.profileVersion || _loadedKey == null) {
        throw const ReminderException('账号已切换，请重试');
      }
      await action();
    });
  }

  void _requireReady() {
    if (!supported) throw const ReminderException('此设备不支持本地定时提醒');
    if (!_ready) throw ReminderException(_error ?? '提醒暂不可用，请重试。');
  }

  Future<void> _updateTimezone({bool initialize = false}) async {
    if (_harmony) return; // The native schedule uses the saved instant.
    final device = await FlutterTimezone.getLocalTimezone();
    if (initialize) timezone_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation(device.identifier));
  }

  Future<bool> _readPermission() async {
    final previous = _permissionGranted;
    final bool? granted;
    if (_harmony) {
      granted = await _harmonyChannel.invokeMethod<bool>(
        'isNotificationEnabled',
      );
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      granted = await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()!
          .areNotificationsEnabled();
    } else {
      final status = await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()!
          .checkPermissions();
      granted = status?.isEnabled;
    }
    if (granted == null) throw const ReminderException('系统未返回通知权限状态');
    _permissionGranted = granted;
    if (previous != _permissionGranted) _emit();
    return _permissionGranted;
  }

  Future<bool> requestPermission() => _serial(() async {
    if (!_settings.profileReady) throw const ReminderException('账号偏好尚未加载');
    if (!_ready && supported) await _initializePlatform();
    _requireReady();
    await _activateProfile();
    if (!_settings.profileReady || _requestedKey != _loadedKey) {
      throw const ReminderException('账号已切换，请重试');
    }
    if (_harmony) {
      await _harmonyChannel.invokeMethod<void>('requestPermission');
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()!
          .requestNotificationsPermission();
    } else {
      await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()!
          .requestPermissions(alert: true, sound: true, badge: true);
    }
    final granted = await _readPermission();
    _error = granted ? null : await _cancelRevokedPermissionPlans();
    return granted;
  });

  Future<void> _requirePermission() async {
    if (!await _readPermission()) {
      throw ReminderException(await _cancelRevokedPermissionPlans());
    }
  }

  Future<void> _scheduleSystem(ReminderPlan plan) async {
    // OS previews may also appear on paired devices. Only the private
    // navigation payload identifies the notice; display text never does.
    const title = 'NotifAI 截止提醒';
    const body = '打开应用查看通知详情。';
    if (_harmony) {
      await _harmonyChannel.invokeMethod<void>('schedule', <Object>[
        plan.notificationId,
        plan.id,
        title,
        body,
        plan.when.millisecondsSinceEpoch.toString(),
      ]);
      if (!(await _pendingSystemPlanIds()).contains(plan.notificationId)) {
        throw const ReminderException('HarmonyOS 未保留提醒计划，请检查通知权限和设备限制');
      }
      return;
    }
    await _plugin.zonedSchedule(
      id: plan.notificationId,
      title: title,
      body: body,
      scheduledDate: tz.TZDateTime.from(plan.when, tz.local),
      notificationDetails: _details,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: plan.id,
    );
    final pending = await _plugin.pendingNotificationRequests();
    if (!pending.any(
      (item) => item.id == plan.notificationId && item.payload == plan.id,
    )) {
      throw const ReminderException('系统未保留提醒计划，请检查通知权限和设备限制');
    }
  }

  Future<Iterable<int>> _pendingSystemPlanIds() async {
    if (_harmony) {
      return (await _harmonyChannel.invokeListMethod<int>('pending'))!;
    }
    final pending = await _plugin.pendingNotificationRequests();
    return pending.map((item) => item.id);
  }

  Future<void> _cancelSystemPlan(int id) => _harmony
      ? _harmonyChannel.invokeMethod<void>('cancel', id)
      : _plugin.cancel(id: id);

  void _recordRegistration(
    ReminderPlan plan,
    ReminderRegistration status, {
    Object? error,
    bool deadlineUnchecked = false,
  }) {
    final index = _plans.indexWhere((entry) => entry.key == plan.key);
    if (index < 0) return;
    _plans[index] = plan.withRegistration(
      status,
      error: error,
      deadlineUnchecked: deadlineUnchecked,
    );
    _emit();
  }

  Future<void> _persist(List<ReminderPlan> next) async {
    await _store.write(_loadedKey!, {
      'version': 1,
      'plans': next.map((plan) => plan.toJson()).toList(),
    });
    _plans
      ..clear()
      ..addAll(next);
    _plans.sort((a, b) => a.when.compareTo(b.when));
    _emit();
  }

  int _allocateId() {
    final used = _plans.map((plan) => plan.notificationId).toSet();
    for (var id = 100; id <= 100 + maxReminderPlans; id++) {
      if (!used.contains(id)) return id;
    }
    throw const ReminderException('暂时无法添加提醒，请先清理旧提醒。');
  }

  Future<void> schedule(
    Notice notice,
    DateTime when, {
    String? occurrenceId,
  }) => _forProfile(() async {
    if (!_settings.value.notificationEnabled) {
      throw const ReminderException('请先在“我的”中启用本地通知提醒');
    }
    if (!_settings.value.importantIds.contains(notice.id)) {
      throw const ReminderException('请先将该通知标记为重要');
    }
    final stages = notice.deadlineOccurrences;
    final stage = occurrenceId != null
        ? notice.occurrence(occurrenceId)
        : stages.length == 1
        ? stages.single
        : null;
    if (stage == null && (occurrenceId != null || stages.isNotEmpty)) {
      throw const ReminderException('请选择有效的截止事项');
    }
    final deadline = stage?.date ?? notice.deadline;
    final rejection = reminderTimeRejection(
      deadline: deadline,
      deadlineTime: stage?.time,
      structured: stage != null,
      when: when,
      now: DateTime.now(),
    );
    if (rejection != null) throw ReminderException(rejection);
    final previous = _plans
        .where((plan) => plan.key == (notice.id, stage?.occurrenceId))
        .firstOrNull;
    if (previous == null && _plans.length >= maxReminderPlans) {
      throw const ReminderException('最多保留 60 个近期提醒，请先取消其他提醒');
    }
    await _requirePermission();
    await _updateTimezone();
    final plan = ReminderPlan(
      id: notice.id,
      title: notice.title,
      when: when,
      deadline: deadline!,
      deadlineTime: stage?.time,
      deadlineLabel: stage?.label,
      audience: stage?.audience,
      occurrenceId: stage?.occurrenceId,
      revision: notice.revision,
      notificationId: previous?.notificationId ?? _allocateId(),
      lastCrawl: notice.lastCrawl,
    );
    if (_loadedKey != _requestedKey ||
        !_settings.value.notificationEnabled ||
        !_settings.value.importantIds.contains(plan.id)) {
      throw const ReminderException('账号或提醒偏好已变更，请重试');
    }
    try {
      await _scheduleSystem(plan);
      await _persist([
        ..._plans.where((item) => item.key != plan.key),
        plan.withRegistration(ReminderRegistration.registered),
      ]);
    } catch (failure) {
      // Commit to SQLite only after the OS accepts scheduling. If persistence
      // fails, restore the old OS state instead of claiming the new plan saved.
      try {
        if (previous == null) {
          await _cancelSystemPlan(plan.notificationId);
        } else {
          await _scheduleSystem(previous);
          _recordRegistration(
            previous,
            ReminderRegistration.registered,
            deadlineUnchecked: previous.deadlineUnchecked,
          );
        }
      } catch (rollback) {
        if (previous != null) {
          _recordRegistration(
            previous,
            ReminderRegistration.failed,
            error: rollback,
          );
        }
        throw ReminderException('提醒未能保存，原提醒也未能恢复。请重新打开应用核对。');
      }
      rethrow;
    }
    _error = null;
  });

  Future<void> _cancelPlan(
    ReminderPlan plan, {
    bool restoreOnFailure = true,
  }) async {
    await _cancelSystemPlan(plan.notificationId);
    _recordRegistration(plan, ReminderRegistration.pending);
    try {
      await _persist(_plans.where((item) => item.key != plan.key).toList());
    } catch (failure) {
      try {
        if (restoreOnFailure && plan.when.isAfter(DateTime.now())) {
          await _scheduleSystem(plan);
          _recordRegistration(
            plan,
            ReminderRegistration.registered,
            deadlineUnchecked: plan.deadlineUnchecked,
          );
        }
      } catch (rollback) {
        _recordRegistration(plan, ReminderRegistration.failed, error: rollback);
        throw ReminderException('取消提醒失败，原提醒未能恢复。请重新打开应用核对。');
      }
      rethrow;
    }
  }

  Future<void> cancel(String noticeId, {String? occurrenceId}) =>
      _forProfile(() async {
        final plan = _plans
            .where((item) => item.key == (noticeId, occurrenceId))
            .firstOrNull;
        if (plan != null) await _cancelPlan(plan);
        _error = null;
      });

  /// Safe for resume / settings listeners. Failures remain visible via [error],
  /// while explicit user scheduling, cancellation and tests throw to their UI.
  Future<void> reconcile() async {
    if (_disposed || !supported || !_listening) return;
    try {
      await initialize();
    } catch (failure) {
      _error = failure.toString();
    }
  }

  Future<void> _clearUnexpectedSystemPlans(
    Set<int> expected,
    List<String> failures,
  ) async {
    final version = _settings.profileVersion;
    if (!_settings.profileReady) return;
    try {
      final pending = await _pendingSystemPlanIds();
      for (final id in pending) {
        if (_disposed ||
            version != _settings.profileVersion ||
            !_settings.profileReady) {
          return;
        }
        if (id < 100 || expected.contains(id)) continue;
        try {
          await _cancelSystemPlan(id);
        } catch (failure) {
          failures.add('取消提醒失败，请重试。');
        }
      }
    } catch (failure) {
      failures.add('无法读取系统提醒，请重试。');
    }
  }

  Future<String> _cancelRevokedPermissionPlans() async {
    const denied = '系统通知权限未获准，请在设备设置中允许 NotifAI 发送通知';
    final version = _settings.profileVersion;
    bool active() =>
        !_disposed &&
        version == _settings.profileVersion &&
        _loadedKey != null &&
        _loadedKey == _requestedKey;
    final failures = <String>[];
    for (final plan in List<ReminderPlan>.of(_plans)) {
      if (!active()) return denied;
      try {
        // A revoked permission is never rolled back into a live OS schedule,
        // even if removing its persisted record fails.
        await _cancelPlan(plan, restoreOnFailure: false);
      } catch (failure) {
        failures.add('未能取消“${plan.title}”的提醒，请重试。');
      }
    }
    if (active()) await _clearUnexpectedSystemPlans({}, failures);
    return [denied, ...failures].join('\n');
  }

  Future<void> _reconcile() async {
    final version = _settings.profileVersion;
    if (_requestedKey == null) return;
    await _activateProfile();
    final key = _loadedKey;
    bool active() =>
        !_disposed &&
        version == _settings.profileVersion &&
        key != null &&
        key == _requestedKey;
    if (!active()) return;
    for (var i = 0; i < _plans.length; i++) {
      _plans[i] = _plans[i].withRegistration(ReminderRegistration.pending);
    }
    if (_plans.isNotEmpty) _emit();
    final failures = <String>[];
    final blocked = <int>{};
    var important = _settings.value.importantIds;
    var importantIds = important.toSet();
    bool locallyEligible(ReminderPlan plan) {
      if (!identical(important, _settings.value.importantIds)) {
        important = _settings.value.importantIds;
        importantIds = important.toSet();
      }
      return shouldKeepLocalReminder(
        plan,
        notificationEnabled: _settings.value.notificationEnabled,
        permissionGranted: true,
        importantIds: importantIds,
        now: DateTime.now(),
      );
    }

    Future<void> discard(ReminderPlan plan) async {
      if (!active()) return;
      blocked.add(plan.notificationId);
      try {
        // Invalid plans must stay cancelled even if SQLite removal fails. Keep
        // the record and an explicit error for retry, not a restored OS alarm.
        await _cancelPlan(plan, restoreOnFailure: false);
      } catch (failure) {
        failures.add('未能取消“${plan.title}”的提醒，请重试。');
      }
    }

    // No cache or permission-channel read may prevent local opt-out, removal
    // from important, expiration, or an already invalid deadline cancellation.
    for (final plan in List<ReminderPlan>.of(_plans)) {
      if (!locallyEligible(plan)) await discard(plan);
    }
    if (!active()) return;
    bool? permitted;
    try {
      permitted = await _readPermission();
    } catch (failure) {
      failures.add('无法确认通知权限，未重新设置提醒。');
    }
    if (!active()) return;
    if (permitted == false) {
      failures.add(await _cancelRevokedPermissionPlans());
      _error = failures.join('\n');
      return;
    }

    // Disk entries are snapshots, possibly older than the plan itself.
    // Only a complete online result can invalidate a locally eligible plan.
    final candidates = _plans
        .where((plan) => !blocked.contains(plan.notificationId))
        .toList();
    final unchecked = <int>{};
    if (candidates.isNotEmpty) {
      try {
        final latest = await _repository.batch(
          candidates.map((plan) => plan.id).toSet().toList(),
          light: true,
        );
        if (!active()) return;
        final byId = {for (final notice in latest.found) notice.id: notice};
        final verified = <int, ReminderPlan>{};
        for (final plan in candidates) {
          if (!active()) return;
          final notice = byId[plan.id];
          if (latest.unknown.contains(plan.id)) {
            unchecked.add(plan.notificationId);
          } else if (latest.missing.contains(plan.id)) {
            await discard(plan);
          } else if (notice == null ||
              (plan.revision != null &&
                  (notice.revision == null ||
                      notice.revision! < plan.revision!)) ||
              (plan.lastCrawl != null &&
                  (notice.lastCrawl == null ||
                      DateTime.parse(notice.lastCrawl!)
                          .isBefore(DateTime.parse(plan.lastCrawl!)))) ||
              const {
                'pending',
                'failed',
                'unavailable',
              }.contains(notice.analysisStatus)) {
            unchecked.add(plan.notificationId);
          } else {
            DeadlineOccurrence? stage;
            if (plan.occurrenceId case final id?) {
              // No projection on an older server does not mean that the
              // occurrence disappeared. Never fall back to another stage.
              if (!notice.hasDeadlineProjection) {
                unchecked.add(plan.notificationId);
                continue;
              }
              stage = notice.occurrence(id);
              if (stage == null ||
                  stage.date != plan.deadline ||
                  stage.time != plan.deadlineTime) {
                await discard(plan);
                continue;
              }
            } else if (notice.deadlineOccurrences.isNotEmpty) {
              // Legacy plans have no identity beyond a civil date. Bind once,
              // only if that date identifies one unclaimed occurrence.
              final matches = notice.deadlineOccurrences.where(
                (item) => item.date == plan.deadline,
              );
              if (matches.isEmpty) {
                await discard(plan);
                continue;
              }
              if (matches.length != 1 ||
                  candidates.any(
                    (other) =>
                        other.key == (plan.id, matches.first.occurrenceId),
                  )) {
                unchecked.add(plan.notificationId);
                continue;
              }
              stage = matches.single;
            } else if (notice.deadline != plan.deadline) {
              await discard(plan);
              continue;
            }
            if (plan.revision != notice.revision ||
                plan.lastCrawl != notice.lastCrawl ||
                plan.title != notice.title ||
                plan.occurrenceId != stage?.occurrenceId ||
                plan.deadlineLabel != stage?.label ||
                plan.audience != stage?.audience) {
              final updated = plan.verified(notice, stage);
              if (!locallyEligible(updated)) {
                await discard(plan);
              } else {
                verified[plan.notificationId] = updated;
              }
            }
          }
        }
        if (!active()) return;
        if (verified.isNotEmpty) {
          await _persist([
            for (final plan in _plans) verified[plan.notificationId] ?? plan,
          ]);
        }
        if (unchecked.isNotEmpty) {
          failures.add('${unchecked.length} 项截止日期暂时无法核对，保留已有有效提醒');
        }
      } catch (failure) {
        unchecked.addAll(candidates.map((plan) => plan.notificationId));
        failures.add('无法核对最新截止日期，已保留原提醒。');
      }
      if (!active()) return;
    }
    // Settings and permissions can change while the network request is in
    // flight. Re-check both before restoring any scheduled notifications.
    for (final plan in List<ReminderPlan>.of(_plans)) {
      if (!blocked.contains(plan.notificationId) && !locallyEligible(plan)) {
        await discard(plan);
      }
    }
    if (permitted == true) {
      try {
        permitted = await _readPermission();
      } catch (failure) {
        permitted = null;
        failures.add('无法确认通知权限，未重新设置提醒。');
      }
      if (!active()) return;
      if (permitted == false) {
        failures.add(await _cancelRevokedPermissionPlans());
        _error = failures.join('\n');
        return;
      }
    }
    if (!active()) return;
    final retained = _plans
        .where((plan) => !blocked.contains(plan.notificationId))
        .toList();
    await _clearUnexpectedSystemPlans(
      retained.map((plan) => plan.notificationId).toSet(),
      failures,
    );
    if (!active()) return;
    if (permitted == true && retained.isNotEmpty) {
      var timezoneReady = false;
      try {
        await _updateTimezone();
        timezoneReady = true;
      } catch (failure) {
        failures.add('无法读取设备时区，未重新设置提醒。');
      }
      if (timezoneReady) {
        for (final plan in retained) {
          if (!active()) return;
          if (!locallyEligible(plan)) {
            await discard(plan);
            continue;
          }
          try {
            await _scheduleSystem(plan);
            if (!active()) return;
            _recordRegistration(
              plan,
              ReminderRegistration.registered,
              deadlineUnchecked: unchecked.contains(plan.notificationId),
            );
          } catch (failure) {
            if (!active()) return;
            _recordRegistration(
              plan,
              ReminderRegistration.failed,
              error: failure,
            );
            failures.add('“${plan.title}”的提醒设置失败，请重试。');
          }
        }
      }
    }
    _error = failures.isEmpty ? null : failures.join('\n');
  }

  Timer? _taskTimer;
  AppLifecycleListener? _lifecycle;
  ValueChanged<String>? _taskMessage;
  int? _taskProfile;
  int _taskGeneration = 0;
  DateTime? _lastFullCheck;
  bool _checkingTasks = false;
  Set<String> _uncheckedTasks = const {};
  Set<String> get uncheckedTaskNotices =>
      _taskProfile == _settings.profileVersion ? _uncheckedTasks : const {};

  /// The application owns the messenger. No permission request or OS alarm
  /// is issued by the timer: an action must be rechecked before delivery.
  void startTaskChecks(ValueChanged<String> onMessage) {
    stopTaskChecks();
    _taskMessage = onMessage;
    _settings.addListener(_taskSettingsChanged);
    _lifecycle = AppLifecycleListener(
      onResume: _resumeTasks,
      onInactive: _pauseTasks,
    );
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _resumeTasks();
  }

  void _taskSettingsChanged() {
    if (_taskProfile != _settings.profileVersion && _taskTimer != null) {
      _resumeTasks();
    }
  }

  void _pauseTasks() {
    _taskTimer?.cancel();
    _taskTimer = null;
    _taskGeneration++;
    _checkingTasks = false;
  }

  void _resumeTasks() {
    _pauseTasks();
    _lastFullCheck = null;
    _taskTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_tickTasks()),
    );
    unawaited(_tickTasks());
  }

  void stopTaskChecks() {
    _pauseTasks();
    if (_taskMessage != null) _settings.removeListener(_taskSettingsChanged);
    _taskMessage = null;
    _lifecycle?.dispose();
    _lifecycle = null;
  }

  Future<void> _tickTasks() async {
    if (_checkingTasks || !_settings.profileReady) return;
    final now = DateTime.now();
    final generation = _taskGeneration;
    final full =
        _lastFullCheck == null ||
        now.difference(_lastFullCheck!) >= const Duration(minutes: 5);
    if (full) _lastFullCheck = now;
    _checkingTasks = true;
    try {
      await checkTaskReminders(full: full);
    } on Exception {
      if (generation == _taskGeneration && full) {
        _taskMessage?.call('无法检查待办提醒，请打开个人待办重试');
      }
    } on StateError {
      if (generation == _taskGeneration && full) {
        _taskMessage?.call('待办暂不可用，请重新打开');
      }
    } finally {
      if (generation == _taskGeneration) _checkingTasks = false;
    }
  }

  Future<void> checkTaskReminders({
    bool full = true,
    DateTime? now,
    ScheduleApi? api,
    ValueChanged<String>? onMessage,
  }) async {
    if (_disposed || !_settings.profileReady) return;
    final workspace = PersonalWorkspace(_store, _settings);
    final generation = _taskGeneration;
    final notify = onMessage ?? _taskMessage;
    bool active() =>
        !_disposed && generation == _taskGeneration && workspace.active;
    if (_taskProfile != _settings.profileVersion) {
      _taskProfile = _settings.profileVersion;
      _uncheckedTasks = const {};
    }
    final requests = <String, Map<String, int>>{};
    final verified = <String, List<ScheduleSession>>{};
    final failed = full ? <String>{} : {..._uncheckedTasks};
    Future<void> deliver({required bool linked}) async {
      final due = <PersonalTask>[];
      await workspace.updateTasks((tasks) {
        if (!active()) return false;
        final clock = now ?? DateTime.now();
        var changed = false;
        for (var i = 0; i < tasks.length; i++) {
          var task = tasks[i];
          if (task.hidden || task.done) continue;
          if (task.actionId != null) {
            final id = task.noticeId!;
            if (!linked) {
              if (full || taskReminderDue(task, clock)) {
                (requests[id] ??= {})[task.id] = task.version!;
              }
              continue;
            }
            final sessions = verified[id];
            if (sessions == null || requests[id]?[task.id] != task.version) {
              continue;
            }
            final latest = sessions
                .where((s) => s.id == task.sessionId)
                .firstOrNull
                ?.action(task.actionId!);
            if (latest != null && latest.version < task.version!) {
              failed.add(id);
              continue;
            }
            final next = task.reconcileAction(sessions);
            if (next != task) {
              tasks[i] = task = next;
              changed = true;
            }
          } else if (linked) {
            continue;
          }
          if (notify == null || !taskReminderDue(task, clock)) continue;
          due.add(task);
          tasks[i] = markTaskNotified(task, clock);
          changed = true;
        }
        return changed;
      });
      if (!active() || due.isEmpty) return;
      notify!(
        due.length == 1
            ? '待办提醒：${due.single.title}'
            : '有 ${due.length} 项待办到了提醒时间，请查看个人待办',
      );
      if (!_settings.value.notificationEnabled || !supported || !_ready) return;
      try {
        if (!await _readPermission() ||
            !active() ||
            !_settings.value.notificationEnabled) {
          return;
        }
        const title = 'NotifAI 待办提醒';
        const body = '有事项到了提醒时间，请打开个人待办查看。';
        if (_harmony) {
          await _harmonyChannel.invokeMethod<void>('sendTest', [title, body]);
        } else {
          await _plugin.show(
            id: 2,
            title: title,
            body: body,
            notificationDetails: _details,
          );
        }
      } on Exception {
        if (active()) _error = '系统通知未送达，已在应用内提醒';
      }
    }

    await deliver(linked: false);
    if (!active()) return;
    failed.removeAll(requests.keys);
    if (requests.isNotEmpty) {
      final schedule = api ?? ScheduleApi(_repository);
      final ids = requests.keys.iterator;
      Future<void> load() async {
        while (active() && ids.moveNext()) {
          final id = ids.current;
          try {
            verified[id] = await schedule.forNotice(id);
          } on Exception {
            failed.add(id);
          }
        }
      }

      try {
        await Future.wait(
          List.generate(requests.length.clamp(1, 4), (_) => load()),
        );
      } finally {
        if (api == null) schedule.close();
      }
      if (!active()) return;
      if (verified.isNotEmpty) await deliver(linked: true);
    }
    if (active() && !setEquals(_uncheckedTasks, failed)) {
      _uncheckedTasks = Set.unmodifiable(failed);
      _emit();
    }
  }

  // Automatic reminders for subscribed notices due today or tomorrow. These
  // scans never register an OS alarm: they run while the app is in front.
  Timer? _ddlTimer;
  AppLifecycleListener? _ddlLifecycle;
  ValueChanged<String>? _ddlMessage;
  int? _ddlProfile;
  int _ddlGeneration = 0;
  bool _checkingDdl = false;
  String? _ddlKey;
  List<String> _ddlUnsent = const [];

  /// The application owns the messenger, exactly like [startTaskChecks].
  void startDdlChecks(ValueChanged<String> onMessage) {
    stopDdlChecks();
    _ddlMessage = onMessage;
    _settings.addListener(_ddlSettingsChanged);
    _ddlLifecycle = AppLifecycleListener(
      onResume: _resumeDdl,
      onInactive: _pauseDdl,
    );
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _resumeDdl();
  }

  void stopDdlChecks() {
    _pauseDdl();
    if (_ddlMessage != null) _settings.removeListener(_ddlSettingsChanged);
    _ddlMessage = null;
    _ddlLifecycle?.dispose();
    _ddlLifecycle = null;
  }

  void _ddlSettingsChanged() {
    if (_ddlProfile != _settings.profileVersion && _ddlTimer != null) {
      _resumeDdl();
    }
  }

  void _pauseDdl() {
    _ddlTimer?.cancel();
    _ddlTimer = null;
    _ddlGeneration++;
    _checkingDdl = false;
  }

  void _resumeDdl() {
    _pauseDdl();
    _ddlProfile = _settings.profileVersion;
    _ddlTimer = Timer.periodic(
      ddlReminderInterval,
      (_) => unawaited(_tickDdl()),
    );
    unawaited(_tickDdl());
  }

  Future<void> _tickDdl() async {
    if (_checkingDdl || !_settings.profileReady) return;
    final generation = _ddlGeneration;
    _checkingDdl = true;
    try {
      await checkDdlReminders();
    } on Exception {
      // A failed scan keeps the last successful result; the next tick retries.
    } on StateError {
      // The account switched while reading local tasks.
    } finally {
      if (generation == _ddlGeneration) _checkingDdl = false;
    }
  }

  /// null means every source; an empty custom subscription matches nothing.
  List<String>? _ddlSources() {
    final preferences = _settings.value;
    if (preferences.subscriptionMode != 'custom') return null;
    return preferences.subscribedDepts.map(normalizeSource).toSet().toList();
  }

  int _ddlNotificationId(String key) => 1000 + (key.hashCode.abs() % 90000);

  Future<bool> _sendDdlNotification(DeadlineEntry entry) async {
    if (!supported || !_ready) return false;
    try {
      if (!await _readPermission()) return false;
      const title = 'NotifAI · DDL 提醒';
      final body = ddlReminderBody(entry);
      if (_harmony) {
        await _harmonyChannel.invokeMethod<void>('sendTest', [title, body]);
      } else {
        await _plugin.show(
          id: _ddlNotificationId(ddlReminderKey(entry)),
          title: title,
          body: body,
          notificationDetails: _details,
          payload: entry.id,
        );
      }
      return true;
    } on Exception {
      return false;
    }
  }

  /// Scans confirmed deadlines of subscribed sources for today and tomorrow.
  /// A failed page keeps the previously stored result untouched.
  Future<void> checkDdlReminders({
    DateTime? now,
    ValueChanged<String>? onMessage,
  }) async {
    if (_disposed || !_settings.profileReady) return;
    if (!_settings.value.notificationEnabled) return;
    final version = _settings.profileVersion;
    final clock = now ?? DateTime.now();
    final day = beijingDay(clock);
    final through = ddlReminderDayAfter(day, ddlReminderWindowDays);
    final minute = beijingMinute(clock).substring(11);
    final accountId = _settings.accountId;
    final key = accountId == null
        ? ddlReminderStorageKey
        : '$ddlReminderStorageKey:account:$accountId';
    if (_ddlKey != key) {
      _ddlKey = key;
      _ddlUnsent = const [];
    }
    bool active() =>
        !_disposed &&
        version == _settings.profileVersion &&
        _settings.profileReady &&
        _settings.value.notificationEnabled;
    final sources = _ddlSources();
    if (sources != null && sources.isEmpty) return;
    var tracked = <String>{};
    var readable = true;
    try {
      tracked = {...decodeDdlReminderKeys(await _store.read(key), day)};
    } on Exception {
      readable = false;
    }
    tracked.addAll(_ddlUnsent);
    if (!active()) return;
    final workspace = PersonalWorkspace(_store, _settings);
    Set<String> personal;
    try {
      personal = {
        for (final task in await workspace.tasks())
          if (task.actionId != null) task.actionId!,
      };
    } on Exception {
      return;
    } on StateError {
      return;
    }
    if (!active()) return;
    final due = <DeadlineEntry>[];
    final claimed = <String>{};
    try {
      for (var page = 1; page <= ddlReminderMaxPages; page++) {
        final result = await _repository.deadlines(
          days: ddlReminderWindowDays,
          sources: sources ?? const [],
          page: page,
          pageSize: ddlReminderPageSize,
        );
        if (!active()) return;
        if (result.items.isEmpty) break;
        final batch = [...result.items]..sort(DeadlineEntry.compare);
        for (final entry in batch) {
          if (!active()) return;
          if (sources != null &&
              !sources.contains(normalizeSource(entry.source))) {
            continue;
          }
          if (!ddlReminderEligible(
            entry,
            day: day,
            through: through,
            minute: minute,
            personalActionIds: personal,
          )) {
            continue;
          }
          final id = ddlReminderKey(entry);
          if (tracked.contains(id) || !claimed.add(id)) continue;
          if (ddlReminderBlocked(entry, _settings.value.blacklistKeywords)) {
            continue;
          }
          due.add(entry);
        }
        if (page * ddlReminderPageSize >= result.total) break;
      }
    } on Exception {
      // Keep the last successful result; entries already claimed still deliver.
    }
    if (!active()) return;
    if (due.isNotEmpty) {
      tracked.addAll([for (final entry in due) ddlReminderKey(entry)]);
      (onMessage ?? _ddlMessage)?.call(ddlReminderMessage(due));
      for (final entry in due) {
        if (!active()) break;
        await _sendDdlNotification(entry);
      }
    } else if (_ddlUnsent.isEmpty) {
      return;
    }
    if (!readable) {
      // Storage is unavailable: never overwrite a record that was not read.
      _ddlUnsent = tracked.toList(growable: false);
      return;
    }
    final current = tracked
        .where((entry) => ddlReminderKeyCurrent(entry, day))
        .toList(growable: false);
    final next = current.length > ddlReminderTrackingLimit
        ? current.sublist(current.length - ddlReminderTrackingLimit)
        : current;
    try {
      await _store.write(key, next);
      _ddlUnsent = const [];
    } on Exception {
      _ddlUnsent = next;
    }
  }

  Future<void> sendTest() => _forProfile(() async {
    if (!_settings.value.notificationEnabled) {
      throw const ReminderException('请先启用本地通知提醒');
    }
    await _requirePermission();
    const title = 'NotifAI 测试提醒';
    const body = '这是一条测试通知。';
    if (_harmony) {
      await _harmonyChannel.invokeMethod<void>('sendTest', [title, body]);
    } else {
      await _plugin.show(
        id: 1,
        title: title,
        body: body,
        notificationDetails: _details,
      );
    }
    _error = null;
  });

  @override
  void dispose() {
    stopTaskChecks();
    stopDdlChecks();
    if (_listening) _settings.removeListener(_settingsChanged);
    _disposed = true;
    openedNotice.dispose();
    super.dispose();
  }
}
