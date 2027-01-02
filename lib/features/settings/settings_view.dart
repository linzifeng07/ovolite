import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import '../../core/storage/account_storage.dart';
import '../ai_classify/ai_classify_panel.dart';
import '../auth/cloud_auth_controller.dart';
import '../auth/cloud_sync_card.dart';
import '../clipboard_poc/clipboard_poc_page.dart';
import '../library/library_actions.dart';
import '../library/widgets/liquid_glass.dart';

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
    final hoverPreviewEnabled = ref.watch(desktopHoverPreviewProvider);
    final iosStickerMode = ref.watch(iosStickerSendModeProvider);
    final autostartState = ref.watch(windowsAutostartProvider);
    final cloudAuth = ref.watch(cloudAuthProvider);
    final counts = ref.watch(libraryCountsProvider);
    final isDesktop = Platform.isMacOS || Platform.isWindows;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 110),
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

        // Appearance (System / Premium Black / Cream White)
        _SectionCard(
          title: '外观主题',
          subtitle: '极简奶油白与高级黑实时切换',
          child: SegmentedButton<AppThemePreference>(
            segments: const [
              ButtonSegment(
                value: AppThemePreference.system,
                label: Text('跟随系统'),
                icon: Icon(Icons.brightness_auto_rounded, size: 16),
              ),
              ButtonSegment(
                value: AppThemePreference.dark,
                label: Text('高级黑'),
                icon: Icon(Icons.dark_mode_rounded, size: 16),
              ),
              ButtonSegment(
                value: AppThemePreference.light,
                label: Text('奶油白'),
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

        // Cloud Sync, Supabase Account & Muse CLI Write-Only Token
        const CloudSyncPanel(),
        const SizedBox(height: 14),

        // iOS iMessage Sticker Extension quick setup (Zero App Group!)
        if (Platform.isIOS) ...[
          _SectionCard(
            title: 'iMessage 贴纸扩展',
            subtitle: '在「信息」App 点左下角 + → ovolite，支持高清大尺寸动图撕贴气泡、无损原图直发与颜文字零乱码',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '默认发送模式',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'sticker',
                      label: Text('贴纸模式（推荐）'),
                      icon: Icon(Icons.auto_awesome_outlined, size: 16),
                    ),
                    ButtonSegment(
                      value: 'lossless',
                      label: Text('原图模式（无损）'),
                      icon: Icon(Icons.gif_box_outlined, size: 16),
                    ),
                  ],
                  selected: {iosStickerMode},
                  onSelectionChanged: (set) {
                    ref
                        .read(iosStickerSendModeProvider.notifier)
                        .setMode(set.first);
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  iosStickerMode == 'sticker'
                      ? '贴纸模式：自动生成高清大尺寸 HEICS/APNG 动图贴纸（≤500KB），支持长按撕贴到聊天气泡上，发出去更大更清晰。'
                      : '原图模式：直接以附件形式发送 100% 未经重编码的原始 GIF 文件，画质与帧率完全无损，但不可撕贴到气泡。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: p.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '零 App Group 方案（兼容全能签 1 年个人定制证书）：\n'
                  '1. 点击下方复制配置（含当前默认模式，不含密码）\n'
                  '2. 首次使用：在系统「信息」→ + → ovolite 点「从剪贴板一键粘贴配置」并登录\n'
                  '3. 随时可在 iMessage 顶部点「贴纸 ⇄ / 原图 ⇄」一键切换，或在「…」菜单点「从剪贴板同步主 App 模式/配置」',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: p.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: cloudAuth.config == null
                      ? null
                      : () async {
                          final payload = jsonEncode({
                            'ovolite_imessage_config': 1,
                            'url': cloudAuth.config!.url.trim(),
                            'anon_key': cloudAuth.config!.anonKey.trim(),
                            'default_mode': iosStickerMode,
                            if (cloudAuth.userEmail != null &&
                                cloudAuth.userEmail!.isNotEmpty)
                              'email': cloudAuth.userEmail,
                          });
                          await Clipboard.setData(ClipboardData(text: payload));
                          if (context.mounted) {
                            LibraryActions.showSnack(context, '成功复制');
                          }
                        },
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 17),
                  label: Text(
                    cloudAuth.config == null
                        ? '请先在上方配置云同步'
                        : '一键复制 iMessage 贴纸配置',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // AI Auto-Classification Center (Scheme B + Scheme A with Priority & Switches)
        const AiClassifyPanel(),
        const SizedBox(height: 14),

        // Desktop hover auto-enlarge preview & default copy mode
        if (isDesktop) ...[
          if (Platform.isWindows) ...[
            _SectionCard(
              title: '开机自动启动',
              subtitle: '登录 Windows 时静默最小化启动，不遮挡桌面，可随时从任务栏或系统托盘小猫咪图标唤出',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      autostartState.loading
                          ? '正在读取系统启动项状态...'
                          : autostartState.status.enabled
                              ? '已开启（开机静默最小化启动）'
                              : '已关闭',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                      ),
                    ),
                    value: autostartState.status.enabled,
                    onChanged: (autostartState.loading || autostartState.busy)
                        ? null
                        : (value) async {
                            final res = await ref
                                .read(windowsAutostartProvider.notifier)
                                .setEnabled(value);
                            if (!context.mounted) return;
                            if (res.ok) {
                              LibraryActions.showSnack(
                                context,
                                value
                                    ? '已开启开机自动启动（开机时将静默最小化至任务栏/托盘）。'
                                    : '已关闭 Windows 开机自动启动。',
                              );
                            } else {
                              LibraryActions.showSnack(
                                context,
                                '设置开机自启动失败：${res.errorMessage ?? res.errorCode}',
                                isError: true,
                              );
                            }
                          },
                  ),
                  if (autostartState.status.needsPathSync) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.amber.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '检测到便携目录位置已变动，系统启动项仍指向旧路径。',
                              style: TextStyle(
                                fontSize: 12,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: autostartState.busy
                                ? null
                                : () async {
                                    final res = await ref
                                        .read(windowsAutostartProvider.notifier)
                                        .syncCurrentPath();
                                    if (!context.mounted) return;
                                    LibraryActions.showSnack(
                                      context,
                                      res.ok
                                          ? '已将开机自启动路径更新为当前程序位置。'
                                          : '更新路径失败：${res.errorMessage ?? res.errorCode}',
                                      isError: !res.ok,
                                    );
                                  },
                            child: const Text('更新路径'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (autostartState.status.enabled &&
                      autostartState.status.registeredCommand.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '启动命令：${autostartState.status.registeredCommand}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        color: p.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          _SectionCard(
            title: '鼠标悬停自动放大预览',
            subtitle: '悬停卡片约 0.28 秒后在侧边弹出原比例液态玻璃大预览（不裁切字幕、不挡单击复制，划过相邻卡片免等待连看）',
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(
                hoverPreviewEnabled ? '已开启（支持 GIF 动图与颜文字）' : '已关闭（仅在原卡片格内播动图）',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: p.textPrimary,
                ),
              ),
              value: hoverPreviewEnabled,
              onChanged: (value) {
                ref.read(desktopHoverPreviewProvider.notifier).setEnabled(value);
              },
            ),
          ),
          const SizedBox(height: 14),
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
                      ? 'macOS（推荐并默认使用 GIF 文件引用）：文件引用写入 public.file-url（X 网页版 / iMessage / 微信 / QQ 均可识别动图）；原始字节仅写入 com.compuserve.gif。'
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
    return LiquidGlass(
      blurSigma: 20,
      useNativeIosGlass: false,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(16),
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
