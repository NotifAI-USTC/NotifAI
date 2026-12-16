import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/models.dart';
import '../data/schedule_api.dart';
import '../state/user_settings.dart';
import 'ics.dart';
import 'runtime_platform.dart';

class PlatformActionException implements Exception {
  const PlatformActionException(this.message);
  final String message;
  @override
  String toString() => message;
}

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

  /// Public website root, without query or fragment.
  String get webBaseUrl => _webBase.toString();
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

  String noticeUrl(Notice notice) => _noticeUrl(notice);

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
    await shareMessage(
      title: notice.title,
      text: shareText(notice),
      origin: origin,
    );
  }

  /// Returns false when the system explicitly reports a dismissed share sheet.
  Future<bool> shareMessage({
    required String title,
    required String text,
    Rect? origin,
  }) async {
    try {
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
          'title': title,
          'left': anchor.left * ratio,
          'top': anchor.top * ratio,
          'width': anchor.width * ratio,
          'height': anchor.height * ratio,
        });
        return true;
      }
      // A dismissed sheet is not an error. Even a successful result only means
      // a destination was selected, not that the recipient received anything.
      final result = await SharePlus.instance.share(
        ShareParams(text: text, subject: title, sharePositionOrigin: anchor),
      );
      return result.status != ShareResultStatus.dismissed;
    } on PlatformException {
      throw PlatformActionException('无法打开系统分享。');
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
    } on PlatformException {
      throw PlatformActionException('复制失败，请重试。');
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
        throw PlatformActionException('无法读取备份文件，请重新选择。');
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
    List<ScheduleOpening> sessions = const [],
    String Function(ScheduleSession session)? sessionLink,
  }) async {
    final content = buildCalendarIcs(
      entries,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      sessions: sessions,
      sessionLink: sessionLink,
    );
    await _saveDocument(
      fileName: 'notifai-calendar-$rangeStart.ics',
      bytes: utf8.encoder.convert(content),
      mimeType: 'text/calendar',
      dialogTitle: '导出当前范围日历',
    );
  }

  /// Saves one activity session as its own calendar file.
  Future<void> exportSession(ScheduleOpening opening, {required String link}) =>
      exportCalendar(
        const [],
        rangeStart: opening.opening.date,
        rangeEnd: opening.opening.date,
        sessions: [opening],
        sessionLink: (_) => link,
      );

  /// Saves arbitrary calendar events, such as personal tasks and reminders.
  Future<void> exportEvents(
    List<IcsEvent> events, {
    required String fileName,
  }) async {
    await _saveDocument(
      fileName: fileName,
      bytes: utf8.encoder.convert(buildEventsIcs(events)),
      mimeType: 'text/calendar',
      dialogTitle: '导出日历文件',
    );
  }

  /// Saves the account data export. Returns false when the user cancels.
  Future<bool> exportAccount(Uint8List bytes) async {
    const fileName = 'notifai-account.json';
    if (_harmonyOS) {
      await _saveDocument(
        fileName: fileName,
        bytes: bytes,
        mimeType: 'application/json',
        dialogTitle: '导出账号数据',
      );
      return true;
    }
    final path = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: 'application/json',
      dialogTitle: '导出账号数据',
    );
    return path != null;
  }

  Future<void> saveShareImage({
    required String noticeId,
    required bool qr,
    required Uint8List bytes,
  }) => _saveDocument(
    fileName:
        'notifai-${qr ? 'qr' : 'card'}-${validatedNoticeId(noticeId)}.png',
    bytes: bytes,
    mimeType: 'image/png',
    dialogTitle: qr ? '保存二维码图片' : '下载分享卡片',
  );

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
      } on PlatformException {
        throw PlatformActionException('文件保存失败，请检查存储空间。');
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
