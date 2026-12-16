import 'package:flutter_test/flutter_test.dart';
import 'package:notifai_mobile/state/cloud_merge.dart';
import 'package:notifai_mobile/state/user_settings.dart';

NoticeFolder renamed(NoticeFolder folder, String name) => NoticeFolder(
  id: folder.id,
  name: name,
  icon: folder.icon,
  createdAt: folder.createdAt,
);

void main() {
  final base = UserPreferences.defaults();

  test('双方不冲突的新增与删除都保留，逐字段列出差异', () {
    final start = base.copyWith(blacklistKeywords: ['共有词', '本机删除', '云端删除']);
    final local = start.copyWith(
      blacklistKeywords: ['共有词', '云端删除', '本机新增'],
      pinnedIds: ['local-pin'],
    );
    final remote = start.copyWith(
      blacklistKeywords: ['共有词', '本机删除', '云端新增'],
      pinnedIds: ['remote-pin'],
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);

    expect(plan.conflicts, isEmpty);
    expect(plan.overflow, isFalse);
    expect(plan.settings, isNotNull);
    expect(plan.settings!.blacklistKeywords, ['共有词', '云端新增', '本机新增']);
    expect(plan.settings!.pinnedIds, ['remote-pin', 'local-pin']);
    expect(plan.diffs.map((row) => row.field), containsAll(['屏蔽词', '置顶']));
    final keywords = plan.diffs.firstWhere((row) => row.field == '屏蔽词');
    expect(keywords.local, ['新增 本机新增', '删除 本机删除']);
    expect(keywords.remote, ['新增 云端新增', '删除 云端删除']);
  });

  test('未修改的一侧不产生差异', () {
    final local = base.copyWith(pinnedIds: ['local-pin']);
    final plan = planCloudMerge(base: base, local: local, remote: base);

    expect(plan.conflicts, isEmpty);
    expect(plan.diffs.single.field, '置顶');
    expect(plan.diffs.single.local, ['新增 local-pin']);
    expect(plan.diffs.single.remote, isEmpty);
    expect(plan.settings!.pinnedIds, ['local-pin']);
  });

  test('冲突项必须先选择一侧，按所选一侧合并', () {
    final local = base.copyWith(
      subscriptionMode: 'custom',
      subscribedDepts: ['本机来源'],
    );
    final remote = base.copyWith(
      subscriptionMode: 'custom',
      subscribedDepts: ['云端来源'],
    );

    final unresolved = planCloudMerge(base: base, local: local, remote: remote);
    expect(unresolved.conflicts, ['来源订阅']);
    expect(unresolved.settings, isNull);

    final keepLocal = planCloudMerge(
      base: base,
      local: local,
      remote: remote,
      side: MergeSide.local,
    );
    expect(keepLocal.settings!.subscriptionMode, 'custom');
    expect(keepLocal.settings!.subscribedDepts, ['本机来源']);

    final keepRemote = planCloudMerge(
      base: base,
      local: local,
      remote: remote,
      side: MergeSide.remote,
    );
    expect(keepRemote.settings!.subscribedDepts, ['云端来源']);
  });

  test('同一收藏夹被双方改成不同名称时按所选一侧保留', () {
    final start = base.copyWith(
      folders: [
        ...base.folders,
        const NoticeFolder(
          id: 'shared',
          name: '共享收藏夹',
          icon: r'$folder',
          createdAt: 7,
        ),
      ],
    );
    final local = start.copyWith(
      folders: [
        for (final folder in start.folders)
          folder.id == 'shared' ? renamed(folder, '本机名称') : folder,
      ],
    );
    final remote = start.copyWith(
      folders: [
        for (final folder in start.folders)
          folder.id == 'shared' ? renamed(folder, '云端名称') : folder,
      ],
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);
    expect(plan.conflicts, ['收藏夹 共享收藏夹']);
    expect(plan.settings, isNull);

    final keepLocal = planCloudMerge(
      base: start,
      local: local,
      remote: remote,
      side: MergeSide.local,
    );
    expect(
      keepLocal.settings!.folders.firstWhere((f) => f.id == 'shared').name,
      '本机名称',
    );
    final keepRemote = planCloudMerge(
      base: start,
      local: local,
      remote: remote,
      side: MergeSide.remote,
    );
    expect(
      keepRemote.settings!.folders.firstWhere((f) => f.id == 'shared').name,
      '云端名称',
    );
  });

  test('收藏夹重命名、新建与收藏移动在两侧不冲突时都保留', () {
    final start = base.copyWith(
      starredIds: ['n1', 'n2'],
      starredFolderMap: const {'n1': 'default', 'n2': 'default'},
    );
    final local = start.copyWith(
      folders: [
        for (final folder in start.folders)
          folder.id == 'course' ? renamed(folder, '我的课程') : folder,
      ],
      starredFolderMap: const {'n1': 'course', 'n2': 'default'},
    );
    final remote = start.copyWith(
      folders: [
        ...start.folders,
        const NoticeFolder(
          id: 'extra',
          name: '新收藏夹',
          icon: r'$folder',
          createdAt: 9,
        ),
      ],
      starredFolderMap: const {'n1': 'default', 'n2': 'campus'},
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);

    expect(plan.conflicts, isEmpty);
    expect(plan.overflow, isFalse);
    expect(plan.settings!.starredFolderMap, {'n1': 'course', 'n2': 'campus'});
    expect(plan.settings!.starredIds, ['n1', 'n2']);
    expect(
      plan.settings!.folders.firstWhere((f) => f.id == 'course').name,
      '我的课程',
    );
    expect(
      plan.settings!.folders.firstWhere((f) => f.id == 'extra').name,
      '新收藏夹',
    );
    final folders = plan.diffs.firstWhere((row) => row.field == '收藏夹');
    expect(folders.local, ['修改 课程相关 → 我的课程（course）']);
    expect(folders.remote, ['新增 新收藏夹']);
    final starred = plan.diffs.firstWhere((row) => row.field == '收藏');
    expect(starred.local, ['移动 n1：默认收藏 → 我的课程']);
    expect(starred.remote, ['移动 n2：默认收藏 → 校园生活']);
  });

  test('一侧删除收藏夹而另一侧把收藏移入时，两者一起按所选一侧解决', () {
    final start = base.copyWith(
      folders: [
        ...base.folders,
        const NoticeFolder(
          id: 'doomed',
          name: '待删收藏夹',
          icon: r'$folder',
          createdAt: 8,
        ),
      ],
      starredIds: ['n1'],
      starredFolderMap: const {'n1': 'default'},
    );
    final local = start.copyWith(starredFolderMap: const {'n1': 'doomed'});
    final remote = start.copyWith(
      folders: [
        for (final folder in start.folders)
          if (folder.id != 'doomed') folder,
      ],
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);
    expect(plan.conflicts, ['收藏夹 待删收藏夹', '收藏 n1']);
    expect(plan.settings, isNull);

    final keepLocal = planCloudMerge(
      base: start,
      local: local,
      remote: remote,
      side: MergeSide.local,
    );
    expect(keepLocal.settings!.starredFolderMap, {'n1': 'doomed'});
    expect(
      keepLocal.settings!.folders.map((folder) => folder.id),
      contains('doomed'),
    );

    final keepRemote = planCloudMerge(
      base: start,
      local: local,
      remote: remote,
      side: MergeSide.remote,
    );
    expect(keepRemote.settings!.starredFolderMap, {'n1': 'default'});
    expect(
      keepRemote.settings!.folders.map((folder) => folder.id),
      isNot(contains('doomed')),
    );
  });

  test('标签按通知逐条合并，差异带上通知 ID', () {
    final start = base.copyWith(
      customTags: const {
        'n1': ['共有', '本机删除', '云端删除'],
      },
    );
    final local = start.copyWith(
      customTags: const {
        'n1': ['共有', '云端删除', '本机新增'],
      },
    );
    final remote = start.copyWith(
      customTags: const {
        'n1': ['共有', '本机删除', '云端新增'],
        'n2': ['仅云端'],
      },
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);

    expect(plan.conflicts, isEmpty);
    expect(plan.settings!.customTags['n1'], ['共有', '云端新增', '本机新增']);
    expect(plan.settings!.customTags['n2'], ['仅云端']);
    final tags = plan.diffs.firstWhere((row) => row.field == '标签');
    expect(tags.local, ['新增 本机新增（n1）', '删除 本机删除（n1）']);
    expect(tags.remote, ['新增 云端新增（n1）', '删除 云端删除（n1）', '新增 仅云端（n2）']);
  });

  test('合并结果超出容量时提示，不截断数据', () {
    List<String> tags(String prefix, int count) => [
      for (var index = 0; index < count; index++) '$prefix$index',
    ];
    final start = base.copyWith(customTags: {'n1': tags('shared', 25)});
    final local = start.copyWith(
      customTags: {
        'n1': [...tags('shared', 25), ...tags('local', 25)],
      },
    );
    final remote = start.copyWith(
      customTags: {
        'n1': [...tags('shared', 25), ...tags('remote', 25)],
      },
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);

    expect(plan.overflow, isTrue);
    expect(plan.settings, isNull);
    expect(plan.diffs, isNotEmpty);
  });

  test('收藏夹数量超出上限时同样提示', () {
    final start = base.copyWith(
      folders: [
        ...base.folders,
        for (var index = 0; index < 94; index++)
          NoticeFolder(
            id: 'folder$index',
            name: '收藏夹 $index',
            icon: r'$folder',
            createdAt: 100 + index,
          ),
      ],
    );
    final local = start.copyWith(
      folders: [
        ...start.folders,
        const NoticeFolder(
          id: 'local-folder',
          name: '本机收藏夹',
          icon: r'$folder',
          createdAt: 900,
        ),
      ],
    );
    final remote = start.copyWith(
      folders: [
        ...start.folders,
        const NoticeFolder(
          id: 'remote-folder',
          name: '云端收藏夹',
          icon: r'$folder',
          createdAt: 901,
        ),
      ],
    );

    final plan = planCloudMerge(base: start, local: local, remote: remote);

    expect(plan.conflicts, isEmpty);
    expect(plan.overflow, isTrue);
    expect(plan.settings, isNull);
  });
}
