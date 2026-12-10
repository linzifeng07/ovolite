import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/config/supabase_config.dart';
import '../library/library_actions.dart';
import '../sync/cloud_gateway.dart';
import 'cloud_auth_controller.dart';

/// Full Stage 2 Cloud Sync, Supabase Account Login, and Muse CLI Write-Only
/// Ingest Token management panel.
class CloudSyncPanel extends ConsumerStatefulWidget {
  const CloudSyncPanel({super.key});

  @override
  ConsumerState<CloudSyncPanel> createState() => _CloudSyncPanelState();
}

class _CloudSyncPanelState extends ConsumerState<CloudSyncPanel> {
  final _urlCtrl = TextEditingController();
  final _anonKeyCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _tokenLabelCtrl = TextEditingController(text: 'Muse CLI');

  bool _configPopulated = false;
  bool _showConfigForm = false;
  bool _loadingTokens = false;
  List<IngestTokenInfo> _tokens = const [];
  CreatedIngestToken? _justCreatedToken;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _anonKeyCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _tokenLabelCtrl.dispose();
    super.dispose();
  }

  void _syncConfigFields(CloudAuthState auth) {
    if (_configPopulated || !auth.initialized) return;
    _configPopulated = true;
    if (auth.config != null) {
      _urlCtrl.text = auth.config!.url;
      _anonKeyCtrl.text = auth.config!.anonKey;
    } else {
      _showConfigForm = true;
    }
    if (auth.isSignedIn) {
      Future.microtask(_loadTokens);
    }
  }

  Future<void> _saveConfig() async {
    final cfg = SupabaseConfig(
      url: _urlCtrl.text,
      anonKey: _anonKeyCtrl.text,
    );
    final err = cfg.validate();
    if (err != null) {
      LibraryActions.showSnack(context, err, isError: true);
      return;
    }
    try {
      await ref.read(cloudAuthProvider.notifier).saveAndConnectConfig(cfg);
      if (mounted) {
        setState(() => _showConfigForm = false);
        LibraryActions.showSnack(context, '已保存 Supabase 连接配置。');
      }
    } catch (e) {
      if (mounted) {
        LibraryActions.showSnack(context, '保存配置失败：$e', isError: true);
      }
    }
  }

  Future<void> _signIn() async {
    if (_emailCtrl.text.trim().isEmpty || _passwordCtrl.text.isEmpty) {
      LibraryActions.showSnack(context, '请输入邮箱和密码。', isError: true);
      return;
    }
    try {
      await ref.read(cloudAuthProvider.notifier).signIn(
            email: _emailCtrl.text,
            password: _passwordCtrl.text,
          );
      _passwordCtrl.clear();
      if (mounted) {
        LibraryActions.showSnack(context, '登录成功，已开始同步云端快照。');
        await _loadTokens();
      }
    } catch (e) {
      if (mounted) {
        LibraryActions.showSnack(context, '登录失败：$e', isError: true);
      }
    }
  }

  Future<void> _resetPassword() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty) {
      LibraryActions.showSnack(context, '请先填写邮箱地址再发送重置邮件。', isError: true);
      return;
    }
    try {
      await ref.read(cloudAuthProvider.notifier).sendPasswordReset(email);
      if (mounted) {
        LibraryActions.showSnack(context, '已向 $email 发送密码重置邮件（请检查收件箱与垃圾箱）。');
      }
    } catch (e) {
      if (mounted) {
        LibraryActions.showSnack(context, '发送重置邮件失败：$e', isError: true);
      }
    }
  }

  Future<void> _signOut() async {
    final pendingCount =
        ref.read(pendingOutboxCountProvider).asData?.value ?? 0;
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出云端登录'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('退出后将清除本机系统安全存储（Keychain/凭据库）中的登录令牌。请选择如何处理本机离线缓存：'),
            if (pendingCount > 0) ...[
              const SizedBox(height: 10),
              Text(
                '注意：当前仍有 $pendingCount 条未同步操作！若选择清除本机缓存，未上传修改将会丢失。',
                style: TextStyle(
                  color: Colors.red.shade400,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '清除本机缓存',
              style: TextStyle(color: Colors.red.shade400),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('保留离线缓存（推荐）'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;

    final env = ref.read(appEnvironmentProvider).asData?.value;
    await ref.read(cloudAuthProvider.notifier).signOut(
          clearLocalAccountData: choice,
          currentAccountStorage: env?.storage,
        );
    if (mounted) {
      setState(() {
        _tokens = const [];
        _justCreatedToken = null;
      });
      LibraryActions.showSnack(
        context,
        choice ? '已退出登录并清除本机缓存。' : '已退出登录，本地缓存已保留。',
      );
    }
  }

  Future<void> _migrateOfflineItems() async {
    final service = ref.read(libraryServiceProvider);
    final migrated = await service.migrateFromOfflineNamespace();
    if (!mounted) return;
    if (migrated > 0) {
      LibraryActions.showSnack(context, '已将 $migrated 个离线本地条目并入当前账号并开始同步。');
      await ref.read(cloudAuthProvider.notifier).triggerSync();
    } else {
      LibraryActions.showSnack(context, '离线本地库中没有需要迁移的新条目。');
    }
  }

  Future<void> _loadTokens() async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) return;
    setState(() => _loadingTokens = true);
    try {
      final list = await gw.listIngestTokens();
      if (mounted) setState(() => _tokens = list);
    } catch (_) {
      // Quietly ignore if offline.
    } finally {
      if (mounted) setState(() => _loadingTokens = false);
    }
  }

  Future<void> _createToken() async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) return;
    try {
      final created = await gw.createIngestToken(
        _tokenLabelCtrl.text.trim().isEmpty
            ? 'Muse CLI'
            : _tokenLabelCtrl.text.trim(),
      );
      if (mounted) {
        setState(() => _justCreatedToken = created);
        await _loadTokens();
        if (mounted) {
          LibraryActions.showSnack(context, '已生成只写导入 Token（明文仅展示一次，请立即复制给 Muse）。');
        }
      }
    } catch (e) {
      if (mounted) {
        LibraryActions.showSnack(context, '生成 Token 失败：$e', isError: true);
      }
    }
  }

  Future<void> _revokeToken(IngestTokenInfo token) async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) return;
    try {
      await gw.revokeIngestToken(token.id);
      await _loadTokens();
      if (mounted) {
        LibraryActions.showSnack(context, '已吊销 Token「${token.label}」。');
      }
    } catch (e) {
      if (mounted) {
        LibraryActions.showSnack(context, '吊销失败：$e', isError: true);
      }
    }
  }

  String _buildMusePromptSnippet(String endpointUrl, String token) {
    return '''
请记住我的 MemeSync 表情包导入接口（仅限写入导入，可随时向它发送 GIF 或颜文字）：

- 接口地址：$endpointUrl
- 请求头：X-MemeSync-Token: $token

1) 上传你刚下载好的本地 GIF 文件（推荐，multipart/form-data）：
curl -X POST "$endpointUrl" \\
  -H "X-MemeSync-Token: $token" \\
  -F "file=@/path/to/meme.gif" \\
  -F "title=名称" \\
  -F "category=猫猫" \\
  -F "tags=可爱,动图"

2) 导入颜文字（application/json）：
curl -X POST "$endpointUrl" \\
  -H "X-MemeSync-Token: $token" \\
  -H "Content-Type: application/json" \\
  -d '{"type":"kaomoji","text":"(=^･ω･^=)","title":"小猫咪","category":"猫猫","tags":["颜文字"]}'
''';
  }

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final auth = ref.watch(cloudAuthProvider);
    final pendingCount =
        ref.watch(pendingOutboxCountProvider).asData?.value ?? 0;
    final allMemes = ref.watch(allMemesProvider).asData?.value ?? const [];
    final conflictCount = allMemes.where((m) => m.hasConflict).length;

    _syncConfigFields(auth);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Supabase project connection config
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.cardSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Supabase 云同步',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _showConfigForm = !_showConfigForm),
                    child: Text(
                      _showConfigForm
                          ? '收起连接配置'
                          : (auth.isConfigured ? '修改项目配置' : '配置 Supabase'),
                    ),
                  ),
                ],
              ),
              Text(
                auth.isSignedIn
                    ? '已登录：${auth.userEmail ?? auth.userId}（数据目录按账号严格隔离）'
                    : (auth.isConfigured
                        ? '已连接项目 ${auth.config!.url}，请使用在 Supabase 控制台创建的个人邮箱密码登录。'
                        : '填写你的 Supabase Project URL 与 Publishable/Anon Key（禁止填入 service_role key）。'),
                style: TextStyle(fontSize: 12.5, color: p.textSecondary),
              ),
              if (auth.authNotice != null) ...[
                const SizedBox(height: 8),
                Text(
                  auth.authNotice!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: p.warningAmber,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (_showConfigForm) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Supabase Project URL',
                    hintText: 'https://your-project-ref.supabase.co',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _anonKeyCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Publishable / Anon Key（绝不填 service_role）',
                    hintText: 'eyJ... 或 sb_publishable_...',
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: auth.isBusy ? null : _saveConfig,
                  child: const Text('保存并连接项目'),
                ),
              ],

              // Login form (when configured & signed out)
              if (auth.isConfigured && !auth.isSignedIn) ...[
                const SizedBox(height: 14),
                Divider(color: p.border),
                const SizedBox(height: 12),
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: '登录邮箱（在 Supabase 控制台创建）',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _passwordCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '密码'),
                  onSubmitted: (_) => _signIn(),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: auth.isBusy ? null : _signIn,
                      icon: const Icon(Icons.login_rounded, size: 18),
                      label: Text(auth.isBusy ? '登录中...' : '登录同步账户'),
                    ),
                    TextButton(
                      onPressed: auth.isBusy ? null : _resetPassword,
                      child: const Text('忘记密码 / 发送重置邮件'),
                    ),
                  ],
                ),
              ],

              // Sync controls (when signed in)
              if (auth.isSignedIn) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.inputFill,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.border),
                  ),
                  child: Text(
                    '同步状态：${auth.isSyncing ? "同步中..." : (conflictCount > 0 ? "存在 $conflictCount 项冲突" : (auth.syncError != null ? "同步异常" : (pendingCount > 0 ? "等待同步 $pendingCount 项" : "已同步")))}\n'
                    '上次同步：${auth.lastSyncedAt != null ? auth.lastSyncedAt!.toLocal().toString().substring(0, 19) : "尚未同步"}'
                    '${auth.syncError != null ? "\n错误详情：${auth.syncError}" : ""}',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: p.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: auth.isSyncing
                          ? null
                          : () => ref
                              .read(cloudAuthProvider.notifier)
                              .triggerSync(retryFailed: true),
                      icon: const Icon(Icons.sync_rounded, size: 18),
                      label: Text(auth.isSyncing ? '同步中...' : '立即同步 / 重试'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _migrateOfflineItems,
                      icon: const Icon(Icons.drive_file_move_outlined, size: 18),
                      label: const Text('导入离线本地库'),
                    ),
                    TextButton.icon(
                      onPressed: auth.isBusy ? null : _signOut,
                      icon: Icon(
                        Icons.logout_rounded,
                        size: 18,
                        color: Colors.red.shade400,
                      ),
                      label: Text(
                        '退出登录',
                        style: TextStyle(color: Colors.red.shade400),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),

        // 2. Muse CLI Write-Only Ingest Tokens panel (when signed in)
        if (auth.isSignedIn && auth.config != null) ...[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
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
                  'Muse 命令行直连接口（只写导入 Token）',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '给 Muse 专属的只写导入令牌（仅存哈希，限流 30 次/分钟，不可读取或删库，可随时吊销）。',
                  style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                ),
                const SizedBox(height: 10),
                SelectableText(
                  'POST ${auth.config!.ingestEndpointUrl}',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: p.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _tokenLabelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Token 备注名称',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      onPressed: _createToken,
                      icon: const Icon(Icons.key_rounded, size: 17),
                      label: const Text('生成新 Token'),
                    ),
                  ],
                ),
                if (_justCreatedToken != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: p.inputFill,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.syncGreen),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '新生成的 Token（仅展示一次，请立即保存或发给 Muse）：',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: p.syncGreen,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SelectableText(
                          _justCreatedToken!.plaintextToken,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () async {
                                final snippet = _buildMusePromptSnippet(
                                  auth.config!.ingestEndpointUrl,
                                  _justCreatedToken!.plaintextToken,
                                );
                                await Clipboard.setData(
                                  ClipboardData(text: snippet),
                                );
                                if (context.mounted) {
                                  LibraryActions.showSnack(
                                    context,
                                    '已复制完整 Muse 对接指令，直接粘贴发给 Muse 即可！',
                                  );
                                }
                              },
                              icon: const Icon(Icons.copy_all_rounded, size: 17),
                              label: const Text('一键复制给 Muse 的对接指令'),
                            ),
                            OutlinedButton(
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(
                                    text: _justCreatedToken!.plaintextToken,
                                  ),
                                );
                                if (context.mounted) {
                                  LibraryActions.showSnack(context, '已复制 Token。');
                                }
                              },
                              child: const Text('仅复制 Token'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (_loadingTokens)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: LinearProgressIndicator(),
                  )
                else if (_tokens.isEmpty)
                  Text(
                    '尚未创建导入 Token。',
                    style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                  )
                else
                  Column(
                    children: [
                      for (final t in _tokens)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            t.label,
                            style: TextStyle(
                              fontSize: 13.5,
                              decoration: t.isRevoked
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                          subtitle: Text(
                            t.isRevoked
                                ? '已吊销'
                                : '创建于 ${t.createdAt.toLocal().toString().substring(0, 16)}'
                                    '${t.lastUsedAt != null ? " · 最近使用 ${t.lastUsedAt!.toLocal().toString().substring(0, 16)}" : ""}',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          trailing: t.isRevoked
                              ? null
                              : TextButton(
                                  onPressed: () => _revokeToken(t),
                                  child: Text(
                                    '吊销',
                                    style: TextStyle(color: Colors.red.shade400),
                                  ),
                                ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
