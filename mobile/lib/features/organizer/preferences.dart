part of '../organizer.dart';

class OnboardingScreen extends StatelessWidget {
  const OnboardingScreen({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) =>
      _PreferenceEditor(services: services, onboarding: true);
}

class SubscriptionScreen extends StatelessWidget {
  const SubscriptionScreen({super.key, required this.services});
  final AppServices services;

  @override
  Widget build(BuildContext context) =>
      _PreferenceEditor(services: services, onboarding: false);
}

class _IdentityPreset {
  const _IdentityPreset(
    this.id,
    this.title,
    this.description,
    this.icon,
    this.sources,
    this.categories,
    this.role,
  );
  final String id;
  final String title;
  final String description;
  final IconData icon;
  final List<String> sources;
  final List<String> categories;

  /// The campus role the wizard's choice stands for.
  final String role;
}

const _identities = [
  _IdentityPreset(
    'freshman',
    '新生',
    '教务、本科招生与瀚海教学信息',
    Icons.school_outlined,
    ['教务处', '本科招生网', '瀚海教学网'],
    [
      'course_selection',
      'exam',
      'scholarship',
      'course_info',
      'campus_event',
      'logistics',
    ],
    '新生',
  ),
  _IdentityPreset(
    'undergraduate',
    '本科生',
    '教务与本科培养信息',
    Icons.menu_book_outlined,
    ['教务处', '质量工程'],
    [
      'course_selection',
      'exam',
      'scholarship',
      'competition',
      'abroad',
      'internship_job',
    ],
    '本科生',
  ),
  _IdentityPreset(
    'postgraduate',
    '研究生',
    '研究生培养与科研学术信息',
    Icons.science_outlined,
    ['研究生院'],
    ['academic_lecture', 'research', 'graduation', 'internship_job', 'abroad'],
    '研究生',
  ),
  _IdentityPreset(
    'custom',
    '全部',
    '关注所有来源和分类，之后可随时调整',
    Icons.public_outlined,
    [],
    [],
    '暂不设置',
  ),
];

class _PreferenceEditor extends StatefulWidget {
  const _PreferenceEditor({required this.services, required this.onboarding});
  final AppServices services;
  final bool onboarding;

  @override
  State<_PreferenceEditor> createState() => _PreferenceEditorState();
}

class _PreferenceEditorState extends State<_PreferenceEditor> {
  final _scroll = ScrollController();
  final _sourceSearch = TextEditingController();
  final _keyword = TextEditingController();
  late final CampusPreferencesController _campus =
      widget.services.campusPreferences ??
      CampusPreferencesController(
        store: widget.services.store,
        settings: widget.services.settings,
        account: widget.services.account,
      );
  bool get _ownsCampus => widget.services.campusPreferences == null;
  String? _confirmVersion;
  List<SourceItem> _sources = [];
  List<CategoryItem> _categories = [];
  List<String> _selectedSources = [];
  List<String> _selectedCategories = [];
  List<String> _keywords = [];
  String _identity = 'freshman';
  String? _catalogError;
  String? _saveError;
  String? _cacheDescription;
  bool _allSources = true;
  bool _allCategories = true;
  bool _loading = true;
  bool _saving = false;
  bool _draftTouched = false;
  int _step = 0;
  int _sequence = 0;

  @override
  void initState() {
    super.initState();
    _campus.addListener(_resetConfirmation);
    final preferences = widget.services.settings.value;
    _identity = widget.services.settings.identity;
    if (!_identities.any((preset) => preset.id == _identity)) {
      _identity = 'freshman';
    }
    _allSources = preferences.subscriptionMode == 'all';
    _allCategories = preferences.categoryMode == 'all';
    _selectedSources = [...preferences.subscribedDepts];
    _selectedCategories = [...preferences.subscribedCategories];
    _keywords = [...preferences.blacklistKeywords];
    if (widget.onboarding) {
      final preset = _identities.firstWhere((item) => item.id == _identity);
      _allSources = preset.id == 'custom';
      _allCategories = preset.categories.isEmpty;
      _selectedSources = [...preset.sources];
      _selectedCategories = [...preset.categories];
    }
    _loadCatalogs();
  }

  @override
  void dispose() {
    _sequence++;
    _campus.removeListener(_resetConfirmation);
    if (_ownsCampus) _campus.dispose();
    _scroll.dispose();
    _sourceSearch.dispose();
    _keyword.dispose();
    super.dispose();
  }

  /// A pending replacement is only valid for the versions the reader compared.
  void _resetConfirmation() {
    if (_confirmVersion == null || !mounted) return;
    setState(() => _confirmVersion = null);
  }

  Future<void> _loadCatalogs() async {
    final request = ++_sequence;
    setState(() {
      _loading = true;
      _catalogError = null;
    });
    final errors = <String>[];
    final caches = <String>[];
    var sources = _sources;
    var categories = _categories;
    await Future.wait([
      () async {
        try {
          sources = await widget.services.repository.sources();
        } catch (error) {
          errors.add('来源更新失败。');
          if (sources.isEmpty) {
            try {
              final cached = await widget.services.repository.cachedSources();
              if (cached != null) {
                sources = cached.value;
                caches.add(
                  '来源上次更新：${_localTimestamp(cached.savedAt)}${cached.stale ? '（已超过 30 天）' : ''}',
                );
              }
            } catch (cacheError) {
              errors.add('无法读取本机保存的来源。');
            }
          } else {
            caches.add('仍显示上次的来源列表。');
          }
        }
      }(),
      () async {
        try {
          categories = await widget.services.repository.categories();
        } catch (error) {
          errors.add('分类更新失败。');
          if (categories.isEmpty) {
            try {
              final cached = await widget.services.repository
                  .cachedCategories();
              if (cached != null) {
                categories = cached.value;
                caches.add(
                  '分类上次更新：${_localTimestamp(cached.savedAt)}${cached.stale ? '（已超过 30 天）' : ''}',
                );
              }
            } catch (cacheError) {
              errors.add('无法读取本机保存的分类。');
            }
          } else {
            caches.add('仍显示上次的分类列表。');
          }
        }
      }(),
    ]);
    if (!mounted || request != _sequence) return;
    setState(() {
      _sources = sources;
      _categories = categories;
      _loading = false;
      _catalogError = errors.isEmpty ? null : errors.join('\n');
      _cacheDescription = caches.isEmpty ? null : caches.join('\n');
    });
  }

  void _selectPreset(_IdentityPreset preset) {
    setState(() {
      _identity = preset.id;
      _allSources = preset.id == 'custom';
      _allCategories = preset.categories.isEmpty;
      // Keep preset names while offline; only real catalog items are offered as choices.
      _selectedSources = [...preset.sources];
      _selectedCategories = [...preset.categories];
      _draftTouched = true;
    });
  }

  void _changeStep(int step) {
    setState(() => _step = step);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _addKeyword() {
    final text = _keyword.text.trim();
    if (text.isEmpty) return;
    if (_keywords.contains(text)) {
      showMessage(context, '该关键词已添加');
      return;
    }
    if (_keywords.length >= 50) {
      showMessage(context, '最多添加50个屏蔽关键词', error: true);
      return;
    }
    setState(() {
      _keywords.add(text);
      _draftTouched = true;
    });
    _keyword.clear();
  }

  Future<void> _save() async {
    if (_saving) return;
    _addKeyword();
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final settings = widget.services.settings;
      if (widget.onboarding) {
        await settings.completeOnboarding(
          identity: _identity,
          sources: _allSources ? [] : _selectedSources,
          categories: _allCategories ? [] : _selectedCategories,
          keywords: _keywords,
        );
        await _campus.setRole(
          _identities.firstWhere((preset) => preset.id == _identity).role,
        );
      } else {
        await settings.update(
          settings.value.copyWith(
            subscriptionMode: _allSources || _selectedSources.isEmpty
                ? 'all'
                : 'custom',
            subscribedDepts: _allSources ? <String>[] : _selectedSources,
            categoryMode: _allCategories || _selectedCategories.isEmpty
                ? 'all'
                : 'custom',
            subscribedCategories: _allCategories
                ? <String>[]
                : _selectedCategories,
            blacklistKeywords: _keywords,
          ),
        );
        if (mounted) {
          showMessage(context, '订阅设置已保存');
          Navigator.of(context).pop();
        }
      }
    } catch (error) {
      if (mounted) setState(() => _saveError = '无法保存订阅，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _identityChoices() => _Section(
    '推荐订阅',
    description: '按身份选择来源和分类，之后可以调整。',
    child: RadioGroup<String>(
      groupValue: _identity,
      onChanged: (value) {
        if (value != null) {
          _selectPreset(_identities.firstWhere((preset) => preset.id == value));
        }
      },
      child: Column(
        children: [
          for (final preset in _identities)
            Card(
              clipBehavior: Clip.antiAlias,
              child: RadioListTile<String>(
                value: preset.id,
                enabled: !_saving,
                title: Text(preset.title),
                subtitle: Text(preset.description),
                secondary: Icon(preset.icon),
              ),
            ),
          if (!_draftTouched)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextButton(
                onPressed: () => _selectPreset(
                  _identities.firstWhere((preset) => preset.id == _identity),
                ),
                child: const Text('使用推荐订阅'),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _catalogStatus() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_loading) const LinearProgressIndicator(semanticsLabel: '正在加载订阅目录'),
      if (_catalogError != null)
        ErrorNotice(
          message: _catalogError!,
          onRetry: _loading ? null : _loadCatalogs,
        ),
      if (_cacheDescription != null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(_cacheDescription!),
        ),
    ],
  );

  Future<void> _copyAtom({String? sourceId}) => perform(context, () async {
    final url = widget.services.repository.atomFeedUrl(sourceId: sourceId);
    await widget.services.actions.copy(url.toString());
    if (mounted) showMessage(context, '已复制 Atom 链接');
  });

  Widget _sourceChoices(List<SourceItem> items, String group) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Semantics(
            header: true,
            child: Text(group, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        for (final item in items)
          Row(
            children: [
              Expanded(
                child: CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(item.name),
                  subtitle: Text('${item.noticeCount} 条通知'),
                  value: _allSources || _selectedSources.contains(item.name),
                  onChanged: _saving
                      ? null
                      : (selected) => setState(() {
                          if (_allSources) {
                            _selectedSources = _sources
                                .map((item) => item.name)
                                .toList();
                            _allSources = false;
                          }
                          if (selected == true) {
                            if (!_selectedSources.contains(item.name)) {
                              _selectedSources.add(item.name);
                            }
                          } else {
                            _selectedSources.remove(item.name);
                          }
                          _draftTouched = true;
                        }),
                ),
              ),
              if (item.id case final id? when !widget.onboarding) ...[
                const SizedBox(width: 8),
                IconButton(
                  tooltip: '复制${item.name}的 Atom 链接',
                  onPressed: () => _copyAtom(sourceId: id),
                  icon: const Icon(Icons.rss_feed),
                ),
              ],
            ],
          ),
      ],
    );
  }

  Widget _sourcesSection({bool collegeOnly = false}) {
    final query = _sourceSearch.text.trim().toLowerCase();
    final groups = <String, List<SourceItem>>{};
    for (final item in _sources) {
      final academic = item.group == '二级学院';
      if ((collegeOnly && !academic) ||
          (!collegeOnly && widget.onboarding && academic) ||
          !item.name.toLowerCase().contains(query)) {
        continue;
      }
      final group = academic || item.group == '校级部门' ? item.group : '其他';
      (groups[group] ??= []).add(item);
    }
    final known = _sources.map((item) => item.name).toSet();
    final unknown = _selectedSources
        .where((name) => !known.contains(name))
        .toList();
    return _Section(
      collegeOnly ? '选择你的学院' : '选择关注来源',
      description: '不选则关注全部来源。已选来源会保留；联网更新后，列表中缺少的来源暂不参与筛选。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _catalogStatus(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('关注全部来源'),
            value: _allSources,
            onChanged: _saving
                ? null
                : (value) => setState(() {
                    _allSources = value;
                    _draftTouched = true;
                  }),
          ),
          TextField(
            controller: _sourceSearch,
            decoration: const InputDecoration(
              labelText: '搜索来源',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (_) => setState(() {}),
          ),
          for (final group in const ['校级部门', '二级学院', '其他'])
            if (groups[group] case final items?) _sourceChoices(items, group),
          if (groups.isEmpty && !_loading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(query.isEmpty ? '当前目录没有可选来源' : '未找到匹配来源'),
            ),
          if (!_allSources && unknown.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('已订阅但未列出的来源'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final name in unknown)
                  InputChip(
                    label: Text(name),
                    onDeleted: _saving
                        ? null
                        : () => setState(() => _selectedSources.remove(name)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _stagePresets() {
    const presets = {
      '开学选课': ['course_selection', 'course_info', 'logistics'],
      '期末备考': ['exam', 'course_info', 'library'],
      '奖助申请': ['scholarship', 'competition'],
      '毕业求职': ['graduation', 'internship_job'],
      '科研交流': ['research', 'academic_lecture', 'abroad'],
    };
    return _Section(
      '按主题选分类',
      description: '选择主题会替换已选分类，保存后生效。来源和屏蔽词不变。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final entry in presets.entries)
                ChoiceChip(
                  label: Text(entry.key),
                  selected:
                      !_allCategories &&
                      listEquals(_selectedCategories, entry.value),
                  onSelected: _saving
                      ? null
                      : (selected) => setState(() {
                          _allCategories = !selected;
                          _selectedCategories = [...entry.value];
                        }),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _allCategories || _selectedCategories.isEmpty
                ? '全部分类'
                : _selectedCategories
                      .map((key) => categoryNames[key] ?? key)
                      .join(' · '),
          ),
        ],
      ),
    );
  }

  /// A temporary overlay: it never replaces the saved categories.
  Widget _stageThemes() {
    final settings = widget.services.settings;
    final active = settings.stageTheme;
    return _Section(
      '阶段主题',
      description: '临时切换分类，来源和屏蔽词不变；重启应用后恢复原订阅。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final theme in stageThemes)
                ChoiceChip(
                  label: Text(theme.name),
                  selected: active?.id == theme.id,
                  onSelected: _saving
                      ? null
                      : (_) => settings.setStageTheme(theme.id),
                ),
              if (active != null)
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => settings.setStageTheme(null),
                  child: const Text('恢复先前订阅'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              active == null
                  ? '正在使用原订阅'
                  : '${active.name}：'
                        '${settings.visibleCategories.map((key) => categoryNames[key] ?? key).join('、')}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _campusVersion(String name, CampusPreferences version) {
    final names = {for (final item in _sources) ?item.id: item.name};
    return ExpansionTile(
      title: Text(
        '$name：${version.role.isEmpty ? '未选身份' : version.role}，'
        '${version.starredSources.length} 个星标，'
        '${version.searches.length} 个搜索',
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '星标：'
                '${version.starredSources.isEmpty ? '无' : version.starredSources.map((id) => names[id] ?? id).join('、')}',
              ),
              for (final rule in version.searches)
                Text('${rule.label} · ${rule.query.values.join(' · ')}'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _campusConflict(CampusSnapshot remote) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('其他设备的校园偏好不同，请核对后选择保留哪一版。'),
      _campusVersion('本机', _campus.preferences),
      _campusVersion(
        '云端',
        remote.preferences ??
            const CampusPreferences(role: '', starredSources: [], searches: []),
      ),
      if (_confirmVersion case final choice?) ...[
        Text('将替换${choice == 'local' ? '云端' : '本机'}的校园偏好，确定继续？'),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: _campus.syncing
                  ? null
                  : () => _campus.resolveConflict(choice),
              child: const Text('确定替换'),
            ),
            TextButton(
              onPressed: () => setState(() => _confirmVersion = null),
              child: const Text('取消'),
            ),
          ],
        ),
      ] else
        Wrap(
          spacing: 8,
          children: [
            FilledButton.tonal(
              onPressed: () => setState(() => _confirmVersion = 'remote'),
              child: const Text('采用云端版本'),
            ),
            OutlinedButton(
              onPressed: () => setState(() => _confirmVersion = 'local'),
              child: const Text('采用本机版本'),
            ),
          ],
        ),
    ],
  );

  Widget _campusSection() => ListenableBuilder(
    listenable: _campus,
    builder: (context, _) {
      final signedIn = widget.services.account?.user != null;
      final theme = Theme.of(context);
      return _Section(
        '校园偏好',
        description: '优先显示与你身份相关的通知。',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final role in campusRoleChoices)
                  ChoiceChip(
                    label: Text(role),
                    selected: _campus.role == role,
                    onSelected: _saving ? null : (_) => _campus.setRole(role),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '已星标 ${_campus.starredSources.length} 个来源，'
              '已保存 ${_campus.searches.length} 个搜索。',
            ),
            if (_campus.error case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  message,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            if (!signedIn)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('游客设置只存在本设备，登录后不会自动导入。'),
              )
            else ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('在本设备同步校园偏好'),
                value: _campus.syncEnabled,
                onChanged: _campus.syncEnabled || _campus.syncAvailable
                    ? _campus.setSyncEnabled
                    : null,
              ),
              const Text('开启后，身份、来源星标和保存的搜索会同步到账号；浏览记录和待办不同步。'),
              if (!_campus.syncAvailable)
                const Text('账号暂不可用，校园偏好仅保存在本机。')
              else if (_campus.syncEnabled) ...[
                if (_campus.syncError case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      message,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _campus.syncing ? null : _campus.refresh,
                    icon: const Icon(Icons.refresh),
                    label: Text(
                      _campus.syncError != null ? '重试同步' : '检查其他设备的更新',
                    ),
                  ),
                ),
                if (_campus.conflict case final remote?)
                  _campusConflict(remote),
              ],
            ],
          ],
        ),
      );
    },
  );

  Widget _categoriesSection() {
    final known = _categories.map((item) => item.key).toSet();
    final settings = widget.services.settings;
    final overlay = settings.stageTheme;
    return _Section(
      '关注的通知分类',
      description: overlay != null
          ? '当前使用阶段主题。请在上方恢复先前订阅后再编辑分类。'
          : '分类与来源同时生效；不选择具体分类时关注全部。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('关注全部分类'),
            value: overlay != null
                ? settings.visibleCategoryMode == 'all'
                : _allCategories,
            onChanged: _saving || overlay != null
                ? null
                : (value) => setState(() => _allCategories = value),
          ),
          if (_categories.isEmpty && !_loading) const Text('分类加载失败，已保留原来的选择。'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in _categories)
                FilterChip(
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 260),
                    child: Text(item.name),
                  ),
                  tooltip: '${item.description} · ${item.noticeCount} 条通知',
                  selected: overlay != null
                      ? settings.visibleCategoryMode == 'all' ||
                            settings.visibleCategories.contains(item.key)
                      : _allCategories ||
                            _selectedCategories.contains(item.key),
                  onSelected: _saving || overlay != null
                      ? null
                      : (selected) => setState(() {
                          if (_allCategories) {
                            _selectedCategories = _categories
                                .map((item) => item.key)
                                .toList();
                            _allCategories = false;
                          }
                          if (selected) {
                            if (!_selectedCategories.contains(item.key)) {
                              _selectedCategories.add(item.key);
                            }
                          } else {
                            _selectedCategories.remove(item.key);
                          }
                        }),
                ),
              if (overlay == null && !_allCategories)
                for (final key in _selectedCategories.where(
                  (key) => !known.contains(key),
                ))
                  InputChip(
                    label: Text(categoryNames[key] ?? key),
                    onDeleted: _saving
                        ? null
                        : () => setState(() => _selectedCategories.remove(key)),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _keywordsSection() => _Section(
    '关键词屏蔽',
    description: '隐藏包含这些关键词的通知。最多 50 个，每个不超过 200 字。',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _keyword,
          maxLength: 200,
          enabled: !_saving,
          decoration: const InputDecoration(
            labelText: '屏蔽关键词',
            hintText: '例如：已毕业年级',
          ),
          onSubmitted: (_) => _addKeyword(),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _saving ? null : _addKeyword,
            icon: const Icon(Icons.add),
            label: const Text('添加关键词'),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final keyword in _keywords)
              InputChip(
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: Text(keyword),
                ),
                onDeleted: _saving
                    ? null
                    : () => setState(() => _keywords.remove(keyword)),
              ),
          ],
        ),
        if (_keywords.isEmpty) const Text('尚未屏蔽任何关键词'),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final steps = ['选择身份', '关注来源', '学院与分类', '关键词'];
    return Scaffold(
      appBar: adaptivePageBar(
        context,
        title: Text(widget.onboarding ? '设置订阅' : '订阅管理'),
      ),
      body: _PageBody(
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.all(20),
          children: [
            if (widget.onboarding) ...[
              if (_step == 0 && widget.services.account != null)
                _Section(
                  '已有 NotifAI 账号？',
                  description: '登录后使用已保存的订阅设置。',
                  child: AccountPanel(
                    account: widget.services.account!,
                    disabled: _saving,
                  ),
                ),
              Semantics(
                liveRegion: true,
                child: Text(
                  '第 ${_step + 1} / 4 步 · ${steps[_step]}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: (_step + 1) / 4,
                semanticsLabel: '引导进度',
              ),
              const SizedBox(height: 24),
              if (_step == 0) _identityChoices(),
              if (_step == 1) _sourcesSection(),
              if (_step == 2) ...[
                _sourcesSection(collegeOnly: true),
                _stagePresets(),
                _categoriesSection(),
              ],
              if (_step == 3) ...[
                _keywordsSection(),
                _Section(
                  '订阅概览',
                  child: Text(
                    '${_allSources || _selectedSources.isEmpty ? '全部来源' : '已选 ${_selectedSources.length} 个来源'} · '
                    '${_allCategories || _selectedCategories.isEmpty ? '全部分类' : '已选 ${_selectedCategories.length} 个分类'}\n'
                    '游客设置保存在本机。搜索时可能会发送筛选条件。可在“我的”中修改。',
                  ),
                ),
              ],
            ] else ...[
              _Section(
                'Atom 订阅',
                description: '把链接添加到阅读器即可订阅公开通知，无需登录，不影响 App 内的关注设置。',
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _copyAtom,
                    icon: const Icon(Icons.rss_feed),
                    label: const Text('复制全部通知的 Atom 链接'),
                  ),
                ),
              ),
              _sourcesSection(),
              _campusSection(),
              _stageThemes(),
              _categoriesSection(),
              _keywordsSection(),
            ],
            if (_saveError != null)
              ErrorNotice(
                message: _saveError!,
                onRetry: _saving ? null : _save,
              ),
            if (widget.services.settings.profileReady &&
                widget.services.settings.readOnly)
              const ErrorNotice(message: '设置由新版应用创建，目前只读。请升级应用后再修改。'),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 12,
              children: [
                if (widget.onboarding && _step > 0)
                  OutlinedButton(
                    onPressed: _saving ? null : () => _changeStep(_step - 1),
                    child: const Text('上一步'),
                  ),
                FilledButton.icon(
                  onPressed: _saving || widget.services.settings.readOnly
                      ? null
                      : widget.onboarding && _step < 3
                      ? () => _changeStep(_step + 1)
                      : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check),
                  label: Text(
                    _saving
                        ? '正在保存…'
                        : widget.onboarding
                        ? (_step < 3 ? '下一步' : '开始使用')
                        : '保存订阅',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
