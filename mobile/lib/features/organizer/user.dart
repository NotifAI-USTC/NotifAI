part of '../organizer.dart';

class UserScreen extends StatefulWidget {
  const UserScreen({
    super.key,
    required this.services,
    required this.onOnboardingReset,
    this.dynamicColorAvailable = false,
  });
  final AppServices services;
  final VoidCallback onOnboardingReset;
  final bool dynamicColorAvailable;

  @override
  State<UserScreen> createState() => _UserScreenState();
}

class _UserScreenState extends State<UserScreen> {
  bool _operationBusy = false;
  String? _operationError;
  bool _importantOpen = true;
  Future<void> Function()? _retryAction;
  String? _retrySuccess;

  UserSettings get _settings => widget.services.settings;
  bool get _busy => _operationBusy || (widget.services.account?.busy ?? false);

  @override
  void initState() {
    super.initState();
    _settings.addListener(_changed);
    widget.services.reminders.addListener(_changed);
    widget.services.account?.addListener(_changed);
  }

  @override
  void dispose() {
    _settings.removeListener(_changed);
    widget.services.reminders.removeListener(_changed);
    widget.services.account?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function() action, {String? success}) async {
    if (_busy) return;
    _retryAction = action;
    _retrySuccess = success;
    setState(() {
      _operationBusy = true;
      _operationError = null;
    });
    try {
      await action();
      if (mounted && success != null) showMessage(context, success);
    } catch (error) {
      if (mounted) setState(() => _operationError = '$error');
    } finally {
      if (mounted) setState(() => _operationBusy = false);
    }
  }

  Future<void> _createFolder() async {
    final name = await askText(
      context,
      title: '新建收藏夹',
      hint: '收藏夹名称',
      maxLength: 20,
    );
    if (!mounted || name == null || name.trim().isEmpty) return;
    await _run(() => _settings.createFolder(name.trim()), success: '收藏夹已创建');
  }

  Future<void> _renameFolder(NoticeFolder folder) async {
    final name = await askText(
      context,
      title: '重命名收藏夹',
      initial: folder.name,
      maxLength: 20,
    );
    if (!mounted ||
        name == null ||
        name.trim().isEmpty ||
        name.trim() == folder.name) {
      return;
    }
    await _run(
      () => _settings.renameFolder(folder.id, name.trim()),
      success: '收藏夹已重命名',
    );
  }

  Future<void> _deleteFolder(NoticeFolder folder) async {
    if (!await _confirm(context, '删除“${folder.name}”？', '其中的收藏会移到“默认收藏”。')) {
      return;
    }
    if (!mounted) return;
    await _run(
      () => _settings.deleteFolder(folder.id),
      success: '收藏夹已删除，收藏已移到“默认收藏”。',
    );
  }

  Future<void> _markCachedRead() async {
    await _run(() async {
      final notices = await widget.services.repository.cachedNotices();
      await _settings.markLoadedRead(notices.map((notice) => notice.id));
      if (mounted) showMessage(context, '已将 ${notices.length} 条缓存通知标为已读');
    });
  }

  Future<void> _showFeedback() => showDialog<void>(
    context: context,
    builder: (_) => _FeedbackDialog(actions: widget.services.actions),
  );

  Future<void> _clearRead() async {
    if (!await _confirm(context, '清除已读记录？', '清除后，之前读过的通知会恢复为未读。收藏和重要标记不会改变。')) {
      return;
    }
    if (!mounted) return;
    await _run(_settings.clearRead, success: '已读记录已清除');
  }

  Future<void> _resetOnboarding() async {
    if (!await _confirm(context, '重新设置身份与订阅？', '现有收藏、重要通知、已读记录和收藏夹都会保留。')) {
      return;
    }
    if (!mounted || _settings.accountMode) return;
    await _run(() async {
      await _settings.resetOnboarding();
      if (mounted) widget.onOnboardingReset();
    });
  }

  Future<void> _setReminders(bool enabled) async {
    await _run(() async {
      final reminders = widget.services.reminders;
      if (enabled && !reminders.permissionGranted) {
        final granted = await reminders.requestPermission();
        if (!granted) throw StateError('未获得系统通知权限，请在系统设置中允许通知后重试。');
      }
      if (!mounted) return;
      await _settings.update(
        _settings.value.copyWith(notificationEnabled: enabled),
      );
      await reminders.reconcile();
    });
  }

  Future<void> _requestPermission() async {
    await _run(() async {
      final granted = await widget.services.reminders.requestPermission();
      if (!granted) throw StateError('系统通知权限未开启，可前往系统设置允许通知。');
      if (mounted) showMessage(context, '已获得系统通知权限');
    });
  }

  Future<void> _testReminder() async {
    await _run(widget.services.reminders.sendTest, success: '测试通知已交给系统，请查看通知栏');
  }

  IconData _folderIcon(String icon) => switch (icon) {
    r'$star' => Icons.star_outline,
    r'$school' => Icons.school_outlined,
    r'$trophy' => Icons.emoji_events_outlined,
    r'$flask' => Icons.science_outlined,
    r'$domain' => Icons.apartment_outlined,
    _ => Icons.folder_outlined,
  };

  Widget _summary() {
    final value = _settings.value;
    final identity = _identities
        .where((preset) => preset.id == _settings.identity)
        .firstOrNull;
    return Card(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('通知概览', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            Text(
              '${_settings.accountMode ? '账号模式' : '游客模式 · 设置保存在本机'}'
              '${identity == null ? '' : ' · ${identity.title}'}',
            ),
            const SizedBox(height: 16),
            if (!_settings.profileReady)
              const Text('账号设置尚未加载，无法修改或导出。请重新连接，或仅退出本机。')
            else
              Wrap(
                spacing: 20,
                runSpacing: 12,
                children: [
                  Text('收藏 ${value.starredIds.length}'),
                  Text('重要 ${value.importantIds.length}'),
                  Text('已读 ${value.readIds.length}'),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _workspace() => _Section(
    '常用功能',
    child: Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.task_alt),
            title: const Text('个人待办'),
            subtitle: const Text('查看到期事项，标记完成或返回通知'),
            trailing: const Icon(Icons.chevron_right),
            onTap: !_settings.profileReady
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          PersonalTasksScreen(services: widget.services),
                    ),
                  ),
          ),
          ListTile(
            leading: const Icon(Icons.travel_explore),
            title: const Text('校园发现'),
            subtitle: const Text('检索公开通知、关联时间线、地点与办事服务'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => DiscoveryScreen(services: widget.services),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.rss_feed),
            title: const Text('智能订阅'),
            subtitle: const Text('已保存的搜索、公开订阅链接和私有日历'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => FeedsScreen(services: widget.services),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.monitor_heart_outlined),
            title: const Text('来源状态'),
            subtitle: const Text('各来源的更新周期、最近成功时间和处理情况'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SourceStatusScreen(services: widget.services),
              ),
            ),
          ),
          const ExpansionTile(
            leading: Icon(Icons.privacy_tip_outlined),
            title: Text('隐私与数据存储'),
            childrenPadding: EdgeInsets.fromLTRB(20, 0, 20, 16),
            children: [
              Text(
                '待办和离线收藏包按账号与游客分开保存在本机，不进入偏好备份或账号同步。退出不会删除副本，取消收藏也不会移除离线包中的通知，请在对应页面删除。公开通知的普通缓存可在本机共用。\n\n登录后订阅、屏蔽词、收藏、置顶和标签会同步到账号。校园发现会向服务器发送检索词或公开通知编号，不附带账号凭据；请勿输入隐私信息。\n\n导出文件可被持有者读取。打开官网、附件或调用系统分享时，相关内容交由外部应用处理。',
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _subscriptions() {
    final value = _settings.value;
    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.tune_outlined),
            title: const Text('订阅管理'),
            subtitle: Text(
              '${value.subscriptionMode == 'all' ? '全部来源' : '${value.subscribedDepts.length} 个来源'} · '
              '${_settings.visibleCategoryMode == 'all' ? '全部分类' : '${_settings.visibleCategories.length} 个分类'} · '
              '${value.blacklistKeywords.length} 个屏蔽词',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy || !_settings.profileReady
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          SubscriptionScreen(services: widget.services),
                    ),
                  ),
          ),
          if (!_settings.accountMode)
            ListTile(
              leading: const Icon(Icons.restart_alt),
              title: const Text('重新设置身份与订阅'),
              subtitle: const Text('保留收藏、收藏夹与阅读数据'),
              onTap: _busy || _settings.readOnly ? null : _resetOnboarding,
            ),
        ],
      ),
    );
  }

  Widget _folderSection() => _Section(
    '收藏夹',
    child: Card(
      child: Column(
        children: [
          for (final folder in _settings.value.folders)
            ListTile(
              leading: Icon(_folderIcon(folder.icon)),
              title: Text(folder.name),
              subtitle: Text(
                '${_settings.value.starredIds.where((id) => (_settings.value.starredFolderMap[id] ?? 'default') == folder.id).length} 条收藏',
              ),
              trailing: folder.id == 'default'
                  ? const Text('默认')
                  : PopupMenuButton<String>(
                      tooltip: '管理${folder.name}',
                      enabled: !_busy && !_settings.readOnly,
                      onSelected: (action) {
                        if (action == 'rename') {
                          _renameFolder(folder);
                        } else {
                          _deleteFolder(folder);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
                        PopupMenuItem(value: 'delete', child: Text('删除并移动收藏')),
                      ],
                    ),
            ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: TextButton.icon(
              onPressed: _busy || _settings.readOnly ? null : _createFolder,
              icon: const Icon(Icons.create_new_folder_outlined),
              label: const Text('新建收藏夹'),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _readingSection() => _Section(
    '阅读记录',
    child: Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.manage_search_outlined),
            title: Text('查看已读通知（${_settings.value.readIds.length}）'),
            subtitle: const Text('可离线查看已缓存的通知'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: const Text('已读通知')),
                        body: _PageBody(
                          child: SavedNotices(
                            services: widget.services,
                            readHistory: true,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          ListTile(
            leading: const Icon(Icons.done_all),
            title: const Text('将本机缓存的通知标为已读'),
            onTap: _busy || _settings.readOnly ? null : _markCachedRead,
          ),
          ListTile(
            leading: const Icon(Icons.history),
            title: Text('清除已读记录（${_settings.value.readIds.length}）'),
            subtitle: const Text('收藏和重要标记不受影响'),
            onTap:
                _busy || _settings.readOnly || _settings.value.readIds.isEmpty
                ? null
                : _clearRead,
          ),
        ],
      ),
    ),
  );

  Widget _backupSection() => _Section(
    '备份与恢复',
    description: _settings.accountMode
        ? '可导出当前偏好和本机阅读记录。账号模式不提供 JSON 导入。'
        : 'JSON 备份兼容网页版，包含订阅、收藏、收藏夹、标签与阅读记录。导入会替换本机偏好，请先导出备份。',
    child: Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.file_upload_outlined),
            title: const Text('导出偏好备份'),
            subtitle: Text(
              _settings.profileReady ? '保存为 JSON 文件' : '偏好尚未就绪，暂时无法导出备份',
            ),
            onTap: _busy || !_settings.profileReady
                ? null
                : () => _run(
                    () => widget.services.actions.exportPreferences(_settings),
                  ),
          ),
          if (!_settings.accountMode)
            ListTile(
              leading: const Icon(Icons.file_download_outlined),
              title: const Text('导入偏好备份'),
              subtitle: const Text('选择已有的 NotifAI JSON 文件'),
              onTap: _busy || _settings.readOnly
                  ? null
                  : () async {
                      if (!await _confirm(
                        context,
                        '导入并替换本机偏好？',
                        '导入会替换本机设置，建议先备份。文件无效时不会覆盖原设置。',
                      )) {
                        return;
                      }
                      if (!mounted || _settings.accountMode) return;
                      await _run(
                        () => widget.services.actions.importPreferences(
                          _settings,
                        ),
                      );
                    },
            ),
        ],
      ),
    ),
  );

  Widget _reminderSection() {
    final reminders = widget.services.reminders;
    final plans = [...reminders.plans]
      ..sort((a, b) => a.when.compareTo(b.when));
    return _Section(
      '本地截止提醒',
      description: '在通知详情中设置截止提醒。提醒仅在本机生效，可能受系统权限和省电设置影响。',
      child: Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('启用本地提醒'),
              subtitle: Text(
                !reminders.supported
                    ? '当前平台不支持系统提醒'
                    : reminders.permissionGranted
                    ? '系统通知权限已允许'
                    : '尚未获得系统通知权限',
              ),
              value: _settings.value.notificationEnabled,
              onChanged: _busy || _settings.readOnly || !reminders.supported
                  ? null
                  : _setReminders,
            ),
            if (reminders.error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ErrorNotice(
                  message: reminders.error!,
                  onRetry: _busy ? null : () => _run(reminders.initialize),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy || !reminders.supported
                        ? null
                        : _requestPermission,
                    icon: const Icon(Icons.security_outlined),
                    label: const Text('申请通知权限'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy || !reminders.supported
                        ? null
                        : _testReminder,
                    icon: const Icon(Icons.notification_add_outlined),
                    label: const Text('发送测试通知'),
                  ),
                ],
              ),
            ),
            if (plans.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text('暂无提醒')),
            for (final plan in plans)
              ListTile(
                title: Text(plan.title),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_localTimestamp(plan.when)} 提醒\n截止 ${plan.deadlineDescription}',
                    ),
                    Text(plan.statusLabel),
                    if (plan.needsRetry)
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _run(reminders.initialize),
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试安排提醒'),
                      ),
                  ],
                ),
                onTap: () => _openNotice(context, widget.services, plan.id),
                trailing: IconButton(
                  tooltip: '取消${plan.title} · ${plan.deadlineDescription}的提醒',
                  onPressed: _busy
                      ? null
                      : () => _run(
                          () => reminders.cancel(
                            plan.id,
                            occurrenceId: plan.occurrenceId,
                          ),
                          success: '提醒已取消',
                        ),
                  icon: const Icon(Icons.alarm_off_outlined),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _themeSection() => _Section(
    '外观',
    child: RadioGroup<String>(
      groupValue: _settings.value.darkMode,
      onChanged: (value) {
        if (value != null) _run(() => _settings.setTheme(value));
      },
      child: Card(
        child: Column(
          children: [
            for (final choice in const [
              ('auto', '跟随系统', Icons.brightness_auto_outlined),
              ('light', '浅色模式', Icons.light_mode_outlined),
              ('dark', '深色模式', Icons.dark_mode_outlined),
            ])
              RadioListTile<String>(
                value: choice.$1,
                enabled: !_busy && !_settings.readOnly,
                title: Text(choice.$2),
                secondary: Icon(choice.$3),
              ),
            if (widget.dynamicColorAvailable)
              SwitchListTile(
                secondary: const Icon(Icons.palette_outlined),
                title: const Text('使用系统动态配色'),
                subtitle: const Text('跟随 Android 系统调色板；关闭后使用 NotifAI 配色。'),
                value: _settings.value.dynamicColor,
                onChanged: _busy || _settings.readOnly
                    ? null
                    : (enabled) =>
                          _run(() => _settings.setDynamicColor(enabled)),
              ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    body: _PageBody(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          _summary(),
          const SizedBox(height: 24),
          if (_operationBusy)
            const LinearProgressIndicator(semanticsLabel: '正在保存或处理操作'),
          if (_operationError != null)
            ErrorNotice(
              message: _operationError!,
              onRetry: _busy || _retryAction == null
                  ? null
                  : () => _run(_retryAction!, success: _retrySuccess),
            ),
          if (_settings.error != null) ErrorNotice(message: _settings.error!),
          if (_settings.profileReady && _settings.readOnly)
            const ErrorNotice(message: '设置由新版应用创建，目前只读。请升级应用后再修改。'),
          if (widget.services.account case final account?)
            _Section(
              '账号与同步',
              description:
                  '登录可同步订阅、屏蔽词、收藏、置顶和标签。重要标记、已读记录、外观和提醒仅保存在本机，账号与游客互不影响。',
              child: AccountPanel(
                account: account,
                disabled: _operationBusy,
                allowLogin: !_settings.accountMode,
              ),
            ),
          AccountPrivacySection(
            services: widget.services,
            onExport: widget.services.actions.exportAccount,
          ),
          if (widget.services.recommendations case final recommendations?)
            RecommendationSettingsSection(controller: recommendations),
          _Section('订阅与身份', child: _subscriptions()),
          _workspace(),
          _Section(
            '重要通知',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _importantOpen = !_importantOpen),
                  icon: Icon(
                    _importantOpen ? Icons.expand_less : Icons.expand_more,
                  ),
                  label: Text(
                    '${_importantOpen ? '收起' : '展开'}（${_settings.value.importantIds.length}）',
                  ),
                ),
                if (_importantOpen)
                  SavedNotices(services: widget.services, important: true),
              ],
            ),
          ),
          _folderSection(),
          _readingSection(),
          _backupSection(),
          _reminderSection(),
          _themeSection(),
          _Section(
            '关于 NotifAI',
            description: '校园通知聚合与 AI 摘要。重要安排请以来源官网原文为准。',
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.feedback_outlined),
                title: const Text('意见反馈'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : _showFeedback,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _FeedbackDialog extends StatefulWidget {
  const _FeedbackDialog({required this.actions});

  final PlatformActions actions;

  @override
  State<_FeedbackDialog> createState() => _FeedbackDialogState();
}

class _FeedbackDialogState extends State<_FeedbackDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _copy() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.actions.copy(PlatformActions.feedbackEmail);
      if (mounted) showMessage(context, '邮箱已复制');
    } catch (error) {
      if (mounted) setState(() => _error = '复制邮箱失败，请重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mail() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.actions.feedback();
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _error = '无法打开邮件应用，请复制邮箱地址。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.email_outlined),
      title: const Text('邮件反馈'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('反馈邮箱'),
          const SizedBox(height: 12),
          SelectableText(
            PlatformActions.feedbackEmail,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(color: colors.primary, fontWeight: FontWeight.bold),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(error, style: TextStyle(color: colors.error)),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.tonal(
          onPressed: _busy ? null : _copy,
          child: const Text('复制邮箱'),
        ),
        FilledButton(onPressed: _busy ? null : _mail, child: const Text('发邮件')),
      ],
    );
  }
}
