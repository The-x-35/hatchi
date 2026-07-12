import 'package:flutter/material.dart';

/// Dark, cute-but-premium.
abstract class HatchiTheme {
  static const bg = Color(0xFF0E0F1A);
  static const surface = Color(0xFF1A1C2E);
  static const surfaceHi = Color(0xFF242741);
  static const primary = Color(0xFF8E7CFF);
  static const gold = Color(0xFFFFD54F);
  static const textDim = Color(0xFF9DA1C0);

  static const rarityColors = [
    Color(0xFFB0BEC5), // Common
    Color(0xFF81C784), // Uncommon
    Color(0xFF4FC3F7), // Rare
    Color(0xFFB388FF), // Epic
    Color(0xFFFFD54F), // Legendary
  ];

  static ThemeData dark() => ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: primary,
          brightness: Brightness.dark,
          surface: surface,
        ),
        cardTheme: const CardThemeData(
          color: surface,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(20)),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: surfaceHi,
          contentTextStyle: TextStyle(color: Colors.white),
          behavior: SnackBarBehavior.floating,
        ),
      );
}
