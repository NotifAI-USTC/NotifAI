part of '../organizer.dart';

class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({
    super.key,
    required this.services,
    this.relatedId,
    this.api,
  });
  final AppServices services;
  final DiscoveryApi? api;
  final String? relatedId;
  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> {
  final _query = TextEditingController();
  late final _api = widget.api ?? DiscoveryApi(widget.services.repository);
  DiscoveryMode _mode = DiscoveryMode.search;
  DiscoveryResult? _result;
  String? _error;
  bool _busy = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    if (widget.relatedId != null) _search();
  }

  @override
  void dispose() {
    _query.dispose();
    if (widget.api == null) _api.close();
    super.dispose();
  }

  Future<void> _search() async {
    final seq = ++_request;
    final id = widget.relatedId;
    if (id == null) FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final result = id == null
          ? await _api.search(_mode, _query.text)
          : await _api.related(id);
      if (mounted && seq == _request) setState(() => _result = result);
    } catch (error) {
      if (mounted && seq == _request) {
        setState(
          () => _error = error is ApiException
              ? error.message
              : '暂时无法读取发现结果，请检查网络或稍后重试。',
        );
      }
    } finally {
      if (mounted && seq == _request) setState(() => _busy = false);
    }
  }

  Widget _official(String url) => TextButton(
    onPressed: () => perform(
      context,
      () => widget.services.actions.openUrl(url, trusted: true),
    ),
    child: const Text('查看官网'),
  );

  Widget _hit(DiscoveryHit hit) => Card.outlined(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${hit.source} · ${publishDateLabel(hit.date)}',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 8),
          Text(hit.title, style: Theme.of(context).textTheme.titleMedium),
          if (hit.deadline != null) Text('截止线索：${hit.deadline}'),
          if (hit.audience.isNotEmpty) Text('对象：${hit.audience}'),
          if (hit.places.isNotEmpty) Text('提及地点：${hit.places.join('、')}'),
          if (hit.reasons.isNotEmpty)
            Text(
              hit.reasons.join(' · '),
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
          if (hit.snippet.isNotEmpty)
            SelectableText(
              '${matchFieldNames[hit.field] ?? '原文'}摘录：${hit.snippet}',
            ),
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => _openNotice(context, widget.services, hit.id),
                child: const Text('通知详情'),
              ),
              if (widget.relatedId == null)
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DiscoveryScreen(
                        services: widget.services,
                        relatedId: hit.id,
                        api: _api,
                      ),
                    ),
                  ),
                  child: const Text('查看关联'),
                ),
              if (hit.url case final url?) _official(url),
            ],
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final related = widget.relatedId != null;
    return Scaffold(
      appBar: adaptivePageBar(context, title: Text(related ? '关联通知' : '校园发现')),
      body: _PageBody(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!related) ...[
              const Text('检索公开通知。检索词会发送至发现服务，请勿输入个人隐私。'),
              Wrap(
                spacing: 8,
                children: [
                  for (final mode in DiscoveryMode.values)
                    ChoiceChip(
                      label: Text(mode.label),
                      selected: _mode == mode,
                      onSelected: (_) => setState(() {
                        _request++;
                        _mode = mode;
                        _busy = false;
                        _error = null;
                        _result = null;
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _query,
                maxLength: _mode == DiscoveryMode.search ? 160 : 80,
                decoration: InputDecoration(
                  labelText: _mode == DiscoveryMode.search
                      ? '检索词'
                      : '关键词（留空查看目录）',
                  suffixIcon: IconButton(
                    tooltip: '提交检索',
                    onPressed: _busy ? null : _search,
                    icon: const Icon(Icons.search),
                  ),
                ),
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search,
                onChanged: (_) => setState(() {
                  _request++;
                  _busy = false;
                  _result = null;
                  _error = null;
                }),
              ),
            ],
            Text(
              related
                  ? '关联和往年规律仅作线索，不代表同一政策或本年安排。'
                  : '结果不保证符合资格或仍可报名。地点为文中提及，不一定是举办地。',
            ),
            if (_busy) const LinearProgressIndicator(semanticsLabel: '正在检索'),
            if (_error != null) ErrorNotice(message: _error!, onRetry: _search),
            if (_result case final result?) ...[
              if (result.truncated) const Text('已达到结果或候选上限，未覆盖全部记录。'),
              for (final note in result.notes) Text(note),
              if (result.groups.isEmpty)
                const EmptyNotice(icon: Icons.search_off, title: '没有匹配结果'),
              for (final group in result.groups) ...[
                const SizedBox(height: 20),
                Semantics(
                  header: true,
                  child: Text(
                    group.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (group.url case final url?) _official(url),
                if (group.hits.isEmpty) const Text('暂无记录'),
                for (final hit in group.hits) _hit(hit),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
