import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'styles/tokens.dart';

class BeeTheme {
  // Apple Design accent (iOS system blue).
  static const Color appleBlue = Color(0xFF007AFF);
  static const Color appleBlueDark = Color(0xFF0A84FF);

  // Legacy brand colors — kept only for skin/compile compatibility.
  // The base theme no longer uses these; header skins are disabled by default.
  static const Color honeyGold = Color(0xFFF8C91C);
  static const Color hiveBrown = Color(0xFF8D6E63);
  static const Color energyOrange = Color(0xFFEF6C00);
  static const Color paperIvory = Color(0xFFFFF8E1);
  static const Color textDark = Color(0xFF333333);

  static const Color honeyGoldDark = honeyGold;
  static const Color hiveBrownDark = hiveBrown;
  static const Color energyOrangeDark = energyOrange;

  static ThemeData lightTheme({TargetPlatform? platform}) {
    final base = ThemeData.light(useMaterial3: true);
    final pf = platform ?? defaultTargetPlatform;
    final isIOS = pf == TargetPlatform.iOS || pf == TargetPlatform.macOS;
    final adjustedTextTheme =
        BeeTypography.buildBase(base.textTheme, isIOS: isIOS)
            .apply(bodyColor: const Color(0xFF1C1C1E),
                displayColor: const Color(0xFF1C1C1E));

    return base.copyWith(
      colorScheme: base.colorScheme.copyWith(
        primary: appleBlue,
        secondary: appleBlue,
        surface: Colors.white,
        onSurface: const Color(0xFF1C1C1E),
      ),
      primaryColor: appleBlue,
      scaffoldBackgroundColor: const Color(0xFFF2F2F7),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFFF2F2F7),
        foregroundColor: Color(0xFF1C1C1E),
        surfaceTintColor: Colors.transparent,
        elevation: 0.0,
        centerTitle: false,
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: appleBlue,
        foregroundColor: Colors.white,
        elevation: 2,
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        selectedItemColor: appleBlue,
        unselectedItemColor: Color(0xFF8E8E93),
        showUnselectedLabels: true,
        backgroundColor: Colors.transparent, // 悬浮胶囊样式，外层透明
        elevation: 0,
      ),
      dividerColor: const Color(0x338E8E93),
      textTheme: adjustedTextTheme,
    );
  }

  static ThemeData darkTheme({TargetPlatform? platform}) {
    final base = ThemeData.dark(useMaterial3: true);
    final pf = platform ?? defaultTargetPlatform;
    final isIOS = pf == TargetPlatform.iOS || pf == TargetPlatform.macOS;
    final adjusted = BeeTypography.buildBase(base.textTheme, isIOS: isIOS)
        .apply(bodyColor: Colors.white, displayColor: Colors.white);

    return base.copyWith(
      brightness: Brightness.dark,
      colorScheme: base.colorScheme.copyWith(
        brightness: Brightness.dark,
        primary: appleBlueDark,
        onPrimary: Colors.white,
        primaryContainer: appleBlueDark,
        onPrimaryContainer: Colors.white,
        secondary: appleBlueDark,
        surface: const Color(0xFF1C1C1E),
        onSurface: Colors.white,
      ),
      primaryColor: appleBlueDark,
      scaffoldBackgroundColor: Colors.black, // 纯黑背景（OLED 友好）
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0.0,
        centerTitle: false,
        iconTheme: IconThemeData(color: Colors.white),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: appleBlueDark,
        foregroundColor: Colors.white,
        elevation: 2,
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        selectedItemColor: appleBlueDark,
        unselectedItemColor: Color(0xFF8E8E93),
        showUnselectedLabels: true,
        backgroundColor: Colors.transparent, // 悬浮胶囊样式，外层透明
        elevation: 0,
      ),
      cardTheme: CardTheme(
        color: const Color(0xFF1C1C1E),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: Colors.white.withValues(alpha: 0.1),
            width: 1,
          ),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: Colors.white.withValues(alpha: 0.12),
        thickness: 0.5,
      ),
      iconTheme: const IconThemeData(color: Colors.white),
      textTheme: adjusted,
    );
  }
}
