import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/models/meme_item.dart';

/// Square rounded meme tile matching the uploaded dark & light mockups.
///
/// Performance guardrail: renders static PNG thumbnail by default so 100+ GIFs
/// scroll smoothly without decoding all animations at once. Plays original GIF
/// animation on desktop mouse hover only.
class MemeCard extends StatefulWidget {
  const MemeCard({
    super.key,
    required this.meme,
    required this.thumbFile,
    required this.originalFile,
    required this.borderRadius,
    required this.onTap,
    required this.onSecondaryAction,
    required this.onToggleFavorite,
    required this.onOpenDetail,
  });

  final MemeRecord meme;
  final File? thumbFile;
  final File? originalFile;
  final double borderRadius;
  final VoidCallback onTap;
  final void Function(Offset? globalPosition) onSecondaryAction;
  final VoidCallback onToggleFavorite;
  final VoidCallback onOpenDetail;

  @override
  State<MemeCard> createState() => _MemeCardState();
}

class _MemeCardState extends State<MemeCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final isDesktop = Platform.isMacOS || Platform.isWindows;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: isDesktop ? (_) => setState(() => _hovered = true) : null,
      onExit: isDesktop ? (_) => setState(() => _hovered = false) : null,
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onLongPress: () => widget.onSecondaryAction(null),
        onSecondaryTapUp: (details) =>
            widget.onSecondaryAction(details.globalPosition),
        child: AnimatedScale(
          scale: _pressed ? 0.965 : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            decoration: BoxDecoration(
              color: p.cardSurface,
              borderRadius: BorderRadius.circular(widget.borderRadius),
              border: Border.all(
                color: _hovered
                    ? p.accentEnd.withValues(alpha: 0.85)
                    : p.border.withValues(alpha: 0.7),
                width: _hovered ? 1.5 : 1,
              ),
              boxShadow: _hovered
                  ? [
                      BoxShadow(
                        color: p.accentEnd.withValues(alpha: 0.18),
                        blurRadius: 14,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (widget.meme.isGif)
                  _buildGifVisual(p)
                else
                  _buildKaomojiVisual(p),

                // Top-left status pill (conflict / trash / cloud-not-downloaded / favorite heart)
                if (widget.meme.hasConflict)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: _MiniPill(
                      text: '冲突',
                      bg: p.warningAmber.withValues(alpha: 0.94),
                    ),
                  )
                else if (widget.meme.isDeleted)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: _MiniPill(
                      text: '剩 ${widget.meme.remainingTrashDays} 天',
                      bg: Colors.red.shade700.withValues(alpha: 0.88),
                    ),
                  )
                else if (widget.meme.downloadState ==
                    MemeDownloadState.downloading)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: p.badgeBg,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  )
                else if (widget.meme.needsDownload)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: p.badgeBg,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.cloud_download_outlined,
                        size: 13,
                        color: Colors.white,
                      ),
                    ),
                  )
                else if (widget.meme.isFavorite && !_hovered)
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: p.badgeBg,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.favorite_rounded,
                        size: 13,
                        color: Color(0xFFFF5E8A),
                      ),
                    ),
                  ),

                // Desktop hover quick actions (favorite + detail/menu)
                if (isDesktop && _hovered && !widget.meme.isDeleted)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _HoverIconButton(
                          tooltip: widget.meme.isFavorite ? '取消收藏' : '收藏',
                          icon: widget.meme.isFavorite
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          iconColor: widget.meme.isFavorite
                              ? const Color(0xFFFF5E8A)
                              : Colors.white,
                          onTap: widget.onToggleFavorite,
                        ),
                        const SizedBox(width: 6),
                        _HoverIconButton(
                          tooltip: '详情与更多',
                          icon: Icons.more_horiz_rounded,
                          iconColor: Colors.white,
                          onTap: widget.onOpenDetail,
                        ),
                      ],
                    ),
                  ),

                // Bottom-right format badge matching mockup ("GIF" / "颜文字")
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: _MiniPill(
                    text: widget.meme.isGif ? 'GIF' : '颜文字',
                    bg: p.badgeBg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGifVisual(MemeSyncPalette p) {
    final orig = widget.originalFile;
    final thumb = widget.thumbFile;

    // On desktop hover, play the original animated GIF; otherwise render static PNG thumb.
    if (_hovered && orig != null && orig.existsSync()) {
      return Image.file(
        orig,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _buildFallbackPlaceholder(p),
      );
    }

    if (thumb != null && thumb.existsSync()) {
      return Image.file(
        thumb,
        fit: BoxFit.cover,
        cacheWidth: 360,
        errorBuilder: (_, _, _) => _buildFallbackPlaceholder(p),
      );
    }

    // Fallback when thumbnail wasn't generated (e.g. headless test or rebuilt pending):
    // decode only scaled first frame or placeholder rather than crashing.
    if (orig != null && orig.existsSync()) {
      return Image.file(
        orig,
        fit: BoxFit.cover,
        cacheWidth: 360,
        errorBuilder: (_, _, _) => _buildFallbackPlaceholder(p),
      );
    }

    return _buildFallbackPlaceholder(p);
  }

  Widget _buildKaomojiVisual(MemeSyncPalette p) {
    final text = widget.meme.textContent ?? '';
    final showCaption =
        widget.meme.title.isNotEmpty && widget.meme.title != text;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.kaomojiCardTop, p.kaomojiCardBottom],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 30),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (showCaption)
            Text(
              widget.meme.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 11.5,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFallbackPlaceholder(MemeSyncPalette p) {
    return Container(
      color: p.cardSurface,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.gif_box_outlined, size: 32, color: p.textSecondary),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                widget.meme.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: p.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniPill extends StatelessWidget {
  const _MiniPill({required this.text, required this.bg});

  final String text;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
          height: 1.1,
        ),
      ),
    );
  }
}

class _HoverIconButton extends StatelessWidget {
  const _HoverIconButton({
    required this.tooltip,
    required this.icon,
    required this.iconColor,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0xBD14141D),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(icon, size: 15, color: iconColor),
          ),
        ),
      ),
    );
  }
}
