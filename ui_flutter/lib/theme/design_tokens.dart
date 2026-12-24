import 'package:flutter/material.dart';

/// Design tokens modeled after Microsoft PC Manager's clean Fluent hierarchy.
/// Every color, spacing, radius, typography scale, and motion token is structured
/// for 1:1 binding to Figma Variables when a design system file is linked.
abstract final class TeleVaultTokens {
  // ---------------------------------------------------------------------------
  // Spacing Scale (Figma: spacing/*)
  // ---------------------------------------------------------------------------
  static const double space2 = 2;
  static const double space4 = 4;
  static const double space6 = 6;
  static const double space8 = 8;
  static const double space12 = 12;
  static const double space16 = 16;
  static const double space20 = 20;
  static const double space24 = 24;
  static const double space32 = 32;
  static const double space40 = 40;

  // Layout Chrome Dimensions
  static const double navRailWidth = 228;
  static const double navRailCompactWidth = 72;
  static const double titleBarHeight = 40;
  static const double cardPadding = 16;
  static const double sectionGap = 16;

  // ---------------------------------------------------------------------------
  // Corner Radii (Figma: radius/*)
  // ---------------------------------------------------------------------------
  static const double radiusXs = 4;
  static const double radiusSm = 6;
  static const double radiusMd = 8;
  static const double radiusLg = 12;
  static const double radiusXl = 16;
  static const double radiusPill = 999;

  // ---------------------------------------------------------------------------
  // Motion & Easing (Figma: motion/*)
  // ---------------------------------------------------------------------------
  static const Duration durationInstant = Duration(milliseconds: 100);
  static const Duration durationFast = Duration(milliseconds: 160);
  static const Duration durationNormal = Duration(milliseconds: 240);
  static const Duration durationSlow = Duration(milliseconds: 360);
  static const Duration durationShimmer = Duration(milliseconds: 1350);

  /// Fluent-style decelerate curve (fast start, crisp settle).
  static const Curve curveFluentDecelerate = Cubic(0.1, 0.9, 0.2, 1.0);
  static const Curve curveFluentStandard = Cubic(0.8, 0.0, 0.2, 1.0);

  // ---------------------------------------------------------------------------
  // Brand & Semantic Palette (Figma: color/brand/*, color/semantic/*)
  // ---------------------------------------------------------------------------
  static const Color brandPrimaryLight = Color(0xFF0067C0);
  static const Color brandPrimaryDark = Color(0xFF60CDFF);
  static const Color brandAccentTeal = Color(0xFF0099BC);

  static const Color semanticSuccessLight = Color(0xFF0F7B0F);
  static const Color semanticSuccessDark = Color(0xFF6CCB5F);
  static const Color semanticWarningLight = Color(0xFF9D5D00);
  static const Color semanticWarningDark = Color(0xFFFCE100);
  static const Color semanticDangerLight = Color(0xFFC42B1C);
  static const Color semanticDangerDark = Color(0xFFFF99A4);
  static const Color semanticInfoLight = Color(0xFF005FB8);
  static const Color semanticInfoDark = Color(0xFF60CDFF);

  // ---------------------------------------------------------------------------
  // Light Surface Tokens (Mica / PC Manager Light)
  // ---------------------------------------------------------------------------
  static const Color lightCanvasBase = Color(0xFFF3F6FA);
  static const Color lightNavSurface = Color(0xFFEBF0F7);
  static const Color lightCardSurface = Color(0xFFFFFFFF);
  static const Color lightCardElevated = Color(0xFFFAFCFF);
  static const Color lightCardStroke = Color(0xFFE0E6EE);
  static const Color lightDivider = Color(0xFFE6EBF2);
  static const Color lightTextPrimary = Color(0xFF1A1F29);
  static const Color lightTextSecondary = Color(0xFF5A6577);
  static const Color lightTextMuted = Color(0xFF8390A3);
  static const Color lightShimmerBase = Color(0xFFE7ECF3);
  static const Color lightShimmerHighlight = Color(0xFFF5F8FC);

  // ---------------------------------------------------------------------------
  // Dark Surface Tokens (Mica / PC Manager Dark)
  // ---------------------------------------------------------------------------
  static const Color darkCanvasBase = Color(0xFF1A1D24);
  static const Color darkNavSurface = Color(0xFF14171D);
  static const Color darkCardSurface = Color(0xFF232730);
  static const Color darkCardElevated = Color(0xFF2A2F3A);
  static const Color darkCardStroke = Color(0xFF333947);
  static const Color darkDivider = Color(0xFF2E3340);
  static const Color darkTextPrimary = Color(0xFFF3F5F8);
  static const Color darkTextSecondary = Color(0xFFB3BCCB);
  static const Color darkTextMuted = Color(0xFF7D8799);
  static const Color darkShimmerBase = Color(0xFF2A2F3A);
  static const Color darkShimmerHighlight = Color(0xFF363C4A);

  // ---------------------------------------------------------------------------
  // Typography Scale (Figma: typography/*)
  // ---------------------------------------------------------------------------
  static const String fontFamily = 'Segoe UI Variable';
  static const String fontFamilyMono = 'Cascadia Mono';

  static const TextStyle displayLarge = TextStyle(
    fontFamily: fontFamily,
    fontSize: 28,
    fontWeight: FontWeight.w600,
    height: 1.25,
    letterSpacing: -0.4,
  );

  static const TextStyle titleLarge = TextStyle(
    fontFamily: fontFamily,
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 1.3,
    letterSpacing: -0.2,
  );

  static const TextStyle titleMedium = TextStyle(
    fontFamily: fontFamily,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    height: 1.35,
  );

  static const TextStyle bodyMedium = TextStyle(
    fontFamily: fontFamily,
    fontSize: 13.5,
    fontWeight: FontWeight.w400,
    height: 1.45,
  );

  static const TextStyle caption = TextStyle(
    fontFamily: fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.w400,
    height: 1.35,
  );

  static const TextStyle metricNumber = TextStyle(
    fontFamily: fontFamily,
    fontSize: 24,
    fontWeight: FontWeight.w700,
    height: 1.15,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}

/// Theme extension allowing widgets to read semantic PC Manager tokens cleanly.
@immutable
class TeleVaultPalette extends ThemeExtension<TeleVaultPalette> {
  const TeleVaultPalette({
    required this.canvasBase,
    required this.navSurface,
    required this.cardSurface,
    required this.cardElevated,
    required this.cardStroke,
    required this.divider,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.brandPrimary,
    required this.accentTeal,
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
    required this.shimmerBase,
    required this.shimmerHighlight,
  });

  final Color canvasBase;
  final Color navSurface;
  final Color cardSurface;
  final Color cardElevated;
  final Color cardStroke;
  final Color divider;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color brandPrimary;
  final Color accentTeal;
  final Color success;
  final Color warning;
  final Color danger;
  final Color info;
  final Color shimmerBase;
  final Color shimmerHighlight;

  static const light = TeleVaultPalette(
    canvasBase: TeleVaultTokens.lightCanvasBase,
    navSurface: TeleVaultTokens.lightNavSurface,
    cardSurface: TeleVaultTokens.lightCardSurface,
    cardElevated: TeleVaultTokens.lightCardElevated,
    cardStroke: TeleVaultTokens.lightCardStroke,
    divider: TeleVaultTokens.lightDivider,
    textPrimary: TeleVaultTokens.lightTextPrimary,
    textSecondary: TeleVaultTokens.lightTextSecondary,
    textMuted: TeleVaultTokens.lightTextMuted,
    brandPrimary: TeleVaultTokens.brandPrimaryLight,
    accentTeal: TeleVaultTokens.brandAccentTeal,
    success: TeleVaultTokens.semanticSuccessLight,
    warning: TeleVaultTokens.semanticWarningLight,
    danger: TeleVaultTokens.semanticDangerLight,
    info: TeleVaultTokens.semanticInfoLight,
    shimmerBase: TeleVaultTokens.lightShimmerBase,
    shimmerHighlight: TeleVaultTokens.lightShimmerHighlight,
  );

  static const dark = TeleVaultPalette(
    canvasBase: TeleVaultTokens.darkCanvasBase,
    navSurface: TeleVaultTokens.darkNavSurface,
    cardSurface: TeleVaultTokens.darkCardSurface,
    cardElevated: TeleVaultTokens.darkCardElevated,
    cardStroke: TeleVaultTokens.darkCardStroke,
    divider: TeleVaultTokens.darkDivider,
    textPrimary: TeleVaultTokens.darkTextPrimary,
    textSecondary: TeleVaultTokens.darkTextSecondary,
    textMuted: TeleVaultTokens.darkTextMuted,
    brandPrimary: TeleVaultTokens.brandPrimaryDark,
    accentTeal: TeleVaultTokens.brandAccentTeal,
    success: TeleVaultTokens.semanticSuccessDark,
    warning: TeleVaultTokens.semanticWarningDark,
    danger: TeleVaultTokens.semanticDangerDark,
    info: TeleVaultTokens.semanticInfoDark,
    shimmerBase: TeleVaultTokens.darkShimmerBase,
    shimmerHighlight: TeleVaultTokens.darkShimmerHighlight,
  );

  @override
  TeleVaultPalette copyWith({
    Color? canvasBase,
    Color? navSurface,
    Color? cardSurface,
    Color? cardElevated,
    Color? cardStroke,
    Color? divider,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? brandPrimary,
    Color? accentTeal,
    Color? success,
    Color? warning,
    Color? danger,
    Color? info,
    Color? shimmerBase,
    Color? shimmerHighlight,
  }) {
    return TeleVaultPalette(
      canvasBase: canvasBase ?? this.canvasBase,
      navSurface: navSurface ?? this.navSurface,
      cardSurface: cardSurface ?? this.cardSurface,
      cardElevated: cardElevated ?? this.cardElevated,
      cardStroke: cardStroke ?? this.cardStroke,
      divider: divider ?? this.divider,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      brandPrimary: brandPrimary ?? this.brandPrimary,
      accentTeal: accentTeal ?? this.accentTeal,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      info: info ?? this.info,
      shimmerBase: shimmerBase ?? this.shimmerBase,
      shimmerHighlight: shimmerHighlight ?? this.shimmerHighlight,
    );
  }

  @override
  TeleVaultPalette lerp(covariant TeleVaultPalette? other, double t) {
    if (other == null) return this;
    return TeleVaultPalette(
      canvasBase: Color.lerp(canvasBase, other.canvasBase, t)!,
      navSurface: Color.lerp(navSurface, other.navSurface, t)!,
      cardSurface: Color.lerp(cardSurface, other.cardSurface, t)!,
      cardElevated: Color.lerp(cardElevated, other.cardElevated, t)!,
      cardStroke: Color.lerp(cardStroke, other.cardStroke, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      brandPrimary: Color.lerp(brandPrimary, other.brandPrimary, t)!,
      accentTeal: Color.lerp(accentTeal, other.accentTeal, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      info: Color.lerp(info, other.info, t)!,
      shimmerBase: Color.lerp(shimmerBase, other.shimmerBase, t)!,
      shimmerHighlight: Color.lerp(shimmerHighlight, other.shimmerHighlight, t)!,
    );
  }
}
