import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../data/models.dart';
import '../state/account.dart';

/// Correction kinds accepted by `POST /api/me/alerts/corrections`.
enum CorrectionType {
  deadline('截止日期错误'),
  summary('摘要错误'),
  category('分类错误'),
  source('来源失效'),
  content('正文缺失'),
  attachment('附件打不开'),
  duplicate('重复通知'),
  withdrawn('通知已撤销');

  const CorrectionType(this.label);

  final String label;
}

enum CorrectionStatus {
  pending('待审核'),
  reviewing('审核中'),
  resolved('已处理'),
  rejected('未采纳');

  const CorrectionStatus(this.label);

  final String label;
}

class NoticeCorrectionException implements Exception {
  const NoticeCorrectionException(this.code);

  final String code;

  @override
  String toString() => code;
}

const _network = NoticeCorrectionException('NETWORK');
const _invalidResponse = NoticeCorrectionException('INVALID_RESPONSE');
const _configuration = NoticeCorrectionException('CONFIGURATION');
const _maxResponseBytes = 1024 * 1024;
const _deadline = Duration(seconds: 8);
const _maxReports = 200;
const _maxRevision = 9007199254740991;
final _identifier = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$');
final _opaqueToken = RegExp(r'^[A-Za-z0-9_-]{43}$');
final _accountId = RegExp(r'^[a-f0-9]{32}$');
final _urlAuthority = RegExp(
  r'^[a-zA-Z][a-zA-Z0-9+.-]*://(?:[a-zA-Z0-9.-]+|\[[a-fA-F0-9:.]+\])(?::[0-9]+)?(?:/|$)',
);
const _loopbackHosts = {'localhost', '127.0.0.1', '::1', '[::1]'};
const _errorCodes = {
  'ALREADY_REPORTED',
  'NOTICE_VERSION_NOT_FOUND',
  'REPORT_LIMIT',
  'ACCOUNT_CHANGED',
  'AUTH_REQUIRED',
  'INVALID_INPUT',
};

/// One reviewable report of a wrong field in a specific notice revision.
class CorrectionReport {
  const CorrectionReport({
    required this.id,
    required this.noticeId,
    required this.revision,
    required this.type,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.description,
  });

  final String id;
  final String noticeId;
  final int revision;
  final CorrectionType type;
  final CorrectionStatus status;
  final String createdAt;
  final String updatedAt;
  final String? description;

  /// Strictly validates one `Report` row of the corrections contract.
  static CorrectionReport fromJson(Object? value, {required String noticeId}) {
    const invalid = DataValidationException('纠错记录格式无效');
    const requiredKeys = {
      'id',
      'noticeId',
      'revision',
      'type',
      'status',
      'createdAt',
      'updatedAt',
    };
    const allowedKeys = {...requiredKeys, 'description'};
    final record = validatedRecord(value);
    final id = record['id'];
    final revision = record['revision'];
    final type = record['type'];
    final status = record['status'];
    final description = record['description'];
    final createdAt = record['createdAt'];
    final updatedAt = record['updatedAt'];
    if (!record.keys.every(allowedKeys.contains) ||
        !record.keys.toSet().containsAll(requiredKeys) ||
        id is! String ||
        !_identifier.hasMatch(id) ||
        record['noticeId'] != noticeId ||
        revision is! int ||
        revision < 1 ||
        revision > _maxRevision ||
        type is! String ||
        CorrectionType.values.asNameMap()[type] == null ||
        status is! String ||
        CorrectionStatus.values.asNameMap()[status] == null ||
        createdAt is! String ||
        updatedAt is! String ||
        (description != null &&
            (description is! String || description.runes.length > 500))) {
      throw invalid;
    }
    return CorrectionReport(
      id: id,
      noticeId: noticeId,
      revision: revision,
      type: CorrectionType.values.asNameMap()[type]!,
      status: CorrectionStatus.values.asNameMap()[status]!,
      createdAt: createdAt,
      updatedAt: updatedAt,
      description: description as String?,
    );
  }
}

/// Session-bound corrections client. Implementations must never cache rows.
abstract class NoticeCorrectionApi {
  Future<List<CorrectionReport>> reports(String noticeId);

  Future<CorrectionReport> submit({
    required String noticeId,
    required int revision,
    required CorrectionType type,
    String? description,
  });
}

/// The wire implementation of `/api/me/alerts/corrections`.
class HttpNoticeCorrectionApi implements NoticeCorrectionApi {
  HttpNoticeCorrectionApi({
    required String baseUrl,
    required String webOrigin,
    required this.userId,
    required this.token,
    http.Client? client,
  }) : _base = _validatedBase(baseUrl),
       _origin = _validatedOrigin(webOrigin),
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  final String _base;
  final String _origin;

  /// The verified account this client is bound to.
  final String userId, token;
  final http.Client _client;
  final bool _ownsClient;
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsClient) _client.close();
  }

  static String _validatedBase(String value) {
    final text = value.trim();
    final uri = Uri.tryParse(text);
    if (text.isEmpty ||
        text.length > 512 ||
        RegExp(r'[\x00-\x20\x7f?#\\]').hasMatch(text) ||
        !_urlAuthority.hasMatch(text) ||
        uri == null ||
        !uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        !isValidHttpUri(uri) ||
        (uri.scheme != 'https' &&
            !(kDebugMode &&
                _loopbackHosts.contains(uri.host) &&
                uri.scheme == 'http'))) {
      throw _configuration;
    }
    return text.replaceFirst(RegExp(r'/+$'), '');
  }

  static String _validatedOrigin(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        !isValidHttpUri(uri) ||
        (uri.scheme != 'https' &&
            !(kDebugMode &&
                _loopbackHosts.contains(uri.host) &&
                uri.scheme == 'http'))) {
      throw _configuration;
    }
    return uri.origin;
  }

  @override
  Future<List<CorrectionReport>> reports(String noticeId) async {
    _checkCredentials();
    if (!_identifier.hasMatch(noticeId)) throw _invalidResponse;
    final value = await _request(
      'GET',
      '/me/alerts/corrections?noticeId=${Uri.encodeQueryComponent(noticeId)}',
    );
    if (value is! List || value.length > _maxReports) throw _invalidResponse;
    return [
      for (final item in value)
        CorrectionReport.fromJson(item, noticeId: noticeId),
    ];
  }

  @override
  Future<CorrectionReport> submit({
    required String noticeId,
    required int revision,
    required CorrectionType type,
    String? description,
  }) async {
    _checkCredentials();
    if (!_identifier.hasMatch(noticeId) ||
        revision < 1 ||
        revision > _maxRevision ||
        (description != null && description.runes.length > 500)) {
      throw const NoticeCorrectionException('INVALID_INPUT');
    }
    final value = await _request(
      'POST',
      '/me/alerts/corrections',
      body: {
        'noticeId': noticeId,
        'revision': revision,
        'type': type.name,
        'description': description,
      },
    );
    final report = CorrectionReport.fromJson(value, noticeId: noticeId);
    // The stored row must be the submitted revision and kind.
    if (report.revision != revision || report.type != type) {
      throw _invalidResponse;
    }
    return report;
  }

  void _checkCredentials() {
    if (_closed) throw _network;
    if (!_opaqueToken.hasMatch(token) || !_accountId.hasMatch(userId)) {
      throw const NoticeCorrectionException('AUTH_REQUIRED');
    }
  }

  Future<Object?> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final request = http.Request(method, Uri.parse('$_base$path'))
      ..followRedirects = false
      ..headers['Accept'] = 'application/json'
      ..headers['Cookie'] = 'notifai_session=$token'
      ..headers['X-NotifAI-Account'] = userId;
    // The backend rejects state-changing account routes without this origin.
    if (method != 'GET') request.headers['Origin'] = _origin;
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    final http.StreamedResponse response;
    final Uint8List bytes;
    try {
      final sent = await _client.send(request).timeout(_deadline);
      final builder = BytesBuilder(copy: false);
      await for (final chunk in sent.stream) {
        if (builder.length + chunk.length > _maxResponseBytes) {
          throw _invalidResponse;
        }
        builder.add(chunk);
      }
      response = sent;
      bytes = builder.takeBytes();
    } on NoticeCorrectionException {
      rethrow;
    } catch (_) {
      // Transport errors can carry request headers, including the session.
      throw _network;
    }
    if (response.statusCode >= 300 && response.statusCode < 400) {
      throw _invalidResponse;
    }
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw _invalidResponse;
    }
    if (response.statusCode != 200) {
      final code = value is Map<String, dynamic> ? value['detail'] : null;
      if (code is String && _errorCodes.contains(code)) {
        throw NoticeCorrectionException(code);
      }
      throw _invalidResponse;
    }
    return value;
  }
}

const _messages = {
  'ALREADY_REPORTED': '此版本已有同类反馈，请重新读取审核状态。',
  'NOTICE_VERSION_NOT_FOUND': '找不到此版本，请刷新通知。',
  'REPORT_LIMIT': '提交过于频繁，请稍后再试。',
  'ACCOUNT_CHANGED': '账号已切换，请刷新页面。',
  'AUTH_REQUIRED': '登录已过期，请重新登录。',
  'INVALID_INPUT': '请检查输入内容后重试。',
};

String correctionErrorMessage(Object error) =>
    error is NoticeCorrectionException && _messages.containsKey(error.code)
    ? _messages[error.code]!
    : '无法确认操作结果，请检查网络后重试。';

/// Follows the signed-in session at call time, so an account switch while a
/// notice is open never sends the previous account's token.
class AccountCorrectionApi implements NoticeCorrectionApi {
  AccountCorrectionApi({required this.account, required this.client});

  final AccountController account;
  final http.Client client;
  HttpNoticeCorrectionApi? _bound;

  NoticeCorrectionApi? _current() {
    final session = account.session;
    final bound = _bound;
    if (session == null) {
      bound?.close();
      _bound = null;
      return null;
    }
    if (bound != null &&
        bound.userId == session.userId &&
        bound.token == session.token) {
      return bound;
    }
    bound?.close();
    return _bound = HttpNoticeCorrectionApi(
      baseUrl: account.api.apiBase,
      webOrigin: account.api.webOrigin,
      userId: session.userId,
      token: session.token,
      client: client,
    );
  }

  @override
  Future<List<CorrectionReport>> reports(String noticeId) async =>
      await _current()?.reports(noticeId) ?? const [];

  @override
  Future<CorrectionReport> submit({
    required String noticeId,
    required int revision,
    required CorrectionType type,
    String? description,
  }) {
    final api = _current();
    if (api == null) {
      return Future.error(const NoticeCorrectionException('AUTH_REQUIRED'));
    }
    return api.submit(
      noticeId: noticeId,
      revision: revision,
      type: type,
      description: description,
    );
  }
}

/// Correction form for one notice revision. Hidden for guests and without a
/// session-bound [api].
class NoticeCorrectionSection extends StatefulWidget {
  const NoticeCorrectionSection({
    super.key,
    required this.account,
    required this.noticeId,
    required this.revision,
    this.api,
  });

  /// The account whose session authorizes corrections; guests see nothing.
  final AccountController? account;
  final String noticeId;
  final int? revision;
  final NoticeCorrectionApi? api;

  @override
  State<NoticeCorrectionSection> createState() =>
      _NoticeCorrectionSectionState();
}

class _NoticeCorrectionSectionState extends State<NoticeCorrectionSection> {
  final _description = TextEditingController();
  List<CorrectionReport> _reports = const [];
  CorrectionType? _type;
  String? _error, _message;
  bool _open = false, _busy = false;
  int _generation = 0;

  String? get _userId => widget.account?.user?.id;

  @override
  void initState() {
    super.initState();
    widget.account?.addListener(_accountChanged);
  }

  @override
  void didUpdateWidget(NoticeCorrectionSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      oldWidget.account?.removeListener(_accountChanged);
      widget.account?.addListener(_accountChanged);
    }
    if (oldWidget.noticeId != widget.noticeId ||
        oldWidget.revision != widget.revision ||
        oldWidget.api != widget.api) {
      _reset();
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.account?.removeListener(_accountChanged);
    _description.dispose();
    super.dispose();
  }

  void _accountChanged() {
    if (!mounted) return;
    if (_userId == null) _reset();
    setState(() {});
  }

  void _reset() {
    _generation++;
    _description.clear();
    _reports = const [];
    _type = null;
    _error = _message = null;
    _open = _busy = false;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || _userId == null || widget.revision == null) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _error = _message = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = correctionErrorMessage(error));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  void _toggle() {
    setState(() => _open = !_open);
    if (_open) unawaited(_read());
  }

  Future<void> _read() => _run(() async {
    final revision = widget.revision;
    final reports = await widget.api!.reports(widget.noticeId);
    if (!mounted) return;
    setState(() {
      _reports = [
        for (final report in reports)
          if (report.revision == revision) report,
      ];
    });
  });

  Future<void> _submit() => _run(() async {
    final type = _type;
    final revision = widget.revision;
    if (type == null || revision == null) return;
    final description = _description.text.trim();
    final report = await widget.api!.submit(
      noticeId: widget.noticeId,
      revision: revision,
      type: type,
      description: description.isEmpty ? null : description,
    );
    if (!mounted) return;
    setState(() {
      _reports = [
        report,
        for (final existing in _reports)
          if (existing.id != report.id) existing,
      ];
      _description.clear();
      _type = null;
      _message = '已提交，可在此查看审核状态。';
    });
  });

  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    // Guests never see the entry point; a missing client cannot submit.
    if (api == null || _userId == null) return const SizedBox.shrink();
    final revision = widget.revision;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            icon: Icon(_open ? Icons.expand_less : Icons.expand_more),
            label: const Text('通知纠错'),
            onPressed: _busy ? null : _toggle,
          ),
          if (_open) ...[
            if (revision == null)
              Semantics(
                liveRegion: true,
                child: Text(
                  '当前缓存缺少版本号，请联网刷新详情后再试。',
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '反馈对应第 $revision 版，由管理员审核。请勿填写个人敏感信息。',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              InputDecorator(
                decoration: const InputDecoration(labelText: '错误类型'),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<CorrectionType>(
                    value: _type,
                    isExpanded: true,
                    hint: const Text('请选择错误类型'),
                    items: [
                      for (final type in CorrectionType.values)
                        DropdownMenuItem(value: type, child: Text(type.label)),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _type = value),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _description,
                enabled: !_busy,
                maxLength: 500,
                maxLines: 2,
                decoration: const InputDecoration(labelText: '补充说明（选填）'),
              ),
              FilledButton(
                onPressed:
                    _type == null ||
                        _busy ||
                        _reports.any((report) => report.type == _type)
                    ? null
                    : _submit,
                child: const Text('提交纠错'),
              ),
              for (final report in _reports)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${report.type.label} · ${report.status.label}',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_message!, style: theme.textTheme.bodyMedium),
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _error!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _busy ? null : _read,
                        child: const Text('重新读取'),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }
}
