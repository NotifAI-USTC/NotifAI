part of 'app.dart';

class _TopRouteObserver extends NavigatorObserver {
  Route<dynamic>? current;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    current = topRoute;
  }
}

/// Ignores a deep-link identifier that is not a schedule occurrence ID.
String? _occurrenceId(String? value) =>
    value != null && RegExp(r'^[0-9a-f]{32}$').hasMatch(value) ? value : null;

/// One navigator owns back gestures and overlays, including after folding.
Future<void> openNoticeDetail(
  BuildContext context,
  AppServices services,
  String id, {
  Notice? preview,
  String? sessionId,
  String? actionId,
}) async {
  final navigator = Navigator.of(context);
  await navigator.push(
    _NoticeRoute(
      services,
      id,
      preview: preview,
      sessionId: _occurrenceId(sessionId),
      actionId: _occurrenceId(actionId),
      split:
          context.findAncestorWidgetOfExactType<_MainShell>() != null &&
          _panes(context) != null,
    ),
  );
}

({double left, double gap, double right})? _panes(BuildContext context) {
  final media = MediaQuery.of(context);
  final width = media.size.width;
  for (final feature in media.displayFeatures) {
    if (feature.type != DisplayFeatureType.hinge &&
        feature.type != DisplayFeatureType.fold) {
      continue;
    }
    final bounds = feature.bounds;
    if (bounds.height >= media.size.height * .8 &&
        bounds.left >= 360 &&
        width - bounds.right >= 360) {
      return (
        left: bounds.left,
        gap: bounds.width,
        right: width - bounds.right,
      );
    }
  }
  if (width < 960 || width <= media.size.height) return null;
  final left = (width * .45).clamp(430.0, 640.0);
  return (left: left, gap: 1.0, right: width - left - 1);
}

class _FoldSafeArea extends StatelessWidget {
  const _FoldSafeArea({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final obstructed = media.displayFeatures.any(
      (feature) =>
          (feature.type == DisplayFeatureType.hinge ||
              feature.type == DisplayFeatureType.fold) &&
          (feature.bounds.width >= media.size.width * .8 ||
              _panes(context) == null),
    );
    return obstructed
        ? DisplayFeatureSubScreen(anchorPoint: Offset.zero, child: child)
        : child;
  }
}

class _NoticeRoute extends PageRouteBuilder<void> {
  _NoticeRoute(
    AppServices services,
    this.id, {
    Notice? preview,
    String? sessionId,
    String? actionId,
    required bool split,
  }) : super(
         opaque: !split,
         pageBuilder: (context, animation, secondary) => Builder(
           builder: (context) {
             final media = MediaQuery.of(context);
             final panes = split ? _panes(context) : null;
             final account = services.account;
             final detail = DetailScreen(
               services: services,
               id: id,
               preview: preview,
               sessionId: sessionId,
               actionId: actionId,
               corrections: account == null
                   ? null
                   : AccountCorrectionApi(
                       account: account,
                       client: services.repository.httpClient,
                     ),
             );
             return Align(
               alignment: Alignment.centerRight,
               child: SizedBox(
                 width: panes?.right ?? media.size.width,
                 child: MediaQuery(
                   data: media.copyWith(
                     size: Size(
                       panes?.right ?? media.size.width,
                       media.size.height,
                     ),
                     displayFeatures: const [],
                   ),
                   child: detail,
                 ),
               ),
             );
           },
         ),
         transitionsBuilder: (context, animation, secondary, child) =>
             FadeTransition(opacity: animation, child: child),
         transitionDuration: const Duration(milliseconds: 180),
       );
  final String id;
  @override
  Widget buildModalBarrier() =>
      opaque ? super.buildModalBarrier() : const SizedBox.shrink();
}

class _QuickSearch extends StatefulWidget {
  const _QuickSearch({required this.services, this.initial = ''});
  final AppServices services;
  final String initial;
  @override
  State<_QuickSearch> createState() => _QuickSearchState();
}

class _QuickSearchState extends State<_QuickSearch> {
  late final _text = TextEditingController(text: widget.initial);
  Future<NoticePage>? _results;
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final keyword = _text.text.trim();
    if (keyword.isEmpty) return;
    setState(
      () => _results = widget.services.repository.list(
        NoticeQuery(keyword: keyword),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('快速搜索')),
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _text,
              autofocus: true,
              maxLength: 100,
              decoration: InputDecoration(
                labelText: '搜索全部公开通知',
                suffixIcon: IconButton(
                  tooltip: '搜索',
                  icon: const Icon(Icons.search),
                  onPressed: _submit,
                ),
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _submit(),
            ),
          ),
          if (_results != null)
            Expanded(
              child: FutureBuilder<NoticePage>(
                future: _results,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(
                      child: TextButton(
                        onPressed: _submit,
                        child: const Text('搜索失败，重试'),
                      ),
                    );
                  }
                  final items = snapshot.requireData.items;
                  if (items.isEmpty) return const Center(child: Text('没有找到通知'));
                  return ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final notice = items[index];
                      return ListTile(
                        title: Text(notice.title),
                        subtitle: Text(notice.source),
                        onTap: () => openNoticeDetail(
                          context,
                          widget.services,
                          notice.id,
                          preview: notice,
                        ),
                      );
                    },
                  );
                },
              ),
            ),
        ],
      ),
    ),
  );
}
