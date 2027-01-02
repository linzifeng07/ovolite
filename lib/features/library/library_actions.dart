import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import '../../core/storage/drag_drop_importer.dart';
import '../ai_classify/ai_classify_controller.dart';
import '../auth/cloud_auth_controller.dart';
import '../sync/conflict_dialog.dart';
import '../sync/sync_engine.dart';
import 'library_service.dart';
import 'widgets/dialogs.dart';
import 'widgets/liquid_glass.dart';
import 'widgets/liquid_toast.dart';

/// Shared UI action handlers used across both desktop and mobile layouts.
class LibraryActions {
  const LibraryActions._();

  static void showSnack(
    BuildContext context,
    String message, {
    bool isError = false,
    SnackBarAction? action,
  }) {
    if (!context.mounted) return;
    LiquidToast.show(
      context,
      message: message,
      isError: isError,
      actionLabel: action?.label,
      onAction: action?.onPressed,
    );
  }

  static Future<void> importGifFromFiles(
    BuildContext context,
    WidgetRef ref, {
    String category = '',
  }) async {
    const gifGroup = XTypeGroup(
      label: 'GIF Images',
      extensions: ['gif'],
      mimeTypes: ['image/gif'],
      uniformTypeIdentifiers: ['com.compuserve.gif'],
    );
    final files = await openFiles(acceptedTypeGroups: const [gifGroup]);
    if (files.isEmpty || !context.mounted) return;

    final batch = <({String name, Uint8List bytes})>[];
    for (final f in files) {
      batch.add((name: f.name, bytes: await f.readAsBytes()));
    }

    final service = ref.read(libraryServiceProvider);
    final report = await service.importGifByteBatch(batch, category: category);
    if (report.imported.isNotEmpty) {
      unawaited(
        ref
            .read(aiClassifyProvider.notifier)
            .maybeAutoClassifyImported(report.imported),
      );
    }
    if (!context.mounted) return;

    if (report.hasAnyWarningOrFailure) {
      await showBatchImportReportDialog(
        context: context,
        report: report,
        onRestoreTrashed: (trashed) async {
          for (final m in trashed) {
            await service.restoreFromTrash(m);
          }
          if (context.mounted) {
            showSnack(context, '已从回收站恢复 ${trashed.length} 个条目。');
          }
        },
      );
    } else {
      showSnack(context, report.toSummaryString());
    }
  }

  /// Imports GIFs received via native drag-and-drop (macOS, iOS, Windows).
  static Future<void> importDroppedPayload(
    BuildContext context,
    WidgetRef ref,
    DragDropPayload payload, {
    String category = '',
  }) async {
    final service = ref.read(libraryServiceProvider);
    final imported = <MemeRecord>[];
    final dupActive = <MemeRecord>[];
    final dupTrash = <MemeRecord>[];
    final failures = <({String name, String reason})>[
      for (final msg in payload.failedMessages) (name: '拖拽项', reason: msg),
    ];

    for (final dropped in payload.files) {
      final file = File(dropped.path);
      try {
        final bytes = await file.readAsBytes();
        final res = await service.importGifBytes(
          bytes: bytes,
          sourceName: dropped.name,
          category: category,
        );
        switch (res.status) {
          case ImportOutcomeStatus.imported:
            if (res.record != null) imported.add(res.record!);
          case ImportOutcomeStatus.duplicateActive:
            if (res.record != null) dupActive.add(res.record!);
          case ImportOutcomeStatus.duplicateInTrash:
            if (res.record != null) dupTrash.add(res.record!);
          case ImportOutcomeStatus.failed:
            failures.add((
              name: dropped.name,
              reason: res.errorMessage ?? 'GIF 校验失败',
            ));
        }
      } catch (e) {
        failures.add((name: dropped.name, reason: '读取拖拽文件失败：$e'));
      } finally {
        if (dropped.deleteAfterImport) {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      }
    }

    if (imported.isNotEmpty) {
      unawaited(
        ref.read(aiClassifyProvider.notifier).maybeAutoClassifyImported(imported),
      );
    }
    if (!context.mounted) return;
    final report = BatchImportReport(
      imported: imported,
      duplicateActive: dupActive,
      duplicateInTrash: dupTrash,
      failures: failures,
      skippedNonGifCount: payload.skippedNonGifCount,
    );

    if (report.hasAnyWarningOrFailure) {
      await showBatchImportReportDialog(
        context: context,
        report: report,
        onRestoreTrashed: (trashed) async {
          for (final m in trashed) {
            await service.restoreFromTrash(m);
          }
          if (context.mounted) {
            showSnack(context, '已从回收站恢复 ${trashed.length} 个条目。');
          }
        },
      );
    } else {
      showSnack(context, '拖拽导入完成：${report.toSummaryString()}');
    }
  }

  static Future<void> importGifFromIosPhotos(
    BuildContext context,
    WidgetRef ref, {
    String category = '',
  }) async {
    final service = ref.read(libraryServiceProvider);
    final report = await service.importFromIosPhotos(category: category);
    if (report != null && report.imported.isNotEmpty) {
      unawaited(
        ref
            .read(aiClassifyProvider.notifier)
            .maybeAutoClassifyImported(report.imported),
      );
    }
    if (report == null || !context.mounted) return;

    if (report.hasAnyWarningOrFailure) {
      await showBatchImportReportDialog(
        context: context,
        report: report,
        onRestoreTrashed: (trashed) async {
          for (final m in trashed) {
            await service.restoreFromTrash(m);
          }
          if (context.mounted) {
            showSnack(context, '已从回收站恢复 ${trashed.length} 个条目。');
          }
        },
      );
    } else {
      showSnack(context, report.toSummaryString());
    }
  }

  static Future<void> addKaomoji(
    BuildContext context,
    WidgetRef ref, {
    String initialCategory = '',
  }) async {
    final counts = ref.read(libraryCountsProvider);
    final input = await showAddKaomojiDialog(
      context: context,
      availableCategories: counts.allCategories,
      initialCategory: initialCategory,
    );
    if (input == null || !context.mounted) return;

    final service = ref.read(libraryServiceProvider);
    final res = await service.importKaomoji(
      rawText: input.text,
      title: input.title,
      category: input.category,
      tags: input.tags,
    );
    if (!context.mounted) return;

    if (res.status == ImportOutcomeStatus.imported) {
      showSnack(context, '已添加颜文字：${input.text}');
    } else if (res.status == ImportOutcomeStatus.duplicateInTrash &&
        res.record != null) {
      showSnack(
        context,
        res.errorMessage ?? '回收站中已有相同颜文字。',
        action: SnackBarAction(
          label: '恢复',
          onPressed: () => service.restoreFromTrash(res.record!),
        ),
      );
    } else {
      showSnack(
        context,
        res.errorMessage ?? '添加颜文字失败。',
        isError: res.status == ImportOutcomeStatus.failed,
      );
    }
  }

  static Future<void> importStarterSamples(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final service = ref.read(libraryServiceProvider);
    final report = await service.importStarterSamples();
    if (!context.mounted) return;
    showSnack(context, report.toSummaryString());
  }

  static Future<void> copyPrimary(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    if (meme.hasConflict) {
      await resolveConflict(context, ref, meme);
      return;
    }

    final service = ref.read(libraryServiceProvider);
    final mode = ref.read(desktopCopyModeProvider);

    if (meme.needsDownload && context.mounted) {
      showSnack(context, '原图未缓存，正在下载并校验 SHA-256，完成后自动写入剪贴板...');
    }

    final res = await service.copyMemePrimary(
      meme,
      desktopMode: mode,
      onDownloadStage: (stage) {
        if (context.mounted) {
          showSnack(context, stage);
        }
      },
    );
    if (!context.mounted) return;
    if (res.ok) {
      showSnack(context, '成功复制');
    } else {
      showSnack(context, '复制失败：${res.errorMessage}', isError: true);
    }
  }

  static Future<void> resolveConflict(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final engine = ref.read(cloudAuthProvider.notifier).activeEngine;
    if (engine == null || meme.conflictRemoteJson == null) {
      showSnack(context, '当前离线或缺少云端冲突详情，请联网后重试同步。', isError: true);
      return;
    }

    final payload = SyncConflictPayload.fromJsonString(meme.conflictRemoteJson!);
    final choice = await showSyncConflictDialog(
      context: context,
      localMeme: meme,
      conflict: payload,
    );
    if (choice == null || !context.mounted) return;

    try {
      switch (choice) {
        case ConflictResolutionChoice.keepLocal:
          await engine.resolveConflictKeepLocal(meme);
          await ref.read(cloudAuthProvider.notifier).triggerSync();
          if (context.mounted) {
            showSnack(context, '已选择保留本地版并重新提交同步。');
          }
        case ConflictResolutionChoice.takeRemote:
          await engine.resolveConflictTakeRemote(meme);
          if (context.mounted) {
            showSnack(context, '已采用云端最新版本。');
          }
        case ConflictResolutionChoice.saveAsNewEntry:
          await engine.resolveDeletedConflictSaveAsNew(meme);
          await ref.read(cloudAuthProvider.notifier).triggerSync();
          if (context.mounted) {
            showSnack(context, '已保留云端墓碑并将本地副本另存为新条目上传。');
          }
      }
    } catch (e) {
      if (context.mounted) {
        showSnack(context, '处理冲突失败：$e', isError: true);
      }
    }
  }

  static Future<void> copyRawBytes(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    final res = await service.copyGifRawBytes(meme);
    if (!context.mounted) return;
    showSnack(
      context,
      res.ok ? '成功复制' : '复制失败：${res.errorMessage}',
      isError: !res.ok,
    );
  }

  static Future<void> copyFileReference(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    final res = await service.copyGifFileReference(meme);
    if (!context.mounted) return;
    showSnack(
      context,
      res.ok ? '成功复制' : '复制文件失败：${res.errorMessage}',
      isError: !res.ok,
    );
  }

  static Future<void> shareIos(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    final res = await service.shareGifIos(meme);
    if (!context.mounted) return;
    showSnack(
      context,
      res.ok ? (res.notice ?? '已调用系统分享。') : '系统分享失败：${res.errorMessage}',
      isError: !res.ok,
    );
  }

  static Future<void> saveToPhotos(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    if (meme.needsDownload && context.mounted) {
      showSnack(context, '原图未缓存，正在下载并校验 SHA-256...');
    }
    final res = await service.saveGifToPhotosIos(
      meme,
      onDownloadStage: (stage) {
        if (context.mounted) {
          showSnack(context, stage);
        }
      },
    );
    if (!context.mounted) return;
    showSnack(
      context,
      res.ok ? '已无损保存到相册' : (res.errorMessage ?? '保存到相册失败。'),
      isError: !res.ok,
    );
  }

  static Future<void> exportSingleOriginal(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final safeName =
        meme.title.replaceAll(RegExp(r'[^a-zA-Z0-9\u4e00-\u9fa5._-]'), '_');
    final suggested = '${safeName.isEmpty ? meme.id : safeName}.gif';
    final service = ref.read(libraryServiceProvider);

    if (Platform.isAndroid) {
      if (meme.localOriginalRelPath == null) {
        showSnack(context, '本地尚未缓存该 GIF 原文件，无法导出。', isError: true);
        return;
      }
      try {
        await service.storage.readAndVerifyOriginal(
          relativePath: meme.localOriginalRelPath!,
          expectedSha256: meme.sha256,
          expectedByteSize: meme.byteSize,
        );
        final srcFile =
            service.storage.resolveRelativePath(meme.localOriginalRelPath!);
        final res = await service.clipboard.saveGifFileAndroid(
          sourcePath: srcFile.path,
          suggestedName: suggested,
          expectedSha256: meme.sha256,
        );
        if (!context.mounted || res.errorCode == 'cancelled') return;
        showSnack(
          context,
          res.ok ? (res.notice ?? '原图已导出：$suggested') : '导出原图失败：${res.errorMessage}',
          isError: !res.ok,
        );
      } catch (e) {
        if (context.mounted) {
          showSnack(context, '导出原图失败：$e', isError: true);
        }
      }
      return;
    }

    final location = await getSaveLocation(
      suggestedName: suggested,
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'GIF Image',
          extensions: ['gif'],
          mimeTypes: ['image/gif'],
          uniformTypeIdentifiers: ['com.compuserve.gif'],
        ),
      ],
    );
    if (location == null || !context.mounted) return;

    try {
      await service.backupService.exportSingleOriginal(
        meme: meme,
        destinationPath: location.path,
      );
      if (context.mounted) {
        showSnack(context, '原图已导出并校验 SHA-256 一致：${p.basename(location.path)}');
      }
    } catch (e) {
      if (context.mounted) {
        showSnack(context, '导出原图失败：$e', isError: true);
      }
    }
  }

  static Future<void> softDeleteWithUndo(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    await service.softDelete(meme);
    if (!context.mounted) return;
    showSnack(
      context,
      '已移入回收站（保留 30 天）：${meme.title}',
      action: SnackBarAction(
        label: '撤销',
        onPressed: () => service.restoreFromTrash(meme),
      ),
    );
  }

  static Future<void> restoreFromTrash(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    await service.restoreFromTrash(meme);
    if (!context.mounted) return;
    showSnack(context, '已恢复：${meme.title}');
  }

  static Future<void> openDetail(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
  ) async {
    final service = ref.read(libraryServiceProvider);
    final counts = ref.read(libraryCountsProvider);
    final orig = service.resolveOriginalFile(meme);

    await showMemeDetailModal(
      context: context,
      meme: meme,
      originalFile: orig,
      availableCategories: counts.allCategories,
      onSaveMetadata: ({
        required title,
        required category,
        required tags,
        required isFavorite,
      }) async {
        await service.updateMetadata(
          id: meme.id,
          title: title,
          category: category,
          tags: tags,
          isFavorite: isFavorite,
        );
        if (category.trim().isNotEmpty) {
          await ref
              .read(libraryUiProvider.notifier)
              .addCustomCategory(category);
        }
      },
      onCopyRaw: () => meme.isGif
          ? copyRawBytes(context, ref, meme)
          : copyPrimary(context, ref, meme),
      onCopyFile: meme.isGif && (Platform.isMacOS || Platform.isWindows)
          ? () => copyFileReference(context, ref, meme)
          : null,
      onIosShare: meme.isGif && (Platform.isIOS || Platform.isAndroid)
          ? () => shareIos(context, ref, meme)
          : null,
      onSaveToPhotos: meme.isGif && Platform.isIOS
          ? () => saveToPhotos(context, ref, meme)
          : null,
      onExportOriginal: meme.isGif
          ? () => exportSingleOriginal(context, ref, meme)
          : null,
      onDeleteOrRestore: () => meme.isDeleted
          ? restoreFromTrash(context, ref, meme)
          : softDeleteWithUndo(context, ref, meme),
    );
  }

  static Future<void> showItemContextMenu(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
    Offset? globalPosition,
  ) async {
    final service = ref.read(libraryServiceProvider);

    if (globalPosition != null && (Platform.isMacOS || Platform.isWindows)) {
      final selected = await showMenu<String>(
        context: context,
        position: RelativeRect.fromLTRB(
          globalPosition.dx,
          globalPosition.dy,
          globalPosition.dx + 1,
          globalPosition.dy + 1,
        ),
        items: [
          if (!meme.isDeleted) ...[
            PopupMenuItem(
              value: 'copy_raw',
              child: Text(meme.isGif ? '复制 GIF 原始字节' : '复制颜文字'),
            ),
            if (meme.isGif)
              const PopupMenuItem(
                value: 'copy_file',
                child: Text('复制文件引用（非原始字节）'),
              ),
            PopupMenuItem(
              value: 'fav',
              child: Text(meme.isFavorite ? '取消收藏' : '加入收藏'),
            ),
            const PopupMenuItem(value: 'detail', child: Text('查看详情 / 编辑标签')),
            if (meme.isGif)
              const PopupMenuItem(value: 'export', child: Text('导出原始 GIF')),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'delete',
              child: Text(
                '移入回收站',
                style: TextStyle(color: Colors.red.shade400),
              ),
            ),
          ] else ...[
            const PopupMenuItem(value: 'restore', child: Text('恢复到表情库')),
            const PopupMenuItem(value: 'detail', child: Text('查看详情')),
          ],
        ],
      );
      if (selected == null || !context.mounted) return;
      await _dispatchMenuAction(context, ref, meme, selected, service);
      return;
    }

    // Mobile / long-press floating Liquid Glass bottom sheet
    final palette = MemeSyncPalette.of(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: 0.24),
      builder: (ctx) {
        final bottomInset = MediaQuery.paddingOf(ctx).bottom;
        return Padding(
          padding: EdgeInsets.fromLTRB(12, 0, 12, bottomInset + 10),
          child: LiquidGlass(
            blurSigma: 28,
            style: LiquidGlassStyle.regular,
            borderRadius: BorderRadius.circular(30),
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 38,
                  height: 4.5,
                  margin: const EdgeInsets.only(bottom: 6),
                  decoration: BoxDecoration(
                    color: palette.textSecondary.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                ListTile(
                  title: Text(
                    meme.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontFamilyFallback: [
                        KaomojiTypography.family,
                        ...KaomojiTypography.fallbackFamilies,
                      ],
                    ),
                  ),
                  subtitle: Text(
                    meme.isGif
                        ? 'GIF · ${meme.width ?? "?"}×${meme.height ?? "?"} · ${meme.frameCount ?? "?"} 帧'
                        : '颜文字 · ${meme.textContent ?? ""}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamilyFallback: [
                        KaomojiTypography.family,
                        ...KaomojiTypography.fallbackFamilies,
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Divider(
                    height: 1,
                    color: palette.border.withValues(alpha: 0.55),
                  ),
                ),
                if (!meme.isDeleted) ...[
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: Icon(
                      meme.isGif ? Icons.gif_box_outlined : Icons.copy_rounded,
                    ),
                    title: Text(meme.isGif ? '复制 GIF 原始字节' : '复制颜文字'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _dispatchMenuAction(context, ref, meme, 'copy_raw', service);
                    },
                  ),
                  if (meme.isGif && Platform.isIOS)
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      leading: const Icon(Icons.photo_library_outlined),
                      title: const Text('保存到相册'),
                      subtitle: const Text('无损写入原始 GIF，仅请求添加照片权限'),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _dispatchMenuAction(
                          context,
                          ref,
                          meme,
                          'save_photos',
                          service,
                        );
                      },
                    ),
                  if (meme.isGif && (Platform.isIOS || Platform.isAndroid))
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      leading: Icon(
                        Platform.isIOS
                            ? Icons.ios_share_rounded
                            : Icons.share_rounded,
                      ),
                      title: const Text('系统分享原始 GIF'),
                      subtitle: const Text('绕过部分软件剪贴板限制，不写回相册'),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _dispatchMenuAction(context, ref, meme, 'share', service);
                      },
                    ),
                  if (meme.isGif && (Platform.isMacOS || Platform.isWindows))
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      leading: const Icon(Icons.insert_drive_file_outlined),
                      title: const Text('复制文件引用'),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _dispatchMenuAction(
                          context,
                          ref,
                          meme,
                          'copy_file',
                          service,
                        );
                      },
                    ),
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: Icon(
                      meme.isFavorite
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                    ),
                    title: Text(meme.isFavorite ? '取消收藏' : '加入收藏'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _dispatchMenuAction(context, ref, meme, 'fav', service);
                    },
                  ),
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('编辑名称、分类与标签'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _dispatchMenuAction(context, ref, meme, 'detail', service);
                    },
                  ),
                  if (meme.isGif)
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      leading: const Icon(Icons.download_rounded),
                      title: const Text('导出原始 GIF'),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _dispatchMenuAction(context, ref, meme, 'export', service);
                      },
                    ),
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.red.shade400,
                    ),
                    title: Text(
                      '移入回收站',
                      style: TextStyle(color: Colors.red.shade400),
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _dispatchMenuAction(context, ref, meme, 'delete', service);
                    },
                  ),
                ] else ...[
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: const Icon(Icons.restore_from_trash_rounded),
                    title: const Text('恢复到表情库'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _dispatchMenuAction(context, ref, meme, 'restore', service);
                    },
                  ),
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: const Icon(Icons.info_outline_rounded),
                    title: const Text('查看详情'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _dispatchMenuAction(context, ref, meme, 'detail', service);
                    },
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  static Future<void> _dispatchMenuAction(
    BuildContext context,
    WidgetRef ref,
    MemeRecord meme,
    String action,
    dynamic service,
  ) async {
    switch (action) {
      case 'copy_raw':
        if (meme.isGif) {
          await copyRawBytes(context, ref, meme);
        } else {
          await copyPrimary(context, ref, meme);
        }
      case 'copy_file':
        await copyFileReference(context, ref, meme);
      case 'share':
        await shareIos(context, ref, meme);
      case 'save_photos':
        await saveToPhotos(context, ref, meme);
      case 'fav':
        await service.toggleFavorite(meme);
      case 'detail':
        await openDetail(context, ref, meme);
      case 'export':
        await exportSingleOriginal(context, ref, meme);
      case 'delete':
        await softDeleteWithUndo(context, ref, meme);
      case 'restore':
        await restoreFromTrash(context, ref, meme);
    }
  }

  static Future<void> exportFullBackup(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final dirPath = await getDirectoryPath(confirmButtonText: '导出到此目录');
    if (dirPath == null || !context.mounted) return;

    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final targetDir = Directory(p.join(dirPath, 'MemeSync_Backup_$stamp'));

    final service = ref.read(libraryServiceProvider);
    try {
      final report = await service.backupService.exportFullBackup(
        backupDir: targetDir,
      );
      if (!context.mounted) return;
      showSnack(
        context,
        '全量备份完成：GIF ${report.exportedGifs} 个、颜文字 ${report.exportedKaomoji} 个'
        ' → ${p.basename(report.backupDirPath)}',
      );
    } catch (e) {
      if (context.mounted) {
        showSnack(context, '导出备份失败：$e', isError: true);
      }
    }
  }

  static Future<void> restoreFullBackup(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final dirPath = await getDirectoryPath(confirmButtonText: '选择含 manifest.json 的备份目录');
    if (dirPath == null || !context.mounted) return;

    final service = ref.read(libraryServiceProvider);
    try {
      final report = await service.backupService.restoreFromBackup(
        backupDir: Directory(dirPath),
      );
      if (!context.mounted) return;
      showSnack(
        context,
        '备份恢复完成：恢复 GIF ${report.restoredGifs}、颜文字 ${report.restoredKaomoji}、'
        '跳过重复 ${report.skippedDuplicates}、失败 ${report.failures.length}',
        isError: report.failures.isNotEmpty,
      );
    } catch (e) {
      if (context.mounted) {
        showSnack(context, '恢复备份失败：$e', isError: true);
      }
    }
  }
}
