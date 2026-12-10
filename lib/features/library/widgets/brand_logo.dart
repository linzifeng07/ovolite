import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

/// Cute minimalist kitten cover avatar / app logo used across Cream White and
/// Matte Obsidian Black themes.
class MemeSyncLogoIcon extends StatelessWidget {
  const MemeSyncLogoIcon({super.key, this.size = 40});

  final double size;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final radius = size * 0.28;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: const Color(0xFFF5EFE4),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: p.border,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/images/kitten_cover.png',
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Center(
          child: Icon(
            Icons.pets_rounded,
            color: const Color(0xFF4A423A),
            size: size * 0.52,
          ),
        ),
      ),
    );
  }
}

enum CloudBadgeStatus {
  offline,
  synced,
  syncing,
  pending,
  conflict,
  error,
}

/// Honest cloud sync indicator reflecting actual Supabase connection & queue state.
class CloudStatusBadge extends StatelessWidget {
  const CloudStatusBadge({
    super.key,
    this.status = CloudBadgeStatus.offline,
    this.size = 18,
    this.tooltip,
    this.onTap,
  });

  final CloudBadgeStatus status;
  final double size;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);

    final (IconData icon, Color color, String defaultTip) = switch (status) {
      CloudBadgeStatus.offline => (
          Icons.cloud_off_rounded,
          p.textSecondary,
          '仅本地离线 · 点击配置云同步',
        ),
      CloudBadgeStatus.synced => (
          Icons.cloud_done_rounded,
          p.syncGreen,
          '已云同步',
        ),
      CloudBadgeStatus.syncing => (
          Icons.sync_rounded,
          p.textPrimary,
          '正在同步...',
        ),
      CloudBadgeStatus.pending => (
          Icons.cloud_upload_outlined,
          p.warningAmber,
          '有待同步修改',
        ),
      CloudBadgeStatus.conflict => (
          Icons.warning_amber_rounded,
          p.warningAmber,
          '存在同步冲突，需手动选择版本',
        ),
      CloudBadgeStatus.error => (
          Icons.cloud_off_rounded,
          Colors.red.shade400,
          '同步异常，点击查看或重试',
        ),
    };

    final widget = Tooltip(
      message: tooltip ?? defaultTip,
      child: Icon(icon, size: size, color: color),
    );

    if (onTap == null) return widget;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: widget,
      ),
    );
  }
}
