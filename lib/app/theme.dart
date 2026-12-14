import 'package:material_ui/material_ui.dart';

/// Refined Minimalist Cream White & Premium Matte Obsidian Black palette.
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
    required this.onAccent,
    required this.syncGreen,
    required this.warningAmber,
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
  final Color onAccent;
  final Color syncGreen;
  final Color warningAmber;
  final Color badgeBg;
  final Color kaomojiCardTop;
  final Color kaomojiCardBottom;

  LinearGradient get brandGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [accentStart, accentEnd],
      );

  /// 高级黑 (Premium Matte Obsidian Black)
  static const MemeSyncPalette dark = MemeSyncPalette(
    canvas: Color(0xFF0B0B0D),
    sidebar: Color(0xFF111114),
    cardSurface: Color(0xFF16161B),
    inputFill: Color(0xFF1B1B22),
    border: Color(0xFF24242D),
    activeNavBg: Color(0xFF23232C),
    activeNavFg: Color(0xFFF6F3EC),
    pillInactiveBg: Color(0xFF1A1A21),
    pillInactiveFg: Color(0xFFC8C8D2),
    textPrimary: Color(0xFFF5F5F7),
    textSecondary: Color(0xFF8B8B97),
    accentStart: Color(0xFFF5F1E8),
    accentEnd: Color(0xFFE5DEC9),
    onAccent: Color(0xFF121215),
    syncGreen: Color(0xFF22C55E),
    warningAmber: Color(0xFFF59E0B),
    badgeBg: Color(0xCC0D0D12),
    kaomojiCardTop: Color(0xFF191920),
    kaomojiCardBottom: Color(0xFF121217),
  );

  /// 极简奶油白 (Minimalist Warm Cream White)
  static const MemeSyncPalette light = MemeSyncPalette(
    canvas: Color(0xFFFAF7F2),
    sidebar: Color(0xFFF3EEE6),
    cardSurface: Color(0xFFFFFFFF),
    inputFill: Color(0xFFEFEAE0),
    border: Color(0xFFE7E0D4),
    activeNavBg: Color(0xFFE7DFD2),
    activeNavFg: Color(0xFF1B1917),
    pillInactiveBg: Color(0xFFEFEAE0),
    pillInactiveFg: Color(0xFF554F47),
    textPrimary: Color(0xFF1D1A17),
    textSecondary: Color(0xFF7D756B),
    accentStart: Color(0xFF262320),
    accentEnd: Color(0xFF161412),
    onAccent: Color(0xFFFAF7F2),
    syncGreen: Color(0xFF16A34A),
    warningAmber: Color(0xFFD97706),
    badgeBg: Color(0xC21B1917),
    kaomojiCardTop: Color(0xFFFFFFFF),
    kaomojiCardBottom: Color(0xFFF4EFE7),
  );

  static MemeSyncPalette of(BuildContext context) {
    return Theme.of(context).extension<MemeSyncPalette>() ?? MemeSyncPalette.light;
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
    Color? onAccent,
    Color? syncGreen,
    Color? warningAmber,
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
      onAccent: onAccent ?? this.onAccent,
      syncGreen: syncGreen ?? this.syncGreen,
      warningAmber: warningAmber ?? this.warningAmber,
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
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      syncGreen: Color.lerp(syncGreen, other.syncGreen, t)!,
      warningAmber: Color.lerp(warningAmber, other.warningAmber, t)!,
      badgeBg: Color.lerp(badgeBg, other.badgeBg, t)!,
      kaomojiCardTop: Color.lerp(kaomojiCardTop, other.kaomojiCardTop, t)!,
      kaomojiCardBottom:
          Color.lerp(kaomojiCardBottom, other.kaomojiCardBottom, t)!,
    );
  }
}

/// Dedicated typography helper for Kaomoji rendering across macOS, iOS,
/// Windows, and Android.
///
/// Uses the bundled `OvoliteKaomoji` Noto-merged font (covering Vedic combining
/// marks like `U+1CD0`, Subscripts `U+208C`, Math Symbols-B `U+2981`, Armenian
/// `U+058A`, Canadian Aboriginal Syllabics, Yi Radicals, Balinese, Tai Le, etc.)
/// so complex Kaomoji like `₌᳐⦁֊⦁₌᳐` shape as a single intact cluster with zero
/// tofu boxes or split dotted circles on every platform.
class KaomojiTypography {
  const KaomojiTypography._();

  static const String family = 'OvoliteKaomoji';

  static const List<String> fallbackFamilies = <String>[
    'PingFang SC',
    'Hiragino Sans',
    'Apple Symbols',
    'Tamil Sangam MN',
    'Mshtakan',
    'Segoe UI Symbol',
    'Cambria Math',
    'Noto Sans CJK SC',
    'Apple Color Emoji',
    'Segoe UI Emoji',
  ];

  static TextStyle style({
    required Color color,
    double fontSize = 20,
    FontWeight fontWeight = FontWeight.w600,
    double height = 1.3,
  }) {
    return TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallbackFamilies,
      color: color,
      fontSize: fontSize,
      fontWeight: fontWeight,
      height: height,
    );
  }
}

class MemeSyncTheme {
  const MemeSyncTheme._();

  static ThemeData light() => _build(Brightness.light, MemeSyncPalette.light);
  static ThemeData dark() => _build(Brightness.dark, MemeSyncPalette.dark);

  static ThemeData _build(Brightness brightness, MemeSyncPalette p) {
    final isDark = brightness == Brightness.dark;
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: p.accentEnd,
      onPrimary: p.onAccent,
      secondary: p.activeNavBg,
      onSecondary: p.activeNavFg,
      error: isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
      onError: Colors.white,
      surface: p.canvas,
      onSurface: p.textPrimary,
      surfaceContainerHighest: p.inputFill,
      outline: p.border,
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
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.accentEnd,
          foregroundColor: p.onAccent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.textPrimary,
          side: BorderSide(color: p.border),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.textPrimary,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: p.pillInactiveBg,
        selectedColor: p.accentEnd,
        color: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.accentEnd;
          return p.pillInactiveBg;
        }),
        checkmarkColor: p.onAccent,
        labelStyle: TextStyle(
          color: WidgetStateColor.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return p.onAccent;
            if (states.contains(WidgetState.disabled)) {
              return p.textSecondary.withValues(alpha: 0.5);
            }
            return p.textPrimary;
          }),
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
        ),
        secondaryLabelStyle: TextStyle(
          color: p.onAccent,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return BorderSide(color: p.accentEnd);
          }
          return BorderSide(color: p.border);
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: isDark ? const Color(0xFF141419) : const Color(0xFFFCF9F5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: p.border),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: isDark ? const Color(0xFF141419) : const Color(0xFFFCF9F5),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? const Color(0xFF23232C) : const Color(0xFF1D1A17),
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
