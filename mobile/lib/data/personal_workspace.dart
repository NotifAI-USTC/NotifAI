import 'dart:convert';

import '../state/user_settings.dart';
import 'local_store.dart';
import 'models.dart';
import 'notice_analysis.dart';
import 'notice_repository.dart';

class PersonalTask {
  PersonalTask({
    required this.noticeId,
    required this.title,
    this.due,
    this.occurrenceId,
    this.done = false,
  });
  final String noticeId, title;
  final String? occurrenceId;
  final CampusDue? due;
  final bool done;

  String get key =>
      jsonEncode([noticeId, title, due?.date, due?.time, ?occurrenceId]);
  String status(DateTime now) => done ? '已完成' : due?.stateAt(now) ?? '未设日期';
  PersonalTask toggle() => PersonalTask(
    noticeId: noticeId,
    occurrenceId: occurrenceId,
    title: title,
    due: due,
    done: !done,
  );
  Map<String, Object?> toJson() => {
    'noticeId': noticeId,
    'occurrenceId': ?occurrenceId,
    'title': title,
    'done': done,
    if (due != null) 'date': due!.date,
    if (due?.time != null) 'time': due!.time,
  };
  factory PersonalTask.fromJson(Object? value) {
    final r = validatedRecord(value);
    return PersonalTask(
      noticeId: validatedNoticeId(r['noticeId']),
      occurrenceId: r['occurrenceId'] == null
          ? null
          : validatedOccurrenceId(r['occurrenceId']),
      title: r['title'] as String,
      done: r['done'] as bool,
      due: r['date'] == null
          ? null
          : CampusDue(r['date'] as String, r['time'] as String?),
    );
  }
}

bool matchesSaved(Notice notice, String keyword, Iterable<String> tags) {
  final query = keyword.trim().toLowerCase();
  if (query.isEmpty) return true;
  return [
    notice.title,
    notice.source,
    notice.aiSummary,
    notice.targetAudience,
    notice.coreAction,
    ...notice.deadlineOccurrences.map((stage) => stage.description),
    ...tags,
    ...notice.categories.map((c) => categoryNames[c] ?? c),
    ...notice.attachments.map((a) => a.name),
    notice.cleanContent,
  ].any((text) => text.toLowerCase().contains(query));
}

/// Each instance is bound to one profile generation, including across awaits.
/// Never put personal tasks or the pack index in synced preferences or the LRU.
class PersonalWorkspace {
  PersonalWorkspace(this._store, this._settings)
    : _version = _settings.profileVersion,
      _scope = _settings.accountMode
          ? 'account:${Uri.encodeComponent(_settings.accountId ?? '')}'
          : 'guest';
  final LocalStore _store;
  final UserSettings _settings;
  final int _version;
  final String _scope;
  String get _tasks => 'tasks.v1:$_scope';
  String get _pack => 'offline.v1:$_scope';
  bool get active =>
      _settings.profileReady && _settings.profileVersion == _version;
  void _check() {
    if (!active) throw StateError('账号已切换或尚未就绪，请重新打开');
  }

  static final _tails = Expando<Future<void>>();
  Future<T> _serial<T>(Future<T> Function() operation) {
    final next = (_tails[_store] ?? Future<void>.value()).then((_) async {
      _check();
      final result = await operation();
      _check();
      return result;
    });
    _tails[_store] = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<List<PersonalTask>> _readTasks() async {
    final rows = await _store.read(_tasks) as List? ?? const [];
    return rows.map(PersonalTask.fromJson).toList();
  }

  Future<List<PersonalTask>> tasks() => _serial(_readTasks);
  Future<void> changeTask(
    PersonalTask task, {
    bool remove = false,
    bool create = false,
  }) => _serial(() async {
    final all = await _readTasks();
    final index = all.indexWhere((item) => item.key == task.key);
    if (create) {
      if (index >= 0) throw StateError('此待办已存在');
      if (all.length >= 1000) throw StateError('最多保存 1000 条待办，请先清理已完成事项');
      all.add(task);
    } else if (index < 0) {
      throw StateError('待办已删除，请刷新');
    } else if (remove) {
      all.removeAt(index);
    } else {
      all[index] = task;
    }
    _check();
    await _store.write(_tasks, all.map((t) => t.toJson()).toList());
  });

  // Separate rows keep adding a notice independent of the size of existing bodies.
  Future<List<String>> _ids() async =>
      ((await _store.read(_pack)) as List? ?? const [])
          .map(validatedNoticeId)
          .toList();
  Future<List<Notice>> offline() => _serial(() async {
    final rows = <Notice>[];
    for (final id in await _ids()) {
      _check();
      final notice = Notice.fromJson(await _store.read('$_pack/$id'));
      if (notice.id != id) throw const FormatException('离线通知不匹配');
      rows.add(notice);
    }
    return rows;
  });

  Future<void> removeOffline(Set<String> ids) => _serial(() async {
    final keys = await _ids();
    keys.removeWhere(ids.contains);
    _check();
    await _store.writeAll({
      _pack: keys,
      for (final id in ids) '$_pack/${validatedNoticeId(id)}': null,
    });
  });

  Future<void> saveOffline(Iterable<Notice> notices) => _serial(() async {
    final keys = (await _ids()).toSet();
    final changes = <String, Object?>{};
    for (final notice in notices) {
      final id = validatedNoticeId(notice.id);
      if (notice.cleanContent.trim().isEmpty) throw StateError('正文为空，无法保存离线副本');
      if (!keys.add(id)) {
        final old = Notice.fromJson(await _store.read('$_pack/$id'));
        if (compareNoticeFreshness(notice, old) < 0) continue;
      }
      changes['$_pack/$id'] = notice.toJson();
    }
    if (keys.length > 100) throw StateError('离线包最多保存 100 条通知，请先移除旧副本');
    _check();
    await _store.writeAll({...changes, _pack: keys.toList()});
  });

  /// Prefer actual cached bodies, never light summaries. Missing/invalid rows
  /// don't delete an existing snapshot or prevent saving successful results.
  Future<int> download(NoticeRepository repository, Set<String> ids) async {
    final found = <Notice>[];
    final missing = <String>[];
    for (final id in ids) {
      _check();
      final cached = await repository.cachedDetail(id);
      if (cached != null &&
          cached.value.id == id &&
          cached.value.cleanContent.trim().isNotEmpty) {
        found.add(cached.value);
      } else {
        missing.add(id);
      }
    }
    if (found.isNotEmpty) await saveOffline(found);
    for (var offset = 0; offset < missing.length; offset += 10) {
      _check();
      final chunk = missing.skip(offset).take(10).toList();
      final result = await repository.batch(chunk);
      final full = result
          .where((n) => n.cleanContent.trim().isNotEmpty)
          .toList();
      if (full.isNotEmpty) await saveOffline(full);
      found.addAll(full);
    }
    return found.length;
  }
}
