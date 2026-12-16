import 'dart:async';
import 'dart:ui' show DisplayFeatureType;

import 'package:app_links/app_links.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'data/local_store.dart';
import 'data/models.dart';
import 'data/notice_repository.dart';
import 'features/detail.dart';
import 'features/feed.dart';
import 'features/notice_correction.dart';
import 'features/organizer.dart';
import 'features/personal_tasks.dart';
import 'services/desktop_bridge.dart';
import 'services/notice_link.dart';
import 'services/platform_actions.dart';
import 'services/reminder_service.dart';
import 'services/runtime_platform.dart';
import 'state/account.dart';
import 'state/campus_preferences.dart';
import 'state/recommendations.dart';
import 'state/user_settings.dart';
import 'ui/harmony_design.dart';

part 'app_navigation.dart';

const defaultApiBase = String.fromEnvironment(
  'VITE_API_BASE_URL',
  defaultValue: 'https://api.notifai.top/api',
);
const defaultWebBase = String.fromEnvironment(
  'WEB_BASE_URL',
  defaultValue: 'https://notifai.top',
);

class AppServices {
  const AppServices({
    required this.store,
    required this.repository,
    required this.settings,
    required this.actions,
    required this.reminders,
    this.account,
    this.recommendations,
    this.campusPreferences,
  });
  final LocalStore store;
  final NoticeRepository repository;
  final UserSettings settings;
  final PlatformActions actions;
  final ReminderService reminders;
  final AccountController? account;
  final RecommendationController? recommendations;

  /// Shared by the subscription page, the detail page and discovery; tests may
  /// leave it null and get the neutral defaults.
  final CampusPreferencesController? campusPreferences;
}

final _lightTheme = _brandTheme(Brightness.light);
final _darkTheme = _brandTheme(Brightness.dark);

ThemeData appTheme(Brightness brightness) => isHarmonyOS
    ? harmonyTheme(brightness)
    : brightness == Brightness.dark
    ? _darkTheme
    : _lightTheme;

ThemeData _brandTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff4a6cf7),
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xffb7c4ff) : const Color(0xff3857db),
        secondary: dark ? const Color(0xff5ee0b3) : const Color(0xff087f5b),
      );
  return _themeFromScheme(scheme);
}

ThemeData _themeFromScheme(ColorScheme scheme) => ThemeData(
  useMaterial3: true,
  colorScheme: scheme,
  scaffoldBackgroundColor: scheme.surface,
  appBarTheme: AppBarTheme(
    backgroundColor: scheme.surface,
    foregroundColor: scheme.onSurface,
    centerTitle: false,
  ),
  inputDecorationTheme: const InputDecorationTheme(
    border: OutlineInputBorder(),
    alignLabelWithHint: true,
  ),
  visualDensity: VisualDensity.standard,
);

class NotifaiApp extends StatefulWidget {
  const NotifaiApp({
    super.key,
    required this.services,
    this.handleAppLinks = true,
  });
  final AppServices services;
  final bool handleAppLinks;
  @override
  State<NotifaiApp> createState() => _NotifaiAppState();
}

class _NotifaiAppState extends State<NotifaiApp> with WidgetsBindingObserver {
  var _navigator = GlobalKey<NavigatorState>();
  var _messenger = GlobalKey<ScaffoldMessengerState>();
  late int _profileVersion;
  int _tab = 0;
  StreamSubscription<Uri>? _links;
  final _pendingNotices = <String>[];
  var _top = _TopRouteObserver();
  final _externalDetails = <_NoticeRoute>[];
  DesktopBridge? _desktop;
  bool _deferHome = true;
  bool _navigationQueued = false;
  ({ThemeData light, ThemeData dark})? _wallpaperThemes;

  Future<void> _loadWallpaperThemes() async {
    if (kIsWeb ||
        isHarmonyOS ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final palette = await DynamicColorPlugin.getCorePalette();
      if (!mounted || palette == null) return;
      final light = palette.toColorScheme();
      final dark = palette.toColorScheme(brightness: Brightness.dark);
      if (_wallpaperThemes?.light.colorScheme == light &&
          _wallpaperThemes?.dark.colorScheme == dark) {
        return;
      }
      setState(() {
        _wallpaperThemes = (
          light: _themeFromScheme(light),
          dark: _themeFromScheme(dark),
        );
      });
    } on PlatformException {
      // Keep the usable palette (or the brand theme) if the platform read fails.
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.services.reminders.openedNotice.addListener(_notificationOpened);
    _profileVersion = widget.services.settings.profileVersion;
    widget.services.settings.addListener(_settingsChanged);
    _notificationOpened();
    unawaited(_loadWallpaperThemes());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.services.reminders.startTaskChecks(_showTaskReminder);
        widget.services.reminders.startDdlChecks(_showTaskReminder);
      }
    });
    if (widget.handleAppLinks) {
      _desktop = DesktopBridge(widget.services.repository, _desktopEntry);
      unawaited(_listenLinks());
    } else {
      _deferHome = _pendingNotices.isNotEmpty;
    }
  }

  Future<void> _listenLinks() async {
    final appLinks = AppLinks();
    final startup = _desktop!.start();
    Uri? initial;
    try {
      initial = await appLinks.getInitialLink();
      await startup;
      if (!mounted) return;
      if (initial != null &&
          _pendingNotices.isEmpty &&
          _externalDetails.isEmpty) {
        _linkOpened(initial);
      }
    } on Exception {
      if (mounted) _showError('通知链接无法读取');
    }
    if (!mounted) return;
    if (_pendingNotices.isEmpty && _externalDetails.isEmpty) {
      setState(() => _deferHome = false);
    }
    _links = appLinks.uriLinkStream.listen((uri) {
      // The plugin also emits the initial link as the first stream event.
      final alreadyHandled = uri == initial;
      initial = null;
      if (!alreadyHandled) _linkOpened(uri);
    }, onError: (Object error) => _showError('通知链接无法读取'));
  }

  void _desktopEntry(String entry) {
    if (!mounted) return;
    if (entry.startsWith('share:')) {
      final id = noticeIdFromShare(
        entry.substring(6),
        webBaseUrl: defaultWebBase,
      );
      if (id == null) {
        _showError('请分享一个有效的 NotifAI 通知链接。');
        return;
      }
      _queueNotice(id);
      return;
    }
    if (entry == 'search' || entry.startsWith('search:')) {
      final query = entry.length > 7 ? entry.substring(7) : '';
      if (query.length > 100 || RegExp(r'[\x00-\x1f\x7f]').hasMatch(query)) {
        return;
      }
      _pushEntry(
        (_) => _QuickSearch(services: widget.services, initial: query),
      );
    } else if (entry == 'calendar' || entry == 'favorites') {
      _openTab(entry == 'calendar' ? 1 : 2);
    } else {
      _showError('无法导入分享内容');
    }
  }

  void _pushEntry(WidgetBuilder builder) {
    final profile = _profileVersion;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || profile != _profileVersion) return;
      unawaited(
        _navigator.currentState?.push<void>(
          MaterialPageRoute<void>(builder: builder),
        ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _openTab(int index) {
    if (_navigator.currentState?.canPop() == true) {
      // A tab link over a detail, dialog or edit form must not pop that route.
      _pushEntry(
        (_) => StatefulBuilder(
          builder: (context, refresh) => _MainShell(
            services: widget.services,
            dynamicColorAvailable: _wallpaperThemes != null,
            index: index,
            onDestinationSelected: (selected) =>
                refresh(() => index = selected),
          ),
        ),
      );
      return;
    }
    setState(() {
      _deferHome = false;
      _tab = index;
    });
  }

  void _linkOpened(Uri uri) {
    if (isOidcReturnLink(uri)) {
      widget.services.account?.notifyOidcBrowserReturn();
      return;
    }
    if (uri.toString() == 'notifai://calendar' ||
        uri.toString() == 'notifai://search' ||
        uri.toString() == 'notifai://favorites') {
      _desktopEntry(uri.host);
      return;
    }
    final id = noticeIdFromUri(uri, webBaseUrl: defaultWebBase);
    if (id == null) {
      if (isWebsiteRootLink(uri, webBaseUrl: defaultWebBase)) {
        if (uri.fragment == '/search') {
          _desktopEntry('search');
        } else {
          _openTab(websiteTabIndex(uri));
        }
        return;
      }
      _showError('无法打开此通知链接。');
      return;
    }
    _queueNotice(id);
  }

  void _queueNotice(String id) {
    if (!isValidNoticeId(id)) return;
    if (_pendingNotices.lastOrNull != id) _pendingNotices.add(id);
    _flushNavigation();
  }

  void _notificationOpened() {
    final id = widget.services.reminders.openedNotice.value;
    if (id != null) {
      widget.services.reminders.openedNotice.value = null;
      _queueNotice(id);
    }
  }

  void _settingsChanged() {
    final version = widget.services.settings.profileVersion;
    if (version != _profileVersion) {
      // Detail, subscription and dialog routes may hold old account state.
      final active = _externalDetails
          .where((route) => route.isActive)
          .lastOrNull;
      if (active != null && _pendingNotices.isEmpty) {
        _pendingNotices.add(active.id);
      }
      _top = _TopRouteObserver();
      _externalDetails.clear();
      _profileVersion = version;
      _navigator = GlobalKey<NavigatorState>();
      _messenger = GlobalKey<ScaffoldMessengerState>();
    }
    _flushNavigation();
  }

  void _showError(String error) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _messenger.currentState?.showSnackBar(
          SnackBar(content: Text(error), showCloseIcon: true),
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _flushNavigation() {
    if (_pendingNotices.isEmpty || _navigationQueued) return;
    _navigationQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _navigationQueued = false;
      final navigator = _navigator.currentState;
      if (!mounted || navigator == null || _pendingNotices.isEmpty) return;
      final id = _pendingNotices.removeAt(0);
      _flushNavigation();
      if (_top.current case _NoticeRoute(id: final currentId)
          when currentId == id) {
        return;
      }
      final route = _NoticeRoute(
        widget.services,
        id,
        split:
            !_deferHome &&
            !navigator.canPop() &&
            _panes(navigator.context) != null,
      );
      _externalDetails.add(route);
      unawaited(
        navigator.push(route).then((_) {
          if (!mounted || !_externalDetails.remove(route)) return;
          if (_deferHome && _externalDetails.isEmpty) {
            setState(() => _deferHome = false);
          }
        }),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_loadWallpaperThemes());
      final account = widget.services.account;
      if (account != null) unawaited(account.checkSession());
      unawaited(widget.services.reminders.reconcile());
      unawaited(_desktop?.drain());
      unawaited(_desktop?.refreshWidget());
    }
  }

  void _showTaskReminder(String message) {
    _messenger.currentState?.showSnackBar(
      SnackBar(content: Text(message), showCloseIcon: true),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _links?.cancel();
    _desktop?.dispose();
    widget.services.reminders.stopDdlChecks();
    widget.services.reminders.stopTaskChecks();
    widget.services.reminders.openedNotice.removeListener(_notificationOpened);
    widget.services.settings.removeListener(_settingsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.services.settings,
    builder: (context, _) {
      final settings = widget.services.settings;
      final wallpaper = settings.value.dynamicColor ? _wallpaperThemes : null;
      return MaterialApp(
        title: 'NotifAI · 科大通知',
        debugShowCheckedModeBanner: false,
        navigatorKey: _navigator,
        navigatorObservers: [_top],
        scaffoldMessengerKey: _messenger,
        theme: wallpaper?.light ?? appTheme(Brightness.light),
        darkTheme: wallpaper?.dark ?? appTheme(Brightness.dark),
        themeMode: switch (settings.value.darkMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        // A launch link opens public detail before mounting the Home tab.
        home: _deferHome
            ? const SizedBox.expand()
            : _MainShell(
                key: ValueKey(_profileVersion),
                services: widget.services,
                dynamicColorAvailable: _wallpaperThemes != null,
                index: _tab,
                onDestinationSelected: (index) => setState(() => _tab = index),
              ),
        builder: (context, child) => Column(
          children: [
            if (settings.error != null)
              Material(
                color: Theme.of(context).colorScheme.errorContainer,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            settings.error!,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onErrorContainer,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭设置提示',
                          color: Theme.of(context).colorScheme.onErrorContainer,
                          onPressed: settings.clearError,
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(
              child: CallbackShortcuts(
                bindings: {
                  for (final modifier in [true, false])
                    SingleActivator(
                      LogicalKeyboardKey.keyK,
                      control: modifier,
                      meta: !modifier,
                    ): () =>
                        _desktopEntry('search'),
                },
                child: _FoldSafeArea(
                  child: isHarmonyOS && child != null
                      ? HarmonyDesignScope(child: child)
                      : child ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _MainShell extends StatefulWidget {
  const _MainShell({
    super.key,
    required this.services,
    required this.dynamicColorAvailable,
    required this.index,
    required this.onDestinationSelected,
  });
  final AppServices services;
  final bool dynamicColorAvailable;
  final int index;
  final ValueChanged<int> onDestinationSelected;

  @override
  State<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<_MainShell> {
  final _visited = <int>{};

  static const _destinations = [
    NavigationDestination(
      icon: Icon(Icons.home_outlined),
      selectedIcon: Icon(Icons.home),
      label: '首页',
    ),
    NavigationDestination(
      icon: Icon(Icons.calendar_month_outlined),
      selectedIcon: Icon(Icons.calendar_month),
      label: '日历',
    ),
    NavigationDestination(
      icon: Icon(Icons.star_border),
      selectedIcon: Icon(Icons.star),
      label: '收藏',
    ),
    NavigationDestination(
      icon: Icon(Icons.person_outline),
      selectedIcon: Icon(Icons.person),
      label: '我的',
    ),
  ];
  @override
  Widget build(BuildContext context) {
    final index = widget.index;
    final services = widget.services;
    final onDestinationSelected = widget.onDestinationSelected;
    _visited.add(index);
    final page = IndexedStack(
      index: index,
      children: [
        for (var tab = 0; tab < _destinations.length; tab++)
          if (_visited.contains(tab))
            TickerMode(
              enabled: tab == index,
              child: ExcludeFocus(
                excluding: tab != index,
                child: switch (tab) {
                  0 =>
                    services.settings.onboarded || services.settings.readOnly
                        ? FeedScreen(
                            services: services,
                            openTask: (context, task) =>
                                openPersonalTask(context, services, task),
                          )
                        : OnboardingScreen(services: services),
                  1 => CalendarScreen(services: services),
                  2 => FavoritesScreen(services: services),
                  _ => UserScreen(
                    services: services,
                    dynamicColorAvailable: widget.dynamicColorAvailable,
                    onOnboardingReset: () => onDestinationSelected(0),
                  ),
                },
              ),
            )
          else
            const SizedBox.shrink(),
      ],
    );
    final panes = _panes(context);
    final wide = (panes?.left ?? MediaQuery.sizeOf(context).width) >= 720;
    return Scaffold(
      body: Row(
        children: [
          Expanded(
            child: SafeArea(
              left: wide,
              right: wide,
              top: wide,
              bottom: wide,
              child: Row(
                children: [
                  if (wide) ...[
                    NavigationRail(
                      scrollable: true,
                      selectedIndex: index,
                      onDestinationSelected: onDestinationSelected,
                      labelType: NavigationRailLabelType.all,
                      destinations: [
                        for (final destination in _destinations)
                          NavigationRailDestination(
                            icon: destination.icon,
                            selectedIcon: destination.selectedIcon,
                            label: Text(destination.label),
                          ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                  ],
                  Expanded(key: const ValueKey('tab-content'), child: page),
                ],
              ),
            ),
          ),
          if (panes != null) ...[
            SizedBox(width: panes.gap),
            SizedBox(
              width: panes.right,
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.article_outlined,
                        size: 44,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '选择通知查看详情',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => _QuickSearch(services: services),
                          ),
                        ),
                        icon: const Icon(Icons.search),
                        label: const Text('快速搜索通知'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : Align(
              heightFactor: 1,
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: panes?.left ?? double.infinity,
                child: _bottomNavigation(index, onDestinationSelected),
              ),
            ),
    );
  }

  Widget _bottomNavigation(
    int index,
    ValueChanged<int> onDestinationSelected,
  ) => isHarmonyOS
      ? HarmonyTabBar(
          selectedIndex: index,
          onDestinationSelected: onDestinationSelected,
          destinations: _destinations,
        )
      : NavigationBar(
          selectedIndex: index,
          onDestinationSelected: onDestinationSelected,
          destinations: _destinations,
        );
}
