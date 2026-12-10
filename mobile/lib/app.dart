import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'data/local_store.dart';
import 'data/notice_repository.dart';
import 'features/detail.dart';
import 'features/feed.dart';
import 'features/organizer.dart';
import 'services/notice_link.dart';
import 'services/platform_actions.dart';
import 'services/reminder_service.dart';
import 'services/runtime_platform.dart';
import 'state/account.dart';
import 'state/recommendations.dart';
import 'state/user_settings.dart';
import 'ui/harmony_design.dart';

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
  });
  final LocalStore store;
  final NoticeRepository repository;
  final UserSettings settings;
  final PlatformActions actions;
  final ReminderService reminders;
  final AccountController? account;
  final RecommendationController? recommendations;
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
  String? _pendingNotice;
  ({String id, Route<void> route})? _externalDetail;
  bool _deferHome = true;
  bool _navigationQueued = false;
  ({ThemeData light, ThemeData dark})? _wallpaperThemes;

  Future<void> _loadWallpaperThemes() async {
    if (kIsWeb || isHarmonyOS || defaultTargetPlatform != TargetPlatform.android) {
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
    if (widget.handleAppLinks) {
      unawaited(_listenLinks());
    } else {
      _deferHome = _pendingNotice != null;
    }
  }

  Future<void> _listenLinks() async {
    final appLinks = AppLinks();
    Uri? initial;
    try {
      initial = await appLinks.getInitialLink();
      if (!mounted) return;
      if (initial != null &&
          _pendingNotice == null &&
          _externalDetail == null) {
        _linkOpened(initial);
      }
    } catch (e) {
      if (mounted) _showError('通知链接无法读取：$e');
    }
    if (!mounted) return;
    if (_pendingNotice == null && _externalDetail == null) {
      setState(() => _deferHome = false);
    }
    _links = appLinks.uriLinkStream.listen((uri) {
      // The plugin also emits the initial link as the first stream event.
      final alreadyHandled = uri == initial;
      initial = null;
      if (!alreadyHandled) _linkOpened(uri);
    }, onError: (Object error) => _showError('通知链接无法读取：$error'));
  }

  void _linkOpened(Uri uri) {
    if (isOidcReturnLink(uri)) {
      widget.services.account?.notifyOidcBrowserReturn();
      return;
    }
    final id = noticeIdFromUri(uri, webBaseUrl: defaultWebBase);
    if (id == null) {
      if (isWebsiteRootLink(uri, webBaseUrl: defaultWebBase)) {
        _pendingNotice = null;
        setState(() {
          _deferHome = false;
          _tab = websiteTabIndex(uri);
        });
        _navigator.currentState?.popUntil((route) => route.isFirst);
        return;
      }
      _showError('无法识别或不可信的通知链接');
      return;
    }
    _pendingNotice = id;
    _flushNavigation();
  }

  void _notificationOpened() {
    final id = widget.services.reminders.openedNotice.value;
    if (id != null) {
      _pendingNotice = id;
      widget.services.reminders.openedNotice.value = null;
      _flushNavigation();
    }
  }

  void _settingsChanged() {
    final version = widget.services.settings.profileVersion;
    if (version != _profileVersion) {
      // Detail, subscription and dialog routes may hold old account state.
      if (_externalDetail case (:final id, :final route) when route.isActive) {
        _pendingNotice ??= id;
      }
      _externalDetail = null;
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
    if (_pendingNotice == null || _navigationQueued) return;
    _navigationQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _navigationQueued = false;
      final navigator = _navigator.currentState;
      final id = _pendingNotice;
      if (!mounted || navigator == null || id == null) return;
      _pendingNotice = null;
      if (_externalDetail case (id: final currentId, :final route)
          when id == currentId && route.isCurrent) {
        return;
      }
      final route = MaterialPageRoute<void>(
        builder: (_) => DetailScreen(services: widget.services, id: id),
      );
      _externalDetail = (id: id, route: route);
      unawaited(
        navigator.push(route).then((_) {
          if (!mounted || _externalDetail?.route != route) return;
          _externalDetail = null;
          if (_deferHome) setState(() => _deferHome = false);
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
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _links?.cancel();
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
                              color: Theme.of(context).colorScheme.onErrorContainer,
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
              child: isHarmonyOS && child != null
                  ? HarmonyDesignScope(child: child)
                  : child ?? const SizedBox.shrink(),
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
                  0 => services.settings.onboarded || services.settings.readOnly
                      ? FeedScreen(services: services)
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
    final wide = MediaQuery.sizeOf(context).width >= 720;
    return Scaffold(
      body: SafeArea(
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
      bottomNavigationBar: wide
          ? null
          : _bottomNavigation(index, onDestinationSelected),
    );
  }

  Widget _bottomNavigation(int index, ValueChanged<int> onDestinationSelected) =>
      isHarmonyOS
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
