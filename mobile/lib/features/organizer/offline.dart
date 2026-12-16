part of '../organizer.dart';

Future<void> _exportSelected(
  BuildContext context,
  PersonalWorkspace workspace,
  List<Notice> rows,
) async {
  final ok = await _confirm(
    context,
    '导出 ${rows.length} 条通知？',
    'JSON 文件包含所选通知、已缓存的正文和附件链接，不含个人标签、待办或账号信息。请妥善保管。',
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
  late Future<List<Notice>> _rows = _load();
  final _selected = <String>{};
  String _query = '';
  Map<String, OfflineState> _states = const {};
  String? _status;
  bool _busy = false;
  bool _stop = false;

  Future<List<Notice>> _load() async {
    final rows = await _workspace.offline();
    await _inspect(rows);
    return rows;
  }

  /// Compare each copy with the local summary; never touches the network.
  Future<void> _inspect(List<Notice> rows) async {
    final cards = <String, Notice>{};
    for (final row in rows) {
      try {
        final cached = await widget.services.repository.cachedNotice(row.id);
        if (cached != null && cached.value.id == row.id) {
          cards[row.id] = cached.value;
        }
      } catch (_) {
        // An unreadable summary leaves the copy without a comparison.
      }
    }
    try {
      final states = await _workspace.offlineStates(
        rows.map((row) => row.id),
        cards: cards,
      );
      if (!mounted || !_workspace.active) return;
      setState(() => _states = states);
    } catch (_) {
      // Keep the previous states rather than hiding the pack.
    }
  }

  Future<void> _update() async {
    if (_busy) return;
    final all = await _rows;
    final ids = _selected.isNotEmpty
        ? [
            for (final row in all)
              if (_selected.contains(row.id)) row.id,
          ]
        : [for (final row in all) row.id];
    if (ids.isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _stop = false;
      _status = '正在更新正文：0 / ${ids.length}';
    });
    var saved = 0;
    var failed = 0;
    try {
      await perform(context, () async {
        for (var start = 0; start < ids.length; start += offlineRunLimit) {
          if (_stop) break;
          final result = await _workspace.refreshOffline(
            widget.services.repository,
            ids.skip(start).take(offlineRunLimit).toList(),
            onProgress: (done, total) {
              if (mounted) {
                setState(
                  () => _status = '正在更新正文：${start + done} / ${ids.length}',
                );
              }
            },
            isStopped: () => _stop,
          );
          saved += result.saved;
          failed += result.failed;
          if (result.stopped) break;
        }
        if (!mounted || !_workspace.active) return;
        setState(
          () => _status = _stop
              ? '操作已停止，已完成的更改保留。'
              : '正文更新：成功 $saved 条，失败 $failed 条',
        );
      });
    } finally {
      if (mounted && _workspace.active) {
        setState(() {
          _busy = false;
          _stop = false;
          _rows = _load();
        });
      }
    }
  }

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
          _rows = _load();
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
                  onRetry: () => setState(() => _rows = _load()),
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
                        const Text('本机最多保存 100 条正文，不含图片和附件。副本需手动更新，取消收藏后仍保留。'),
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
                          EmptyNotice(
                            icon: Icons.offline_pin_outlined,
                            title: _query.trim().isEmpty
                                ? '暂无离线通知'
                                : '没有匹配的离线通知',
                            message: _query.trim().isEmpty
                                ? '在收藏或通知详情中保存正文。'
                                : '换个关键词试试。',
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
                              if (_busy)
                                TextButton(
                                  onPressed: () => setState(() => _stop = true),
                                  child: const Text('停止更新'),
                                )
                              else
                                TextButton(
                                  onPressed: _update,
                                  child: Text(
                                    _selected.isEmpty ? '联网更新全部' : '联网更新所选',
                                  ),
                                ),
                            ],
                          ),
                        if (_status != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(_status!),
                          ),
                      ],
                    );
                  }
                  final notice = rows[index - 1];
                  final state = _states[notice.id];
                  return Card.outlined(
                    child: ExpansionTile(
                      leading: Checkbox(
                        value: _selected.contains(notice.id),
                        semanticLabel: '选择 ${notice.title}',
                        onChanged: _busy
                            ? null
                            : (value) => setState(() {
                                if (value == true) {
                                  _selected.add(notice.id);
                                } else {
                                  _selected.remove(notice.id);
                                }
                              }),
                      ),
                      title: Text(notice.title),
                      subtitle: Text(
                        '${notice.source} · ${publishDateLabel(notice.publishDate)}'
                        ' · ${state?.label ?? '检查缓存中'}',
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
