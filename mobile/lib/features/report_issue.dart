import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/notice_repository.dart';
import '../data/sources_api.dart';

/// Without a notice this is the public link suggestion form.
class ReportIssueForm extends StatelessWidget {
  const ReportIssueForm({
    super.key,
    required this.services,
    this.noticeId,
    this.revision,
    this.api,
  }) : assert(noticeId != null || revision == null);

  final AppServices services;
  final String? noticeId;
  final int? revision;
  final SourcesApi? api;

  @override
  Widget build(BuildContext context) => _IssueForm(
    key: ValueKey((services.repository, api, noticeId, revision)),
    owner: this,
  );
}

class _IssueForm extends StatefulWidget {
  const _IssueForm({required super.key, required this.owner});
  final ReportIssueForm owner;

  @override
  State<_IssueForm> createState() => _IssueFormState();
}

class _IssueFormState extends State<_IssueForm>
    with AutomaticKeepAliveClientMixin {
  final _form = GlobalKey<FormState>();
  final _input = TextEditingController();
  final _receipts = <IssueReceipt>[];
  late final _api =
      widget.owner.api ?? SourcesApi(widget.owner.services.repository);
  IssueKind _kind = IssueKind.incorrect;
  SourceIssue? _pending;
  bool _busy = false;
  String? _error, _status;

  bool get _link => widget.owner.noticeId == null;

  // Scrolling an embedded form off screen must not discard the withdrawal key.
  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _input.dispose();
    if (widget.owner.api == null) _api.close();
    super.dispose();
  }

  void _edited() {
    _pending = null;
    if (_status != null || _error != null) {
      setState(() => _status = _error = null);
    }
  }

  Future<void> _send([IssueReceipt? receipt]) async {
    if (_busy || (receipt == null && !_form.currentState!.validate())) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _status = _error = null;
    });
    try {
      if (receipt != null) {
        await _api.withdrawIssue(receipt);
        if (!mounted) return;
        _receipts.remove(receipt);
        _status = '已撤回提交内容。';
      } else {
        _pending ??= _link
            ? SourceIssue.link(_input.text)
            : SourceIssue.correction(
                noticeId: widget.owner.noticeId!,
                revision: widget.owner.revision,
                kind: _kind,
                note: _input.text,
              );
        final result = await _api.submitIssue(_pending!);
        if (!mounted) return;
        _receipts.insert(0, result);
        _pending = null;
        _form.currentState!.reset();
        _input.clear();
        _status = '已提交，等待人工核对。';
      }
    } on ApiException catch (error) {
      _error = switch (error.statusCode) {
        404 => '暂时找不到该记录。',
        409 => '记录已变化，请刷新后重试。',
        422 => '请检查提交内容后重试。',
        429 => '提交较多，请稍后再试。',
        _ => '反馈暂不可用，请稍后重试。',
      };
    } on DataValidationException {
      _error = '未能确认处理结果，请刷新后重试。';
    } on Exception {
      _error = '无法连接服务，请检查网络后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final content = Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_link) ...[
            const Text('支持学校官网或公众号公开短链接，提交后由人工审核。'),
            const SizedBox(height: 12),
            TextFormField(
              enabled: !_busy,
              controller: _input,
              onChanged: (_) => _edited(),
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              validator: SourceIssue.linkError,
              decoration: const InputDecoration(
                labelText: '公开原文链接（必填）',
                helperText: '使用 https:// 开头的文章地址，去掉 ? 参数和 # 片段。',
                helperMaxLines: 4,
                errorMaxLines: 5,
              ),
            ),
          ] else ...[
            Semantics(
              header: true,
              child: Text('报告失效、错误或重复', style: theme.textTheme.titleMedium),
            ),
            const SizedBox(height: 8),
            const Text('问题类型'),
            Wrap(
              spacing: 8,
              children: [
                for (final kind in IssueKind.values)
                  ChoiceChip(
                    label: Text(kind.label),
                    selected: _kind == kind,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    onSelected: _busy
                        ? null
                        : (selected) {
                            if (!selected) return;
                            _edited();
                            setState(() => _kind = kind);
                          },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _input,
              enabled: !_busy,
              onChanged: (_) => _edited(),
              maxLength: 300,
              maxLengthEnforcement: MaxLengthEnforcement.none,
              validator: SourceIssue.noteError,
              decoration: const InputDecoration(
                labelText: '补充说明（选填）',
                helperText: '请勿填写链接或个人信息。',
                helperMaxLines: 3,
                errorMaxLines: 3,
              ),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.tonal(
            onPressed: _busy ? null : _send,
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(_link ? '提交链接' : '提交纠错'),
          ),
          if (_busy) const LinearProgressIndicator(semanticsLabel: '正在处理'),
          if (_error ?? _status case final message?)
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: TextStyle(
                  color: _error == null
                      ? theme.colorScheme.primary
                      : theme.colorScheme.error,
                ),
              ),
            ),
          if (_receipts.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Text('回执仅在本页保留，离开后无法撤回。'),
            for (final item in _receipts)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('回执 ${item.id.substring(0, 8)}'),
                  TextButton(
                    onPressed: _busy ? null : () => _send(item),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: Text(
                      '撤回提交',
                      semanticsLabel: '撤回提交 ${item.id.substring(0, 8)}',
                    ),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
    if (!_link) return content;
    return ExpansionTile(
      maintainState: true,
      title: const Text('提交公开活动链接'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      children: [content],
    );
  }
}
