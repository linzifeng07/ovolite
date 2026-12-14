import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import 'liquid_glass.dart';

/// Refined Apple-inspired floating Liquid Glass pill toast.
///
/// Appears centered near the top edge (avoiding mobile bottom Liquid Glass dock
/// overlap and desktop window controls), animates in with crisp spring motion,
/// and supports an optional inline action chip (e.g. "撤销").
class LiquidToast {
  LiquidToast._();

  static OverlayEntry? _activeEntry;
  static Timer? _dismissTimer;

  static void dismiss() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    try {
      _activeEntry?.remove();
    } catch (_) {}
    _activeEntry = null;
  }

  static void show(
    BuildContext context, {
    required String message,
    bool isError = false,
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
  }) {
    if (!context.mounted) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: isError ? Colors.red.shade700 : null,
          action: actionLabel != null && onAction != null
              ? SnackBarAction(label: actionLabel, onPressed: onAction)
              : null,
        ),
      );
      return;
    }

    dismiss();

    final effectiveDuration = duration ??
        (actionLabel != null
            ? const Duration(seconds: 4)
            : isError
                ? const Duration(milliseconds: 3200)
                : const Duration(milliseconds: 1900));

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) => _LiquidToastBanner(
        message: message,
        isError: isError,
        actionLabel: actionLabel,
        onAction: onAction,
        onDismiss: () {
          if (_activeEntry == entry) {
            dismiss();
          }
        },
      ),
    );

    _activeEntry = entry;
    overlay.insert(entry);
    _dismissTimer = Timer(effectiveDuration, () {
      if (_activeEntry == entry) {
        dismiss();
      }
    });
  }
}

class _LiquidToastBanner extends StatefulWidget {
  const _LiquidToastBanner({
    required this.message,
    required this.isError,
    required this.onDismiss,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDismiss;

  @override
  State<_LiquidToastBanner> createState() => _LiquidToastBannerState();
}

class _LiquidToastBannerState extends State<_LiquidToastBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
    _opacity = CurvedAnimation(parent: _anim, curve: Curves.easeOut);
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.35),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutBack));
    _scale = Tween<double>(begin: 0.92, end: 1.0).animate(
      CurvedAnimation(parent: _anim, curve: Curves.easeOutBack),
    );
    _anim.forward();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final topSafe = MediaQuery.paddingOf(context).top;
    final topOffset = topSafe + (Platform.isMacOS ? 34.0 : 12.0);
    final accentColor = widget.isError
        ? (isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626))
        : p.syncGreen;

    return Positioned(
      top: topOffset,
      left: 18,
      right: 18,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: FadeTransition(
            opacity: _opacity,
            child: SlideTransition(
              position: _slide,
              child: ScaleTransition(
                scale: _scale,
                child: Material(
                  color: Colors.transparent,
                  child: GestureDetector(
                    onTap: widget.onDismiss,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: LiquidGlass(
                        isCapsule: true,
                        useNativeIosGlass: false,
                        blurSigma: 26,
                        tintOpacity: isDark ? 0.68 : 0.84,
                        padding: EdgeInsets.fromLTRB(
                          10,
                          8,
                          widget.actionLabel != null ? 8 : 16,
                          8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: accentColor.withValues(
                                  alpha: isDark ? 0.22 : 0.14,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                widget.isError
                                    ? Icons.error_outline_rounded
                                    : Icons.check_rounded,
                                size: 15,
                                color: accentColor,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Flexible(
                              child: Text(
                                widget.message,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamilyFallback: const [
                                    KaomojiTypography.family,
                                    ...KaomojiTypography.fallbackFamilies,
                                  ],
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.1,
                                  color: p.textPrimary,
                                  height: 1.25,
                                ),
                              ),
                            ),
                            if (widget.actionLabel != null &&
                                widget.onAction != null) ...[
                              const SizedBox(width: 10),
                              GestureDetector(
                                onTap: () {
                                  final cb = widget.onAction;
                                  widget.onDismiss();
                                  cb?.call();
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: p.brandGradient,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    widget.actionLabel!,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: p.onAccent,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
