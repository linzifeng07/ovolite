import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/clipboard/gif_clipboard.dart';
import '../../core/database/app_database.dart';
import '../../core/gif/gif_thumbnailer.dart';
import '../../core/gif/gif_validator.dart';
import '../../core/models/meme_item.dart';
import '../../core/storage/account_storage.dart';
import '../../core/storage/backup_service.dart';
import '../../core/storage/ios_photos_picker.dart';
import '../sync/sync_engine.dart';

/// Top-level helper so `Isolate.run` captures ONLY `bytes` and NEVER captures
/// `LibraryService` (`this` -> `AppDatabase` -> unsendable `DatabaseConnection`).
Future<GifInspectionResult> _inspectGifInIsolate(Uint8List bytes) {
  return Isolate.run(() => GifValidator.inspect(bytes));
}

enum ImportOutcomeStatus {
  imported,
  duplicateActive,
  duplicateInTrash,
  failed,
}

class SingleImportResult {
  const SingleImportResult({
    required this.status,
    required this.sourceName,
    this.record,
    this.errorMessage,
  });

  final ImportOutcomeStatus status;
  final String sourceName;
  final MemeRecord? record;
  final String? errorMessage;
}

class BatchImportReport {
  const BatchImportReport({
    required this.imported,
    required this.duplicateActive,
    required this.duplicateInTrash,
    required this.failures,
    this.skippedNonGifCount = 0,
  });

  final List<MemeRecord> imported;
  final List<MemeRecord> duplicateActive;
  final List<MemeRecord> duplicateInTrash;
  final List<({String name, String reason})> failures;
  final int skippedNonGifCount;

  bool get hasAnyWarningOrFailure =>
      duplicateActive.isNotEmpty ||
      duplicateInTrash.isNotEmpty ||
      failures.isNotEmpty ||
      skippedNonGifCount > 0;

  String toSummaryString() {
    final parts = <String>[];
    if (imported.isNotEmpty) parts.add('成功导入 ${imported.length} 项');
    if (duplicateActive.isNotEmpty) {
      parts.add('重复复用 ${duplicateActive.length} 项');
    }
    if (duplicateInTrash.isNotEmpty) {
      parts.add('回收站已存在 ${duplicateInTrash.length} 项');
    }
    if (skippedNonGifCount > 0) {
      parts.add('跳过非 GIF $skippedNonGifCount 项');
    }
    if (failures.isNotEmpty) parts.add('失败 ${failures.length} 项');
    return parts.isEmpty ? '未导入任何项目' : parts.join(' · ');
  }
}

/// Coordinates offline GIF + kaomoji import, deduplication, clipboard copy,
/// metadata updates, soft deletion, thumbnail rebuilding, and backups.
class LibraryService {
  LibraryService({
    required this.db,
    required this.storage,
    required this.thumbnailer,
    required this.clipboard,
    required this.backupService,
    required this.iosPhotosPicker,
    this.accountUserId,
    this.syncEngineGetter,
    this.syncEngineAsyncGetter,
    this.onMutationQueued,
  });

  static const Uuid _uuid = Uuid();

  final AppDatabase db;
  final AccountStorage storage;
  final GifThumbnailGenerator thumbnailer;
  final GifClipboard clipboard;
  final BackupService backupService;
  final IosPhotosGifPicker iosPhotosPicker;
  final String? accountUserId;
  final SyncEngine? Function()? syncEngineGetter;
  final Future<SyncEngine?> Function()? syncEngineAsyncGetter;
  final void Function()? onMutationQueued;

  bool get isCloudAccount => accountUserId != null && accountUserId!.isNotEmpty;

  /// Validates raw GIF bytes in a background isolate, deduplicates by SHA-256,
  /// writes unmodified original bytes atomically, generates a static first-frame
  /// thumbnail, and inserts metadata into Drift SQLite.
  Future<SingleImportResult> importGifBytes({
    required Uint8List bytes,
    required String sourceName,
    String category = '',
    List<String> tags = const [],
    bool runInIsolate = true,
  }) async {
    final inspection = runInIsolate
        ? await _inspectGifInIsolate(bytes)
        : GifValidator.inspect(bytes);

    if (!inspection.isValid) {
      return SingleImportResult(
        status: ImportOutcomeStatus.failed,
        sourceName: sourceName,
        errorMessage: inspection.errorMessage ?? 'GIF 校验失败。',
      );
    }

    final existing = await db.findBySha256(inspection.sha256Hex);
    if (existing != null) {
      return SingleImportResult(
        status: existing.isDeleted
            ? ImportOutcomeStatus.duplicateInTrash
            : ImportOutcomeStatus.duplicateActive,
        sourceName: sourceName,
        record: existing,
        errorMessage: existing.isDeleted
            ? '回收站中已存在相同 GIF（SHA-256 相同），可前往回收站恢复。'
            : '库中已存在相同 GIF（SHA-256 相同），已复用现有条目「${existing.title}」。',
      );
    }

    final newId = _uuid.v4();
    String? storedRelPath;
    String? thumbRelPath;

    try {
      storedRelPath = await storage.writeOriginalAtomically(
        id: newId,
        sha256Hex: inspection.sha256Hex,
        bytes: bytes,
      );

      final thumbPng = await thumbnailer.generateStaticFirstFramePng(
        bytes,
        originalWidth: inspection.width!,
        originalHeight: inspection.height!,
      );
      if (thumbPng != null && thumbPng.isNotEmpty) {
        thumbRelPath = await storage.writeThumbnailAtomically(
          id: newId,
          pngBytes: thumbPng,
        );
      }

      final now = DateTime.now().toUtc();
      final baseName = p.basenameWithoutExtension(sourceName).trim();
      final title = normalizeTitle(baseName.isEmpty ? '未命名 GIF' : baseName);

      await db.transaction(() async {
        await db.insertMeme(
          MemesCacheCompanion.insert(
            id: newId,
            userId: Value(accountUserId),
            itemType: Value(MemeItemType.gif.dbValue),
            sha256: inspection.sha256Hex,
            byteSize: Value(inspection.byteSize),
            width: Value(inspection.width),
            height: Value(inspection.height),
            frameCount: Value(inspection.frameCount),
            hasTransparency: Value(inspection.hasTransparency),
            title: Value(title),
            category: Value(normalizeCategory(category)),
            tagsJson: Value(encodeTagsJson(tags)),
            isFavorite: const Value(false),
            revision: const Value(0),
            createdAt: now,
            updatedAt: now,
            localOriginalRelPath: Value(storedRelPath),
            localThumbRelPath: Value(thumbRelPath),
            downloadState: Value(MemeDownloadState.cached.dbValue),
            syncState: Value(
              isCloudAccount
                  ? MemeSyncState.pending.dbValue
                  : MemeSyncState.localOnly.dbValue,
            ),
            localModifiedAt: now,
          ),
        );
        if (isCloudAccount) {
          await db.enqueueOutbox(
            OutboxEntriesCompanion.insert(
              operationId: _uuid.v4(),
              memeId: newId,
              opType: 'create',
              payloadJson: jsonEncode({'id': newId}),
              baseRevision: const Value(0),
              createdAt: now,
              updatedAt: now,
            ),
          );
        }
      });
      if (isCloudAccount) onMutationQueued?.call();

      final inserted = await db.findById(newId);
      return SingleImportResult(
        status: ImportOutcomeStatus.imported,
        sourceName: sourceName,
        record: inserted,
      );
    } catch (e) {
      // Clean up written files if DB insert failed.
      await storage.deleteRelativeIfExists(storedRelPath);
      await storage.deleteRelativeIfExists(thumbRelPath);
      return SingleImportResult(
        status: ImportOutcomeStatus.failed,
        sourceName: sourceName,
        errorMessage: '保存失败：$e',
      );
    }
  }

  Future<BatchImportReport> importGifByteBatch(
    List<({String name, Uint8List bytes})> items, {
    String category = '',
    bool runInIsolate = true,
  }) async {
    final imported = <MemeRecord>[];
    final dupActive = <MemeRecord>[];
    final dupTrash = <MemeRecord>[];
    final failures = <({String name, String reason})>[];

    for (final item in items) {
      final res = await importGifBytes(
        bytes: item.bytes,
        sourceName: item.name,
        category: category,
        runInIsolate: runInIsolate,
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
            name: item.name,
            reason: res.errorMessage ?? '未知错误',
          ));
      }
    }

    return BatchImportReport(
      imported: imported,
      duplicateActive: dupActive,
      duplicateInTrash: dupTrash,
      failures: failures,
    );
  }

  /// Imports raw GIFs directly from iOS Photos via `PHPickerViewController`
  /// without re-encoding or writing back to Photos.
  Future<BatchImportReport?> importFromIosPhotos({
    String category = '',
  }) async {
    final pickRes = await iosPhotosPicker.pickGifsFromPhotos();
    if (!pickRes.ok) {
      return BatchImportReport(
        imported: const [],
        duplicateActive: const [],
        duplicateInTrash: const [],
        failures: [
          (
            name: '系统相册',
            reason: pickRes.errorMessage ?? '从相册选择 GIF 失败。',
          ),
        ],
      );
    }
    if (pickRes.cancelled) {
      return null;
    }

    final imported = <MemeRecord>[];
    final dupActive = <MemeRecord>[];
    final dupTrash = <MemeRecord>[];
    final failures = <({String name, String reason})>[
      for (final msg in pickRes.failedMessages) (name: '相册项目', reason: msg),
    ];

    for (final picked in pickRes.files) {
      final stagedFile = File(picked.path);
      try {
        final bytes = await stagedFile.readAsBytes();
        final res = await importGifBytes(
          bytes: bytes,
          sourceName: picked.name,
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
              name: picked.name,
              reason: res.errorMessage ?? '校验或保存失败',
            ));
        }
      } catch (e) {
        failures.add((name: picked.name, reason: '读取临时文件失败：$e'));
      } finally {
        try {
          if (await stagedFile.exists()) {
            await stagedFile.delete();
          }
        } catch (_) {}
      }
    }

    return BatchImportReport(
      imported: imported,
      duplicateActive: dupActive,
      duplicateInTrash: dupTrash,
      failures: failures,
      skippedNonGifCount: pickRes.skippedNonGifCount,
    );
  }

  Future<SingleImportResult> importKaomoji({
    required String rawText,
    String title = '',
    String category = '',
    List<String> tags = const [],
  }) async {
    late final String normalized;
    try {
      normalized = normalizeKaomoji(rawText);
    } on FormatException catch (e) {
      return SingleImportResult(
        status: ImportOutcomeStatus.failed,
        sourceName: '颜文字',
        errorMessage: e.message,
      );
    }

    final sha = computeKaomojiSha256(normalized);
    final existing = await db.findBySha256(sha);
    if (existing != null) {
      return SingleImportResult(
        status: existing.isDeleted
            ? ImportOutcomeStatus.duplicateInTrash
            : ImportOutcomeStatus.duplicateActive,
        sourceName: normalized,
        record: existing,
        errorMessage: existing.isDeleted
            ? '回收站中已存在相同颜文字，可前往回收站恢复。'
            : '库中已存在相同颜文字，已复用现有条目。',
      );
    }

    final now = DateTime.now().toUtc();
    final newId = _uuid.v4();
    final effectiveTitle =
        normalizeTitle(title.trim().isEmpty ? normalized : title);

    await db.transaction(() async {
      await db.insertMeme(
        MemesCacheCompanion.insert(
          id: newId,
          userId: Value(accountUserId),
          itemType: Value(MemeItemType.kaomoji.dbValue),
          textContent: Value(normalized),
          sha256: sha,
          title: Value(effectiveTitle),
          category: Value(normalizeCategory(category)),
          tagsJson: Value(encodeTagsJson(tags)),
          isFavorite: const Value(false),
          revision: const Value(0),
          createdAt: now,
          updatedAt: now,
          downloadState: Value(MemeDownloadState.notApplicable.dbValue),
          syncState: Value(
            isCloudAccount
                ? MemeSyncState.pending.dbValue
                : MemeSyncState.localOnly.dbValue,
          ),
          localModifiedAt: now,
        ),
      );
      if (isCloudAccount) {
        await db.enqueueOutbox(
          OutboxEntriesCompanion.insert(
            operationId: _uuid.v4(),
            memeId: newId,
            opType: 'create',
            payloadJson: jsonEncode({'id': newId}),
            baseRevision: const Value(0),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    });
    if (isCloudAccount) onMutationQueued?.call();

    final record = await db.findById(newId);
    return SingleImportResult(
      status: ImportOutcomeStatus.imported,
      sourceName: normalized,
      record: record,
    );
  }

  /// Imports the bundled Stage 0 sample GIFs + starter kaomoji for quick offline
  /// exploration without needing external files.
  Future<BatchImportReport> importStarterSamples() async {
    const gifSamples = [
      (
        asset: 'assets/test_fixtures/sample_multiframe.gif',
        name: '多帧测试动图',
        category: '日常',
        tags: ['动图', '测试'],
      ),
      (
        asset: 'assets/test_fixtures/sample_transparent.gif',
        name: '透明背景动图',
        category: '动漫',
        tags: ['透明', '动图'],
      ),
      (
        asset: 'assets/test_fixtures/sample_large.gif',
        name: '大体积动图样本',
        category: '搞笑',
        tags: ['大图', '测试'],
      ),
    ];

    final imported = <MemeRecord>[];
    final dupActive = <MemeRecord>[];
    final dupTrash = <MemeRecord>[];
    final failures = <({String name, String reason})>[];

    for (final sample in gifSamples) {
      final data = await rootBundle.load(sample.asset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final res = await importGifBytes(
        bytes: bytes,
        sourceName: sample.name,
        category: sample.category,
        tags: sample.tags,
      );
      if (res.status == ImportOutcomeStatus.imported && res.record != null) {
        imported.add(res.record!);
      } else if (res.status == ImportOutcomeStatus.duplicateActive &&
          res.record != null) {
        dupActive.add(res.record!);
      } else if (res.status == ImportOutcomeStatus.duplicateInTrash &&
          res.record != null) {
        dupTrash.add(res.record!);
      } else if (res.status == ImportOutcomeStatus.failed) {
        failures.add((name: sample.name, reason: res.errorMessage ?? '失败'));
      }
    }

    const kaomojiSamples = [
      (text: '(╯°□°）╯︵ ┻━┻', title: '掀桌', category: '搞笑', tags: ['生气', '颜文字']),
      (text: '(｡•̀ᴗ-)✧', title: '比心眨眼', category: '日常', tags: ['可爱', '颜文字']),
      (text: '(=^･ω･^=)', title: '小猫咪', category: '猫猫', tags: ['猫猫', '颜文字']),
    ];

    for (final k in kaomojiSamples) {
      final res = await importKaomoji(
        rawText: k.text,
        title: k.title,
        category: k.category,
        tags: k.tags,
      );
      if (res.status == ImportOutcomeStatus.imported && res.record != null) {
        imported.add(res.record!);
      } else if (res.status == ImportOutcomeStatus.duplicateActive &&
          res.record != null) {
        dupActive.add(res.record!);
      } else if (res.status == ImportOutcomeStatus.duplicateInTrash &&
          res.record != null) {
        dupTrash.add(res.record!);
      }
    }

    return BatchImportReport(
      imported: imported,
      duplicateActive: dupActive,
      duplicateInTrash: dupTrash,
      failures: failures,
    );
  }

  /// Primary single-tap copy action. If a cloud GIF is not yet cached locally,
  /// downloads & verifies SHA-256 on demand before writing to the clipboard.
  Future<ClipboardOperationResult> copyMemePrimary(
    MemeRecord meme, {
    required DesktopCopyMode desktopMode,
    void Function(String stage)? onDownloadStage,
  }) async {
    if (meme.isKaomoji) {
      final res = await clipboard.copyPlainTextKaomoji(meme.textContent ?? '');
      if (res.ok) {
        await db.markUsed(id: meme.id, usedAt: DateTime.now().toUtc());
      }
      return res;
    }

    var effective = meme;
    if (effective.needsDownload) {
      final engine = syncEngineGetter?.call() ??
          await syncEngineAsyncGetter?.call();
      if (engine == null) {
        return const ClipboardOperationResult(
          ok: false,
          mode: ClipboardActionMode.rawGifBytes,
          errorCode: 'not_cached_offline',
          errorMessage: '该云端 GIF 尚未下载到本机，当前离线无法下载。',
        );
      }
      try {
        await engine.downloadAndVerifyOriginal(
          effective,
          onStage: onDownloadStage,
        );
        effective = (await db.findById(effective.id)) ?? effective;
      } catch (e) {
        return ClipboardOperationResult(
          ok: false,
          mode: ClipboardActionMode.rawGifBytes,
          errorCode: 'download_failed',
          errorMessage: '按需下载原图失败：$e',
        );
      }
    }

    final useFileMode = (Platform.isMacOS || Platform.isWindows) &&
        desktopMode == DesktopCopyMode.fileReference;

    if (useFileMode) {
      return copyGifFileReference(effective);
    }
    return copyGifRawBytes(effective);
  }

  Future<ClipboardOperationResult> copyGifRawBytes(MemeRecord meme) async {
    if (!meme.isGif || meme.localOriginalRelPath == null) {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        errorCode: 'not_cached',
        errorMessage: '本地尚未缓存该 GIF 原文件，无法复制。',
      );
    }

    try {
      final bytes = await storage.readAndVerifyOriginal(
        relativePath: meme.localOriginalRelPath!,
        expectedSha256: meme.sha256,
        expectedByteSize: meme.byteSize,
      );
      final res = await clipboard.copyGifBytes(
        bytes: bytes,
        expectedSha256: meme.sha256,
      );
      if (res.ok) {
        await db.markUsed(id: meme.id, usedAt: DateTime.now().toUtc());
      }
      return res;
    } on StorageIntegrityException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        errorCode: e.code,
        errorMessage: e.message,
      );
    }
  }

  Future<ClipboardOperationResult> copyGifFileReference(MemeRecord meme) async {
    if (!meme.isGif || meme.localOriginalRelPath == null) {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.fileReference,
        errorCode: 'not_cached',
        errorMessage: '本地尚未缓存该 GIF 原文件，无法复制文件引用。',
      );
    }

    try {
      // Verify file integrity first.
      await storage.readAndVerifyOriginal(
        relativePath: meme.localOriginalRelPath!,
        expectedSha256: meme.sha256,
        expectedByteSize: meme.byteSize,
      );
      final file = storage.resolveRelativePath(meme.localOriginalRelPath!);
      final res = await clipboard.copyGifFile(
        filePath: file.path,
        expectedSha256: meme.sha256,
      );
      if (res.ok) {
        await db.markUsed(id: meme.id, usedAt: DateTime.now().toUtc());
      }
      return res;
    } on StorageIntegrityException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.fileReference,
        errorCode: e.code,
        errorMessage: e.message,
      );
    }
  }

  Future<ClipboardOperationResult> shareGifIos(MemeRecord meme) async {
    if (!meme.isGif || meme.localOriginalRelPath == null) {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.iosSystemShare,
        errorCode: 'not_cached',
        errorMessage: '本地尚未缓存该 GIF 原文件，无法分享。',
      );
    }

    try {
      await storage.readAndVerifyOriginal(
        relativePath: meme.localOriginalRelPath!,
        expectedSha256: meme.sha256,
        expectedByteSize: meme.byteSize,
      );
      final file = storage.resolveRelativePath(meme.localOriginalRelPath!);
      final res = await clipboard.shareGifFile(
        filePath: file.path,
        expectedSha256: meme.sha256,
      );
      if (res.ok) {
        await db.markUsed(id: meme.id, usedAt: DateTime.now().toUtc());
      }
      return res;
    } on StorageIntegrityException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.iosSystemShare,
        errorCode: e.code,
        errorMessage: e.message,
      );
    }
  }

  /// Saves unmodified raw GIF bytes to the iOS Photos library when explicitly
  /// requested by the user. Never called during import.
  Future<PhotoGifSaveResult> saveGifToPhotosIos(
    MemeRecord meme, {
    void Function(String stage)? onDownloadStage,
  }) async {
    if (!meme.isGif) {
      return const PhotoGifSaveResult(
        ok: false,
        errorCode: 'not_gif',
        errorMessage: '仅 GIF 动图支持保存到相册。',
      );
    }

    var effective = meme;
    if (effective.needsDownload) {
      final engine = syncEngineGetter?.call() ??
          await syncEngineAsyncGetter?.call();
      if (engine == null) {
        return const PhotoGifSaveResult(
          ok: false,
          errorCode: 'not_cached_offline',
          errorMessage: '该云端 GIF 尚未下载到本机，当前离线无法保存到相册。',
        );
      }
      try {
        await engine.downloadAndVerifyOriginal(
          effective,
          onStage: onDownloadStage,
        );
        effective = (await db.findById(effective.id)) ?? effective;
      } catch (e) {
        return PhotoGifSaveResult(
          ok: false,
          errorCode: 'download_failed',
          errorMessage: '按需下载原图失败：$e',
        );
      }
    }

    if (effective.localOriginalRelPath == null) {
      return const PhotoGifSaveResult(
        ok: false,
        errorCode: 'not_cached',
        errorMessage: '本地尚未缓存该 GIF 原文件，无法保存到相册。',
      );
    }

    try {
      await storage.readAndVerifyOriginal(
        relativePath: effective.localOriginalRelPath!,
        expectedSha256: effective.sha256,
        expectedByteSize: effective.byteSize,
      );
      final file = storage.resolveRelativePath(effective.localOriginalRelPath!);
      return await iosPhotosPicker.saveGifToPhotos(file.path);
    } on StorageIntegrityException catch (e) {
      return PhotoGifSaveResult(
        ok: false,
        errorCode: e.code,
        errorMessage: e.message,
      );
    }
  }

  Future<void> toggleFavorite(MemeRecord meme) async {
    final now = DateTime.now().toUtc();
    final nextFav = !meme.isFavorite;
    await db.transaction(() async {
      await db.setFavorite(
        id: meme.id,
        isFavorite: nextFav,
        modifiedAt: now,
      );
      if (isCloudAccount && meme.revision > 0) {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.pending,
        );
        await db.enqueueOutbox(
          OutboxEntriesCompanion.insert(
            operationId: _uuid.v4(),
            memeId: meme.id,
            opType: 'update',
            payloadJson: jsonEncode({'is_favorite': nextFav}),
            baseRevision: Value(meme.revision),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    });
    if (isCloudAccount) onMutationQueued?.call();
  }

  Future<void> updateMetadata({
    required String id,
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  }) async {
    final existing = await db.findById(id);
    final now = DateTime.now().toUtc();
    await db.transaction(() async {
      await db.updateMetadata(
        id: id,
        title: title,
        category: category,
        tags: tags,
        isFavorite: isFavorite,
        modifiedAt: now,
      );
      if (isCloudAccount && existing != null && existing.revision > 0) {
        await db.updateSyncStateFields(
          id: id,
          syncState: MemeSyncState.pending,
        );
        await db.enqueueOutbox(
          OutboxEntriesCompanion.insert(
            operationId: _uuid.v4(),
            memeId: id,
            opType: 'update',
            payloadJson: jsonEncode({
              'title': normalizeTitle(title),
              'category': normalizeCategory(category),
              'tags': normalizeTags(tags),
              'is_favorite': isFavorite,
            }),
            baseRevision: Value(existing.revision),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    });
    if (isCloudAccount) onMutationQueued?.call();
  }

  Future<void> softDelete(MemeRecord meme) async {
    final now = DateTime.now().toUtc();
    await db.transaction(() async {
      await db.softDelete(id: meme.id, deletedAt: now);
      if (isCloudAccount) {
        if (meme.revision > 0) {
          await db.updateSyncStateFields(
            id: meme.id,
            syncState: MemeSyncState.pending,
          );
          await db.enqueueOutbox(
            OutboxEntriesCompanion.insert(
              operationId: _uuid.v4(),
              memeId: meme.id,
              opType: 'delete',
              payloadJson: jsonEncode({'id': meme.id}),
              baseRevision: Value(meme.revision),
              createdAt: now,
              updatedAt: now,
            ),
          );
        } else {
          // Never synced to cloud yet; remove pending create outbox.
          await db.deleteOutboxForMeme(meme.id);
        }
      }
    });
    if (isCloudAccount) onMutationQueued?.call();
  }

  Future<void> restoreFromTrash(MemeRecord meme) async {
    final now = DateTime.now().toUtc();
    await db.transaction(() async {
      await db.restoreFromTrash(id: meme.id, restoredAt: now);
      if (isCloudAccount) {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.pending,
        );
        await db.enqueueOutbox(
          OutboxEntriesCompanion.insert(
            operationId: _uuid.v4(),
            memeId: meme.id,
            opType: meme.revision > 0 ? 'restore' : 'create',
            payloadJson: jsonEncode({'id': meme.id}),
            baseRevision: Value(meme.revision),
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    });
    if (isCloudAccount) onMutationQueued?.call();
  }

  /// Imports items from the offline local_offline namespace into the currently
  /// signed-in cloud account and queues them for upload.
  Future<int> migrateFromOfflineNamespace() async {
    if (!isCloudAccount) return 0;
    final offlineStorage = await AccountStorage.openDefault(
      accountScope: AccountStorage.defaultOfflineScope,
    );
    if (!await offlineStorage.databaseFile.exists()) return 0;

    final offlineDb = AppDatabase.forFile(offlineStorage.databaseFile);
    var migrated = 0;
    try {
      final items = await offlineDb.getAllMemes(includeDeleted: false);
      for (final item in items) {
        if (item.isKaomoji) {
          final res = await importKaomoji(
            rawText: item.textContent ?? '',
            title: item.title,
            category: item.category,
            tags: item.tags,
          );
          if (res.status == ImportOutcomeStatus.imported) migrated += 1;
        } else if (item.localOriginalRelPath != null) {
          try {
            final bytes = await offlineStorage.readAndVerifyOriginal(
              relativePath: item.localOriginalRelPath!,
              expectedSha256: item.sha256,
              expectedByteSize: item.byteSize,
            );
            final res = await importGifBytes(
              bytes: bytes,
              sourceName: item.title,
              category: item.category,
              tags: item.tags,
            );
            if (res.status == ImportOutcomeStatus.imported) migrated += 1;
          } catch (_) {}
        }
      }
    } finally {
      await offlineDb.close();
    }
    return migrated;
  }

  /// Rebuilds missing (or all, when [forceAll] is true) static PNG thumbnails
  /// from cached original GIFs without altering any original file.
  Future<int> rebuildThumbnails({bool forceAll = false}) async {
    final all = await db.getAllMemes(includeDeleted: true);
    var rebuilt = 0;
    for (final meme in all) {
      if (!meme.isGif || meme.localOriginalRelPath == null) continue;
      if (!forceAll && meme.localThumbRelPath != null) {
        final existingThumb = storage.resolveRelativePath(meme.localThumbRelPath!);
        if (await existingThumb.exists()) continue;
      }

      try {
        final origBytes = await storage.readAndVerifyOriginal(
          relativePath: meme.localOriginalRelPath!,
          expectedSha256: meme.sha256,
          expectedByteSize: meme.byteSize,
        );
        final png = await thumbnailer.generateStaticFirstFramePng(
          origBytes,
          originalWidth: meme.width ?? 320,
          originalHeight: meme.height ?? 320,
        );
        if (png != null && png.isNotEmpty) {
          final rel = await storage.writeThumbnailAtomically(
            id: meme.id,
            pngBytes: png,
          );
          await db.updateLocalThumbRelPath(id: meme.id, thumbRelPath: rel);
          rebuilt += 1;
        }
      } catch (_) {
        // Skip broken entries; integrity error will be surfaced on copy/export.
      }
    }
    return rebuilt;
  }

  File? resolveOriginalFile(MemeRecord meme) {
    final rel = meme.localOriginalRelPath;
    if (rel == null || rel.isEmpty) return null;
    try {
      return storage.resolveRelativePath(rel);
    } catch (_) {
      return null;
    }
  }

  File? resolveThumbFile(MemeRecord meme) {
    final rel = meme.localThumbRelPath;
    if (rel == null || rel.isEmpty) return null;
    try {
      return storage.resolveRelativePath(rel);
    } catch (_) {
      return null;
    }
  }
}
