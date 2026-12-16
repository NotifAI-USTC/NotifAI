import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/account_api.dart';
import '../state/account.dart';
import '../state/cloud_merge.dart';

export 'account_privacy.dart' show AccountPrivacySection;

class AccountPanel extends StatefulWidget {
  const AccountPanel({
    super.key,
    required this.account,
    this.disabled = false,
    this.allowLogin = true,
  });

  final AccountController account;
  final bool disabled;
  final bool allowLogin;

  @override
  State<AccountPanel> createState() => _AccountPanelState();
}

class _AccountPanelState extends State<AccountPanel> {
  bool _working = false;
  String? _error;
  MergeSide? _side;
  int? _sideRevision;

  AccountController get _account => widget.account;
  bool get _blocked => widget.disabled || _account.busy || _working;

  /// A side chosen for an older cloud version must not be reused silently.
  MergeSide? _sideFor(CloudConflict? conflict) =>
      conflict != null && _sideRevision == conflict.revision ? _side : null;

  Future<void> _run(
    Future<void> Function() action,
    String errorMessage, {
    String Function(Object error)? describe,
  }) async {
    if (_blocked) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() => _error = describe?.call(error) ?? errorMessage);
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _signOut() async {
    final user = _account.user;
    if (_account.hasUnsynced &&
        !await _confirm('退出登录？', '尚未同步的修改可能丢失。', '确认退出')) {
      return;
    }
    if (!mounted || user?.id != _account.user?.id) return;
    await _run(_account.signOut, '退出登录失败，请重试');
  }

  Future<void> _signOutLocally() async {
    final account = _account;
    final user = account.user;
    if (!await _confirm(
      '仅退出本机？',
      '只在本机退出，服务器上的登录仍有效。账号草稿会保留，并恢复游客设置。',
      '确认仅退出本机',
    )) {
      return;
    }
    if (!mounted || account != _account || user != account.user) return;
    await _run(account.signOutLocally, '未能保存草稿或清除本机会话，请检查设备存储后重试。');
  }

  Future<void> _overwrite() async {
    final user = _account.user;
    if (!await _confirm('覆盖云端设置？', '将用本机设置覆盖云端设置。', '确认覆盖')) {
      return;
    }
    if (!mounted ||
        user?.id != _account.user?.id ||
        _account.status != AccountStatus.conflict ||
        !_account.canOverwrite) {
      return;
    }
    await _run(_account.overwriteCloud, '覆盖云端设置失败，请重试');
  }

  Future<void> _useCloudVersion() async {
    final user = _account.user;
    if (!await _confirm('使用云端版本？', '将丢弃所有尚未同步的本机修改，改用云端设置。', '确认使用云端')) {
      return;
    }
    if (!mounted ||
        user?.id != _account.user?.id ||
        _account.status != AccountStatus.conflict) {
      return;
    }
    await _run(
      _account.useCloudVersion,
      '读取云端设置失败，请重试',
      describe: (error) =>
          error is AccountApiException && error.code == 'REVISION_CONFLICT'
          ? '云端设置已更新，请重新核对差异后再试。'
          : '读取云端设置失败，请重试',
    );
  }

  Future<void> _merge(CloudConflict conflict, MergeSide? side) async {
    final user = _account.user;
    final sideNote = side == null
        ? ''
        : '有冲突的项目以${side == MergeSide.local ? '本机' : '云端'}为准。';
    if (!await _confirm(
      '合并双方修改？',
      '将同步双方的新增、删除、重命名与移动操作。$sideNote确认已核对差异？',
      '确认合并',
    )) {
      return;
    }
    if (!mounted ||
        user?.id != _account.user?.id ||
        _account.status != AccountStatus.conflict) {
      return;
    }
    await _run(() async {
      if (!await _account.mergeConflict(conflict, side: side)) {
        throw StateError('stale');
      }
    }, '未能合并，云端版本或冲突选项已变化，请重新核对差异。');
  }

  Future<bool> _confirm(String title, String message, String label) async =>
      await showAdaptiveDialog<bool>(
        context: context,
        builder: (context) => AlertDialog.adaptive(
          title: Text(title),
          content: Text(message),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(label),
            ),
          ],
        ),
      ) ??
      false;

  void _openLogin() {
    setState(() => _error = null);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AccountLoginDialog(account: _account),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _account,
    builder: (context, _) {
      final user = _account.user;
      final status = _account.status;
      final conflict = status == AccountStatus.conflict
          ? _account.conflict
          : null;
      final side = _sideFor(conflict);
      final plan = conflict == null
          ? null
          : planCloudMerge(
              base: conflict.base,
              local: conflict.local,
              remote: conflict.remote,
              side: side,
            );
      final statusLabel = switch (status) {
        AccountStatus.guest => '游客模式',
        AccountStatus.checking => '正在检查登录状态…',
        AccountStatus.unavailable => '暂时无法连接账号服务',
        AccountStatus.loading => '正在读取云端偏好…',
        AccountStatus.synced => '偏好已同步',
        AccountStatus.saving => '正在同步偏好…',
        AccountStatus.dirty => '本机有未同步的修改',
        AccountStatus.conflict => '其他设备已更新云端偏好，请选择要保留的版本。',
      };
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (user != null) ...[
                Text(
                  user.displayName.trim().isEmpty
                      ? user.username ?? 'NotifAI 账号'
                      : user.displayName,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
              ],
              Semantics(liveRegion: true, child: Text(statusLabel)),
              if (_account.notice case final notice?) ...[
                const SizedBox(height: 8),
                Semantics(liveRegion: true, child: Text(notice)),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                _AccountError(error),
              ],
              if (_account.busy || _working) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(semanticsLabel: '正在处理账号操作'),
              ],
              const SizedBox(height: 12),
              if (status == AccountStatus.unavailable)
                OutlinedButton(
                  onPressed: _blocked
                      ? null
                      : () => _run(_account.restore, '检查登录状态失败，请重试'),
                  child: const Text('重新连接'),
                ),
              if (user == null &&
                  widget.allowLogin &&
                  status != AccountStatus.checking)
                FilledButton(
                  onPressed: _blocked ? null : _openLogin,
                  child: const Text('登录 NotifAI'),
                ),
              if (user != null) ...[
                if (status == AccountStatus.dirty)
                  FilledButton.tonal(
                    onPressed: _blocked
                        ? null
                        : () => _run(_account.retrySave, '同步失败，请重试'),
                    child: const Text('重试同步'),
                  ),
                if (status == AccountStatus.conflict) ...[
                  if (conflict != null) ...[
                    Text(
                      '与上次同步相比 · 云端版本 ${conflict.revision}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    for (final row in plan!.diffs) _FieldDiffTile(row: row),
                    if (plan.conflicts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      const Text('请选择冲突项的处理方式'),
                      Text(plan.conflicts.join('、')),
                      RadioGroup<MergeSide>(
                        groupValue: side,
                        onChanged: (value) {
                          if (_blocked) return;
                          setState(() {
                            _side = value;
                            _sideRevision = conflict.revision;
                          });
                        },
                        child: const Column(
                          children: [
                            RadioListTile<MergeSide>(
                              value: MergeSide.local,
                              title: Text('冲突项采用本机修改'),
                            ),
                            RadioListTile<MergeSide>(
                              value: MergeSide.remote,
                              title: Text('冲突项采用云端修改'),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      plan.overflow
                          ? '合并结果超出容量或引用无效。请调整设置，系统不会截断数据。'
                          : '合并会保留双方不冲突的修改，请先核对上方各项。',
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: _blocked || plan.settings == null
                          ? null
                          : () => _merge(conflict, side),
                      child: const Text('合并双方修改'),
                    ),
                  ] else
                    const Text('缺少上次同步的基线，无法逐项比较，请选择整份版本。'),
                  OutlinedButton(
                    onPressed: _blocked ? null : _useCloudVersion,
                    child: const Text('使用云端版本'),
                  ),
                  OutlinedButton(
                    onPressed: _blocked || !_account.canOverwrite
                        ? null
                        : _overwrite,
                    child: const Text('用本机版本覆盖'),
                  ),
                  if (!_account.canOverwrite)
                    FilledButton.tonal(
                      onPressed: _blocked
                          ? null
                          : () =>
                                _run(_account.refreshConflict, '读取云端设置失败，请重试'),
                      child: const Text('重试读取云端版本'),
                    ),
                ],
                if (status == AccountStatus.synced &&
                    _account.hasImportCandidate &&
                    !_account.hasUnsynced) ...[
                  const Text('云端暂无设置。可导入游客的订阅、收藏、置顶和标签等，保留原数据。重要标记和提醒不导入。'),
                  const SizedBox(height: 8),
                  FilledButton.tonal(
                    onPressed: _blocked
                        ? null
                        : () => _run(_account.importLocal, '导入失败，请重试'),
                    child: const Text('导入本机偏好'),
                  ),
                ],
                TextButton(
                  onPressed: _blocked ? null : _signOut,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  child: const Text('退出登录'),
                ),
              ],
              if (user != null || status == AccountStatus.unavailable)
                TextButton(
                  onPressed: _blocked ? null : _signOutLocally,
                  child: const Text('仅退出本机'),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _FieldDiffTile extends StatelessWidget {
  const _FieldDiffTile({required this.row});

  final FieldDiff row;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: Text(
      '${row.field} · 本机 ${row.local.length} 项，云端 ${row.remote.length} 项',
    ),
    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('本机：${row.local.isEmpty ? '未修改' : row.local.join('；')}'),
      const SizedBox(height: 4),
      Text('云端：${row.remote.isEmpty ? '未修改' : row.remote.join('；')}'),
    ],
  );
}

class _AccountError extends StatelessWidget {
  const _AccountError(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}

class _AccountLoginDialog extends StatefulWidget {
  const _AccountLoginDialog({required this.account});

  final AccountController account;

  @override
  State<_AccountLoginDialog> createState() => _AccountLoginDialogState();
}

class _AccountLoginDialogState extends State<_AccountLoginDialog> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _nickname = TextEditingController();
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<void> _browserReturns;
  String? _ssoProof;
  bool _needsNickname = false;
  AccountCapabilities? _capabilities;
  String? _error;
  bool _discovering = true;
  bool _submitting = false;
  bool _openingBrowser = false;
  bool _checkingSso = false;
  bool _checkOnResume = false;
  bool _returnedDuringLaunch = false;
  bool _showPassword = false;

  bool get _inProgress => _submitting || _openingBrowser || _checkingSso;
  bool get _blocked => _inProgress || widget.account.busy;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _resumeAuthentication);
    _browserReturns = widget.account.oidcBrowserReturns.listen((_) {
      _browserReturned();
    });
    _discover();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_browserReturns.cancel());
    _username.dispose();
    _password.dispose();
    _nickname.dispose();
    super.dispose();
  }

  Future<void> _discover() async {
    setState(() {
      _discovering = true;
      _error = null;
    });
    try {
      final capabilities = await widget.account.getCapabilities();
      if (mounted) setState(() => _capabilities = capabilities);
    } catch (error) {
      if (!mounted) return;
      final code = error is AccountApiException ? error.code : null;
      setState(
        () => _error = switch (code) {
          'ACCOUNTS_DISABLED' => '此服务未启用账号登录，可以继续使用游客模式。',
          'NETWORK' => '无法连接账号服务，请检查网络连接后重试。',
          _ => '账号登录暂不可用，请稍后重试。',
        },
      );
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Future<void> _submit() async {
    if (_blocked ||
        _capabilities?.hasPassword != true ||
        !_form.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.account.signIn(_username.text.trim(), _password.text);
      if (!mounted) return;
      TextInput.finishAutofillContext();
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      _password.clear();
      final code = error is AccountApiException ? error.code : null;
      setState(
        () => _error = switch (code) {
          'INVALID_CREDENTIALS' => '用户名或密码不正确',
          'LOGIN_RATE_LIMITED' => '尝试次数过多，请稍后再试',
          'INVALID_INPUT' => '请检查用户名和密码格式',
          'ACCOUNT_CHANGED' => '当前登录状态已改变，请重新登录',
          _ => '登录失败，请检查网络连接后重试',
        },
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _resetSso() {
    setState(() {
      _ssoProof = null;
      _needsNickname = false;
      _checkOnResume = false;
      _nickname.clear();
      _error = null;
    });
  }

  void _ssoFailed(AccountApiException error) {
    if (!mounted) return;
    setState(() {
      if (error.code == 'SSO_SIGNUP_REQUIRED') {
        _needsNickname = true;
        return;
      }
      if (const {
        'SSO_APP_EXPIRED',
        'SSO_ALREADY_REGISTERED',
        'ACCOUNT_CHANGED',
      }.contains(error.code)) {
        _ssoProof = null;
        _needsNickname = false;
        _checkOnResume = false;
      }
      _error = switch (error.code) {
        'SSO_APP_PENDING' => '请先完成校园认证，再继续登录。',
        'SSO_APP_EXPIRED' => '认证失败或已过期，请重新发起。',
        'SSO_ALREADY_REGISTERED' => '此身份已有账号，请重新发起登录。',
        'ACCOUNT_CHANGED' => '当前登录状态已改变，请重新登录。',
        'INVALID_INPUT' => '昵称须为 1–32 个字符，且不能含控制字符。',
        'LOGIN_RATE_LIMITED' => '尝试次数过多，请稍后再试。',
        'SSO_PROVIDER_UNAVAILABLE' ||
        'ACCOUNTS_DISABLED' => '此服务暂不支持 App 统一身份认证。',
        _ => '统一身份认证暂不可用，请检查网络后重试。',
      };
    });
  }

  void _resumeAuthentication() {
    if (_checkOnResume) _browserReturned();
  }

  void _browserReturned() {
    if (!mounted ||
        ModalRoute.isCurrentOf(context) != true ||
        _needsNickname ||
        _ssoProof == null) {
      return;
    }
    _checkOnResume = false;
    if (_openingBrowser) {
      _returnedDuringLaunch = true;
      return;
    }
    unawaited(_redeem());
  }

  Future<void> _sso() async {
    if (_blocked) return;
    if (_ssoProof != null) return _redeem();
    FocusScope.of(context).unfocus();
    setState(() {
      _openingBrowser = true;
      _error = null;
    });
    try {
      final flow = await widget.account.beginOidc();
      if (!mounted) return;
      _ssoProof = flow.proof;
      _checkOnResume = true;
      await widget.account.openOidcInBrowser(flow.browserUrl);
    } on AccountApiException catch (error) {
      _ssoFailed(error);
    } catch (_) {
      _ssoProof = null;
      _checkOnResume = false;
      if (mounted) setState(() => _error = '无法打开统一身份认证页面，请重试。');
    } finally {
      if (mounted) setState(() => _openingBrowser = false);
    }
    if (_returnedDuringLaunch) {
      _returnedDuringLaunch = false;
      if (mounted) await _redeem();
    }
  }

  Future<void> _redeem() async {
    final proof = _ssoProof;
    if (proof == null || _blocked) return;
    final nickname = _needsNickname ? _nickname.text.trim() : null;
    if (nickname != null && (nickname.isEmpty || nickname.runes.length > 32)) {
      setState(() => _error = '请输入 1–32 个字符的昵称');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _checkingSso = true;
      _checkOnResume = false;
      _error = null;
    });
    try {
      await widget.account.finishOidc(proof, nickname: nickname);
      if (mounted) Navigator.of(context).pop();
    } on AccountApiException catch (error) {
      _ssoFailed(error);
    } catch (_) {
      if (mounted) setState(() => _error = '统一身份认证暂不可用，请检查网络后重试。');
    } finally {
      if (mounted) setState(() => _checkingSso = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.account,
    builder: (context, _) => PopScope(
      canPop: !_blocked,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        title: const Text('登录 NotifAI'),
        content: SizedBox(
          width: 360,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_discovering) ...[
                const Text('正在检查可用的登录方式…'),
                const SizedBox(height: 8),
              ] else if (_capabilities?.hasPassword == true) ...[
                const Text('使用维护者分配的 NotifAI 账号，不要输入校园账号密码。'),
                const SizedBox(height: 16),
                AutofillGroup(
                  onDisposeAction: AutofillContextAction.cancel,
                  child: Form(
                    key: _form,
                    child: Column(
                      children: [
                        TextFormField(
                          controller: _username,
                          readOnly: _blocked,
                          autofillHints: const [AutofillHints.username],
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.next,
                          maxLength: 32,
                          decoration: const InputDecoration(
                            labelText: '用户名',
                            counterText: '',
                          ),
                          validator: (value) =>
                              value == null || value.trim().isEmpty
                              ? '请输入用户名'
                              : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _password,
                          readOnly: _blocked,
                          autofillHints: const [AutofillHints.password],
                          obscureText: !_showPassword,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          maxLength: 256,
                          onFieldSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: '密码',
                            counterText: '',
                            suffixIcon: IconButton(
                              tooltip: _showPassword ? '隐藏密码' : '显示密码',
                              onPressed: _blocked
                                  ? null
                                  : () => setState(
                                      () => _showPassword = !_showPassword,
                                    ),
                              icon: Icon(
                                _showPassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                              ),
                            ),
                          ),
                          validator: (value) =>
                              value == null || value.isEmpty ? '请输入密码' : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ] else if (_capabilities != null) ...[
                const Text('暂不支持密码登录。'),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                _AccountError(error),
              ],
              if (_discovering || _inProgress) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  semanticsLabel: _discovering
                      ? '正在检查登录方式'
                      : _submitting
                      ? '正在登录'
                      : '正在处理统一身份认证',
                ),
              ],
              if (_capabilities?.hasPassword == true) ...[
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _blocked ? null : _submit,
                  child: const Text('登录'),
                ),
              ],
              if (!_discovering && _capabilities == null)
                OutlinedButton(
                  onPressed: _blocked ? null : _discover,
                  child: const Text('重新检查登录方式'),
                ),
              if (_capabilities?.hasOidc == true) ...[
                const SizedBox(height: 16),
                if (_needsNickname)
                  TextField(
                    controller: _nickname,
                    readOnly: _blocked,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _sso(),
                    decoration: const InputDecoration(labelText: '账号昵称'),
                  )
                else if (_ssoProof != null)
                  const Text('在浏览器完成认证后返回 NotifAI。若未自动登录，可点「继续登录」。'),
                const Text('请在系统浏览器的校园认证页面输入校园密码，NotifAI 不会读取或保存。'),
                OutlinedButton(
                  onPressed: _blocked ? null : _sso,
                  child: Text(
                    _needsNickname
                        ? '创建账号并登录'
                        : _ssoProof == null
                        ? '使用统一身份认证'
                        : '继续登录',
                  ),
                ),
                if (_ssoProof != null)
                  TextButton(
                    onPressed: _blocked ? null : _resetSso,
                    child: const Text('重新发起认证'),
                  ),
              ],
              const SizedBox(height: 8),
              TextButton(
                onPressed: _blocked ? null : () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
