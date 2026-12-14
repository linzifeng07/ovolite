import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../auth/cloud_auth_controller.dart';
import '../library/library_actions.dart';
import '../library/widgets/liquid_glass.dart';
import 'ai_classify_config.dart';
import 'ai_classify_controller.dart';
import 'ai_classify_preview_dialog.dart';

/// Settings panel managing BOTH Scheme B (App Vision API) and Scheme A (Muse
/// Controlled Organize Bridge) with independent switches and live priority order.
class AiClassifyPanel extends ConsumerStatefulWidget {
  const AiClassifyPanel({super.key});

  @override
  ConsumerState<AiClassifyPanel> createState() => _AiClassifyPanelState();
}

class _AiClassifyPanelState extends ConsumerState<AiClassifyPanel> {
  final _baseUrlCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  final _tokenLabelCtrl = TextEditingController(text: 'Muse 分类整理');
  bool _syncedInitialFields = false;
  bool _obscureApiKey = true;
  bool _creatingToken = false;

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _apiKeyCtrl.dispose();
    _tokenLabelCtrl.dispose();
    super.dispose();
  }

  void _syncFieldsOnce(AiClassifyState ai) {
    if (_syncedInitialFields || !ai.initialized) return;
    _syncedInitialFields = true;
    _baseUrlCtrl.text = ai.settings.baseUrl;
    _modelCtrl.text = ai.settings.model;
    _apiKeyCtrl.text = ai.settings.apiKey;
  }

  Future<void> _saveSchemeBConfig() async {
    await ref.read(aiClassifyProvider.notifier).saveAppApiConfig(
          baseUrl: _baseUrlCtrl.text,
          apiKey: _apiKeyCtrl.text,
          model: _modelCtrl.text,
        );
    if (mounted) {
      LibraryActions.showSnack(context, '已保存方案 B 视觉 API 配置（密钥仅存本机加密区）。');
    }
  }

  Future<void> _testSchemeB() async {
    await ref.read(aiClassifyProvider.notifier).saveAppApiConfig(
          baseUrl: _baseUrlCtrl.text,
          apiKey: _apiKeyCtrl.text,
          model: _modelCtrl.text,
        );
    final res = await ref.read(aiClassifyProvider.notifier).testAppApiConnection();
    if (mounted) {
      LibraryActions.showSnack(context, res.message, isError: !res.ok);
    }
  }

  Future<void> _createOrganizeToken() async {
    setState(() => _creatingToken = true);
    try {
      await ref
          .read(aiClassifyProvider.notifier)
          .createOrganizeToken(_tokenLabelCtrl.text);
      if (mounted) {
        LibraryActions.showSnack(context, '已生成 Muse 分类整理令牌（仅限整理，无删库权限）。');
      }
    } catch (e) {
      if (mounted) {
        LibraryActions.showSnack(
          context,
          '生成整理令牌失败（请确认已执行 202612140001 迁移 SQL）：$e',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _creatingToken = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final ai = ref.watch(aiClassifyProvider);
    final auth = ref.watch(cloudAuthProvider);
    final counts = ref.watch(libraryCountsProvider);
    final allMemes = ref.watch(allMemesProvider).asData?.value ?? const [];
    final notifier = ref.read(aiClassifyProvider.notifier);

    _syncFieldsOnce(ai);

    final settings = ai.settings;
    final candidates = notifier.selectCandidates(allMemes);
    final primary = settings.primaryProvider;
    final secondary = settings.secondaryProvider;

    return LiquidGlass(
      blurSigma: 20,
      useNativeIosGlass: false,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome_rounded, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'AI 自动分类与打标（方案 B + 方案 A）',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: ai.isRunningBatch
                    ? null
                    : () => triggerAiClassificationFlow(context, ref),
                icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                label: Text('一键整理 (${candidates.length})'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '支持 App 内置视觉 API（方案 B）与 Muse 受控分类接口（方案 A）双引擎协作，'
            '默认方案 B 优先，可随时单独开关或互换优先级。',
            style: TextStyle(fontSize: 12.5, color: p.textSecondary),
          ),
          const SizedBox(height: 14),

          // Priority Order & Independent Switches Card
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.inputFill.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '引擎优先级与独立开关',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    OutlinedButton.icon(
                      onPressed: notifier.swapPriority,
                      icon: const Icon(Icons.swap_vert_rounded, size: 16),
                      label: const Text('互换优先级'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _ProviderPriorityRow(
                  rank: 1,
                  kind: primary,
                  enabled: settings.isProviderEnabled(primary),
                  statusText: _providerStatus(primary, settings, auth.isSignedIn),
                  onToggle: (v) => primary == AiClassifyProviderKind.appVisionApi
                      ? notifier.setAppApiEnabled(v)
                      : notifier.setMuseBridgeEnabled(v),
                ),
                const SizedBox(height: 6),
                _ProviderPriorityRow(
                  rank: 2,
                  kind: secondary,
                  enabled: settings.isProviderEnabled(secondary),
                  statusText: _providerStatus(secondary, settings, auth.isSignedIn),
                  onToggle: (v) => secondary == AiClassifyProviderKind.appVisionApi
                      ? notifier.setAppApiEnabled(v)
                      : notifier.setMuseBridgeEnabled(v),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Shared classification guardrails
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilterChip(
                label: const Text('4 帧 2×2 拼图看动图'),
                selected: settings.use4FrameCollage,
                onSelected: (v) => notifier.updateOptions(use4FrameCollage: v),
              ),
              FilterChip(
                label: const Text('仅整理未分类/乱码名'),
                selected: settings.onlyUnclassified,
                onSelected: (v) => notifier.updateOptions(onlyUnclassified: v),
              ),
              FilterChip(
                label: const Text('允许 AI 新建分类'),
                selected: settings.allowNewCategories,
                onSelected: (v) => notifier.updateOptions(allowNewCategories: v),
              ),
              FilterChip(
                label: const Text('导入新图自动分类'),
                selected: settings.autoClassifyOnImport,
                onSelected: (v) =>
                    notifier.updateOptions(autoClassifyOnImport: v),
              ),
            ],
          ),

          const SizedBox(height: 14),
          Divider(height: 1, color: p.border.withValues(alpha: 0.7)),
          const SizedBox(height: 12),

          // Scheme B: App Built-In OpenAI-Compatible Vision API Config
          Text(
            '方案 B：App 内置视觉 API 配置（OpenAI 兼容，密钥仅存本机）',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in kAiVisionPresets)
                ActionChip(
                  label: Text(preset.name, style: const TextStyle(fontSize: 12)),
                  onPressed: () {
                    setState(() {
                      _baseUrlCtrl.text = preset.baseUrl;
                      _modelCtrl.text = preset.model;
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _baseUrlCtrl,
            decoration: const InputDecoration(
              labelText: 'API Base URL',
              hintText: 'https://generativelanguage.googleapis.com/v1beta/openai',
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _modelCtrl,
                  decoration: const InputDecoration(
                    labelText: '视觉模型名（Model）',
                    hintText: 'gemini-2.5-flash-lite / gpt-4o-mini / qwen-vl-plus',
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _apiKeyCtrl,
            obscureText: _obscureApiKey,
            decoration: InputDecoration(
              labelText: 'API Key（本地 Ollama 可留空）',
              isDense: true,
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureApiKey
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscureApiKey = !_obscureApiKey),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _saveSchemeBConfig,
                icon: const Icon(Icons.save_outlined, size: 17),
                label: const Text('保存方案 B 配置'),
              ),
              OutlinedButton.icon(
                onPressed: ai.testingConnection ? null : _testSchemeB,
                icon: const Icon(Icons.wifi_tethering_rounded, size: 17),
                label: Text(ai.testingConnection ? '测试中...' : '测试连接'),
              ),
              OutlinedButton.icon(
                onPressed: ai.isRunningBatch
                    ? null
                    : () => triggerAiClassificationFlow(
                          context,
                          ref,
                          forceProvider: AiClassifyProviderKind.appVisionApi,
                        ),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('立即用方案 B 整理'),
              ),
            ],
          ),

          const SizedBox(height: 16),
          Divider(height: 1, color: p.border.withValues(alpha: 0.7)),
          const SizedBox(height: 12),

          // Scheme A: Muse Controlled Organize API Section
          Text(
            '方案 A：Muse 外部受控整理接口（仅限读写分类/标签，无删库权限）',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            auth.isSignedIn && auth.config != null
                ? '接口地址：${auth.config!.organizeEndpointUrl}\n'
                  '上方关闭方案 A 开关后，服务端会立即返回 403 拒绝调用；支持 5 分钟短时签名图与 revision 乐观锁。'
                : '登录 Supabase 云同步后，可在此生成独立的 Muse 分类整理令牌（ms_org_...）。',
            style: TextStyle(fontSize: 12, color: p.textSecondary),
          ),
          if (auth.isSignedIn && auth.config != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _tokenLabelCtrl,
                    decoration: const InputDecoration(
                      labelText: '整理令牌备注名',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _creatingToken ? null : _createOrganizeToken,
                  icon: const Icon(Icons.key_rounded, size: 17),
                  label: Text(_creatingToken ? '生成中...' : '生成整理 Token'),
                ),
              ],
            ),
            if (ai.justCreatedOrganizeToken != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: p.inputFill,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.syncGreen.withValues(alpha: 0.6)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '新整理令牌（明文仅展示这一次）：',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: p.syncGreen,
                      ),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      ai.justCreatedOrganizeToken!.plaintextToken,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: () async {
                            final snippet =
                                AiClassifyController.buildMuseOrganizePrompt(
                              endpointUrl: auth.config!.organizeEndpointUrl,
                              token:
                                  ai.justCreatedOrganizeToken!.plaintextToken,
                              existingCategories: counts.allCategories,
                              allowNewCategories: settings.allowNewCategories,
                              pendingCount: candidates.length,
                            );
                            await Clipboard.setData(
                              ClipboardData(text: snippet),
                            );
                            if (context.mounted) {
                              LibraryActions.showSnack(context, '成功复制');
                            }
                          },
                          icon: const Icon(Icons.copy_all_rounded, size: 16),
                          label: const Text('一键复制给 Muse 的整理指令'),
                        ),
                        OutlinedButton(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(
                                text:
                                    ai.justCreatedOrganizeToken!.plaintextToken,
                              ),
                            );
                            if (context.mounted) {
                              LibraryActions.showSnack(context, '成功复制');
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
            const SizedBox(height: 8),
            if (ai.loadingTokens)
              const LinearProgressIndicator()
            else if (ai.organizeTokens.isEmpty)
              Text(
                '尚未创建 Muse 整理令牌。',
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              )
            else
              Column(
                children: [
                  for (final t in ai.organizeTokens)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        t.label,
                        style: TextStyle(
                          fontSize: 13,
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
                              onPressed: () => notifier.revokeOrganizeToken(t.id),
                              child: Text(
                                '吊销',
                                style: TextStyle(color: Colors.red.shade400),
                              ),
                            ),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  static String _providerStatus(
    AiClassifyProviderKind kind,
    AiClassifySettings settings,
    bool cloudSignedIn,
  ) {
    final enabled = settings.isProviderEnabled(kind);
    if (!enabled) return '已关闭';
    return switch (kind) {
      AiClassifyProviderKind.appVisionApi => settings.isAppApiConfigured
          ? '已开启 · 模型 ${settings.model}'
          : '已开启 · 待填 API Key',
      AiClassifyProviderKind.museBridge =>
        cloudSignedIn ? '已开启 · 服务端允许调用' : '已开启 · 待登录云同步',
    };
  }
}

class _ProviderPriorityRow extends StatelessWidget {
  const _ProviderPriorityRow({
    required this.rank,
    required this.kind,
    required this.enabled,
    required this.statusText,
    required this.onToggle,
  });

  final int rank;
  final AiClassifyProviderKind kind;
  final bool enabled;
  final String statusText;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: p.cardSurface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: rank == 1 && enabled
              ? p.accentEnd.withValues(alpha: 0.45)
              : p.border.withValues(alpha: 0.6),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              gradient: rank == 1 && enabled ? p.brandGradient : null,
              color: rank == 1 && enabled ? null : p.inputFill,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '优先级 $rank',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: rank == 1 && enabled ? p.onAccent : p.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  kind.displayName,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: enabled ? p.textPrimary : p.textSecondary,
                  ),
                ),
                Text(
                  statusText,
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
              ],
            ),
          ),
          Switch(
            value: enabled,
            onChanged: onToggle,
          ),
        ],
      ),
    );
  }
}
