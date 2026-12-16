import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/account_api.dart';
import '../state/account.dart';

class AccountPrivacySection extends StatelessWidget {
  const AccountPrivacySection({
    super.key,
    required this.services,
    this.onExport,
  });

  final AppServices services;
  final Future<bool> Function(Uint8List bytes)? onExport;

  @override
  Widget build(BuildContext context) {
    final account = services.account;
    if (account == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) {
        final user = account.user;
        if (user == null ||
            !services.settings.profileReady ||
            services.settings.accountId != user.id) {
          return const SizedBox.shrink();
        }
        // Never reuse another login's list, notices or pending confirmation.
        return _PrivacyPanel(
          key: ObjectKey(user),
          account: account,
          user: user,
          save: onExport ?? services.actions.exportAccount,
        );
      },
    );
  }
}

String _localTime(DateTime time) => time.toLocal().toString().split('.').first;

class _PrivacyPanel extends StatefulWidget {
  const _PrivacyPanel({
    required super.key,
    required this.account,
    required this.user,
    required this.save,
  });
  final AccountController account;
  final AccountUser user;
  final Future<bool> Function(Uint8List bytes) save;

  @override
  State<_PrivacyPanel> createState() => _PrivacyPanelState();
}

class _PrivacyPanelState extends State<_PrivacyPanel> {
  List<DeviceSession>? _sessions;
  String? _notice;
  bool _working = false;

  bool get _active => mounted && widget.account.user == widget.user;
  bool get _busy => _working || widget.account.busy;

  Future<void> _run(Future<String?> Function() action, String failure) async {
    if (!_active || _busy) return;
    setState(() {
      _working = true;
      _notice = null;
    });
    String? notice;
    try {
      notice = await action();
    } on AccountApiException catch (error) {
      notice = switch (error.code) {
        'REAUTH_REQUIRED' => '请退出后重新登录，并在五分钟内申请删除。',
        'DELETE_CONFIRMATION_REQUIRED' => '确认已失效，请重新申请删除。',
        'ACCOUNT_UNSYNCED' => '请先完成云端同步，再申请删除。',
        _ => failure,
      };
    } catch (_) {
      notice = failure;
    } finally {
      if (_active) {
        setState(() {
          _working = false;
          _notice = notice;
        });
      }
    }
  }

  Future<String?> _export() async {
    final bytes = await widget.account.exportAccount();
    if (!_active) return null;
    try {
      return await widget.save(bytes) ? '账号数据已保存。' : '已取消导出。';
    } catch (_) {
      return '文件保存失败，请检查存储空间后重试。';
    }
  }

  Future<String?> _list() async {
    _sessions = await widget.account.listSessions();
    return null;
  }

  Future<String?> _revoke() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('注销其他会话？'),
        scrollable: true,
        content: const Text('其他设备需要重新登录。本机的当前会话将保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认注销其他会话'),
          ),
        ],
      ),
    );
    if (confirmed != true || !_active) return null;
    final count = await widget.account.revokeOthers();
    if (!_active) return null;
    final notice = '已注销 $count 个其他会话。';
    _sessions = null;
    try {
      await _list();
      return notice;
    } catch (_) {
      return '$notice会话列表刷新失败，请重试。';
    }
  }

  Future<String?> _delete() async {
    final account = widget.account;
    final user = widget.user;
    final expiresAt = await account.beginDelete();
    try {
      if (!mounted || account.user != user) return null;
      final confirmation = await showDialog<String>(
        context: context,
        builder: (_) =>
            _DeleteDialog(account: account, user: user, expiresAt: expiresAt),
      );
      if (confirmation != null && _active) {
        await account.deleteSelf(confirmation);
      }
      return null;
    } finally {
      if (account.user == user) account.cancelDelete();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unsynced = widget.account.hasUnsynced;
    return Card(
      child: ExpansionTile(
        title: const Text('隐私与账号数据'),
        leading: const Icon(Icons.manage_accounts_outlined),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('导出文件包含云端偏好、推荐反馈和登录会话等，不含密码和本机记录。请妥善保管。'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _busy ? null : () => _run(_export, '导出失败，请检查网络后重试。'),
                child: const Text('导出账号数据'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _run(_list, '无法读取登录会话，请重试。'),
                child: const Text('查看登录会话'),
              ),
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _run(_revoke, '无法确认注销结果，请刷新会话列表。'),
                child: const Text('注销其他会话'),
              ),
            ],
          ),
          if (_working || _notice != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(_working ? '正在处理…' : _notice!),
              ),
            ),
          if (_sessions case final sessions?) ...[
            if (sessions.isEmpty) const Text('暂无登录会话。'),
            for (final session in sessions) ...[
              const SizedBox(height: 12),
              Text(
                session.current ? '当前会话' : '其他会话',
                style: theme.textTheme.titleSmall,
              ),
              Text(
                '登录：${_localTime(session.createdAt)}\n到期：${_localTime(session.expiresAt)}',
              ),
            ],
          ],
          const Divider(height: 32),
          const Text('删除前建议先导出数据。请在登录后五分钟内申请删除。'),
          if (unsynced) const Text('请先完成云端同步，再申请删除。'),
          const SizedBox(height: 8),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            onPressed: _busy || unsynced
                ? null
                : () => _run(_delete, '无法确认删除结果，请检查网络后重试。'),
            child: const Text('删除本人账号'),
          ),
        ],
      ),
    );
  }
}

class _DeleteDialog extends StatefulWidget {
  const _DeleteDialog({
    required this.account,
    required this.user,
    required this.expiresAt,
  });
  final AccountController account;
  final AccountUser user;
  final DateTime expiresAt;

  @override
  State<_DeleteDialog> createState() => _DeleteDialogState();
}

class _DeleteDialogState extends State<_DeleteDialog> {
  late final Timer _timer;
  bool _expired = false;
  String _confirmation = '';

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.expiresAt.difference(DateTime.now()), () {
      setState(() => _expired = true);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.account,
    builder: (context, _) {
      final account = widget.account;
      final invalid = _expired || account.user != widget.user;
      final enabled =
          !invalid &&
          !account.busy &&
          !account.hasUnsynced &&
          _confirmation == 'DELETE';
      return AlertDialog(
        scrollable: true,
        title: const Text('删除本人账号？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '当前账号、云端偏好、反馈和会话将永久删除，订阅链接也将失效。此操作不可恢复，不影响学校统一身份账号或游客偏好。',
            ),
            const SizedBox(height: 12),
            Text(
              '账号：${widget.user.displayName}。请在 ${_localTime(widget.expiresAt)} 前确认。',
            ),
            const SizedBox(height: 12),
            const Text('输入 DELETE 确认永久删除'),
            TextField(
              enabled: !invalid,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: null,
              decoration: const InputDecoration(labelText: '确认词'),
              onChanged: (value) => setState(() => _confirmation = value),
            ),
            if (invalid || account.hasUnsynced)
              Semantics(
                liveRegion: true,
                child: Text(invalid ? '确认已失效，请重新申请删除。' : '请先完成云端同步，再申请删除。'),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: enabled
                ? () => Navigator.pop(context, _confirmation)
                : null,
            child: const Text('确认删除本人账号'),
          ),
        ],
      );
    },
  );
}
