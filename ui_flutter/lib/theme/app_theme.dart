import 'package:flutter/material.dart';
import 'design_tokens.dart';

abstract final class TeleVaultTheme {
  static ThemeData light() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      fontFamily: TeleVaultTokens.fontFamily,
      scaffoldBackgroundColor: TeleVaultTokens.lightCanvasBase,
      colorScheme: const ColorScheme.light(
        primary: TeleVaultTokens.brandPrimaryLight,
        secondary: TeleVaultTokens.brandAccentTeal,
        surface: TeleVaultTokens.lightCardSurface,
        error: TeleVaultTokens.semanticDangerLight,
      ),
      cardTheme: CardThemeData(
        color: TeleVaultTokens.lightCardSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
          side: const BorderSide(color: TeleVaultTokens.lightCardStroke),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: TeleVaultTokens.lightDivider,
        thickness: 1,
      ),
      extensions: const [TeleVaultPalette.light],
    );
  }

  static ThemeData dark() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: TeleVaultTokens.fontFamily,
      scaffoldBackgroundColor: TeleVaultTokens.darkCanvasBase,
      colorScheme: const ColorScheme.dark(
        primary: TeleVaultTokens.brandPrimaryDark,
        secondary: TeleVaultTokens.brandAccentTeal,
        surface: TeleVaultTokens.darkCardSurface,
        error: TeleVaultTokens.semanticDangerDark,
      ),
      cardTheme: CardThemeData(
        color: TeleVaultTokens.darkCardSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(TeleVaultTokens.radiusLg),
          side: const BorderSide(color: TeleVaultTokens.darkCardStroke),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: TeleVaultTokens.darkDivider,
        thickness: 1,
      ),
      extensions: const [TeleVaultPalette.dark],
    );
  }
}
