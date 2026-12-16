import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app.dart';
import '../../data/account_api.dart';
import '../../data/feeds_api.dart';
import '../../data/models.dart';
import '../../data/schedule_api.dart';
import '../../state/account.dart';
import '../../state/saved_searches.dart';
import '../../ui/common.dart';
import '../../ui/harmony_design.dart';

class FeedsScreen extends StatelessWidget {
  const FeedsScreen({
    super.key,
    required this.services,
    this.sessionId,
    this.api,
    this.schedule,
  });
  final AppServices services;
  final String? sessionId;
  final FeedsApi? api;
  final ScheduleApi? schedule;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: adaptivePageBar(context, title: const Text('智能订阅')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: ListenableBuilder(
            listenable: Listenable.merge([services.settings, services.account]),
            builder: (context, _) {
              final owner = savedSearchOwner(
                services.settings,
                services.account,
              );
              return _FeedsBody(
                key: ValueKey((
                  services,
                  owner,
                  services.settings.profileVersion,
                  sessionId,
                )),
                screen: this,
                owner: owner,
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _FeedsBody extends StatefulWidget {
  const _FeedsBody({super.key, required this.screen, required this.owner});
  final FeedsScreen screen;
  final String? owner;
  @override
  State<_FeedsBody> createState() => _FeedsBodyState();
}

class _FeedsBodyState extends State<_FeedsBody> {
  AppServices get services => widget.screen.services;
  late final _api =
      widget.screen.api ??
      FeedsApi(services.repository, calendar: services.account?.calendarFeeds);
  final _links = GlobalKey<_LinkBuilderState>();
  final _private = GlobalKey<_PrivateCalendarState>();
  Map<String, String> _sources = const {};
  bool _loading = true;
  String? _sourceError;

  @override
  void initState() {
    super.initState();
    _loadSources();
  }

  Future<void> _loadSources() async {
    if (!_loading) setState(() => _loading = true);
    List<SourceItem>? rows;
    String? error;
    try {
      rows = await services.repository.sources();
    } catch (_) {
      error = '来源列表更新失败。';
      try {
        rows = (await services.repository.cachedSources())?.value;
      } catch (_) {
        error = '来源列表和本机缓存都无法读取。';
      }
    }
    if (!mounted) return;
    final sources = <String, String>{};
    for (final row in rows ?? const <SourceItem>[]) {
      final id = row.id;
      if (id != null && validFeedSource(id)) sources[id] = row.name;
    }
    setState(() {
      _sources = sources;
      _loading = false;
      _sourceError = sources.isEmpty
          ? '${error ?? '暂无可用来源。'}仍可订阅全部来源。'
          : error == null
          ? null
          : '$error正在使用本机缓存。';
    });
  }

  void _notice(String id) {
    _private.currentState?.forget();
    openNoticeDetail(context, services, id);
  }

  void _apply(SearchRule rule) {
    final links = _links.currentState!;
    links.apply(rule);
    Scrollable.ensureVisible(links.context);
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.owner;
    final account = services.account;
    final events = _Events(
      services: services,
      schedule: widget.screen.schedule,
      sessionId: widget.screen.sessionId,
      onNotice: _notice,
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.screen.sessionId != null) events,
          _section(context, '已保存的搜索', [
            if (owner == null) ...[
              const Text('账号状态未确认，暂不显示本机订阅。'),
              if (account != null &&
                  !account.busy &&
                  account.status == AccountStatus.unavailable)
                TextButton(
                  onPressed: account.restore,
                  child: const Text('重新确认账号'),
                ),
            ] else
              _Searches(
                services: services,
                api: _api,
                sources: _sources,
                onApply: _apply,
                onNotice: _notice,
              ),
          ]),
          if (_loading)
            const LinearProgressIndicator(semanticsLabel: '正在读取来源')
          else if (_sourceError case final error?)
            ErrorNotice(message: error, onRetry: _loadSources),
          _LinkBuilder(
            key: _links,
            services: services,
            api: _api,
            sources: _sources,
            privateKey: _private,
            owner: owner == 'guest' ? null : owner,
          ),
          if (widget.screen.sessionId == null) events,
        ],
      ),
    );
  }
}

Widget _section(BuildContext context, String title, List<Widget> children) =>
    Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
          ...children,
        ],
      ),
    );

Widget _select<T>(
  String label,
  T value,
  Map<T, String> choices,
  ValueChanged<T> change,
) => DropdownButtonFormField<T>(
  key: ValueKey((label, value)),
  initialValue: value,
  isExpanded: true,
  decoration: InputDecoration(labelText: label),
  items: [
    for (final entry in choices.entries)
      DropdownMenuItem(
        value: entry.key,
        child: Text(entry.value, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: (v) {
    if (v != null) change(v);
  },
);

Map<String, String> _sourceChoices(
  Map<String, String> sources,
  String selected,
) => {
  '': '全部来源',
  ...sources,
  if (selected.isNotEmpty && !sources.containsKey(selected)) selected: selected,
};
const _categories = {'': '全部分类', ...categoryNames};

Future<void> _copy(
  BuildContext context,
  AppServices services,
  Uri uri,
  String message,
) async {
  try {
    await services.actions.copy(uri.toString());
    if (context.mounted) showMessage(context, message);
  } catch (_) {
    if (context.mounted) showMessage(context, '复制失败，请重试。', error: true);
  }
}

class _Searches extends StatefulWidget {
  const _Searches({
    required this.services,
    required this.api,
    required this.sources,
    required this.onApply,
    required this.onNotice,
  });
  final AppServices services;
  final FeedsApi api;
  final Map<String, String> sources;
  final ValueChanged<SearchRule> onApply;
  final ValueChanged<String> onNotice;
  @override
  State<_Searches> createState() => _SearchesState();
}

class _SearchesState extends State<_Searches> {
  late final _saved = SavedSearches(
    widget.services.store,
    widget.services.settings,
    account: widget.services.account,
  );
  List<SavedSearch> _items = const [];
  bool _loading = true, _editing = false;
  String? _error;
  SavedSearch? _opened;
  Future<SearchMatches>? _results;

  @override
  void initState() {
    super.initState();
    _update();
  }

  Future<void> _update({SearchRule? save, String? remove}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await (save != null
          ? _saved.save(save)
          : remove != null
          ? _saved.remove(remove)
          : _saved.read());
      if (!mounted) return;
      _items = items;
      if (save != null) _editing = false;
      if (_opened != null && !items.any((item) => item.id == _opened!.id)) {
        _opened = null;
        _results = null;
      }
      if (save != null || remove != null) {
        showMessage(context, save != null ? '已保存到本机。' : '已移除本机订阅。');
      }
    } on SearchSaveFailure catch (failure) {
      if (mounted) {
        showMessage(
          context,
          failure == SearchSaveFailure.duplicate
              ? '已保存相同条件。'
              : '最多保存 40 条，请先移除旧订阅。',
        );
      }
    } catch (_) {
      _error = save == null && remove == null
          ? '无法读取本机订阅，请检查设备存储。'
          : '未能更新本机订阅，请重新读取后再试。';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _description(SearchRule s) => [
    if (s.sourceId.isNotEmpty) widget.sources[s.sourceId] ?? s.sourceId,
    if (s.category.isNotEmpty) categoryNames[s.category]!,
    if (s.contentType.isNotEmpty) contentTypeNames[s.contentType]!,
    if (s.audience.isNotEmpty) s.audience,
    if (s.openOnly) '未截止',
    for (final (label, from, to) in [
      ('发布', s.dateFrom, s.dateTo),
      ('截止', s.deadlineFrom, s.deadlineTo),
    ])
      if (from.isNotEmpty || to.isNotEmpty)
        '$label ${from.isEmpty ? '不限' : from} 至 ${to.isEmpty ? '不限' : to}',
    '最多 ${s.limit} 条',
  ].join(' · ');

  void _open(SavedSearch item) => setState(() {
    _opened = item;
    _results = widget.api.search(item.search);
  });

  Widget _matches(SavedSearch item) => FutureBuilder<SearchMatches>(
    future: _results,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator(semanticsLabel: '正在重新检索');
      }
      if (snapshot.hasError) {
        return ErrorNotice(
          message: '检索失败，请检查网络后重试。',
          onRetry: () => _open(item),
        );
      }
      final result = snapshot.requireData;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (result.items.isEmpty) const Text('暂无匹配的通知。'),
          if (result.truncated) const Text('仅显示部分结果，请缩小搜索范围。'),
          for (final hit in result.items)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(hit.title),
              subtitle: Text('${hit.source} · ${publishDateLabel(hit.date)}'),
              onTap: () => widget.onNotice(hit.id),
            ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      Text(
        '${widget.services.settings.accountMode ? '当前账号' : '游客'}的搜索只保存在本机。打开时重新检索，不在后台推送。',
      ),
      if (_loading)
        const LinearProgressIndicator(semanticsLabel: '正在读取本机订阅')
      else if (_error case final error?)
        ErrorNotice(message: error, onRetry: _update)
      else if (_items.isEmpty)
        const Text('暂无保存的搜索。'),
      if (_editing)
        _RuleEditor(
          sources: widget.sources,
          onSave: _loading || _error != null
              ? null
              : (rule) => _update(save: rule),
          onCancel: () => setState(() => _editing = false),
        )
      else
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _loading || _error != null
                ? null
                : () => setState(() => _editing = true),
            icon: const Icon(Icons.add),
            label: const Text('新增搜索'),
          ),
        ),
      for (final item in _items) ...[
        const Divider(),
        Text(
          item.search.keyword,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text(_description(item.search)),
        Wrap(
          spacing: 8,
          children: [
            TextButton(onPressed: () => _open(item), child: const Text('重新检索')),
            TextButton(
              onPressed: () => widget.onApply(item.search),
              child: const Text('带入订阅链接'),
            ),
            TextButton(
              onPressed: _loading ? null : () => _update(remove: item.id),
              child: const Text('移除'),
            ),
          ],
        ),
        if (_opened?.id == item.id) _matches(item),
      ],
    ],
  );
}

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({
    required this.sources,
    required this.onSave,
    required this.onCancel,
  });
  final Map<String, String> sources;
  final ValueChanged<SearchRule>? onSave;
  final VoidCallback onCancel;
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  final _form = GlobalKey<FormState>();
  String _keyword = '',
      _source = '',
      _category = '',
      _audience = '',
      _type = '';
  final _dates = ['', '', '', ''];
  bool _open = false;

  void _save() {
    if (!_form.currentState!.validate()) return;
    widget.onSave!(
      SearchRule(
        keyword: _keyword,
        sourceId: _source,
        category: _category,
        audience: _audience,
        contentType: _type,
        openOnly: _open,
        dateFrom: _dates[0],
        dateTo: _dates[1],
        deadlineFrom: _dates[2],
        deadlineTo: _dates[3],
      ),
    );
  }

  String? _validateDate(String? value, int i) {
    if (value == null || value.isEmpty) return null;
    try {
      parseDateOnly(value);
    } on DataValidationException {
      return '请输入有效日期，如 2026-09-01。';
    }
    return i.isOdd && value.compareTo(_dates[i - 1]) < 0
        ? '结束日期不能早于开始日期。'
        : null;
  }

  String? _validateText(String? _) {
    if (_keyword.trim().isEmpty) return '请输入关键词。';
    try {
      SearchRule(keyword: _keyword, audience: _audience);
    } on DataValidationException {
      return '请检查字数，移除控制字符或私密链接。';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => Form(
    key: _form,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        const Text('重新检索时会将搜索条件发给服务器，请勿填写个人信息。'),
        TextFormField(
          decoration: const InputDecoration(labelText: '搜索关键词'),
          maxLength: 160,
          onChanged: (v) => _keyword = v,
          validator: _validateText,
        ),
        _select(
          '搜索来源',
          _source,
          _sourceChoices(widget.sources, _source),
          (v) => _source = v,
        ),
        _select('搜索分类', _category, _categories, (v) => _category = v),
        _select('内容类型', _type, const {
          '': '全部类型',
          ...contentTypeNames,
        }, (v) => _type = v),
        TextFormField(
          decoration: const InputDecoration(labelText: '适用对象（选填）'),
          maxLength: 48,
          onChanged: (v) => _audience = v,
        ),
        for (final (i, label) in const [
          '发布开始日期',
          '发布结束日期',
          '截止开始日期',
          '截止结束日期',
        ].indexed)
          TextFormField(
            decoration: InputDecoration(
              labelText: '$label（选填）',
              hintText: 'YYYY-MM-DD',
            ),
            keyboardType: TextInputType.datetime,
            onChanged: (v) => _dates[i] = v,
            validator: (v) => _validateDate(v, i),
          ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _open,
          title: const Text('只看未截止'),
          onChanged: (v) => setState(() => _open = v!),
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: widget.onSave == null ? null : _save,
              child: const Text('保存搜索'),
            ),
            TextButton(onPressed: widget.onCancel, child: const Text('取消')),
          ],
        ),
      ],
    ),
  );
}

class _LinkBuilder extends StatefulWidget {
  const _LinkBuilder({
    super.key,
    required this.services,
    required this.api,
    required this.sources,
    required this.owner,
    required this.privateKey,
  });
  final AppServices services;
  final FeedsApi api;
  final Map<String, String> sources;
  final String? owner;
  final GlobalKey<_PrivateCalendarState> privateKey;
  @override
  State<_LinkBuilder> createState() => _LinkBuilderState();
}

class _LinkBuilderState extends State<_LinkBuilder> {
  final _keyword = TextEditingController();
  String _source = '', _category = '', _days = '30';
  String? _note;
  FeedKind _kind = FeedKind.all;

  void apply(SearchRule search) => setState(() {
    _source = search.sourceId;
    _category = search.category;
    _keyword.text = search.publicKeyword(
      widget.services.settings.value.blacklistKeywords,
    );
    _note = _keyword.text.isEmpty
        ? '只带入来源和分类。含身份或屏蔽词的关键词已移除。'
        : '只带入来源、分类和关键词，请核对公开范围。';
  });

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  FeedOptions? get _options {
    try {
      return FeedOptions(
        source: _source,
        category: _category,
        keyword: _keyword.text,
        kind: _kind,
        days: int.tryParse(_days) ?? 0,
      );
    } on DataValidationException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = _options;
    final days = int.tryParse(_days) ?? 0;
    final links = options == null ? null : widget.api.publicLinks(options);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section(context, '公开订阅链接', [
          const Text('链接公开可读，不要填写个人信息。Atom 提供最新通知，ICS 提供发布或截止日期。'),
          if (_note case final note?)
            Semantics(liveRegion: true, child: Text(note)),
          _select(
            '来源',
            _source,
            _sourceChoices(widget.sources, _source),
            (v) => setState(() => _source = v),
          ),
          _select(
            '分类',
            _category,
            _categories,
            (v) => setState(() => _category = v),
          ),
          TextField(
            controller: _keyword,
            maxLength: 128,
            onChanged: (_) => setState(() => _note = null),
            decoration: InputDecoration(
              labelText: '关键词（最多 128 字）',
              errorText: options == null && days >= 1 && days <= 90
                  ? '请检查字数，移除控制字符或私密链接。'
                  : null,
            ),
          ),
          _select('日历内容', _kind, {
            for (final kind in FeedKind.values) kind: kind.label,
          }, (v) => setState(() => _kind = v)),
          TextFormField(
            initialValue: _days,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(
              labelText: '日历前后各几天（1–90）',
              errorText: days < 1 || days > 90 ? '请输入 1 到 90 之间的天数。' : null,
            ),
            onChanged: (v) => setState(() => _days = v),
          ),
          if (links != null && options != null) ...[
            Card.outlined(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Text(
                      '公开范围预览',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(options.preview(widget.sources)),
                    Text('仅 ICS：${options.calendar}'),
                    const Text('不附带账号身份、屏蔽词、个人安排或备注。'),
                  ],
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, uri) in [
                  ('Atom', links.atom),
                  ('ICS', links.ics),
                ])
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.copy_outlined),
                    label: Text('复制 $label'),
                    onPressed: () =>
                        _copy(context, widget.services, uri, '已复制公开链接。'),
                  ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('查看公开链接'),
              children: [
                SelectableText(links.atom.toString()),
                const SizedBox(height: 12),
                SelectableText(links.ics.toString()),
              ],
            ),
          ],
        ]),
        if (widget.owner case final owner?)
          _PrivateCalendar(
            key: widget.privateKey,
            owner: owner,
            services: widget.services,
            api: widget.api,
            options: options,
            sources: widget.sources,
          ),
      ],
    );
  }
}

class _PrivateCalendar extends StatefulWidget {
  const _PrivateCalendar({
    super.key,
    required this.owner,
    required this.services,
    required this.api,
    required this.options,
    required this.sources,
  });
  final String owner;
  final AppServices services;
  final FeedsApi api;
  final FeedOptions? options;
  final Map<String, String> sources;
  @override
  State<_PrivateCalendar> createState() => _PrivateCalendarState();
}

class _PrivateCalendarState extends State<_PrivateCalendar>
    with WidgetsBindingObserver {
  FeedScope _scope = FeedScope.starred;
  List<CalendarFeed> _feeds = const [];
  ({String id, Uri url})? _issued;
  String? _error, _message, _confirm;
  bool _busy = false, _manual = false;
  int _visibility = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _run();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      forget();
    }
  }

  void _clear() {
    _issued = null;
    _manual = false;
  }

  void forget() {
    // Also drop a capability if creation finishes after the page was hidden.
    _visibility++;
    if (_issued != null) setState(_clear);
  }

  bool get _active =>
      mounted &&
      savedSearchOwner(widget.services.settings, widget.services.account) ==
          widget.owner;

  Future<void> _copySecret() async {
    final issued = _issued;
    if (_busy || issued == null || !_active) return;
    setState(() => _busy = true);
    try {
      await widget.services.actions.copy(issued.url.toString());
      if (_active && _issued == issued) {
        _clear();
        _message = '已复制私密链接，请粘贴到可信日历中。';
      }
    } catch (_) {
      if (_active && _issued == issued) _manual = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run({FeedOptions? create, String? revoke}) async {
    if (!_active || _busy) return;
    setState(() {
      _busy = true;
      _error = _message = _confirm = null;
    });
    try {
      if (create != null) {
        final visibility = _visibility;
        final created = await widget.api.create(widget.owner, _scope, create);
        if (!_active) return;
        _feeds = [created.item, ..._feeds];
        if (visibility == _visibility) {
          _issued = (id: created.item.id, url: created.url);
        } else {
          _message = '已创建日历。离开页面后链接已清除，需要时请撤销并重新创建。';
        }
      } else if (revoke != null) {
        await widget.api.revoke(widget.owner, revoke);
        if (!_active) return;
        if (_issued?.id == revoke) _clear();
        _feeds = _feeds.where((item) => item.id != revoke).toList();
        _message = '已撤销。请从日历客户端移除旧订阅和已导入的副本。';
      } else {
        final feeds = await widget.api.list(widget.owner);
        if (!_active) return;
        _feeds = feeds;
        if (!feeds.any((feed) => feed.id == _issued?.id)) _clear();
      }
    } catch (error) {
      if (!mounted) return;
      if (error is AccountApiException &&
          const {'AUTH_REQUIRED', 'ACCOUNT_CHANGED'}.contains(error.code)) {
        _clear();
        _feeds = const [];
        _error = '账号状态已变化，请重新确认登录。';
      } else if (error is AccountApiException &&
          error.code == 'CALENDAR_FEED_LIMIT') {
        _error = '已达到私有日历上限，请先撤销不再使用的日历。';
      } else {
        _error = create == null && revoke == null
            ? '无法加载私有日历，请检查网络后重试。'
            : '未能确认操作结果，请先刷新列表核对。';
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _time(DateTime instant) => instant
      .add(const Duration(hours: 8))
      .toIso8601String()
      .substring(0, 16)
      .replaceFirst('T', ' ');

  @override
  Widget build(BuildContext context) => _section(context, '私有日历', [
    const Text('使用上方筛选条件和下方云端范围。持有链接的人在到期或撤销前都能读取，请勿公开分享。'),
    _select('私有范围', _scope, {
      for (final scope in FeedScope.values) scope: scope.label,
    }, (v) => setState(() => _scope = v)),
    Wrap(
      spacing: 8,
      children: [
        FilledButton(
          onPressed:
              _busy ||
                  widget.options == null ||
                  _issued != null ||
                  _error != null
              ? null
              : () => _run(create: widget.options),
          child: const Text('创建私有日历'),
        ),
        TextButton(onPressed: _busy ? null : _run, child: const Text('刷新列表')),
      ],
    ),
    if (_busy) const LinearProgressIndicator(semanticsLabel: '正在处理私有日历'),
    if (_error case final error?)
      ErrorNotice(message: error, onRetry: _busy ? null : _run),
    if (_message case final message?)
      Semantics(liveRegion: true, child: Text(message)),
    if (_issued case final issued?) ...[
      const Text('创建成功。链接仅本次可复制，复制、关闭或离开后无法找回。'),
      if (_manual) ...[
        const Text('无法自动复制，请手动复制后关闭。'),
        SelectableText(issued.url.toString()),
      ],
      Wrap(
        spacing: 8,
        children: [
          FilledButton.tonal(
            onPressed: _busy ? null : _copySecret,
            child: const Text('复制私密链接'),
          ),
          TextButton(onPressed: forget, child: const Text('关闭并清除')),
        ],
      ),
    ],
    if (!_busy && _error == null && _feeds.isEmpty) const Text('暂无有效私有日历。'),
    for (final feed in _feeds) ...[
      const Divider(),
      Text(
        '${feed.scope.label} · ${feed.options.calendar}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      Text(feed.options.preview(widget.sources)),
      Text('创建于 ${_time(feed.createdAt)} · 到期 ${_time(feed.expiresAt)}（北京时间）'),
      if (_confirm == feed.id) ...[
        const Text('撤销后链接永久失效。已下载的内容不会删除，请从日历客户端移除旧副本。'),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: _busy ? null : () => _run(revoke: feed.id),
              child: const Text('确认撤销'),
            ),
            TextButton(
              onPressed: () => setState(() => _confirm = null),
              child: const Text('取消'),
            ),
          ],
        ),
      ] else
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _busy ? null : () => setState(() => _confirm = feed.id),
            child: const Text('撤销'),
          ),
        ),
    ],
  ]);
}

class _Events extends StatefulWidget {
  const _Events({
    required this.services,
    required this.schedule,
    required this.sessionId,
    required this.onNotice,
  });
  final AppServices services;
  final ScheduleApi? schedule;
  final String? sessionId;
  final ValueChanged<String> onNotice;
  @override
  State<_Events> createState() => _EventsState();
}

class _EventsState extends State<_Events> {
  late final _schedule =
      widget.schedule ?? ScheduleApi(widget.services.repository);
  static const _pageSize = 3;
  bool _busy = false, _failed = false;
  int _offset = 0, _requested = 0, _total = 0;
  List<(ScheduleSession, ScheduleAction)>? _rows;

  @override
  void initState() {
    super.initState();
    if (widget.sessionId != null) _load();
  }

  @override
  void dispose() {
    if (widget.schedule == null) _schedule.close();
    super.dispose();
  }

  ScheduleAction? _opening(ScheduleSession session) {
    if (session.category.isEmpty ||
        !const {'active', 'cancelled'}.contains(session.status)) {
      return null;
    }
    ScheduleAction? cancelled;
    for (final action in session.actions) {
      if (action.kind != 'event') continue;
      if (scheduleActionable(action)) return action;
      if (action.status == 'cancelled' &&
          action.date.isNotEmpty &&
          const {'explicit', 'verified'}.contains(action.verification)) {
        cancelled ??= action;
      }
    }
    return cancelled;
  }

  Future<void> _load([int offset = 0]) async {
    setState(() {
      _busy = true;
      _failed = false;
      _requested = offset;
    });
    final id = widget.sessionId;
    final today = DateTime.now().toUtc().add(const Duration(hours: 8));
    try {
      final result = id == null
          ? await _schedule.sessions(
              from: dateOnly(today),
              to: dateOnly(today.add(const Duration(days: 365))),
              limit: _pageSize,
              offset: offset,
            )
          : await _schedule.sessions(id: id, limit: 1);
      if (!mounted) return;
      _rows = [
        for (final s in result.items)
          if (id == null || id == s.id)
            if (_opening(s) case final opening?) (s, opening),
      ];
      _offset = offset;
      _total = result.total;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _button([String? id]) => FilledButton.tonalIcon(
    icon: const Icon(Icons.copy_outlined),
    label: Text(id == null ? '复制全校活动 ICS' : '复制单场 ICS'),
    onPressed: () => _copy(
      context,
      widget.services,
      _schedule.sessionFeedUrl(id),
      '已复制活动订阅链接，请在日历客户端选择「通过网址订阅」。',
    ),
  );

  Widget _row(ScheduleSession item, ScheduleAction opening) {
    final cancelled =
        item.status == 'cancelled' || opening.status == 'cancelled';
    final location = [
      if (!item.location.contains(item.campus)) item.campus,
      item.location,
      item.mode,
    ].where((part) => part.isNotEmpty).join(' · ');
    final endDate =
        opening.endDate.isNotEmpty && opening.endDate != opening.date
        ? '${opening.endDate} '
        : '';
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              '${cancelled ? '已取消 · ' : ''}${item.title}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              '${opening.date} ${opening.time.isEmpty ? '具体时段待定' : opening.time}${opening.endTime.isEmpty ? '' : ' – $endDate${opening.endTime}'}',
            ),
            Text(location.isEmpty ? '地点待核对' : location),
            Wrap(
              spacing: 8,
              children: [
                _button(item.id),
                TextButton(
                  onPressed: () => widget.onNotice(item.noticeId),
                  child: const Text('通知详情'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final single = widget.sessionId != null;
    return _section(context, '活动日程订阅', [
      Text(
        single
            ? '仅订阅此场活动。'
            : '全校公开活动包含过去 90 天至未来 365 天的活动，不使用通知筛选条件。可预览近期活动并单独订阅。',
      ),
      const Text(
        '公开链接包含活动名称、开场和结束时间、地点及取消状态，不含个人身份、待办或备注。时间为北京时间，更新频率由日历客户端决定。',
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (!single) _button(),
          TextButton(
            onPressed: _busy ? null : _load,
            child: Text(single ? '刷新场次' : '预览近期活动'),
          ),
        ],
      ),
      if (_busy) const LinearProgressIndicator(semanticsLabel: '正在读取活动'),
      if (_failed)
        ErrorNotice(
          message: '无法刷新活动预览，请检查网络后重试。',
          onRetry: () => _load(_requested),
        ),
      if (!_busy && !_failed && _rows?.isEmpty == true)
        Text(single ? '此场次没有可订阅的已确认开场。' : '暂无近期活动可预览。'),
      for (final (session, action)
          in _rows ?? const <(ScheduleSession, ScheduleAction)>[])
        _row(session, action),
      if (!single)
        Wrap(
          spacing: 8,
          children: [
            if (_offset > 0)
              TextButton(
                onPressed: _busy ? null : () => _load(_offset - _pageSize),
                child: const Text('上一页活动'),
              ),
            if (_offset + _pageSize < _total)
              TextButton(
                onPressed: _busy ? null : () => _load(_offset + _pageSize),
                child: const Text('下一页活动'),
              ),
          ],
        ),
    ]);
  }
}
