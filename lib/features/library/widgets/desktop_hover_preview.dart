import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/models/meme_item.dart';
import 'liquid_glass.dart';

/// Coordinates desktop (macOS & Windows) "hover to auto-enlarge side popover"
/// preview with Apple-grade anti-flicker ergonomics:
///
/// 1. **Initial hover delay (`280ms`)**: sweeping the mouse across the grid to
///    reach the search bar or sidebar never triggers distracting flashes.
/// 2. **Warm-switch grace (`180ms`)**: once the enlarged preview is open (or
///    closed within 180ms), moving onto an adjacent card switches with **0ms**
///    delay so scanning a whole row feels effortless.
/// 3. **Gutter grace (`95ms`)**: crossing the 10–14px gap between neighboring
///    cards glides smoothly instead of closing and re-opening.
/// 4. **Zero pointer theft**: the overlay wraps in `IgnorePointer`, so clicking
///    to copy, clicking corner ❤️/`...`, scrolling, or dragging never fights
///    the popover.
class DesktopHoverPreviewController extends ChangeNotifier {
  DesktopHoverPreviewController({
    this.hoverDelay = const Duration(milliseconds: 280),
    this.warmGraceDuration = const Duration(milliseconds: 180),
    this.exitGraceDuration = const Duration(milliseconds: 95),
    this.onEnsureLocalOriginal,
  });

  final Duration hoverDelay;
  final Duration warmGraceDuration;
  final Duration exitGraceDuration;
  final Future<void> Function(MemeRecord meme)? onEnsureLocalOriginal;

  bool _enabled = true;
  bool _visible = false;
  MemeRecord? _activeMeme;
  File? _activeThumbFile;
  File? _activeOriginalFile;
  Rect? _anchorGlobalRect;

  String? _pendingMemeId;
  DateTime? _lastClosedAt;
  Timer? _showTimer;
  Timer? _hideTimer;
  Timer? _clearAfterFadeTimer;
  final Set<String> _downloadRequestedIds = <String>{};

  bool get enabled => _enabled;
  bool get isVisible => _enabled && _visible && _activeMeme != null && _anchorGlobalRect != null;
  MemeRecord? get activeMeme => _activeMeme;
  String? get activeMemeId => isVisible ? _activeMeme?.id : null;
  File? get activeThumbFile => _activeThumbFile;
  File? get activeOriginalFile => _activeOriginalFile;
  Rect? get anchorGlobalRect => _anchorGlobalRect;

  void setEnabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (!_enabled) {
      dismiss(recordWarmWindow: false);
    } else {
      notifyListeners();
    }
  }

  void onCardEnter({
    required MemeRecord meme,
    required File? thumbFile,
    required File? originalFile,
    required Rect anchorGlobalRect,
  }) {
    if (!_enabled) return;

    _hideTimer?.cancel();
    _hideTimer = null;
    _clearAfterFadeTimer?.cancel();
    _clearAfterFadeTimer = null;

    final now = DateTime.now();
    final isWarm = _visible ||
        (_lastClosedAt != null &&
            now.difference(_lastClosedAt!) <= warmGraceDuration);

    if (isWarm) {
      _showTimer?.cancel();
      _showTimer = null;
      _pendingMemeId = null;
      _showNow(
        meme: meme,
        thumbFile: thumbFile,
        originalFile: originalFile,
        anchorGlobalRect: anchorGlobalRect,
      );
      return;
    }

    _showTimer?.cancel();
    _pendingMemeId = meme.id;
    _showTimer = Timer(hoverDelay, () {
      _showTimer = null;
      if (!_enabled || _pendingMemeId != meme.id) return;
      _pendingMemeId = null;
      _showNow(
        meme: meme,
        thumbFile: thumbFile,
        originalFile: originalFile,
        anchorGlobalRect: anchorGlobalRect,
      );
    });
  }

  void onCardExit(String memeId) {
    if (_pendingMemeId == memeId) {
      _showTimer?.cancel();
      _showTimer = null;
      _pendingMemeId = null;
    }
    if (_visible && _activeMeme?.id == memeId) {
      _hideTimer?.cancel();
      _hideTimer = Timer(exitGraceDuration, () {
        _hideTimer = null;
        if (_activeMeme?.id == memeId) {
          dismiss(recordWarmWindow: true);
        }
      });
    }
  }

  /// Keeps an already-open preview synced if cloud download completes or the
  /// user toggles favorite / edits metadata while hovering.
  void syncUpdatedItem({
    required MemeRecord meme,
    required File? thumbFile,
    required File? originalFile,
    Rect? anchorGlobalRect,
  }) {
    if (!_visible || _activeMeme?.id != meme.id) return;
    final changed = _activeOriginalFile?.path != originalFile?.path ||
        _activeThumbFile?.path != thumbFile?.path ||
        _activeMeme?.downloadState != meme.downloadState ||
        _activeMeme?.title != meme.title ||
        _activeMeme?.category != meme.category ||
        _activeMeme?.tags.length != meme.tags.length ||
        _activeMeme?.isFavorite != meme.isFavorite ||
        (anchorGlobalRect != null && anchorGlobalRect != _anchorGlobalRect);

    _activeMeme = meme;
    _activeThumbFile = thumbFile;
    _activeOriginalFile = originalFile;
    if (anchorGlobalRect != null) {
      _anchorGlobalRect = anchorGlobalRect;
    }
    if (changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_visible && _activeMeme?.id == meme.id) {
          notifyListeners();
        }
      });
    }
  }

  void dismiss({bool recordWarmWindow = false}) {
    _showTimer?.cancel();
    _showTimer = null;
    _hideTimer?.cancel();
    _hideTimer = null;
    _clearAfterFadeTimer?.cancel();
    _clearAfterFadeTimer = null;
    _pendingMemeId = null;

    if (!_visible) {
      if (!recordWarmWindow) _lastClosedAt = null;
      return;
    }
    _visible = false;
    _lastClosedAt = recordWarmWindow ? DateTime.now() : null;
    _clearAfterFadeTimer?.cancel();
    _clearAfterFadeTimer = Timer(const Duration(milliseconds: 200), () {
      _clearAfterFadeTimer = null;
      if (!_visible) {
        _activeMeme = null;
        _activeThumbFile = null;
        _activeOriginalFile = null;
        _anchorGlobalRect = null;
        notifyListeners();
      }
    });
    notifyListeners();
  }

  void _showNow({
    required MemeRecord meme,
    required File? thumbFile,
    required File? originalFile,
    required Rect anchorGlobalRect,
  }) {
    _visible = true;
    _activeMeme = meme;
    _activeThumbFile = thumbFile;
    _activeOriginalFile = originalFile;
    _anchorGlobalRect = anchorGlobalRect;
    _maybeTriggerCloudDownload(meme);
    notifyListeners();
  }

  void _maybeTriggerCloudDownload(MemeRecord meme) {
    if (!meme.isGif || !meme.needsDownload) return;
    final downloader = onEnsureLocalOriginal;
    if (downloader == null) return;
    if (!_downloadRequestedIds.add(meme.id)) return;
    downloader(meme).whenComplete(() {
      _downloadRequestedIds.remove(meme.id);
    });
  }

  @override
  void dispose() {
    _showTimer?.cancel();
    _hideTimer?.cancel();
    _clearAfterFadeTimer?.cancel();
    super.dispose();
  }
}

/// Computes non-overlapping smart side popover placement (right by default,
/// auto-flipping left near right edge, vertically clamped within safe margins).
@visibleForTesting
({Rect rect, bool placedOnRight}) computeSmartPopoverRect({
  required Rect anchorRect,
  required Size viewportSize,
  required Size popoverSize,
  double gap = 16.0,
  double edgeMargin = 16.0,
  double topMargin = 24.0,
}) {
  final rightSpace = viewportSize.width - anchorRect.right - gap - edgeMargin;
  final leftSpace = anchorRect.left - gap - edgeMargin;

  final bool placeRight;
  if (rightSpace >= popoverSize.width) {
    placeRight = true;
  } else if (leftSpace >= popoverSize.width) {
    placeRight = false;
  } else {
    placeRight = rightSpace >= leftSpace;
  }

  double left = placeRight
      ? anchorRect.right + gap
      : anchorRect.left - gap - popoverSize.width;
  final maxLeft = math.max(edgeMargin, viewportSize.width - edgeMargin - popoverSize.width);
  left = left.clamp(edgeMargin, maxLeft);

  double top = anchorRect.center.dy - popoverSize.height / 2;
  final maxTop = math.max(topMargin, viewportSize.height - edgeMargin - popoverSize.height);
  top = top.clamp(topMargin, maxTop);

  return (
    rect: Rect.fromLTWH(left, top, popoverSize.width, popoverSize.height),
    placedOnRight: placeRight,
  );
}

/// Computes ideal aspect-preserving visual stage + footer dimensions for a meme.
@visibleForTesting
({double stageWidth, double stageHeight, double totalWidth, double totalHeight})
    computePopoverDimensions(MemeRecord meme, {required Size viewportSize}) {
  final maxStageW = math.min(340.0, math.max(240.0, viewportSize.width * 0.30));
  final maxStageH = math.min(320.0, math.max(220.0, viewportSize.height * 0.48));

  double stageW;
  double stageH;

  if (meme.isKaomoji) {
    stageW = math.min(320.0, maxStageW);
    stageH = 196.0;
  } else {
    final rawW = (meme.width ?? 0).toDouble();
    final rawH = (meme.height ?? 0).toDouble();
    final aspect = (rawW > 0 && rawH > 0)
        ? (rawW / rawH).clamp(0.58, 1.85)
        : 1.0;

    if (aspect >= 1.0) {
      stageW = maxStageW;
      stageH = (stageW / aspect).clamp(180.0, maxStageH);
    } else {
      stageH = maxStageH;
      stageW = (stageH * aspect).clamp(210.0, maxStageW);
    }
  }

  const innerPad = 12.0;
  final hasPills = meme.category.trim().isNotEmpty || meme.tags.isNotEmpty;
  final footerH = hasPills ? 74.0 : 58.0;

  return (
    stageWidth: stageW,
    stageHeight: stageH,
    totalWidth: math.max(248.0, stageW + innerPad * 2),
    totalHeight: stageH + innerPad * 2 + footerH,
  );
}

/// Non-blocking (`IgnorePointer`) Liquid Glass side preview popover rendered in
/// the top-level `Stack` of `LibraryPage`.
class DesktopHoverPreviewOverlay extends StatelessWidget {
  const DesktopHoverPreviewOverlay({
    super.key,
    required this.controller,
  });

  final DesktopHoverPreviewController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final meme = controller.activeMeme;
        final anchorGlobal = controller.anchorGlobalRect;
        final visible = controller.isVisible;

        if (meme == null || anchorGlobal == null) {
          return const SizedBox.shrink();
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final viewportSize = constraints.biggest;
            if (viewportSize.width < 420 || viewportSize.height < 320) {
              return const SizedBox.shrink();
            }

            // Convert anchor rect from global screen coordinates to this Stack's
            // local coordinate space so nested test scaffolds align 1:1 too.
            Rect localAnchor = anchorGlobal;
            final renderObj = context.findRenderObject();
            if (renderObj is RenderBox && renderObj.hasSize) {
              final localTopLeft = renderObj.globalToLocal(anchorGlobal.topLeft);
              localAnchor = Rect.fromLTWH(
                localTopLeft.dx,
                localTopLeft.dy,
                anchorGlobal.width,
                anchorGlobal.height,
              );
            }

            final dims = computePopoverDimensions(
              meme,
              viewportSize: viewportSize,
            );
            final placement = computeSmartPopoverRect(
              anchorRect: localAnchor,
              viewportSize: viewportSize,
              popoverSize: Size(dims.totalWidth, dims.totalHeight),
              topMargin: Platform.isMacOS ? 34.0 : 18.0,
            );

            return IgnorePointer(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 140),
                    curve: Curves.easeOutCubic,
                    left: placement.rect.left,
                    top: placement.rect.top,
                    width: dims.totalWidth,
                    height: dims.totalHeight,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 130),
                      curve: Curves.easeOut,
                      opacity: visible ? 1.0 : 0.0,
                      child: AnimatedScale(
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeOutCubic,
                        scale: visible ? 1.0 : 0.94,
                        alignment: placement.placedOnRight
                            ? Alignment.centerLeft
                            : Alignment.centerRight,
                        child: _DesktopPreviewCard(
                          key: const ValueKey('desktop_hover_preview_card'),
                          meme: meme,
                          thumbFile: controller.activeThumbFile,
                          originalFile: controller.activeOriginalFile,
                          stageWidth: dims.stageWidth,
                          stageHeight: dims.stageHeight,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _DesktopPreviewCard extends StatelessWidget {
  const _DesktopPreviewCard({
    super.key,
    required this.meme,
    required this.thumbFile,
    required this.originalFile,
    required this.stageWidth,
    required this.stageHeight,
  });

  final MemeRecord meme;
  final File? thumbFile;
  final File? originalFile;
  final double stageWidth;
  final double stageHeight;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasPills = meme.category.trim().isNotEmpty || meme.tags.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.56 : 0.18),
            blurRadius: 34,
            spreadRadius: -4,
            offset: const Offset(0, 16),
          ),
        ],
      ),
      child: LiquidGlass(
        useNativeIosGlass: false,
        blurSigma: 28,
        borderRadius: BorderRadius.circular(22),
        padding: const EdgeInsets.all(12),
        tintColor: isDark
            ? const Color(0xFF181820).withValues(alpha: 0.86)
            : const Color(0xFFFFFCF7).withValues(alpha: 0.90),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Aspect-preserving uncropped visual stage
            SizedBox(
              height: stageHeight,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  decoration: BoxDecoration(
                    color: meme.isKaomoji
                        ? null
                        : (isDark
                            ? const Color(0xFF111116)
                            : const Color(0xFFF3EFE8)),
                    gradient: meme.isKaomoji
                        ? LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [p.kaomojiCardTop, p.kaomojiCardBottom],
                          )
                        : null,
                  ),
                  child: meme.isGif
                      ? _buildGifStage(p)
                      : _buildKaomojiStage(p),
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Row 1: Title + Resolution / Size metadata
            Row(
              children: [
                Expanded(
                  child: Text(
                    meme.title.isEmpty ? (meme.isGif ? 'GIF 动图' : '颜文字') : meme.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _metaSummary(meme),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: p.textSecondary,
                  ),
                ),
              ],
            ),
            // Row 2: Category & up to 3 tags (or subtle click-to-copy hint)
            if (hasPills) ...[
              const SizedBox(height: 6),
              SizedBox(
                height: 22,
                child: ClipRect(
                  child: Row(
                    children: [
                      if (meme.category.trim().isNotEmpty) ...[
                        _PreviewPill(
                          label: meme.category.trim(),
                          bg: p.accentEnd,
                          fg: p.onAccent,
                          bold: true,
                        ),
                        const SizedBox(width: 5),
                      ],
                      for (final tag in meme.tags.take(3)) ...[
                        Flexible(
                          child: _PreviewPill(
                            label: '#$tag',
                            bg: p.pillInactiveBg,
                            fg: p.pillInactiveFg,
                          ),
                        ),
                        const SizedBox(width: 5),
                      ],
                    ],
                  ),
                ),
              ),
            ] else ...[
              const SizedBox(height: 4),
              Text(
                '单击卡片即可直接复制',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: p.textSecondary.withValues(alpha: 0.85),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGifStage(MemeSyncPalette p) {
    final orig = originalFile;
    final thumb = thumbFile;
    final hasOrig = orig != null && orig.existsSync();
    final hasThumb = thumb != null && thumb.existsSync();

    return Stack(
      fit: StackFit.expand,
      children: [
        if (hasOrig)
          Center(
            child: Image.file(
              orig,
              key: ValueKey('desktop_preview_gif_${meme.id}_${orig.path}'),
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _buildFallback(p),
            ),
          )
        else if (hasThumb)
          Center(
            child: Image.file(
              thumb,
              key: ValueKey('desktop_preview_thumb_${meme.id}'),
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _buildFallback(p),
            ),
          )
        else
          _buildFallback(p),

        // Subtle cloud loading indicator when original GIF is being fetched
        if (!hasOrig && (meme.needsDownload || meme.downloadState == MemeDownloadState.downloading))
          Positioned(
            left: 10,
            bottom: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(width: 6),
                  Text(
                    '正在拉取原图动效...',
                    style: TextStyle(fontSize: 10.5, color: Colors.white),
                  ),
                ],
              ),
            ),
          ),

        // Favorite heart badge if favorited
        if (meme.isFavorite)
          Positioned(
            top: 8,
            right: 8,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.52),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.favorite_rounded,
                size: 13,
                color: Color(0xFFFF5E8A),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildKaomojiStage(MemeSyncPalette p) {
    final text = meme.textContent ?? '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: stageWidth - 28),
            child: Text(
              text,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: KaomojiTypography.style(
                color: p.textPrimary,
                fontSize: 34,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFallback(MemeSyncPalette p) {
    return Center(
      child: Icon(Icons.gif_box_outlined, size: 42, color: p.textSecondary),
    );
  }

  static String _metaSummary(MemeRecord meme) {
    if (meme.isKaomoji) return '颜文字';
    final parts = <String>[];
    if ((meme.width ?? 0) > 0 && (meme.height ?? 0) > 0) {
      parts.add('${meme.width}×${meme.height}');
    }
    final bytes = meme.byteSize ?? 0;
    if (bytes > 0) {
      if (bytes < 1024) {
        parts.add('$bytes B');
      } else if (bytes < 1024 * 1024) {
        parts.add('${(bytes / 1024).toStringAsFixed(0)} KB');
      } else {
        parts.add('${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB');
      }
    }
    return parts.isEmpty ? 'GIF' : parts.join(' · ');
  }
}

class _PreviewPill extends StatelessWidget {
  const _PreviewPill({
    required this.label,
    required this.bg,
    required this.fg,
    this.bold = false,
  });

  final String label;
  final Color bg;
  final Color fg;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
          color: fg,
        ),
      ),
    );
  }
}
