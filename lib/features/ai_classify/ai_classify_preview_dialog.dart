import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import '../auth/cloud_auth_controller.dart';
import '../library/library_actions.dart';
import 'ai_classify_config.dart';
import 'ai_classify_controller.dart';
import 'vision_classifier_client.dart';

/// Unified entry point for triggering AI classification respecting user's
/// priority order (`B > A` or `A > B`) and independent switches.
Future<void> triggerAiClassificationFlow(
  BuildContext context,
  WidgetRef ref, {
  AiClassifyProviderKind? forceProvider,
}) async {
  final aiState = ref.read(aiClassifyProvider);
  final settings = aiState.settings;
  final auth = ref.read(cloudAuthProvider);
  final allMemes = ref.read(allMemesProvider).asData?.value ?? const [];
  final counts = ref.read(libraryCountsProvider);

  final provider = forceProvider ??
      settings.resolveActiveProvider(cloudSignedIn: auth.isSignedIn);

  if (provider == null) {
    if (!settings.appApiEnabled && !settings.museBridgeEnabled) {
      LibraryActions.showSnack(
        context,
        '请先在「设置 → AI 自动分类」中开启方案 B 或方案 A。',
        isError: true,
      );
      return;
    }
    if (settings.appApiEnabled && !settings.isAppApiConfigured) {
      LibraryActions.showSnack(
        context,
        '方案 B 已开启，请先在「设置 → AI 自动分类」填写视觉 API Key 与模型。',
        isError: true,
      );
      return;
    }
    LibraryActions.showSnack(
      context,
      '方案 A（Muse 接口）需要先在设置页登录 Supabase 云同步账户。',
      isError: true,
    );
    return;
  }

  final candidates =
      ref.read(aiClassifyProvider.notifier).selectCandidates(allMemes);

  if (provider == AiClassifyProviderKind.appVisionApi) {
    if (!settings.isAppApiConfigured) {
      LibraryActions.showSnack(
        context,
        '请先在「设置 → AI 自动分类」配置方案 B 的 Base URL、模型与 API Key。',
        isError: true,
      );
      return;
    }
    if (candidates.isEmpty) {
      LibraryActions.showSnack(
        context,
        settings.onlyUnclassified
            ? '所有表情包都已分类和打标，无需整理。'
            : '当前表情库为空，暂无可整理条目。',
      );
      return;
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AiBatchReviewDialog(
        candidates: candidates,
        existingCategories: counts.allCategories,
      ),
    );
    return;
  }

  // Scheme A (Muse Controlled Organize Bridge)
  if (!auth.isSignedIn || auth.config == null) {
    LibraryActions.showSnack(
      context,
      '请先登录 Supabase 云同步后再使用方案 A（Muse 接口）。',
      isError: true,
    );
    return;
  }

  final token = aiState.justCreatedOrganizeToken?.plaintextToken ??
      'ms_org_<请先在设置页生成整理Token>';
  final prompt = AiClassifyController.buildMuseOrganizePrompt(
    endpointUrl: auth.config!.organizeEndpointUrl,
    token: token,
    existingCategories: counts.allCategories,
    allowNewCategories: settings.allowNewCategories,
    pendingCount: candidates.length,
  );

  final canFallbackToB =
      settings.appApiEnabled && settings.isAppApiConfigured && candidates.isNotEmpty;

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('方案 A · 发给 Muse 整理表情包'),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前优先引擎为「方案 A（Muse 接口）」，共有 ${candidates.length} 个待整理条目。'
              '复制下方指令直接发给 Muse，它会自动看图并回写分类与标签。',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: MemeSyncPalette.of(ctx).inputFill,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: MemeSyncPalette.of(ctx).border),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  prompt,
                  style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace'),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (canFallbackToB)
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              triggerAiClassificationFlow(
                context,
                ref,
                forceProvider: AiClassifyProviderKind.appVisionApi,
              );
            },
            child: const Text('改用方案 B 立即本地整理'),
          ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: prompt));
            if (ctx.mounted) Navigator.of(ctx).pop();
            if (context.mounted) {
              LibraryActions.showSnack(context, '成功复制');
            }
          },
          icon: const Icon(Icons.copy_all_rounded, size: 17),
          label: const Text('复制给 Muse 的整理指令'),
        ),
      ],
    ),
  );
}

class _AiBatchReviewDialog extends ConsumerStatefulWidget {
  const _AiBatchReviewDialog({
    required this.candidates,
    required this.existingCategories,
  });

  final List<MemeRecord> candidates;
  final List<String> existingCategories;

  @override
  ConsumerState<_AiBatchReviewDialog> createState() =>
      _AiBatchReviewDialogState();
}

class _AiBatchReviewDialogState extends ConsumerState<_AiBatchReviewDialog> {
  final List<AiClassifySuggestion> _suggestions = <AiClassifySuggestion>[];
  bool _running = true;
  bool _applying = false;
  int _completed = 0;

  @override
  void initState() {
    super.initState();
    Future.microtask(_startRun);
  }

  Future<void> _startRun() async {
    final results = await ref.read(aiClassifyProvider.notifier).runAppApiBatch(
      candidates: widget.candidates,
      existingCategories: widget.existingCategories,
      onItemFinished: (done, total, latest) {
        if (!mounted) return;
        setState(() {
          _completed = done;
          _suggestions.add(latest);
        });
      },
    );
    if (!mounted) return;
    setState(() {
      if (_suggestions.length != results.length) {
        _suggestions
          ..clear()
          ..addAll(results);
      }
      _running = false;
    });
  }

  Future<void> _applySelected() async {
    setState(() => _applying = true);
    try {
      final count = await ref
          .read(aiClassifyProvider.notifier)
          .applySuggestions(_suggestions);
      if (mounted) {
        Navigator.of(context).pop();
        LibraryActions.showSnack(
          context,
          count > 0 ? '已完成 AI 分类整理，更新了 $count 个条目。' : '未选中需要更新的条目。',
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final service = ref.read(libraryServiceProvider);
    final selectedCount =
        _suggestions.where((s) => s.selected && !s.hasError).length;
    final total = widget.candidates.length;
    final progress = total == 0 ? 1.0 : (_completed / total).clamp(0.0, 1.0);

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.auto_awesome_rounded, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _running
                  ? '方案 B · AI 正在识别分类（$_completed / $total）'
                  : 'AI 分类整理建议预览（已选 $selectedCount 项）',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_running) ...[
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 8),
              Text(
                '正在抽取 GIF 关键帧并请求视觉模型，请稍候（可随时中止并应用已完成条目）...',
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
              const SizedBox(height: 10),
            ],
            Expanded(
              child: _suggestions.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 12),
                          Text(
                            '正在分析第 1 个表情包...',
                            style: TextStyle(fontSize: 13, color: p.textSecondary),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      itemCount: _suggestions.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                      itemBuilder: (ctx, i) {
                        final item = _suggestions[i];
                        final thumb = service.resolveThumbFile(item.meme);
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Checkbox(
                                value: item.selected && !item.hasError,
                                onChanged: item.hasError
                                    ? null
                                    : (val) => setState(() {
                                          _suggestions[i] =
                                              item.copyWith(selected: val == true);
                                        }),
                              ),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Container(
                                  width: 48,
                                  height: 48,
                                  color: p.cardSurface,
                                  alignment: Alignment.center,
                                  child: item.meme.isGif &&
                                          thumb != null &&
                                          thumb.existsSync()
                                      ? Image.file(
                                          thumb,
                                          fit: BoxFit.cover,
                                          width: 48,
                                          height: 48,
                                        )
                                      : Text(
                                          item.meme.isKaomoji
                                              ? (item.meme.textContent ?? '')
                                              : 'GIF',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: KaomojiTypography.style(
                                            color: p.textPrimary,
                                            fontSize: 13,
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: item.hasError
                                    ? Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.meme.title,
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              color: p.textPrimary,
                                              fontSize: 13,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            item.errorMessage!,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: Colors.red.shade400,
                                            ),
                                          ),
                                        ],
                                      )
                                    : Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.meme.title == item.suggestedTitle
                                                ? item.suggestedTitle
                                                : '${item.meme.title}  →  ${item.suggestedTitle}',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              color: p.textPrimary,
                                              fontSize: 13,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            children: [
                                              if (item.suggestedCategory.isNotEmpty)
                                                _MiniTag(
                                                  label: '分类：${item.suggestedCategory}',
                                                  highlight: true,
                                                ),
                                              for (final t in item.suggestedTags)
                                                _MiniTag(label: '#$t'),
                                            ],
                                          ),
                                        ],
                                      ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (_running)
          TextButton(
            onPressed: () {
              ref.read(aiClassifyProvider.notifier).cancelActiveBatch();
            },
            child: const Text('停止继续识别'),
          )
        else
          TextButton(
            onPressed: _applying ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        FilledButton.icon(
          onPressed: (_running || _applying || selectedCount == 0)
              ? null
              : _applySelected,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: Text(_applying ? '应用中...' : '应用已选（$selectedCount）'),
        ),
      ],
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.label, this.highlight = false});

  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: highlight ? p.activeNavBg : p.inputFill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.border.withValues(alpha: 0.7)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: highlight ? FontWeight.w700 : FontWeight.w500,
          color: highlight ? p.activeNavFg : p.textSecondary,
        ),
      ),
    );
  }
}
