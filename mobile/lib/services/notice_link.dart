import '../data/models.dart';

bool _matchesWebsite(Uri uri, Uri web) =>
    web.scheme == 'https' &&
    web.host.isNotEmpty &&
    web.userInfo.isEmpty &&
    uri.userInfo.isEmpty &&
    uri.host == web.host &&
    !uri.hasQuery &&
    switch (uri.scheme) {
      'https' => uri.port == web.port,
      'http' => !web.hasPort && uri.port == 80,
      _ => false,
    };

String _prefix(Uri web) => web.path.endsWith('/')
    ? web.path.substring(0, web.path.length - 1)
    : web.path;

bool _matchesBasePath(Uri uri, Uri web) {
  final base = _prefix(web);
  return uri.path == base || uri.path == '$base/';
}

bool isWebsiteRootLink(Uri uri, {required String webBaseUrl}) {
  final web = Uri.tryParse(webBaseUrl);
  return web != null &&
      _matchesWebsite(uri, web) &&
      _matchesBasePath(uri, web) &&
      const {
        '',
        '/',
        '/calendar',
        '/favorites',
        '/user',
        '/search',
      }.contains(uri.fragment);
}

int websiteTabIndex(Uri uri) => switch (uri.fragment) {
  '/calendar' => 1,
  '/favorites' => 2,
  '/user' => 3,
  _ => 0,
};

String? noticeIdFromUri(Uri uri, {required String webBaseUrl}) {
  if (uri.userInfo.isNotEmpty || uri.hasQuery) return null;
  if (uri.scheme == 'notifai' &&
      uri.host == 'detail' &&
      !uri.hasPort &&
      !uri.hasFragment) {
    final parts = uri.pathSegments;
    return parts.length == 1 && isValidNoticeId(parts.first)
        ? parts.first
        : null;
  }
  final web = Uri.tryParse(webBaseUrl);
  if (web == null || !_matchesWebsite(uri, web)) return null;
  final base = _prefix(web);
  final String path;
  if (uri.hasFragment) {
    if (!_matchesBasePath(uri, web)) return null;
    path = uri.fragment;
  } else {
    if (!uri.path.startsWith('$base/')) return null;
    path = uri.path.substring(base.length);
  }
  final parts = path.split('/');
  return parts.length == 3 &&
          parts.first.isEmpty &&
          const {'detail', 'n'}.contains(parts[1]) &&
          isValidNoticeId(parts.last)
      ? parts.last
      : null;
}

/// Shares are text, not navigation commands. Never resolve a URL found inside
/// another URL or permit Uri.parse to canonicalize traversal or credentials.
String? noticeIdFromShare(String text, {required String webBaseUrl}) {
  if (text.length > 16384 ||
      RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
          .hasMatch(text)) {
    return null;
  }
  final tokens = RegExp(r'(?:^|[\s【】（(])([a-zA-Z][\w+.-]*://[^\s）)]+)')
      .allMatches(text)
      .iterator;
  if (!tokens.moveNext()) return null;
  final raw = tokens.current[1]!;
  if (tokens.moveNext() ||
      raw.length > 2048 ||
      RegExp(r'[%@\\?]|/\.{1,2}/').hasMatch(raw)) {
    return null;
  }
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.scheme != 'https' || uri.toString() != raw) {
    return null;
  }
  return noticeIdFromUri(uri, webBaseUrl: webBaseUrl);
}
