import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:harmony_ui/harmony_ui.dart';

final _lightTokens = OhosThemeData.light(fontFamily: 'HarmonyOS Sans');
final _darkTokens = OhosThemeData.dark(fontFamily: 'HarmonyOS Sans');
final _harmonyLight = _buildHarmonyTheme(_lightTokens);
final _harmonyDark = _buildHarmonyTheme(_darkTokens);

ThemeData harmonyTheme(Brightness brightness) =>
    brightness == Brightness.dark ? _harmonyDark : _harmonyLight;

ThemeData _buildHarmonyTheme(OhosThemeData tokens) {
  final surface = tokens.cardColor;
  final page = tokens.backgroundColor;
  final accent = tokens.highlightTextColor;
  final primaryContainer = Color.alphaBlend(
    tokens.emphasizeSecondaryColor ??
        tokens.highlightColor.withValues(alpha: .2),
    surface,
  );
  final colors =
      ColorScheme.fromSeed(
        seedColor: tokens.highlightColor,
        brightness: tokens.brightness,
      ).copyWith(
        primary: accent,
        onPrimary: tokens.isDark ? Colors.black : tokens.onHighlightColor,
        primaryContainer: primaryContainer,
        onPrimaryContainer: Color.alphaBlend(
          tokens.textPrimaryColor,
          primaryContainer,
        ),
        surface: surface,
        surfaceContainerLowest: surface,
        surfaceContainerLow: page,
        surfaceContainer: tokens.compBackgroundGrayColor,
        surfaceContainerHigh: tokens.backgroundTertiaryColor,
        onSurface: Color.alphaBlend(tokens.textPrimaryColor, surface),
        onSurfaceVariant: Color.alphaBlend(tokens.textSecondaryColor, surface),
        outlineVariant: Color.alphaBlend(tokens.dividerColor, surface),
      );
  final typography = tokens.typography;
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    fontFamily: typography.fontFamily,
  );
  final text = base.textTheme.copyWith(
    displayLarge: typography.displayLarge,
    displayMedium: typography.displayMedium,
    headlineLarge: typography.headlineLarge,
    headlineMedium: typography.headlineMedium,
    headlineSmall: typography.headlineMedium,
    titleLarge: typography.titleLarge,
    titleMedium: typography.titleMedium,
    titleSmall: typography.titleSmall,
    bodyLarge: typography.bodyLarge,
    bodyMedium: typography.bodyMedium,
    bodySmall: typography.bodySmall,
    labelLarge: typography.labelLarge,
    labelMedium: typography.labelMedium,
    labelSmall: typography.labelSmall,
  );
  const cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(OhosGeometry.radiusLarge)),
  );
  const fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(OhosGeometry.radiusSearch)),
    borderSide: BorderSide.none,
  );
  return base.copyWith(
    scaffoldBackgroundColor: page,
    textTheme: text,
    splashFactory: NoSplash.splashFactory,
    highlightColor: tokens.interactivePressedColor,
    focusColor: tokens.interactiveFocusColor,
    hoverColor: tokens.interactiveHoverColor,
    appBarTheme: AppBarTheme(
      backgroundColor: page,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: text.titleLarge,
    ),
    cardTheme: CardThemeData(
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: cardShape,
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surfaceContainer,
      alignLabelWithHint: true,
      border: fieldBorder,
      focusedBorder: fieldBorder.copyWith(
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
      errorBorder: fieldBorder.copyWith(
        borderSide: BorderSide(color: colors.error),
      ),
      focusedErrorBorder: fieldBorder.copyWith(
        borderSide: BorderSide(color: colors.error, width: 2),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: const StadiumBorder(),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: tokens.popupColor,
      surfaceTintColor: Colors.transparent,
      shape: cardShape,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: tokens.popupColor,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(OhosGeometry.radiusLarge),
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: colors.surface,
      indicatorColor: colors.primaryContainer,
      selectedIconTheme: IconThemeData(color: colors.primary),
      selectedLabelTextStyle: text.labelMedium?.copyWith(color: colors.primary),
    ),
  );
}

class HarmonyDesignScope extends StatelessWidget {
  const HarmonyDesignScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => OhosTheme(
    data: Theme.brightnessOf(context) == Brightness.dark
        ? _darkTokens
        : _lightTokens,
    child: child,
  );
}

PreferredSizeWidget adaptivePageBar(
  BuildContext context, {
  required Widget title,
  List<Widget>? actions,
}) {
  final tokens = OhosTheme.maybeOf(context);
  if (tokens == null) return AppBar(title: title, actions: actions);

  final canPop = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
  final style = Theme.of(context).textTheme.titleLarge!;
  return OhosAppBar(
    title: Semantics(
      header: true,
      child: DefaultTextStyle.merge(
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: title,
      ),
    ),
    titleAlignment: OhosAppBarTitleAlignment.start,
    titlePadding: EdgeInsetsDirectional.only(
      start: canPop ? OhosGeometry.spaceXxs : OhosGeometry.spaceMd,
      end: OhosGeometry.spaceXs,
    ),
    height:
        (24 +
                MediaQuery.textScalerOf(context).scale(style.fontSize!) *
                    (style.height ?? 1.3))
            .clamp(56.0, double.infinity)
            .toDouble(),
    actions: actions,
    leading: canPop ? const BackButton() : null,
    automaticallyImplyLeading: false,
    systemOverlayStyle: tokens.isDark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark,
  );
}

/// A floating, safe-area-aware tab group following HarmonyOS bottom tab design.
class HarmonyTabBar extends StatelessWidget {
  const HarmonyTabBar({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tab = TextButton.styleFrom(
      foregroundColor: colors.onSurfaceVariant,
      minimumSize: const Size(48, 56),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const StadiumBorder(),
      textStyle: theme.textTheme.labelMedium,
    );
    final selectedTab = tab.copyWith(
      backgroundColor: WidgetStatePropertyAll(colors.primaryContainer),
      foregroundColor: WidgetStatePropertyAll(colors.onPrimaryContainer),
    );
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(
        OhosGeometry.spaceMd,
        OhosGeometry.spaceXs,
        OhosGeometry.spaceMd,
        OhosGeometry.spaceXs,
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: OhosLightMaterial(
            borderRadius: const BorderRadius.all(
              Radius.circular(OhosGeometry.radiusCapsule),
            ),
            palette: OhosLightPalette(surfaceTint: colors.surface),
            tintOpacity: .95,
            // The scaffold reserves space for the bar, so there is nothing to blur.
            effectTuning: const OhosLightEffectTuning(
              blurScale: 0,
              glowScale: .35,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(
                padding: const EdgeInsets.all(OhosGeometry.spaceXxs),
                child: Row(
                  children: [
                    for (var i = 0; i < destinations.length; i++)
                      Expanded(
                        child: Semantics(
                          selected: i == selectedIndex,
                          child: TextButton(
                            onPressed: () => onDestinationSelected(i),
                            style: i == selectedIndex ? selectedTab : tab,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ExcludeSemantics(
                                  child: IconTheme.merge(
                                    data: const IconThemeData(size: 22),
                                    child: destinations[i].icon,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  destinations[i].label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
