import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

/// Rounded-square purple gradient app icon matching the MemeSync mockups.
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
        gradient: p.brandGradient,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: p.accentEnd.withValues(alpha: 0.28),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Center(
        child: Icon(
          Icons.landscape_rounded,
          color: Colors.white,
          size: size * 0.56,
        ),
      ),
    );
  }
}

/// Honest cloud sync indicator: Stage 1 is local offline mode, Stage 2 will
/// switch to green synced state once Supabase sync is connected.
class CloudStatusBadge extends StatelessWidget {
  const CloudStatusBadge({
    super.key,
    this.isCloudConnected = false,
    this.size = 18,
  });

  final bool isCloudConnected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    return Tooltip(
      message: isCloudConnected
          ? '云端同步已开启'
          : '离线本地模式（阶段 2 将接入 Supabase 云同步）',
      child: Icon(
        isCloudConnected ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
        size: size,
        color: isCloudConnected ? p.syncGreen : p.textSecondary,
      ),
    );
  }
}
