import 'package:flutter/material.dart';

/// Palette from docs/design/*.dc.html.
abstract final class AppColors {
  static const ink = Color(0xFF1C2230); // dark surfaces, primary text
  static const inkRaised = Color(0xFF262E3E);
  static const inkBorder = Color(0xFF4A5366);
  static const paper = Color(0xFFF6F2EA); // light background
  static const card = Color(0xFFFFFFFF);
  static const line = Color(0xFFE4DED3);
  static const lineSoft = Color(0xFFEEE8DE);
  static const muted = Color(0xFF5B6270);
  static const mutedOnInk = Color(0xFFC9CED6);
  static const brand = Color(0xFFB9581C); // CTA
  static const brandDark = Color(0xFF8A3F12);
  static const accent = Color(0xFFE07B39);
  static const accentSoft = Color(0xFFF0A066);
  static const success = Color(0xFF1F5139);
  static const successSoft = Color(0xFFE3F0E8);
  static const danger = Color(0xFFB3261E);
}

abstract final class AppFonts {
  static const sans = 'Inter';
  static const serif = 'SourceSerif4';
}

/// Bundled fonts are variable; set the wght axis along with fontWeight.
TextStyle _style(double size, FontWeight weight, {String family = AppFonts.sans, double? height, Color? color}) =>
    TextStyle(
      fontFamily: family,
      fontSize: size,
      fontWeight: weight,
      fontVariations: [FontVariation.weight(weight.value.toDouble())],
      height: height,
      color: color,
    );

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.brand,
    primary: AppColors.brand,
    onPrimary: Colors.white,
    secondary: AppColors.accent,
    surface: AppColors.paper,
    onSurface: AppColors.ink,
    error: AppColors.danger,
  );
  final text = TextTheme(
    headlineLarge: _style(38, FontWeight.w700, family: AppFonts.serif, height: 1.12),
    headlineMedium: _style(26, FontWeight.w700, family: AppFonts.serif, height: 1.2),
    headlineSmall: _style(22, FontWeight.w700, family: AppFonts.serif),
    titleMedium: _style(16, FontWeight.w600),
    titleSmall: _style(14, FontWeight.w600),
    bodyLarge: _style(15, FontWeight.w400, height: 1.55),
    bodyMedium: _style(14, FontWeight.w400, height: 1.45),
    bodySmall: _style(12, FontWeight.w400, color: AppColors.muted),
    labelLarge: _style(16, FontWeight.w600),
    labelSmall: _style(11, FontWeight.w600),
  ).apply(bodyColor: AppColors.ink, displayColor: AppColors.ink);

  final radius14 = BorderRadius.circular(14);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.paper,
    fontFamily: AppFonts.sans,
    textTheme: text,
    appBarTheme: AppBarTheme(
      backgroundColor: AppColors.paper,
      foregroundColor: AppColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: _style(18, FontWeight.w700, color: AppColors.ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.brand,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(54),
        shape: RoundedRectangleBorder(borderRadius: radius14),
        textStyle: _style(16, FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.ink,
        minimumSize: const Size.fromHeight(54),
        side: const BorderSide(color: AppColors.line),
        shape: RoundedRectangleBorder(borderRadius: radius14),
        textStyle: _style(16, FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: AppColors.brand, textStyle: _style(14, FontWeight.w500)),
    ),
    // Sheets, dialogs and pickers on theme surfaces instead of Material's tinted pink (IOS-03, IOS-07, IOS-09).
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.paper,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: AppColors.line,
    ),
    dialogTheme: const DialogThemeData(backgroundColor: AppColors.card, surfaceTintColor: Colors.transparent),
    datePickerTheme: const DatePickerThemeData(backgroundColor: AppColors.card, surfaceTintColor: Colors.transparent),
    timePickerTheme: TimePickerThemeData(
      backgroundColor: AppColors.card,
      dayPeriodColor: AppColors.accentSoft.withValues(alpha: 0.35),
      dayPeriodTextColor: AppColors.ink,
      hourMinuteColor: AppColors.lineSoft,
      hourMinuteTextColor: AppColors.ink,
      dialBackgroundColor: AppColors.lineSoft,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.card,
      border: OutlineInputBorder(borderRadius: radius14, borderSide: const BorderSide(color: AppColors.line)),
      enabledBorder: OutlineInputBorder(borderRadius: radius14, borderSide: const BorderSide(color: AppColors.line)),
      focusedBorder: OutlineInputBorder(borderRadius: radius14, borderSide: const BorderSide(color: AppColors.brand, width: 1.5)),
      labelStyle: _style(14, FontWeight.w500, color: AppColors.muted),
    ),
    cardTheme: CardThemeData(
      color: AppColors.card,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: AppColors.line)),
    ),
    dividerTheme: const DividerThemeData(color: AppColors.lineSoft, space: 1),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: AppColors.card,
      indicatorColor: Colors.transparent,
      elevation: 0,
      height: 64,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? _style(11, FontWeight.w600, color: AppColors.brand)
            : _style(11, FontWeight.w500, color: AppColors.muted),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(size: 22, color: s.contains(WidgetState.selected) ? AppColors.brand : AppColors.muted),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating, backgroundColor: AppColors.ink),
  );
}
