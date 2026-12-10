import 'package:material_ui/material_ui.dart';

/// Custom color tokens faithfully implementing the MemeSync Dark & Light mockups.
class MemeSyncPalette extends ThemeExtension<MemeSyncPalette> {
  const MemeSyncPalette({
    required this.canvas,
    required this.sidebar,
    required this.cardSurface,
    required this.inputFill,
    required this.border,
    required this.activeNavBg,
    required this.activeNavFg,
    required this.pillInactiveBg,
    required this.pillInactiveFg,
    required this.textPrimary,
    required this.textSecondary,
    required this.accentStart,
    required this.accentEnd,
    required this.syncGreen,
    required this.badgeBg,
    required this.kaomojiCardTop,
    required this.kaomojiCardBottom,
  });

  final Color canvas;
  final Color sidebar;
  final Color cardSurface;
  final Color inputFill;
  final Color border;
  final Color activeNavBg;
  final Color activeNavFg;
  final Color pillInactiveBg;
  final Color pillInactiveFg;
  final Color textPrimary;
  final Color textSecondary;
  final Color accentStart;
  final Color accentEnd;
  final Color syncGreen;
  final Color badgeBg;
  final Color kaomojiCardTop;
  final Color kaomojiCardBottom;

  LinearGradient get brandGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [accentStart, accentEnd],
      );

  static const MemeSyncPalette dark = MemeSyncPalette(
    canvas: Color(0xFF121218),
    sidebar: Color(0xFF181822),
    cardSurface: Color(0xFF1F1F2B),
    inputFill: Color(0xFF21212E),
    border: Color(0xFF282836),
    activeNavBg: Color(0xFF332B58),
    activeNavFg: Color(0xFFFFFFFF),
    pillInactiveBg: Color(0xFF21212E),
    pillInactiveFg: Color(0xFFD2D3E2),
    textPrimary: Color(0xFFF4F4FA),
    textSecondary: Color(0xFF8E90A6),
    accentStart: Color(0xFF8B6BFF),
    accentEnd: Color(0xFF6B4BF6),
    syncGreen: Color(0xFF22C55E),
    badgeBg: Color(0xBD14141D),
    kaomojiCardTop: Color(0xFF232136),
    kaomojiCardBottom: Color(0xFF1A1929),
  );

  static const MemeSyncPalette light = MemeSyncPalette(
    canvas: Color(0xFFFFFFFF),
    sidebar: Color(0xFFF6F7FB),
    cardSurface: Color(0xFFF3F4F9),
    inputFill: Color(0xFFF0F1F7),
    border: Color(0xFFE9EAF2),
    activeNavBg: Color(0xFFECE8FF),
    activeNavFg: Color(0xFF6344F5),
    pillInactiveBg: Color(0xFFF0F1F7),
    pillInactiveFg: Color(0xFF47495C),
    textPrimary: Color(0xFF171721),
    textSecondary: Color(0xFF76788D),
    accentStart: Color(0xFF8B6BFF),
    accentEnd: Color(0xFF6B4BF6),
    syncGreen: Color(0xFF22C55E),
    badgeBg: Color(0xBD1A1A26),
    kaomojiCardTop: Color(0xFFF6F3FF),
    kaomojiCardBottom: Color(0xFFECE9FC),
  );

  static MemeSyncPalette of(BuildContext context) {
    return Theme.of(context).extension<MemeSyncPalette>() ?? MemeSyncPalette.dark;
  }

  @override
  MemeSyncPalette copyWith({
    Color? canvas,
    Color? sidebar,
    Color? cardSurface,
    Color? inputFill,
    Color? border,
    Color? activeNavBg,
    Color? activeNavFg,
    Color? pillInactiveBg,
    Color? pillInactiveFg,
    Color? textPrimary,
    Color? textSecondary,
    Color? accentStart,
    Color? accentEnd,
    Color? syncGreen,
    Color? badgeBg,
    Color? kaomojiCardTop,
    Color? kaomojiCardBottom,
  }) {
    return MemeSyncPalette(
      canvas: canvas ?? this.canvas,
      sidebar: sidebar ?? this.sidebar,
      cardSurface: cardSurface ?? this.cardSurface,
      inputFill: inputFill ?? this.inputFill,
      border: border ?? this.border,
      activeNavBg: activeNavBg ?? this.activeNavBg,
      activeNavFg: activeNavFg ?? this.activeNavFg,
      pillInactiveBg: pillInactiveBg ?? this.pillInactiveBg,
      pillInactiveFg: pillInactiveFg ?? this.pillInactiveFg,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      accentStart: accentStart ?? this.accentStart,
      accentEnd: accentEnd ?? this.accentEnd,
      syncGreen: syncGreen ?? this.syncGreen,
      badgeBg: badgeBg ?? this.badgeBg,
      kaomojiCardTop: kaomojiCardTop ?? this.kaomojiCardTop,
      kaomojiCardBottom: kaomojiCardBottom ?? this.kaomojiCardBottom,
    );
  }

  @override
  MemeSyncPalette lerp(ThemeExtension<MemeSyncPalette>? other, double t) {
    if (other is! MemeSyncPalette) return this;
    return MemeSyncPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      cardSurface: Color.lerp(cardSurface, other.cardSurface, t)!,
      inputFill: Color.lerp(inputFill, other.inputFill, t)!,
      border: Color.lerp(border, other.border, t)!,
      activeNavBg: Color.lerp(activeNavBg, other.activeNavBg, t)!,
      activeNavFg: Color.lerp(activeNavFg, other.activeNavFg, t)!,
      pillInactiveBg: Color.lerp(pillInactiveBg, other.pillInactiveBg, t)!,
      pillInactiveFg: Color.lerp(pillInactiveFg, other.pillInactiveFg, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      accentStart: Color.lerp(accentStart, other.accentStart, t)!,
      accentEnd: Color.lerp(accentEnd, other.accentEnd, t)!,
      syncGreen: Color.lerp(syncGreen, other.syncGreen, t)!,
      badgeBg: Color.lerp(badgeBg, other.badgeBg, t)!,
      kaomojiCardTop: Color.lerp(kaomojiCardTop, other.kaomojiCardTop, t)!,
      kaomojiCardBottom:
          Color.lerp(kaomojiCardBottom, other.kaomojiCardBottom, t)!,
    );
  }
}

class MemeSyncTheme {
  const MemeSyncTheme._();

  static ThemeData light() => _build(Brightness.light, MemeSyncPalette.light);
  static ThemeData dark() => _build(Brightness.dark, MemeSyncPalette.dark);

  static ThemeData _build(Brightness brightness, MemeSyncPalette p) {
    final isDark = brightness == Brightness.dark;
    final colorScheme = ColorScheme.fromSeed(
      seedColor: p.accentEnd,
      brightness: brightness,
      primary: p.accentEnd,
      surface: p.canvas,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: p.canvas,
      dividerColor: p.border,
      extensions: [p],
      appBarTheme: AppBarTheme(
        backgroundColor: p.canvas,
        foregroundColor: p.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: isDark ? const Color(0xFF1B1B26) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: isDark ? const Color(0xFF1B1B26) : Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? const Color(0xFF282838) : const Color(0xFF1E1E2B),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.inputFill,
        hintStyle: TextStyle(color: p.textSecondary, fontSize: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.accentEnd, width: 1.4),
        ),
      ),
    );
  }
}
