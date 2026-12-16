import 'dart:async';

import 'package:flutter/material.dart';

import '../data/account_api.dart';
import '../data/models.dart';
import '../state/recommendations.dart';
import 'common.dart';

const _settingsLoadError = '无法读取推荐设置，请重试。';
const _feedbackSaveError = '未能保存反馈，请重试。';

bool _needsSettings(RecommendationController controller) =>
    controller.signedIn &&
    controller.preferences == null &&
    !controller.settingsBusy &&
    controller.settingsError == null;

class RecommendationSettingsSection extends StatefulWidget {
  const RecommendationSettingsSection({super.key, required this.controller});

  final RecommendationController controller;

  @override
  State<RecommendationSettingsSection> createState() =>
      _RecommendationSettingsSectionState();
}

class _RecommendationSettingsSectionState
    extends State<RecommendationSettingsSection> {
  bool _hadPreferences = false;
  bool _confirmingOff = false;
  int _session = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(RecommendationSettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_changed);
    _session++;
    widget.controller.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final controller = widget.controller;
    final hasPreferences = controller.preferences != null;
    if (_hadPreferences && !hasPreferences) {
      _session++;
    }
    _hadPreferences = hasPreferences;
    if (!_needsSettings(controller)) return;
    scheduleMicrotask(() {
      if (mounted &&
          controller == widget.controller &&
          _needsSettings(controller)) {
        unawaited(controller.loadSettings());
      }
    });
  }

  Future<void> _changeEnabled(bool enabled) async {
    final controller = widget.controller;
    if (_confirmingOff || controller.settingsBusy) return;
    final session = _session;
    final generation = controller.preferences?.generation;
    if (!enabled) {
      _confirmingOff = true;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('关闭个性化推荐？'),
          content: const Text(
            '关闭后会清除此账号的兴趣反馈和不感兴趣的原因。'
            '这不会影响收藏、订阅、普通通知或截止提醒。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认关闭'),
            ),
          ],
        ),
      );
      _confirmingOff = false;
      if (!mounted ||
          confirmed != true ||
          session != _session ||
          generation != controller.preferences?.generation ||
          controller.settingsBusy) {
        return;
      }
    }
    await controller.setEnabled(enabled);
    if (mounted &&
        enabled &&
        session == _session &&
        controller.settingsError == null) {
      unawaited(controller.loadRecommendations());
    }
  }

  Future<void> _retryClose() async {
    if (widget.controller.settingsBusy) return;
    await widget.controller.setEnabled(false);
  }

  Future<void> _changeMode(bool strict) async {
    try {
      await widget.controller.setStrict(strict);
    } catch (_) {
      if (mounted) showMessage(context, '无法保存推荐范围，请检查设备存储后重试。');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      if (!controller.signedIn) return const SizedBox.shrink();
      final preferences = controller.preferences;
      final busy = controller.settingsBusy;
      return Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                '隐私与个性化',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Text(
                      '推荐依据：兴趣标记和已同步的收藏、订阅及筛选设置。不记录点击，不使用已读记录。\n'
                      '标为“不感兴趣”的通知不再推荐。关闭后会清除兴趣反馈及原因。',
                    ),
                  ),
                  if (preferences != null && !preferences.available)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        preferences.enabled
                            ? '个性化推荐暂不可用；仍可关闭并清除兴趣反馈。'
                            : '个性化推荐暂不可用。',
                      ),
                    ),
                  if (preferences != null)
                    SwitchListTile(
                      title: const Text('个性化通知推荐'),
                      value: preferences.enabled,
                      onChanged:
                          !busy &&
                              (preferences.available || preferences.enabled)
                          ? _changeEnabled
                          : null,
                    ),
                  if (controller.enabled)
                    SwitchListTile(
                      title: const Text('只推荐订阅范围内的通知'),
                      subtitle: const Text('来源和分类都要符合订阅设置。此选项只对本机上的这个账号生效。'),
                      value: controller.strict,
                      onChanged:
                          busy || controller.savingMode || !controller.enabled
                          ? null
                          : _changeMode,
                    ),
                  if (busy || controller.savingMode)
                    LinearProgressIndicator(
                      semanticsLabel: preferences == null
                          ? '正在读取推荐设置'
                          : '正在处理推荐设置',
                    ),
                  if (controller.settingsError != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      child:
                          controller.revokePending &&
                              preferences?.enabled == true
                          ? _RevokePendingNotice(
                              message: controller.settingsError!,
                              onRetry: busy ? null : _retryClose,
                            )
                          : ErrorNotice(
                              message: controller.settingsError!,
                              onRetry: busy
                                  ? null
                                  : () => controller.loadSettings(force: true),
                            ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// The server still reports recommendations as enabled after a failed opt-out.
class _RevokePendingNotice extends StatelessWidget {
  const _RevokePendingNotice({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Card.filled(
        color: scheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                message,
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
              if (onRetry != null)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSecondaryContainer,
                  ),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试关闭'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class RecommendationFeedbackActions extends StatefulWidget {
  const RecommendationFeedbackActions({
    super.key,
    required this.controller,
    required this.notice,
    required this.trailing,
    this.load = true,
  });

  final RecommendationController controller;
  final Notice notice;
  final bool load;
  final Widget trailing;

  @override
  State<RecommendationFeedbackActions> createState() =>
      _RecommendationFeedbackActionsState();
}

enum _FeedbackLoad { idle, loading, failed, ready }

typedef _FeedbackStatus = ({
  bool signedIn,
  bool enabled,
  String? generation,
  bool readingSettings,
  bool settingsError,
  RecommendationInterest? interest,
  bool saving,
});

class _RecommendationFeedbackActionsState
    extends State<RecommendationFeedbackActions> {
  late _FeedbackStatus _status;
  late bool _validNotice;
  _FeedbackLoad _load = _FeedbackLoad.idle;
  Future<void> Function()? _retrySave;
  int _generation = 0;

  _FeedbackStatus _readStatus() {
    final controller = widget.controller;
    final id = widget.notice.id;
    final needsPreferences = widget.load && controller.preferences == null;
    return (
      signedIn: controller.signedIn,
      enabled: controller.enabled,
      generation: controller.preferences?.generation,
      readingSettings: needsPreferences && controller.settingsBusy,
      settingsError: needsPreferences && controller.settingsError != null,
      interest: controller.interest(id),
      saving: controller.savingFeedback(id),
    );
  }

  @override
  void initState() {
    super.initState();
    _validNotice = isValidNoticeId(widget.notice.id);
    _status = _readStatus();
    widget.controller.addListener(_changed);
    _queueLoad();
  }

  @override
  void didUpdateWidget(RecommendationFeedbackActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controllerChanged = oldWidget.controller != widget.controller;
    if (controllerChanged) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    final noticeChanged = oldWidget.notice.id != widget.notice.id;
    if (noticeChanged) _validNotice = isValidNoticeId(widget.notice.id);
    if (controllerChanged || noticeChanged || oldWidget.load != widget.load) {
      _reset();
      _status = _readStatus();
      _queueLoad();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _reset() {
    _generation++;
    _load = _FeedbackLoad.idle;
    _retrySave = null;
  }

  void _changed() {
    final next = _readStatus();
    final scopeChanged =
        next.signedIn != _status.signedIn ||
        next.enabled != _status.enabled ||
        next.generation != _status.generation;
    if (next != _status) {
      setState(() {
        if (scopeChanged) _reset();
        if (next.interest != _status.interest) _retrySave = null;
        _status = next;
      });
    }
    if (widget.load && (scopeChanged || _needsSettings(widget.controller))) {
      _queueLoad();
    }
  }

  void _queueLoad() {
    if (!widget.load || !_validNotice) return;
    final generation = _generation;
    scheduleMicrotask(() {
      if (!mounted || generation != _generation) return;
      final controller = widget.controller;
      if (_needsSettings(controller)) {
        unawaited(controller.loadSettings());
      } else if (_status.enabled && _load == _FeedbackLoad.idle) {
        unawaited(_loadFeedback());
      }
    });
  }

  Future<void> _loadFeedback({bool force = false}) async {
    if (_load == _FeedbackLoad.loading) return;
    final generation = _generation;
    setState(() => _load = _FeedbackLoad.loading);
    var result = _FeedbackLoad.ready;
    try {
      await widget.controller.loadFeedback([widget.notice.id], force: force);
    } catch (_) {
      result = _FeedbackLoad.failed;
    }
    if (mounted && generation == _generation) {
      setState(() => _load = result);
    }
  }

  Future<void> _saveInterest(RecommendationInterest? interest) async {
    final controller = widget.controller;
    final id = widget.notice.id;
    if (!_status.enabled || controller.savingFeedback(id)) return;
    final generation = _generation;
    if (_retrySave != null) setState(() => _retrySave = null);
    try {
      await controller.saveFeedback(id, interest);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _retrySave = () => _saveInterest(interest));
      }
    }
  }

  Future<void> _openDismissal() {
    final controller = widget.controller;
    final notice = widget.notice;
    if (_retrySave != null) setState(() => _retrySave = null);
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DismissalDialog(controller: controller, notice: notice),
    );
  }

  Widget _layout({Widget? feedback, Widget? status}) {
    final controls = feedback == null
        ? Align(
            alignment: AlignmentDirectional.centerEnd,
            heightFactor: 1,
            child: widget.trailing,
          )
        : Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 4,
            children: [feedback, widget.trailing],
          );
    if (status == null) return controls;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [controls, status],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_status.signedIn || !_validNotice) return _layout();
    if (_status.settingsError) {
      return _layout(
        status: ErrorNotice(
          message: _settingsLoadError,
          onRetry: () => widget.controller.loadSettings(force: true),
        ),
      );
    }
    if (_status.readingSettings) {
      return _layout(
        status: const LinearProgressIndicator(semanticsLabel: '正在读取推荐设置'),
      );
    }
    if (!_status.enabled) return _layout();
    if (widget.load && _load == _FeedbackLoad.failed) {
      return _layout(
        status: ErrorNotice(
          message: '无法读取此通知的推荐反馈，请重试。',
          onRetry: () => _loadFeedback(force: true),
        ),
      );
    }
    if (widget.load && _load != _FeedbackLoad.ready) {
      return _layout(
        status: const LinearProgressIndicator(semanticsLabel: '正在读取推荐反馈'),
      );
    }
    final interested = _status.interest == RecommendationInterest.interested;
    final dismissed = _status.interest == RecommendationInterest.notInterested;
    final feedback = Wrap(
      spacing: 8,
      children: [
        IconButton(
          tooltip: interested ? '撤销感兴趣' : '感兴趣',
          isSelected: interested,
          icon: const Icon(Icons.thumb_up_outlined),
          selectedIcon: const Icon(Icons.thumb_up),
          onPressed: _status.saving
              ? null
              : () => _saveInterest(
                  interested ? null : RecommendationInterest.interested,
                ),
        ),
        IconButton(
          tooltip: dismissed ? '已标记不感兴趣' : '不感兴趣',
          isSelected: dismissed,
          icon: const Icon(Icons.thumb_down_outlined),
          selectedIcon: const Icon(Icons.thumb_down),
          style: dismissed
              ? IconButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                )
              : null,
          onPressed: _status.saving ? null : _openDismissal,
        ),
      ],
    );
    return _layout(
      feedback: feedback,
      status: _status.saving
          ? const LinearProgressIndicator(semanticsLabel: '正在保存推荐反馈')
          : _retrySave == null
          ? null
          : ErrorNotice(message: _feedbackSaveError, onRetry: _retrySave),
    );
  }
}

class _DismissalDialog extends StatefulWidget {
  const _DismissalDialog({required this.controller, required this.notice});

  final RecommendationController controller;
  final Notice notice;

  @override
  State<_DismissalDialog> createState() => _DismissalDialogState();
}

class _DismissalDialogState extends State<_DismissalDialog> {
  final _form = GlobalKey<FormState>();
  final _keyword = TextEditingController();
  final _keywordFocus = FocusNode();
  final _categories = <String>{};
  bool _source = false;
  bool _useKeyword = false;
  bool _other = false;
  bool _saving = false;
  bool _failed = false;
  bool _invalidated = false;
  late final String? _generation;

  @override
  void initState() {
    super.initState();
    _generation = widget.controller.preferences?.generation;
    widget.controller.addListener(_consentChanged);
    _consentChanged();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_consentChanged);
    _keyword.dispose();
    _keywordFocus.dispose();
    super.dispose();
  }

  void _consentChanged() {
    if (_invalidated ||
        (widget.controller.signedIn &&
            widget.controller.enabled &&
            _generation == widget.controller.preferences?.generation)) {
      return;
    }
    _invalidated = true;
    scheduleMicrotask(() {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    });
  }

  void _submit() {
    if (!_form.currentState!.validate()) {
      _keywordFocus.requestFocus();
      return;
    }
    unawaited(
      _save(
        RecommendationInterest.notInterested,
        reasons: RecommendationReasons(
          source: _source,
          categories: _categories.toList(growable: false),
          keyword: _useKeyword ? _keyword.text.trim() : null,
          other: _other,
        ),
      ),
    );
  }

  Future<void> _save(
    RecommendationInterest? interest, {
    RecommendationReasons? reasons,
  }) async {
    if (_saving || _invalidated) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.controller.saveFeedback(
        widget.notice.id,
        interest,
        reasons: reasons,
      );
    } catch (_) {
      if (mounted && !_invalidated) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
      return;
    }
    if (mounted && !_invalidated) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    final dismissed =
        widget.controller.interest(notice.id) ==
        RecommendationInterest.notInterested;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        constraints: const BoxConstraints(maxWidth: 520),
        title: const Text('为什么不感兴趣？'),
        content: Form(
          key: _form,
          child: SizedBox(
            width: 472,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dismissed
                      ? '可多选。提交后替换上次的原因。'
                      : '可多选。原因只用于推荐。下次刷新后，这条通知会从“关注”隐藏，仍可搜索。',
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text('来源：${normalizeSource(notice.source)}'),
                  value: _source,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _source = value!),
                ),
                if (notice.categories.isNotEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.only(top: 8, bottom: 4),
                    child: Text('分类'),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final category in notice.categories)
                        FilterChip(
                          label: Text(categoryNames[category] ?? category),
                          selected: _categories.contains(category),
                          onSelected: _saving
                              ? null
                              : (selected) {
                                  setState(() {
                                    if (selected) {
                                      _categories.add(category);
                                    } else {
                                      _categories.remove(category);
                                    }
                                  });
                                },
                        ),
                    ],
                  ),
                ],
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('某个关键词'),
                  value: _useKeyword,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _useKeyword = value!),
                ),
                if (_useKeyword)
                  TextFormField(
                    controller: _keyword,
                    focusNode: _keywordFocus,
                    enabled: !_saving,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(
                      labelText: '关键词',
                      helperText: '匹配标题或摘要，最多 80 个字符（表情可能占多个字符）。',
                      helperMaxLines: 3,
                      errorMaxLines: 3,
                    ),
                    validator: (value) {
                      // Dart String.length counts UTF-16 code units.
                      final length = value!.trim().length;
                      if (length == 0) return '请输入关键词。';
                      if (length > 80) return '关键词不能超过 80 个字符。';
                      return null;
                    },
                  ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('其他'),
                  value: _other,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _other = value!),
                ),
                if (_saving)
                  const LinearProgressIndicator(semanticsLabel: '正在保存推荐反馈'),
                if (_failed)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _feedbackSaveError,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 8,
                  overflowSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => _save(
                              dismissed
                                  ? null
                                  : RecommendationInterest.notInterested,
                            ),
                      child: Text(dismissed ? '撤销反馈' : '跳过原因'),
                    ),
                    FilledButton(
                      onPressed:
                          !_saving &&
                              (_source ||
                                  _categories.isNotEmpty ||
                                  _useKeyword ||
                                  _other)
                          ? _submit
                          : null,
                      child: const Text('提交'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
