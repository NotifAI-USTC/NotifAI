import 'dart:async';

import 'package:flutter/services.dart';

import '../data/models.dart';
import '../data/notice_repository.dart';

/// Native sides retain a bounded inbox until Dart consumes it. A signal is
/// only a wake-up; it never contains URLs, notification payloads or queries.
class DesktopBridge {
  DesktopBridge(this.repository, this.onEntry);
  static const _channel = MethodChannel('notifai/desktop');
  final NoticeRepository repository;
  final void Function(String) onEntry;
  bool _disposed = false;
  bool _updating = false;

  Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'available') throw MissingPluginException();
      await drain();
    });
    unawaited(refreshWidget());
    await drain();
  }

  Future<void> drain() async {
    try {
      final entries = await _channel.invokeListMethod<Object?>('drain');
      if (entries == null || _disposed) return;
      for (final entry in entries) {
        if (entry is String) onEntry(entry);
      }
    } on MissingPluginException {
      // Non-mobile embeddings do not install desktop integrations.
    } on PlatformException {
      if (!_disposed) onEntry('invalid');
    }
  }

  Future<void> refreshWidget() async {
    if (_updating || _disposed) return;
    _updating = true;
    try {
      if (await _channel.invokeMethod<bool>('hasWidget') != true || _disposed) {
        return;
      }
      // Always public, independent of profile. Do not pass IDs, titles, source
      // filters or counts to OS surfaces, even if the user has reminders.
      final deadlines = await repository.deadlines(days: 30, pageSize: 1);
      if (_disposed) return;
      final date = deadlines.items.firstOrNull?.deadline;
      await _channel.invokeMethod<void>('deadline', date ?? '');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } on ApiException {
      // Native snapshot expires on its own. An offline read is not an empty list.
      return;
    } on DataValidationException {
      return;
    } finally {
      _updating = false;
    }
  }

  void dispose() {
    _disposed = true;
    _channel.setMethodCallHandler(null);
  }
}
