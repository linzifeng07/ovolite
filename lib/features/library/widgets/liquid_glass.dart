import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

enum LiquidGlassStyle {
  regular,
  clear,
}

bool get _isNativeIosPlatform => !kIsWeb && Platform.isIOS;

/// Apple iOS 26 / macOS Liquid Glass surface.
///
/// - On **iOS 26+**, embeds a genuine UIKit `UIVisualEffectView(effect: UIGlassEffect)`
///   with `UICornerConfiguration` so scrolling content underneath undergoes authentic
///   Apple optical edge refraction, dynamic contrast adaptation, and specular lensing.
/// - On **iOS < 26**, uses native `UIBlurEffect(.systemChromeMaterial)`.
/// - On **macOS / Windows / scrolling content cards**, renders a crystal-clear
///   Impeller `BackdropFilter` glass surface with luminous top specular edge rim.
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.isCapsule = false,
    this.blurSigma = 24,
    this.padding,
    this.elevationShadow = true,
    this.tintOpacity,
    this.tintColor,
    this.style = LiquidGlassStyle.regular,
    this.interactive = false,
    this.useNativeIosGlass = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool isCapsule;
  final double blurSigma;
  final EdgeInsetsGeometry? padding;
  final bool elevationShadow;
  final double? tintOpacity;
  final Color? tintColor;
  final LiquidGlassStyle style;
  final bool interactive;
  final bool useNativeIosGlass;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (_isNativeIosPlatform && useNativeIosGlass) {
      final radius = isCapsule ? 999.0 : borderRadius.topLeft.x;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: _NativeIosLiquidGlassSurface(
              isDark: isDark,
              isCapsule: isCapsule,
              cornerRadius: radius,
              style: style,
              interactive: interactive,
              tintColor: tintColor,
            ),
          ),
          Padding(
            padding: padding ?? EdgeInsets.zero,
            child: child,
          ),
        ],
      );
    }

    // Refined Flutter Impeller crystal-glass fallback (macOS / Windows / content cards)
    final effectiveRadius =
        isCapsule ? BorderRadius.circular(999) : borderRadius;
    final topColor = isDark
        ? Color.fromRGBO(42, 42, 52, tintOpacity ?? 0.44)
        : Color.fromRGBO(255, 253, 249, tintOpacity ?? 0.56);
    final bottomColor = isDark
        ? Color.fromRGBO(18, 18, 24, tintOpacity ?? 0.34)
        : Color.fromRGBO(244, 238, 229, tintOpacity ?? 0.42);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.18)
        : Colors.white.withValues(alpha: 0.90);
    final outerHairline = isDark
        ? Colors.black.withValues(alpha: 0.36)
        : const Color(0xFFD8CEBF).withValues(alpha: 0.55);

    return Container(
      decoration: BoxDecoration(
        borderRadius: effectiveRadius,
        boxShadow: elevationShadow
            ? [
                BoxShadow(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.38)
                      : const Color(0xFF2B2219).withValues(alpha: 0.08),
                  blurRadius: isDark ? 24 : 20,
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
        borderRadius: effectiveRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: effectiveRadius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  tintColor?.withValues(alpha: 0.24) ?? topColor,
                  bottomColor,
                ],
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

class _NativeIosLiquidGlassSurface extends StatefulWidget {
  const _NativeIosLiquidGlassSurface({
    required this.isDark,
    required this.isCapsule,
    required this.cornerRadius,
    required this.style,
    required this.interactive,
    required this.tintColor,
  });

  final bool isDark;
  final bool isCapsule;
  final double cornerRadius;
  final LiquidGlassStyle style;
  final bool interactive;
  final Color? tintColor;

  @override
  State<_NativeIosLiquidGlassSurface> createState() =>
      _NativeIosLiquidGlassSurfaceState();
}

class _NativeIosLiquidGlassSurfaceState
    extends State<_NativeIosLiquidGlassSurface> {
  MethodChannel? _channel;

  Map<String, dynamic> _buildParams() => <String, dynamic>{
        'isDark': widget.isDark,
        'isCapsule': widget.isCapsule,
        'cornerRadius': widget.cornerRadius,
        'style': widget.style == LiquidGlassStyle.clear ? 'clear' : 'regular',
        'interactive': widget.interactive,
        if (widget.tintColor != null)
          'tintColorArgb': widget.tintColor!.toARGB32(),
      };

  @override
  void didUpdateWidget(covariant _NativeIosLiquidGlassSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDark != widget.isDark ||
        oldWidget.isCapsule != widget.isCapsule ||
        oldWidget.cornerRadius != widget.cornerRadius ||
        oldWidget.style != widget.style ||
        oldWidget.interactive != widget.interactive ||
        oldWidget.tintColor != widget.tintColor) {
      _channel?.invokeMethod<void>('update', _buildParams());
    }
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: UiKitView(
        viewType: 'ovolite/liquid_glass_surface',
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        creationParams: _buildParams(),
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: (id) {
          _channel = MethodChannel('ovolite/liquid_glass_surface_$id');
        },
      ),
    );
  }
}

/// Native Apple iOS 26 Floating Liquid Glass Bottom Tab Dock + Companion `+` Orb.
///
/// Uses `UIGlassContainerEffect` on iOS 26+ so the floating capsule tab bar and
/// circular interactive `+` glass button share one unified optical glass field,
/// with finger-scrubbing lens tracking and native haptics.
class IosLiquidGlassDock extends StatefulWidget {
  const IosLiquidGlassDock({
    super.key,
    required this.selectedIndex,
    required this.showAddButton,
    required this.onTabSelected,
    required this.onAddPressed,
  });

  final int selectedIndex;
  final bool showAddButton;
  final ValueChanged<int> onTabSelected;
  final VoidCallback onAddPressed;

  @override
  State<IosLiquidGlassDock> createState() => _IosLiquidGlassDockState();
}

class _IosLiquidGlassDockState extends State<IosLiquidGlassDock> {
  MethodChannel? _channel;
  bool? _lastIsDark;

  Map<String, dynamic> _buildParams(bool isDark) => <String, dynamic>{
        'selectedIndex': widget.selectedIndex,
        'showAddButton': widget.showAddButton,
        'isDark': isDark,
      };

  @override
  void didUpdateWidget(covariant IosLiquidGlassDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isNativeIosPlatform &&
        (oldWidget.selectedIndex != widget.selectedIndex ||
            oldWidget.showAddButton != widget.showAddButton)) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      _channel?.invokeMethod<void>('update', _buildParams(isDark));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (_isNativeIosPlatform) {
      if (_lastIsDark != null && _lastIsDark != isDark) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _channel?.invokeMethod<void>('update', _buildParams(isDark));
          }
        });
      }
      _lastIsDark = isDark;

      return SizedBox(
        height: 64,
        child: UiKitView(
          viewType: 'ovolite/ios26_glass_dock',
          creationParams: _buildParams(isDark),
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) {
            final ch = MethodChannel('ovolite/ios26_glass_dock_$id');
            _channel = ch;
            ch.setMethodCallHandler((call) async {
              switch (call.method) {
                case 'onTabSelected':
                  final idx = (call.arguments as num?)?.toInt();
                  if (idx != null) widget.onTabSelected(idx);
                case 'onAddPressed':
                  widget.onAddPressed();
              }
            });
          },
        ),
      );
    }

    // Fallback for narrow desktop windows & Flutter tests
    final p = MemeSyncPalette.of(context);
    const items = [
      (icon: Icons.home_rounded, label: '表情库'),
      (icon: Icons.schedule_rounded, label: '最近'),
      (icon: Icons.settings_outlined, label: '设置'),
    ];

    return Row(
      children: [
        Expanded(
          child: LiquidGlass(
            isCapsule: true,
            blurSigma: 28,
            padding: const EdgeInsets.all(5),
            child: Row(
              children: [
                for (var i = 0; i < items.length; i++)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onTabSelected(i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: widget.selectedIndex == i
                              ? p.activeNavBg.withValues(alpha: 0.85)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              items[i].icon,
                              size: 20,
                              color: widget.selectedIndex == i
                                  ? p.textPrimary
                                  : p.textSecondary,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              items[i].label,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: widget.selectedIndex == i
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: widget.selectedIndex == i
                                    ? p.textPrimary
                                    : p.textSecondary,
                              ),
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
        if (widget.showAddButton) ...[
          const SizedBox(width: 12),
          SizedBox(
            width: 58,
            height: 58,
            child: LiquidGlass(
              isCapsule: true,
              blurSigma: 26,
              child: Material(
                color: Colors.transparent,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: widget.onAddPressed,
                  child: Icon(
                    Icons.add_rounded,
                    color: p.textPrimary,
                    size: 28,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Native iOS 26 Liquid Glass `UISegmentedControl` with sliding magnifying lens.
class IosLiquidGlassSegmented extends StatefulWidget {
  const IosLiquidGlassSegmented({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> items;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  State<IosLiquidGlassSegmented> createState() =>
      _IosLiquidGlassSegmentedState();
}

class _IosLiquidGlassSegmentedState extends State<IosLiquidGlassSegmented> {
  MethodChannel? _channel;
  bool? _lastIsDark;

  Map<String, dynamic> _buildParams(bool isDark) => <String, dynamic>{
        'items': widget.items,
        'selectedIndex': widget.selectedIndex,
        'isDark': isDark,
      };

  @override
  void didUpdateWidget(covariant IosLiquidGlassSegmented oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isNativeIosPlatform &&
        (oldWidget.selectedIndex != widget.selectedIndex ||
            !listEquals(oldWidget.items, widget.items))) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      _channel?.invokeMethod<void>('update', _buildParams(isDark));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (_isNativeIosPlatform) {
      if (_lastIsDark != null && _lastIsDark != isDark) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _channel?.invokeMethod<void>('update', _buildParams(isDark));
          }
        });
      }
      _lastIsDark = isDark;

      return SizedBox(
        height: 36,
        child: UiKitView(
          viewType: 'ovolite/ios26_glass_segmented',
          creationParams: _buildParams(isDark),
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) {
            final ch = MethodChannel('ovolite/ios26_glass_segmented_$id');
            _channel = ch;
            ch.setMethodCallHandler((call) async {
              if (call.method == 'onChanged') {
                final idx = (call.arguments as num?)?.toInt();
                if (idx != null) widget.onChanged(idx);
              }
            });
          },
        ),
      );
    }

    // Fallback for narrow desktop windows & Flutter tests
    final p = MemeSyncPalette.of(context);
    return LiquidGlass(
      isCapsule: true,
      blurSigma: 22,
      padding: const EdgeInsets.all(3),
      child: Row(
        children: [
          for (var i = 0; i < widget.items.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => widget.onChanged(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  decoration: BoxDecoration(
                    gradient:
                        widget.selectedIndex == i ? p.brandGradient : null,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    widget.items[i],
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: widget.selectedIndex == i
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: widget.selectedIndex == i
                          ? p.onAccent
                          : p.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Native iOS 26 circular / capsule `UIButton.Configuration.glass()` button.
class IosLiquidGlassButton extends StatefulWidget {
  const IosLiquidGlassButton({
    super.key,
    required this.sfSymbol,
    required this.fallbackIcon,
    required this.onPressed,
    this.tooltip,
    this.size = 42,
    this.pointSize = 16.5,
    this.style = LiquidGlassStyle.regular,
  });

  final String sfSymbol;
  final IconData fallbackIcon;
  final VoidCallback onPressed;
  final String? tooltip;
  final double size;
  final double pointSize;
  final LiquidGlassStyle style;

  @override
  State<IosLiquidGlassButton> createState() => _IosLiquidGlassButtonState();
}

class _IosLiquidGlassButtonState extends State<IosLiquidGlassButton> {
  MethodChannel? _channel;
  bool? _lastIsDark;

  Map<String, dynamic> _buildParams(bool isDark) => <String, dynamic>{
        'sfSymbol': widget.sfSymbol,
        'isDark': isDark,
        'pointSize': widget.pointSize,
        'style': widget.style == LiquidGlassStyle.clear ? 'clear' : 'regular',
      };

  @override
  void didUpdateWidget(covariant IosLiquidGlassButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isNativeIosPlatform &&
        (oldWidget.sfSymbol != widget.sfSymbol ||
            oldWidget.pointSize != widget.pointSize ||
            oldWidget.style != widget.style)) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      _channel?.invokeMethod<void>('update', _buildParams(isDark));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (_isNativeIosPlatform) {
      if (_lastIsDark != null && _lastIsDark != isDark) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _channel?.invokeMethod<void>('update', _buildParams(isDark));
          }
        });
      }
      _lastIsDark = isDark;

      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: UiKitView(
          viewType: 'ovolite/ios26_glass_button',
          creationParams: _buildParams(isDark),
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) {
            final ch = MethodChannel('ovolite/ios26_glass_button_$id');
            _channel = ch;
            ch.setMethodCallHandler((call) async {
              if (call.method == 'onPressed') {
                widget.onPressed();
              }
            });
          },
        ),
      );
    }

    final p = MemeSyncPalette.of(context);
    final btn = SizedBox(
      width: widget.size,
      height: widget.size,
      child: LiquidGlass(
        isCapsule: true,
        blurSigma: 22,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: widget.onPressed,
            child: Icon(
              widget.fallbackIcon,
              color: p.textPrimary,
              size: 20,
            ),
          ),
        ),
      ),
    );
    return widget.tooltip != null
        ? Tooltip(message: widget.tooltip!, child: btn)
        : btn;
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
    final bg = tintColor ?? const Color(0x8A121218);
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
              color: Colors.white.withValues(alpha: 0.24),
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
/// exhibit rich optical refraction in both Cream White and Matte Obsidian Black modes.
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
          top: -110,
          right: -70,
          child: IgnorePointer(
            child: Container(
              width: 420,
              height: 420,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    isDark
                        ? const Color(0xFF423C56).withValues(alpha: 0.24)
                        : const Color(0xFFF6E6CC).withValues(alpha: 0.55),
                    isDark
                        ? const Color(0xFF423C56).withValues(alpha: 0.0)
                        : const Color(0xFFF6E6CC).withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: -130,
          left: -70,
          child: IgnorePointer(
            child: Container(
              width: 380,
              height: 380,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    isDark
                        ? const Color(0xFF28344A).withValues(alpha: 0.22)
                        : const Color(0xFFEDE2D3).withValues(alpha: 0.50),
                    isDark
                        ? const Color(0xFF28344A).withValues(alpha: 0.0)
                        : const Color(0xFFEDE2D3).withValues(alpha: 0.0),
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
