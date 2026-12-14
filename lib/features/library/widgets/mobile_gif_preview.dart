import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/models/meme_item.dart';
import 'liquid_glass.dart';

/// Registration entry for a visible grid tile that participates in mobile
/// hold-and-scrub GIF preview.
class PreviewCardTarget {
  const PreviewCardTarget({
    required this.meme,
    required this.thumbFile,
    required this.originalFile,
    required this.contextGetter,
  });

  final MemeRecord meme;
  final File? thumbFile;
  final File? originalFile;
  final BuildContext? Function() contextGetter;
}

/// Coordinates mobile "light-hold to preview + scrub across cards + drop onto
/// bottom Liquid Glass capsule for full action sheet".
class MobileHoldPreviewController extends ChangeNotifier {
  MobileHoldPreviewController({this.onEnsureLocalOriginal});

  final Future<void> Function(MemeRecord meme)? onEnsureLocalOriginal;

  final Map<String, PreviewCardTarget> _targets = <String, PreviewCardTarget>{};
  final GlobalKey actionPillKey = GlobalKey(debugLabel: 'preview_action_pill');

  bool _active = false;
  MemeRecord? _activeMeme;
  File? _activeThumbFile;
  File? _activeOriginalFile;
  Offset? _pointerGlobalPosition;
  bool _hoveringActionDock = false;
  bool _placePreviewLower = false;
  final Set<String> _downloadRequestedIds = <String>{};

  bool get isActive => _active && _activeMeme != null;
  MemeRecord? get activeMeme => _activeMeme;
  String? get activeMemeId => _active ? _activeMeme?.id : null;
  File? get activeThumbFile => _activeThumbFile;
  File? get activeOriginalFile => _activeOriginalFile;
  Offset? get pointerGlobalPosition => _pointerGlobalPosition;
  bool get hoveringActionDock => _hoveringActionDock;
  bool get placePreviewLower => _placePreviewLower;

  void registerTarget(PreviewCardTarget target) {
    _targets[target.meme.id] = target;
    // Keep live preview synced if metadata or downloaded original updates mid-hold.
    if (_active && _activeMeme?.id == target.meme.id) {
      final pathChanged =
          _activeOriginalFile?.path != target.originalFile?.path ||
              _activeMeme?.downloadState != target.meme.downloadState ||
              _activeMeme?.isFavorite != target.meme.isFavorite;
      _activeMeme = target.meme;
      _activeThumbFile = target.thumbFile;
      _activeOriginalFile = target.originalFile;
      if (pathChanged) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_active) notifyListeners();
        });
      }
    }
  }

  void unregisterTarget(String memeId) {
    _targets.remove(memeId);
  }

  void startPreview({
    required String memeId,
    required Offset globalPosition,
    required Size screenSize,
  }) {
    final target = _targets[memeId];
    if (target == null) return;

    _active = true;
    _activeMeme = target.meme;
    _activeThumbFile = target.thumbFile;
    _activeOriginalFile = target.originalFile;
    _pointerGlobalPosition = globalPosition;
    _hoveringActionDock = false;
    // Place preview away from the user's thumb so the animation is never covered.
    _placePreviewLower = globalPosition.dy < screenSize.height * 0.44;

    HapticFeedback.lightImpact();
    _maybeTriggerCloudDownload(target.meme);
    notifyListeners();
  }

  void updatePointer({
    required Offset globalPosition,
    required Size screenSize,
  }) {
    if (!_active) return;

    _pointerGlobalPosition = globalPosition;
    bool changed = false;

    final overDock = _isPointInActionDock(globalPosition);
    if (overDock != _hoveringActionDock) {
      _hoveringActionDock = overDock;
      HapticFeedback.mediumImpact();
      changed = true;
    }

    // Hysteresis zone so the preview smoothly glides out of the finger's way
    // without jittering near the vertical midpoint.
    if (overDock && _placePreviewLower) {
      _placePreviewLower = false;
      changed = true;
    } else if (!overDock) {
      if (!_placePreviewLower && globalPosition.dy < screenSize.height * 0.34) {
        _placePreviewLower = true;
        changed = true;
      } else if (_placePreviewLower &&
          globalPosition.dy > screenSize.height * 0.56) {
        _placePreviewLower = false;
        changed = true;
      }
    }

    // Scrub across visible grid cards when not targeting the bottom action pill.
    if (!overDock) {
      final hit = _hitTestCard(globalPosition);
      if (hit != null && hit.meme.id != _activeMeme?.id) {
        _activeMeme = hit.meme;
        _activeThumbFile = hit.thumbFile;
        _activeOriginalFile = hit.originalFile;
        HapticFeedback.selectionClick();
        _maybeTriggerCloudDownload(hit.meme);
        changed = true;
      }
    }

    if (changed) {
      notifyListeners();
    }
  }

  void endPreview({required void Function(MemeRecord meme) onOpenMenu}) {
    if (!_active) return;
    final meme = _activeMeme;
    final shouldOpenMenu = _hoveringActionDock && meme != null;
    _reset();
    if (shouldOpenMenu) {
      HapticFeedback.lightImpact();
      onOpenMenu(meme);
    }
  }

  void cancelPreview() {
    if (!_active) return;
    _reset();
  }

  void _reset() {
    _active = false;
    _activeMeme = null;
    _activeThumbFile = null;
    _activeOriginalFile = null;
    _pointerGlobalPosition = null;
    _hoveringActionDock = false;
    _placePreviewLower = false;
    notifyListeners();
  }

  void _maybeTriggerCloudDownload(MemeRecord meme) {
    if (!meme.isGif || !meme.needsDownload) return;
    if (!_downloadRequestedIds.add(meme.id)) return;
    final fetcher = onEnsureLocalOriginal;
    if (fetcher == null) return;
    fetcher(meme).whenComplete(() {
      _downloadRequestedIds.remove(meme.id);
    });
  }

  bool _isPointInActionDock(Offset globalPos) {
    final ctx = actionPillKey.currentContext;
    if (ctx == null) return false;
    final ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) return false;
    final origin = ro.localToGlobal(Offset.zero);
    final rect = (origin & ro.size).inflate(18);
    return rect.contains(globalPos);
  }

  PreviewCardTarget? _hitTestCard(Offset globalPos) {
    for (final target in _targets.values) {
      final ctx = target.contextGetter();
      if (ctx == null || !ctx.mounted) continue;
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize || !ro.attached) continue;
      final origin = ro.localToGlobal(Offset.zero);
      final rect = origin & ro.size;
      if (rect.contains(globalPos)) {
        return target;
      }
    }
    return null;
  }
}

/// Full-screen floating Liquid Glass preview overlay for mobile light-hold &
/// scrub-to-preview.
class MobileGifPreviewOverlay extends StatelessWidget {
  const MobileGifPreviewOverlay({
    super.key,
    required this.controller,
  });

  final MobileHoldPreviewController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final meme = controller.activeMeme;
        if (!controller.isActive || meme == null) {
          return const SizedBox.shrink();
        }

        final p = MemeSyncPalette.of(context);
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final media = MediaQuery.of(context);
        final topSafe = media.padding.top;
        final bottomSafe = media.padding.bottom;
        final size = media.size;

        final stageWidth = math.min(size.width - 48.0, 296.0);
        final mediaHeight = math.min(size.height * 0.34, 256.0);
        final totalStageHeight = mediaHeight + 66.0;

        final topAnchor = topSafe + 24.0;
        final bottomAnchor = math.max(
          topAnchor,
          size.height - bottomSafe - 96.0 - totalStageHeight,
        );
        final stageTop = controller.placePreviewLower ? bottomAnchor : topAnchor;

        return IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Translucent light blur veil: highlights preview while keeping
              // neighboring grid cards faintly visible so finger-scrubbing is effortless.
              BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                child: ColoredBox(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.44)
                      : const Color(0xFF1F1B16).withValues(alpha: 0.22),
                ),
              ),

              // Floating enlarged animated preview card (avoids thumb overlap)
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                top: stageTop,
                left: (size.width - stageWidth) / 2,
                width: stageWidth,
                child: TweenAnimationBuilder<double>(
                  key: const ValueKey('preview_stage_scale'),
                  tween: Tween<double>(begin: 0.86, end: 1.0),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  builder: (context, scale, child) => Transform.scale(
                    scale: scale,
                    child: child,
                  ),
                  child: LiquidGlass(
                    useNativeIosGlass: false,
                    blurSigma: 28,
                    tintOpacity: isDark ? 0.62 : 0.78,
                    borderRadius: BorderRadius.circular(28),
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: Container(
                            width: double.infinity,
                            height: mediaHeight,
                            color: isDark
                                ? const Color(0xFF101016)
                                : const Color(0xFFF3EEE6),
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 130),
                              child: _PreviewMediaBody(
                                key: ValueKey(
                                  '${meme.id}_${controller.activeOriginalFile?.path ?? ""}',
                                ),
                                meme: meme,
                                thumbFile: controller.activeThumbFile,
                                originalFile: controller.activeOriginalFile,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        if (meme.isFavorite) ...[
                                          const Icon(
                                            Icons.favorite_rounded,
                                            size: 13,
                                            color: Color(0xFFFF5E8A),
                                          ),
                                          const SizedBox(width: 4),
                                        ],
                                        Flexible(
                                          child: Text(
                                            meme.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700,
                                              color: p.textPrimary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _metaSummary(meme),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: p.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              GlassMicroPill(
                                text: meme.isGif ? 'GIF 预览' : '颜文字',
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Bottom Liquid Glass Drop Target Capsule for full action menu
              Positioned(
                left: 22,
                right: 22,
                bottom: bottomSafe + 16,
                child: Center(
                  child: AnimatedScale(
                    scale: controller.hoveringActionDock ? 1.07 : 1.0,
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOutBack,
                    child: KeyedSubtree(
                      key: controller.actionPillKey,
                      child: LiquidGlass(
                        isCapsule: true,
                        blurSigma: 28,
                        style: LiquidGlassStyle.regular,
                        tintColor: controller.hoveringActionDock
                            ? (isDark
                                ? const Color(0xFFF5F1E8).withValues(alpha: 0.28)
                                : const Color(0xFF1D1A17).withValues(alpha: 0.16))
                            : null,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              controller.hoveringActionDock
                                  ? Icons.tune_rounded
                                  : Icons.more_horiz_rounded,
                              size: 18,
                              color: p.textPrimary,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                controller.hoveringActionDock
                                    ? '松手打开操作菜单（分享 · 收藏 · 编辑 · 删除）'
                                    : '滑屏可连看 · 拖到此处松手打开更多操作',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: controller.hoveringActionDock
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _metaSummary(MemeRecord meme) {
    if (!meme.isGif) {
      return '松手关闭预览 · 单击可直接复制纯文本';
    }
    final parts = <String>[];
    if (meme.width != null && meme.height != null) {
      parts.add('${meme.width}×${meme.height}');
    }
    if (meme.frameCount != null) {
      parts.add('${meme.frameCount} 帧');
    }
    if (meme.byteSize != null) {
      parts.add(_formatBytes(meme.byteSize!));
    }
    if (parts.isEmpty) return '原始 GIF 动图预览';
    return parts.join(' · ');
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

class _PreviewMediaBody extends StatelessWidget {
  const _PreviewMediaBody({
    super.key,
    required this.meme,
    required this.thumbFile,
    required this.originalFile,
  });

  final MemeRecord meme;
  final File? thumbFile;
  final File? originalFile;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);

    if (!meme.isGif) {
      return Container(
        width: double.infinity,
        height: double.infinity,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [p.kaomojiCardTop, p.kaomojiCardBottom],
          ),
        ),
        padding: const EdgeInsets.all(20),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Text(
                meme.textContent ?? '',
                textAlign: TextAlign.center,
                style: KaomojiTypography.style(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                  height: 1.35,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final orig = originalFile;
    if (orig != null && orig.existsSync()) {
      return Center(
        child: Image.file(
          orig,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _fallbackThumb(p),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        _fallbackThumb(p),
        if (meme.needsDownload ||
            meme.downloadState == MemeDownloadState.downloading)
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(width: 8),
                  Text(
                    '正在拉取云端原图播放...',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _fallbackThumb(MemeSyncPalette p) {
    final thumb = thumbFile;
    if (thumb != null && thumb.existsSync()) {
      return Center(
        child: Image.file(
          thumb,
          fit: BoxFit.contain,
          gaplessPlayback: true,
        ),
      );
    }
    return Center(
      child: Icon(
        Icons.gif_box_outlined,
        size: 48,
        color: p.textSecondary,
      ),
    );
  }
}
