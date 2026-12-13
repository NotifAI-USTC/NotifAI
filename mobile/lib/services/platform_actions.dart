import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/parser.dart' as html;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/models.dart';
import '../state/user_settings.dart';
import '../ui/deadline_picker.dart';
import 'ics.dart';
import 'runtime_platform.dart';

class PlatformActionException implements Exception {
  const PlatformActionException(this.message);
  final String message;
  @override
  String toString() => message;
}

enum _ShareAction { system, link, content, text, qr, calendar }

class PlatformActions {
  PlatformActions({required String webBaseUrl})
    : this._(webBaseUrl, isHarmonyOS);

  @visibleForTesting
  PlatformActions.forHarmonyOS({required String webBaseUrl})
    : this._(webBaseUrl, true);

  PlatformActions._(String webBaseUrl, this._harmonyOS) {
    final uri = _httpUri(webBaseUrl);
    if (uri.scheme != 'https' || uri.hasQuery || uri.hasFragment) {
      throw const PlatformActionException('公开网页地址必须是不含查询参数和片段的 HTTPS 地址');
    }
    _webBase = uri.replace(
      path: uri.path.endsWith('/') ? uri.path : '${uri.path}/',
    );
  }

  late final Uri _webBase;
  final bool _harmonyOS;
  static const _harmonyChannel = MethodChannel('notifai/platform_actions');
  static const _oversizeBackup = PlatformActionException('偏好文件不能超过 5 MiB');
  static const feedbackEmail = 'cuijunxi@mail.ustc.edu.cn';

  static Uri _httpUri(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !['http', 'https'].contains(uri.scheme) ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(value)) {
      throw const PlatformActionException('链接地址无效，仅允许不含账号密码的 HTTP / HTTPS 链接');
    }
    return uri;
  }

  String _noticeUrl(Notice notice) {
    if (!isValidNoticeId(notice.id)) {
      throw const PlatformActionException('通知编号无效，无法分享');
    }
    return _webBase
        .replace(fragment: '/detail/${Uri.encodeComponent(notice.id)}')
        .toString();
  }

  Rect _shareOrigin([Rect? origin]) {
    if (origin != null && origin.width > 0 && origin.height > 0) return origin;
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    return Rect.fromLTWH(size.width / 2, size.height / 2, 1, 1);
  }

  String shareText(Notice notice) => [
    '【通知】${notice.title}',
    '【摘要】${notice.aiSummary}',
    '【来源】${notice.source}',
    '【发布时间】${publishDateLabel(notice.publishDate)}',
    if (notice.deadlineOccurrences.isNotEmpty)
      for (final stage in notice.deadlineOccurrences) '【截止】${stage.description}'
    else if (notice.deadline != null)
      '【截止】${notice.deadline}',
    '',
    '【链接】${_noticeUrl(notice)}',
  ].join('\n');

  Future<void> shareNotice(Notice notice, {Rect? origin}) async {
    try {
      final text = shareText(notice);
      final anchor = _shareOrigin(origin);
      if (_harmonyOS) {
        final ratio = WidgetsBinding
            .instance
            .platformDispatcher
            .views
            .first
            .devicePixelRatio;
        await _harmonyChannel.invokeMethod<void>('shareText', {
          'text': text,
          'title': notice.title,
          'left': anchor.left * ratio,
          'top': anchor.top * ratio,
          'width': anchor.width * ratio,
          'height': anchor.height * ratio,
        });
        return;
      }
      // A dismissed sheet is not an error. Even a successful result only means
      // a destination was selected, not that the recipient received anything.
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: notice.title,
          sharePositionOrigin: anchor,
        ),
      );
    } on PlatformException catch (error) {
      throw PlatformActionException('无法打开系统分享：${error.message ?? error.code}');
    }
  }

  Future<void> showShareOptions(BuildContext context, Notice notice) async {
    final box = context.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    final action = await showModalBottomSheet<_ShareAction>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '分享通知',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              for (final option in <(_ShareAction, IconData, String)>[
                (_ShareAction.system, Icons.share_outlined, '系统分享'),
                (_ShareAction.link, Icons.link, '复制链接'),
                (_ShareAction.content, Icons.content_copy, '复制通知内容'),
                (_ShareAction.text, Icons.text_snippet_outlined, '复制分享文本'),
                (_ShareAction.qr, Icons.qr_code_2, '显示二维码'),
                if (notice.hasDeadline || notice.publishDate != null)
                  (
                    _ShareAction.calendar,
                    Icons.event_available_outlined,
                    '添加到系统日历',
                  ),
              ])
                ListTile(
                  leading: Icon(option.$2),
                  title: Text(option.$3),
                  onTap: () => Navigator.pop(sheetContext, option.$1),
                ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case _ShareAction.calendar:
        final stages = notice.deadlineOccurrences;
        final stage = stages.length > 1
            ? await pickDeadline(context, stages)
            : stages.firstOrNull;
        if (stage == null && stages.isNotEmpty) return;
        await addCalendarEvent(
          CalendarEntry(
            id: notice.id,
            title: notice.title,
            source: notice.source,
            publishDate: notice.publishDate,
            deadline: notice.deadline,
            deadlineOccurrences: stages,
            revision: notice.revision,
          ),
          date: stage?.date ?? notice.deadline ?? notice.publishDate!,
          occurrenceId: stage?.occurrenceId,
        );
        return;
      case _ShareAction.system:
        await shareNotice(notice, origin: origin);
      case _ShareAction.link:
        await copy(_noticeUrl(notice));
      case _ShareAction.content:
        final content = html.parse(notice.cleanContent).body?.text.trim() ?? '';
        await copy(
          [
            notice.title,
            '',
            notice.aiSummary,
            if (content.isNotEmpty) ...['', content],
            '',
            '来源: ${notice.source}',
            '发布时间: ${publishDateLabel(notice.publishDate)}',
            if (notice.deadlineOccurrences.isNotEmpty)
              for (final stage in notice.deadlineOccurrences)
                '截止事项: ${stage.description}'
            else if (notice.deadline != null)
              '截止日期: ${notice.deadline}',
          ].join('\n'),
        );
      case _ShareAction.text:
        await copy(shareText(notice));
      case _ShareAction.qr:
        final url = _noticeUrl(notice);
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('扫描二维码查看通知'),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 280,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(notice.title),
                    const SizedBox(height: 16),
                    Semantics(
                      label: '通知网页二维码，下方提供可选择的完整链接',
                      image: true,
                      child: ColoredBox(
                        color: Colors.white,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: QrImageView(
                            data: url,
                            size: 220,
                            backgroundColor: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SelectableText(url),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
    }
    if (context.mounted &&
        action != _ShareAction.system &&
        action != _ShareAction.qr) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已复制到剪贴板')));
    }
  }

  Future<void> openUrl(String value, {bool trusted = false}) async {
    final uri = _httpUri(value);
    if (trusted && (uri.scheme != 'https' || !isTrustedNoticeHost(uri.host))) {
      throw const PlatformActionException('原文链接必须来自中国科学技术大学或 LUG 的 HTTPS 网站');
    }
    // External applications only: attachments never execute inside our app,
    // and arbitrary custom schemes / credentials are never forwarded.
    await _openExternal(uri, '无法打开链接，请检查是否安装了可用的浏览器或阅读器');
  }

  Future<void> openAccountAuthentication(String value) async {
    final uri = _httpUri(value);
    // url_launcher's Android in-app mode may fall back to WebView. SSO must not.
    if (!_harmonyOS &&
        defaultTargetPlatform == TargetPlatform.android &&
        await const MethodChannel('notifai/oidc')
                .invokeMethod<bool>('openCustomTab', uri.toString()) ==
            true) {
      return;
    }
    await _openExternal(uri, '无法打开统一身份认证页面');
  }

  Future<void> _openExternal(Uri uri, String failure) async {
    if (_harmonyOS) {
      try {
        await _harmonyChannel.invokeMethod<void>(
          'openExternal',
          uri.toString(),
        );
        return;
      } on PlatformException {
        // Do not surface the external URL (which may contain SSO state).
        throw PlatformActionException(failure);
      }
    }
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw PlatformActionException(failure);
    }
  }

  Future<void> copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException catch (error) {
      throw PlatformActionException('复制失败：${error.message ?? error.code}');
    }
  }

  Future<void> exportPreferences(UserSettings settings) async {
    final bytes = utf8.encoder.convert(settings.exportBackup());
    if (bytes.length > maxPreferenceBytes) throw _oversizeBackup;
    await _saveDocument(
      fileName: 'notifai-settings-${dateOnly(DateTime.now())}.json',
      bytes: bytes,
      mimeType: 'application/json',
      dialogTitle: '导出偏好设置',
    );
  }

  Future<void> importPreferences(UserSettings settings) async {
    final bytes = await _pickPreferenceBytes();
    if (bytes == null) return;
    if (bytes.isEmpty) throw const PlatformActionException('偏好文件为空');
    String json;
    try {
      json = utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      throw const PlatformActionException('偏好文件必须为有效的 UTF-8 编码');
    }
    if (json.startsWith('\uFEFF')) json = json.substring(1);
    await settings.importBackup(json);
  }

  Future<Uint8List?> _pickPreferenceBytes() async {
    if (_harmonyOS) {
      try {
        final bytes = await _harmonyChannel.invokeMethod<Uint8List>(
          'pickPreferences',
          maxPreferenceBytes,
        );
        if (bytes != null && bytes.length > maxPreferenceBytes) {
          throw _oversizeBackup;
        }
        return bytes;
      } on PlatformException catch (error) {
        if (error.code == 'file_too_large') throw _oversizeBackup;
        throw PlatformActionException(
          '无法读取偏好文件：${error.message ?? error.code}',
        );
      }
    }
    final file = await FilePicker.pickFile(
      dialogTitle: '导入 NotifAI 偏好设置',
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (file == null) return null;
    final knownLength = file.lengthSync();
    if (knownLength != null && knownLength > maxPreferenceBytes) {
      throw _oversizeBackup;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.readAsByteStream()) {
      if (bytes.length + chunk.length > maxPreferenceBytes) {
        throw _oversizeBackup;
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  /// Native drafts only support all-day events. Preserve explicit instants via
  /// single-event ICS rather than silently dropping the minute or a sibling.
  Future<void> addCalendarEvent(
    CalendarEntry entry, {
    required String date,
    String? occurrenceId,
  }) async {
    final matches = entry.events().where(
      (event) =>
          event.date == date &&
          (occurrenceId == null ||
              event.occurrence?.occurrenceId == occurrenceId),
    );
    if (!isValidNoticeId(entry.id) ||
        entry.title.trim().isEmpty ||
        matches.length != 1) {
      throw const PlatformActionException('日历事项无效或未指定截止阶段');
    }
    final event = matches.single;
    final stage = event.occurrence;
    final day = parseDateOnly(date);
    final title = [
      event.deadline ? '截止' : '发布',
      ?stage?.label,
      ?stage?.audience,
      entry.title.trim(),
    ].join(' · ');
    Future<void> exportOne() => exportCalendar(
      [stage == null ? entry : entry.deadlinesOnly(selected: stage)],
      rangeStart: date,
      rangeEnd: date,
    );
    if (stage?.time != null) return exportOne();
    try {
      await const MethodChannel('notifai/desktop').invokeMethod<void>(
        'calendar',
        {
          'title': title,
          'date': date,
          'nextDate': dateOnly(DateTime(day.year, day.month, day.day + 1)),
          'link': _webBase.replace(fragment: '/detail/${entry.id}').toString(),
        },
      );
    } on MissingPluginException {
      await exportOne();
    } on PlatformException catch (error) {
      if (error.code != 'unavailable') {
        throw const PlatformActionException('无法打开系统日历，请检查设备日历设置');
      }
      await exportOne();
    }
  }

  Future<void> exportCalendar(
    List<CalendarEntry> entries, {
    required String rangeStart,
    required String rangeEnd,
  }) async {
    final content = buildCalendarIcs(
      entries,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
    );
    await _saveDocument(
      fileName: 'notifai-calendar-$rangeStart.ics',
      bytes: utf8.encoder.convert(content),
      mimeType: 'text/calendar',
      dialogTitle: '导出当前范围日历',
    );
  }

  Future<void> _saveDocument({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    required String dialogTitle,
  }) async {
    if (_harmonyOS) {
      try {
        await _harmonyChannel.invokeMethod<void>('saveDocument', {
          'name': fileName,
          'bytes': bytes,
        });
      } on PlatformException catch (error) {
        throw PlatformActionException('无法保存文件：${error.message ?? error.code}');
      }
      return;
    }
    await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
      dialogTitle: dialogTitle,
    );
  }

  Future<void> feedback() async {
    final uri = Uri(
      scheme: 'mailto',
      path: feedbackEmail,
      query: _harmonyOS
          ? 'subject=${Uri.encodeComponent('NotifAI 意见反馈')}'
          : null,
      queryParameters: _harmonyOS ? null : const {'subject': 'NotifAI 意见反馈'},
    );
    await _openExternal(uri, '未找到邮件应用，请发送邮件至 $feedbackEmail');
  }
}
