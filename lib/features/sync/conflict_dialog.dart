import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import 'sync_engine.dart';

enum ConflictResolutionChoice {
  keepLocal,
  takeRemote,
  saveAsNewEntry,
}

Future<ConflictResolutionChoice?> showSyncConflictDialog({
  required BuildContext context,
  required MemeRecord localMeme,
  required SyncConflictPayload conflict,
}) {
  return showDialog<ConflictResolutionChoice>(
    context: context,
    builder: (ctx) {
      final p = MemeSyncPalette.of(ctx);
      final remote = conflict.remote;
      final isDeletedOrExpired = conflict.reason == 'deleted_conflict' ||
          conflict.reason == 'retention_expired' ||
          conflict.reason == 'storage_object_missing';

      final headerTitle = switch (conflict.reason) {
        'deleted_conflict' => '同步冲突：云端已删除该条目',
        'retention_expired' => '回收站已超过 30 天保留期',
        'storage_object_missing' => '云端原文件已清理',
        _ => '同步冲突：双端并发修改',
      };

      final explanation = switch (conflict.reason) {
        'deleted_conflict' =>
          '另一台设备已删除此条目（墓碑优先），本机仍有未同步的修改。你可以接受云端删除，或保留本机副本并另存为全新条目（不会复活旧 ID）。',
        'retention_expired' =>
          '该条目已超过 30 天删除保留期，旧 ID 不可复活。若本机仍有缓存，可另存为新条目继续使用。',
        'storage_object_missing' =>
          '云端原文件已被维护任务清理，旧 ID 无法恢复。若本机仍有缓存，可另存为新条目。',
        _ =>
          '你在此设备修改期间，云端版本已更新至 v${remote.revision}。请对比两版后明确选择保留哪一版，绝不静默丢弃你的修改。',
      };

      return AlertDialog(
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: p.warningAmber),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                headerTitle,
                style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  explanation,
                  style: TextStyle(fontSize: 13, height: 1.5, color: p.textSecondary),
                ),
                const SizedBox(height: 14),
                _VersionBox(
                  heading: '本机版本（基线 v${localMeme.revision}）',
                  title: localMeme.title,
                  category: localMeme.category,
                  tags: localMeme.tags,
                  isFavorite: localMeme.isFavorite,
                  statusText: localMeme.isDeleted ? '本地已删除' : '本地有效',
                ),
                const SizedBox(height: 10),
                _VersionBox(
                  heading: '云端最新版本（v${remote.revision}）',
                  title: remote.title,
                  category: remote.category,
                  tags: remote.tags,
                  isFavorite: remote.isFavorite,
                  statusText: remote.deletedAt != null
                      ? '云端已删除（${remote.deletedAt!.toLocal()}）'
                      : '云端有效',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('稍后处理'),
          ),
          if (isDeletedOrExpired) ...[
            OutlinedButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(ConflictResolutionChoice.takeRemote),
              child: const Text('接受删除'),
            ),
            if (localMeme.isGif && localMeme.localOriginalRelPath != null)
              FilledButton(
                onPressed: () => Navigator.of(ctx)
                    .pop(ConflictResolutionChoice.saveAsNewEntry),
                child: const Text('本地副本另存新条目'),
              ),
          ] else ...[
            OutlinedButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(ConflictResolutionChoice.takeRemote),
              child: const Text('采用云端版'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(ConflictResolutionChoice.keepLocal),
              child: const Text('保留本地版（覆盖云端）'),
            ),
          ],
        ],
      );
    },
  );
}

class _VersionBox extends StatelessWidget {
  const _VersionBox({
    required this.heading,
    required this.title,
    required this.category,
    required this.tags,
    required this.isFavorite,
    required this.statusText,
  });

  final String heading;
  final String title;
  final String category;
  final List<String> tags;
  final bool isFavorite;
  final String statusText;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            heading,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '名称：$title\n'
            '分类：${category.isEmpty ? "(无)" : category}｜收藏：${isFavorite ? "是" : "否"}｜状态：$statusText\n'
            '标签：${tags.isEmpty ? "(无)" : tags.join(", ")}',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: p.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
