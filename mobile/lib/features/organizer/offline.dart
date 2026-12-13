part of '../organizer.dart';

Future<void> _exportSelected(
  BuildContext context,
  PersonalWorkspace workspace,
  List<Notice> rows,
) async {
  final ok = await _confirm(
    context,
    '导出 ${rows.length} 条通知？',
    'JSON 文件包含当前可见的通知数据、已缓存的正文与附件链接，不含个人标签、待办或账号信息。请妥善保管文件。',
  );
  if (!ok || !context.mounted || !workspace.active) return;
  await perform(context, () => exportCollection(rows));
}

class _OfflineScreen extends StatefulWidget {
  const _OfflineScreen(this.services);
  final AppServices services;
  @override
  State<_OfflineScreen> createState() => _OfflineScreenState();
}

class _OfflineScreenState extends State<_OfflineScreen> {
  late final _workspace = PersonalWorkspace(
    widget.services.store,
    widget.services.settings,
  );
  late Future<List<Notice>> _rows = _workspace.offline();
  final _selected = <String>{};
  String _query = '';

  Future<void> _remove() async {
    final ids = {..._selected};
    if (!await _confirm(context, '移除 ${ids.length} 个离线副本？', '不影响收藏或公开通知缓存。') ||
        !mounted) {
      return;
    }
    await perform(context, () async {
      await _workspace.removeOffline(ids);
      if (mounted) {
        setState(() {
          _selected.clear();
          _rows = _workspace.offline();
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: adaptivePageBar(context, title: const Text('离线收藏包')),
    body: _PageBody(
      child: ListenableBuilder(
        listenable: widget.services.settings,
        builder: (context, _) {
          if (!_workspace.active) return const Text('账号已切换，请重新打开离线包');
          return FutureBuilder(
            future: _rows,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return ErrorNotice(
                  message: '离线包读取失败',
                  onRetry: () => setState(() => _rows = _workspace.offline()),
                );
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final tags = widget.services.settings.value.customTags;
              final rows = snapshot.requireData
                  .where((n) => matchesSaved(n, _query, tags[n.id] ?? const []))
                  .toList();
              return ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: rows.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '本机保存的正文副本，最多 100 条。图片与附件不下载，不自动更新。取消收藏不会删除副本。',
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          decoration: const InputDecoration(
                            labelText: '搜索离线包',
                            prefixIcon: Icon(Icons.search),
                          ),
                          onChanged: (text) => setState(() {
                            _query = text;
                            _selected.clear();
                          }),
                        ),
                        if (rows.isEmpty)
                          const EmptyNotice(
                            icon: Icons.offline_pin_outlined,
                            title: '没有离线记录',
                            message: '在收藏中批量保存，或在通知详情中存入离线包。',
                          )
                        else
                          Wrap(
                            spacing: 8,
                            children: [
                              TextButton(
                                onPressed: () => setState(() {
                                  if (_selected.length == rows.length) {
                                    _selected.clear();
                                  } else {
                                    _selected.addAll(rows.map((n) => n.id));
                                  }
                                }),
                                child: Text(
                                  _selected.length == rows.length
                                      ? '取消全选'
                                      : '全选',
                                ),
                              ),
                              TextButton(
                                onPressed: _selected.isEmpty
                                    ? null
                                    : () => _exportSelected(
                                        context,
                                        _workspace,
                                        rows
                                            .where(
                                              (n) => _selected.contains(n.id),
                                            )
                                            .toList(),
                                      ),
                                child: const Text('导出所选'),
                              ),
                              TextButton(
                                onPressed: _selected.isEmpty ? null : _remove,
                                child: const Text('移除副本'),
                              ),
                            ],
                          ),
                      ],
                    );
                  }
                  final notice = rows[index - 1];
                  return Card.outlined(
                    child: ExpansionTile(
                      leading: Checkbox(
                        value: _selected.contains(notice.id),
                        semanticLabel: '选择 ${notice.title}',
                        onChanged: (value) => setState(() {
                          if (value == true) {
                            _selected.add(notice.id);
                          } else {
                            _selected.remove(notice.id);
                          }
                        }),
                      ),
                      title: Text(notice.title),
                      subtitle: Text(
                        '${notice.source} · ${publishDateLabel(notice.publishDate)}',
                      ),
                      children: [_OfflineBody(notice)],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    ),
  );
}

/// Plain text prevents network requests even from embedded, trusted images.
class _OfflineBody extends StatelessWidget {
  const _OfflineBody(this.notice);
  final Notice notice;
  @override
  Widget build(BuildContext context) {
    final content = sanitizeNoticeContent(
      notice.cleanContent,
      notice.originUrl,
    );
    final text = html
        .parseFragment(
          content.html.replaceAll(
            RegExp(r'</(?:p|div|li|tr|h[1-6])>|<br\s*/?>'),
            '\n',
          ),
        )
        .text;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (notice.deadlineOccurrences.isNotEmpty)
            for (final item in notice.deadlineOccurrences)
              Text('截止事项：${item.description}')
          else if (notice.deadline != null)
            Text('截止日期：${notice.deadline}'),
          if (content.limited) const Text('部分复杂内容已省略'),
          SelectableText(
            text?.trim().isNotEmpty == true ? text!.trim() : '此通知没有可离线阅读的文字。',
          ),
          for (final file in notice.attachments)
            SelectableText('附件：${file.name}\n${file.url}'),
          if (notice.originUrl.isNotEmpty) SelectableText(notice.originUrl),
        ],
      ),
    );
  }
}
