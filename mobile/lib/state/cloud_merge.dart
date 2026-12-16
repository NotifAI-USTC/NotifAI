import 'dart:convert';

import '../data/account_api.dart';
import '../data/models.dart';
import 'user_settings.dart';

/// Which side wins for the items both devices changed in different ways.
/// Non-conflicting edits from both sides are always kept.
enum MergeSide { local, remote }

/// One reviewable field: what this device changed and what the cloud changed,
/// both compared against the last acknowledged version.
class FieldDiff {
  const FieldDiff({
    required this.field,
    required this.local,
    required this.remote,
  });

  final String field;
  final List<String> local;
  final List<String> remote;
}

/// The three versions a conflict is decided from. [base] is the last cloud
/// version this device acknowledged, not the draft that failed to save.
class CloudConflict {
  const CloudConflict({
    required this.base,
    required this.local,
    required this.remote,
    required this.revision,
  });

  final UserPreferences base;
  final UserPreferences local;
  final UserPreferences remote;
  final int revision;
}

class CloudMergePlan {
  const CloudMergePlan({
    required this.diffs,
    required this.conflicts,
    required this.overflow,
    required this.settings,
  });

  final List<FieldDiff> diffs;

  /// Labels of the items both sides changed differently. A [side] must be
  /// chosen for them before [settings] becomes available.
  final List<String> conflicts;

  /// The merged version exceeds a capacity limit or references a folder that
  /// no longer exists. Nothing is truncated or repaired silently.
  final bool overflow;

  /// Null while conflicts are unresolved or the result cannot be stored.
  final UserPreferences? settings;
}

/// Canonical JSON of the cloud projection, used to compare versions and to
/// bound what may be persisted as a draft.
String cloudSettingsKey(UserPreferences value) {
  final settings = projectCloudSettings(value);
  // JSON object order is immaterial, including numeric-looking notice IDs.
  for (final key in const ['starredFolderMap', 'customTags']) {
    final map = settings[key] as Map<String, Object?>;
    if (map.length > 1) {
      settings[key] = {for (final id in map.keys.toList()..sort()) id: map[id]};
    }
  }
  return jsonEncode(settings);
}

bool boundedCloudSettings(String settings) =>
    settings.length <= maxPreferenceBytes &&
    (settings.length <= maxPreferenceBytes ~/ 3 ||
        utf8.encode(settings).length <= maxPreferenceBytes);

List<String> _delta(
  List<String> before,
  List<String> after, [
  String Function(String value)? label,
]) {
  final previous = before.toSet();
  final next = after.toSet();
  final name = label ?? (String value) => value;
  return [
    for (final value in after)
      if (!previous.contains(value)) '新增 ${name(value)}',
    for (final value in before)
      if (!next.contains(value)) '删除 ${name(value)}',
  ];
}

/// Keeps remote items this device did not remove, then adds local items the
/// cloud did not already have. Removals win, additions from both sides stay.
List<String> _mergeStringSet(
  List<String> baseline,
  List<String> local,
  List<String> remote,
) {
  final baselineSet = baseline.toSet();
  final localSet = local.toSet();
  final locallyRemoved = {
    for (final item in baseline)
      if (!localSet.contains(item)) item,
  };
  final merged = <String>[
    for (final item in remote)
      if (!locallyRemoved.contains(item)) item,
  ];
  final mergedSet = merged.toSet();
  for (final item in local) {
    if (!baselineSet.contains(item) && mergedSet.add(item)) merged.add(item);
  }
  return merged;
}

bool _sameFolder(NoticeFolder? first, NoticeFolder? second) {
  if (first == null || second == null) return first == null && second == null;
  return first.id == second.id &&
      first.name == second.name &&
      first.icon == second.icon &&
      first.createdAt == second.createdAt;
}

typedef _Subscription = ({String mode, List<String> items});

/// Three-way merge of the cloud settings against the last acknowledged
/// version. No normalization that could silently drop overflow or orphaned
/// moves is allowed: the result is validated as a whole and rejected instead.
CloudMergePlan planCloudMerge({
  required UserPreferences base,
  required UserPreferences local,
  required UserPreferences remote,
  MergeSide? side,
}) {
  final diffs = <FieldDiff>[];
  final conflicts = <String>[];

  void diff(String field, List<String> left, List<String> right) {
    if (left.isEmpty && right.isEmpty) return;
    diffs.add(FieldDiff(field: field, local: left, remote: right));
  }

  T choose<T>(String label, T left, T right) {
    conflicts.add(label);
    return side == MergeSide.remote ? right : left;
  }

  List<String> mergeSet(
    String label,
    List<String> before,
    List<String> left,
    List<String> right,
  ) {
    diff(label, _delta(before, left), _delta(before, right));
    return _mergeStringSet(before, left, right);
  }

  _Subscription subscription({
    required String label,
    required String baseMode,
    required List<String> before,
    required String localMode,
    required List<String> left,
    required String remoteMode,
    required List<String> right,
    required String Function(String value) display,
  }) {
    List<String> changes(String mode, List<String> values) {
      final result = _delta(before, values, display);
      if (mode != baseMode) result.insert(0, mode == 'all' ? '全部' : '自定义');
      return result;
    }

    final a = changes(localMode, left);
    final b = changes(remoteMode, right);
    diff(label, a, b);
    final l = (mode: localMode, items: left);
    final r = (mode: remoteMode, items: right);
    if (a.isEmpty) return r;
    if (b.isEmpty) return l;
    if (l.mode == r.mode && _delta(left, right).isEmpty) return l;
    // "all" also covers future sources; it is not a finite set to subtract
    // from, so a mode disagreement cannot be resolved item by item.
    final items = _mergeStringSet(before, left, right);
    if (l.mode != r.mode || baseMode == 'all' || items.isEmpty) {
      return choose(label, l, r);
    }
    return (mode: l.mode, items: items);
  }

  final sources = subscription(
    label: '来源订阅',
    baseMode: base.subscriptionMode,
    before: base.subscribedDepts,
    localMode: local.subscriptionMode,
    left: local.subscribedDepts,
    remoteMode: remote.subscriptionMode,
    right: remote.subscribedDepts,
    display: (value) => value,
  );
  final categories = subscription(
    label: '分类订阅',
    baseMode: base.categoryMode,
    before: base.subscribedCategories,
    localMode: local.categoryMode,
    left: local.subscribedCategories,
    remoteMode: remote.categoryMode,
    right: remote.subscribedCategories,
    display: (value) => categoryNames[value] ?? value,
  );
  final blacklistKeywords = mergeSet(
    '屏蔽词',
    base.blacklistKeywords,
    local.blacklistKeywords,
    remote.blacklistKeywords,
  );
  final pinnedIds = mergeSet(
    '置顶',
    base.pinnedIds,
    local.pinnedIds,
    remote.pinnedIds,
  );

  final customTags = <String, dynamic>{};
  final tagChanges = <List<String>>[[], []];
  List<String> tags(UserPreferences settings, String id) =>
      settings.customTags[id] ?? const [];
  final tagIds = <String>{
    ...base.customTags.keys,
    ...local.customTags.keys,
    ...remote.customTags.keys,
  };
  for (final id in tagIds) {
    final before = tags(base, id);
    final left = tags(local, id);
    final right = tags(remote, id);
    String label(String tag) => '$tag（$id）';
    tagChanges[0].addAll(_delta(before, left, label));
    tagChanges[1].addAll(_delta(before, right, label));
    final merged = _mergeStringSet(before, left, right);
    if (merged.isNotEmpty) customTags[id] = merged;
  }
  diff('标签', tagChanges[0], tagChanges[1]);

  Map<String, NoticeFolder> index(UserPreferences settings) => {
    for (final folder in settings.folders) folder.id: folder,
  };

  final original = index(base);
  final a = index(local);
  final b = index(remote);
  final folderChanges = <List<String>>[[], []];
  final folders = <NoticeFolder>[];
  final disputed = <String>{};
  String? location(UserPreferences settings, String id) =>
      settings.starredFolderMap[id];
  // A deletion can conflict with an incoming move even if the other device
  // did not edit the folder itself. Resolve the deletion and its moves
  // together.
  Set<String> destinations(UserPreferences settings) {
    final result = <String>{};
    for (final id in settings.starredIds) {
      if (location(base, id) == location(settings, id)) continue;
      final folder = location(settings, id);
      if (folder != null) result.add(folder);
    }
    return result;
  }

  final incomingLeft = destinations(local);
  final incomingRight = destinations(remote);
  final folderIds = <String>{...original.keys, ...a.keys, ...b.keys};
  for (final id in folderIds) {
    final before = original[id];
    final left = a[id];
    final right = b[id];
    List<String> changes(NoticeFolder? after) {
      if (_sameFolder(after, before)) return [];
      if (before == null) return ['新增 ${after!.name}'];
      if (after == null) return ['删除 ${before.name}'];
      return ['修改 ${before.name} → ${after.name}（$id）'];
    }

    final l = changes(left);
    final r = changes(right);
    folderChanges[0].addAll(l);
    folderChanges[1].addAll(r);
    final crossMove =
        (left == null && incomingRight.contains(id)) ||
        (right == null && incomingLeft.contains(id));
    NoticeFolder? merged = l.isNotEmpty ? left : right;
    if (crossMove ||
        (l.isNotEmpty && r.isNotEmpty && !_sameFolder(left, right))) {
      merged = choose('收藏夹 ${before?.name ?? id}', left, right);
      if (left == null || right == null) disputed.add(id);
    }
    if (merged != null) folders.add(merged);
  }
  diff('收藏夹', folderChanges[0], folderChanges[1]);

  final starredIds = <String>[];
  final starredFolderMap = <String, dynamic>{};
  final moves = <List<String>>[[], []];
  final starIds = <String>{
    ...base.starredIds,
    ...local.starredIds,
    ...remote.starredIds,
  };
  for (final id in starIds) {
    final before = location(base, id);
    final left = location(local, id);
    final right = location(remote, id);
    List<String> change(String? next, Map<String, NoticeFolder> names) {
      if (next == before) return [];
      if (next == null) return ['删除 $id'];
      final to = names[next]?.name ?? next;
      if (before == null) return ['新增 $id → $to'];
      return ['移动 $id：${original[before]?.name ?? before} → $to'];
    }

    moves[0].addAll(change(left, a));
    moves[1].addAll(change(right, b));
    String? merged = left != before ? left : right;
    if (left != right &&
        ((left != before && right != before) ||
            disputed.contains(left ?? '') ||
            disputed.contains(right ?? ''))) {
      merged = choose('收藏 $id', left, right);
    }
    if (merged != null) {
      starredIds.add(id);
      starredFolderMap[id] = merged;
    }
  }
  diff('收藏', moves[0], moves[1]);

  UserPreferences? settings;
  var overflow = false;
  try {
    final merged = parseCloudSettings(<String, dynamic>{
      'subscriptionMode': sources.mode,
      'subscribedDepts': sources.items,
      'categoryMode': categories.mode,
      'subscribedCategories': categories.items,
      'blacklistKeywords': blacklistKeywords,
      'starredIds': starredIds,
      'starredFolderMap': starredFolderMap,
      'pinnedIds': pinnedIds,
      'customTags': customTags,
      'folders': [for (final folder in folders) folder.toJson()],
    });
    if (boundedCloudSettings(cloudSettingsKey(merged))) {
      settings = merged;
    } else {
      overflow = true;
    }
  } catch (_) {
    overflow = true;
  }
  return CloudMergePlan(
    diffs: diffs,
    conflicts: conflicts,
    overflow: overflow,
    settings: conflicts.isNotEmpty && side == null ? null : settings,
  );
}
