import '../data/models.dart';

bool _matchesWebsite(Uri uri, Uri web) =>
    web.scheme == 'https' &&
    uri.userInfo.isEmpty &&
    uri.host == web.host &&
    switch (uri.scheme) {
      'https' => uri.port == web.port,
      'http' => !web.hasPort && uri.port == 80,
      _ => false,
    };

bool _matchesBasePath(Uri uri, Uri web) {
  final base = web.path.endsWith('/')
      ? web.path.substring(0, web.path.length - 1)
      : web.path;
  return uri.path == base || uri.path == '$base/';
}

bool isWebsiteRootLink(Uri uri, {required String webBaseUrl}) {
  final web = Uri.tryParse(webBaseUrl);
  return web != null && _matchesWebsite(uri, web) && _matchesBasePath(uri, web);
}

int websiteTabIndex(Uri uri) => switch (uri.fragment) {
  '/calendar' => 1,
  '/favorites' => 2,
  '/user' => 3,
  _ => 0,
};

String? noticeIdFromUri(Uri uri, {required String webBaseUrl}) {
  if (uri.userInfo.isNotEmpty) return null;
  List<String> segments;
  if (uri.scheme == 'notifai' &&
      uri.host == 'detail' &&
      !uri.hasQuery &&
      !uri.hasFragment) {
    segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    return segments.length == 1 && isValidNoticeId(segments.first)
        ? segments.first
        : null;
  }
  final web = Uri.tryParse(webBaseUrl);
  if (web == null || !_matchesWebsite(uri, web)) return null;
  if (uri.fragment.isNotEmpty) {
    if (!_matchesBasePath(uri, web)) return null;
    final fragment = Uri.tryParse(uri.fragment);
    if (fragment == null || fragment.hasAuthority || fragment.hasQuery) {
      return null;
    }
    segments = fragment.pathSegments.where((part) => part.isNotEmpty).toList();
  } else {
    segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    final prefix = web.pathSegments.where((part) => part.isNotEmpty).toList();
    if (segments.length < prefix.length ||
        List.generate(
          prefix.length,
          (i) => segments[i] == prefix[i],
        ).contains(false)) {
      return null;
    }
    segments = segments.skip(prefix.length).toList();
  }
  if (segments.length != 2 ||
      !{'detail', 'n'}.contains(segments.first) ||
      !isValidNoticeId(segments.last)) {
    return null;
  }
  return segments.last;
}
