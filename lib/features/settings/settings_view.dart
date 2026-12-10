import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import '../../core/storage/account_storage.dart';
import '../clipboard_poc/clipboard_poc_page.dart';
import '../library/library_actions.dart';

class SettingsView extends ConsumerStatefulWidget {
  const SettingsView({super.key, this.onCloseDesktop});

  final VoidCallback? onCloseDesktop;

  @override
  ConsumerState<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends ConsumerState<SettingsView> {
  StorageUsageStats? _usage;
  bool _rebuilding = false;

  @override
  void initState() {
    super.initState();
    _refreshStats();
  }

  Future<void> _refreshStats() async {
    final env = ref.read(appEnvironmentProvider).asData?.value;
    if (env == null) return;
    final stats = await env.storage.computeUsageStats();
    if (mounted) {
      setState(() => _usage = stats);
    }
  }

  Future<void> _rebuildThumbs() async {
    setState(() => _rebuilding = true);
    try {
      final service = ref.read(libraryServiceProvider);
      final rebuilt = await service.rebuildThumbnails(forceAll: true);
      await _refreshStats();
      if (mounted) {
        LibraryActions.showSnack(context, '已重建 $rebuilt 张静态首帧缩略图（原图未改动）。');
      }
    } finally {
      if (mounted) setState(() => _rebuilding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final themePref = ref.watch(themePreferenceProvider);
    final copyMode = ref.watch(desktopCopyModeProvider);
    final counts = ref.watch(libraryCountsProvider);
    final isDesktop = Platform.isMacOS || Platform.isWindows;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            Text(
              '设置',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: p.textPrimary,
              ),
            ),
            const Spacer(),
            if (widget.onCloseDesktop != null)
              TextButton.icon(
                onPressed: widget.onCloseDesktop,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('返回表情库'),
              ),
          ],
        ),
        const SizedBox(height: 16),

        // Appearance (System / Dark / Light)
        _SectionCard(
          title: '外观主题',
          subtitle: '支持深色模式与浅色模式实时切换',
          child: SegmentedButton<AppThemePreference>(
            segments: const [
              ButtonSegment(
                value: AppThemePreference.system,
                label: Text('跟随系统'),
                icon: Icon(Icons.brightness_auto_rounded, size: 16),
              ),
              ButtonSegment(
                value: AppThemePreference.dark,
                label: Text('深色'),
                icon: Icon(Icons.dark_mode_rounded, size: 16),
              ),
              ButtonSegment(
                value: AppThemePreference.light,
                label: Text('浅色'),
                icon: Icon(Icons.light_mode_rounded, size: 16),
              ),
            ],
            selected: {themePref},
            onSelectionChanged: (set) {
              ref.read(themePreferenceProvider.notifier).setTheme(set.first);
            },
          ),
        ),
        const SizedBox(height: 14),

        // Desktop default copy mode
        if (isDesktop) ...[
          _SectionCard(
            title: '桌面端单击卡片默认复制方式',
            subtitle: '右键菜单仍可随时单独切换；绝不把静态首帧或文件路径冒充为原始 GIF 字节',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<DesktopCopyMode>(
                  segments: const [
                    ButtonSegment(
                      value: DesktopCopyMode.rawGifBytes,
                      label: Text('原始 GIF 字节'),
                      icon: Icon(Icons.gif_box_outlined, size: 16),
                    ),
                    ButtonSegment(
                      value: DesktopCopyMode.fileReference,
                      label: Text('GIF 文件引用'),
                      icon: Icon(Icons.insert_drive_file_outlined, size: 16),
                    ),
                  ],
                  selected: {copyMode},
                  onSelectionChanged: (set) {
                    ref.read(desktopCopyModeProvider.notifier).setMode(set.first);
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  Platform.isMacOS
                      ? 'macOS：原始字节写入 com.compuserve.gif；文件引用写入 public.file-url。'
                      : 'Windows：原始字节写入注册格式 "GIF"；文件引用写入 CF_HDROP（微信/QQ 桌面端常用）。',
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Local storage & cache
        _SectionCard(
          title: '本地离线存储与缩略图缓存',
          subtitle: '原 GIF 字节保存在应用私有目录且绝不重编码；缩略图为可重建静态首帧缓存',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '有效条目：${counts.totalActive}（含收藏 ${counts.favoritesCount}）｜回收站：${counts.trashCount}\n'
                '本地原图缓存：${_usage?.originalsCount ?? 0} 个（${_formatBytes(_usage?.originalsBytes ?? 0)}）｜'
                '缩略图缓存：${_usage?.thumbsCount ?? 0} 张（${_formatBytes(_usage?.thumbsBytes ?? 0)}）',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _rebuilding ? null : _rebuildThumbs,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(_rebuilding ? '正在重建...' : '重建缩略图缓存'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await LibraryActions.importStarterSamples(context, ref);
                      await _refreshStats();
                    },
                    icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: const Text('载入内置测试样本'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Full backup & restore
        _SectionCard(
          title: '原图导出与全量备份恢复',
          subtitle: '同步不是备份。导出目录包含所有原始 GIF 与带 SHA-256 校验清单的 manifest.json',
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => LibraryActions.exportFullBackup(context, ref),
                icon: const Icon(Icons.backup_outlined, size: 18),
                label: const Text('导出全量备份'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await LibraryActions.restoreFullBackup(context, ref);
                  await _refreshStats();
                },
                icon: const Icon(Icons.restore_page_outlined, size: 18),
                label: const Text('从备份目录恢复'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Cloud sync status (Stage 2 placeholder — honest)
        _SectionCard(
          title: '云同步与 Muse 接口（阶段 2）',
          subtitle: '当前处于阶段 1 离线本地 MVP；阶段 2 将接入 Supabase 账号登录、三端同步与 Muse HTTPS 导入接口',
          child: Row(
            children: [
              Icon(Icons.cloud_off_rounded, size: 18, color: p.textSecondary),
              const SizedBox(width: 8),
              Text(
                '当前账户命名空间：local_offline（仅本地）',
                style: TextStyle(fontSize: 13, color: p.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Stage 0 clipboard diagnostic tool shortcut
        _SectionCard(
          title: '剪贴板诊断与 SHA-256 自检工具',
          subtitle: '随时在 Windows / macOS / iPhone 复核剪贴板写读 SHA-256 与格式列表',
          child: OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ClipboardPocPage(),
                ),
              );
            },
            icon: const Icon(Icons.science_outlined, size: 18),
            label: const Text('打开阶段 0 剪贴板自检工具'),
          ),
        ),
      ],
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MiB';
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(fontSize: 12.5, color: p.textSecondary),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}
