import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

/// Apple iOS 26 / macOS 26 inspired Liquid Glass surface.
///
/// Combines real `BackdropFilter` Gaussian blur, layered translucent fill,
/// luminous specular rim border, and soft ambient depth shadow tuned for both
/// Minimalist Cream White and Premium Matte Obsidian Black themes.
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.blurSigma = 24,
    this.padding,
    this.elevationShadow = true,
    this.tintOpacity,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double blurSigma;
  final EdgeInsetsGeometry? padding;
  final bool elevationShadow;
  final double? tintOpacity;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final topColor = isDark
        ? Color.fromRGBO(38, 38, 48, tintOpacity ?? 0.64)
        : Color.fromRGBO(255, 253, 249, tintOpacity ?? 0.78);
    final bottomColor = isDark
        ? Color.fromRGBO(20, 20, 26, tintOpacity ?? 0.56)
        : Color.fromRGBO(245, 239, 230, tintOpacity ?? 0.66);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.14)
        : Colors.white.withValues(alpha: 0.85);
    final outerHairline = isDark
        ? Colors.black.withValues(alpha: 0.35)
        : const Color(0xFFDCD3C5).withValues(alpha: 0.55);

    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: elevationShadow
            ? [
                BoxShadow(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.42)
                      : const Color(0xFF2B2219).withValues(alpha: 0.08),
                  blurRadius: isDark ? 24 : 22,
                  spreadRadius: -4,
                  offset: const Offset(0, 10),
                ),
                BoxShadow(
                  color: outerHairline,
                  blurRadius: 0,
                  spreadRadius: 0.5,
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [topColor, bottomColor],
              ),
              border: Border.all(color: borderColor, width: 1.0),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Compact frosted glass pill badge (used for `GIF`, `颜文字`, status pills).
class GlassMicroPill extends StatelessWidget {
  const GlassMicroPill({
    super.key,
    required this.text,
    this.tintColor,
  });

  final String text;
  final Color? tintColor;

  @override
  Widget build(BuildContext context) {
    final bg = tintColor ?? const Color(0x99121218);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.22),
              width: 0.75,
            ),
          ),
          child: Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.25,
              height: 1.1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Subtle ambient diffused glow behind the main canvas so Liquid Glass surfaces
/// exhibit refined depth in both Cream White and Matte Obsidian Black modes.
class LiquidGlassCanvasBackdrop extends StatelessWidget {
  const LiquidGlassCanvasBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: p.canvas),
        Positioned(
          top: -120,
          right: -80,
          child: IgnorePointer(
            child: Container(
              width: 420,
              height: 420,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    isDark
                        ? const Color(0xFF3A3548).withValues(alpha: 0.24)
                        : const Color(0xFFF3E2C8).withValues(alpha: 0.55),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: -140,
          left: -80,
          child: IgnorePointer(
            child: Container(
              width: 380,
              height: 380,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    isDark
                        ? const Color(0xFF282E3D).withValues(alpha: 0.22)
                        : const Color(0xFFEAE2D6).withValues(alpha: 0.55),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
