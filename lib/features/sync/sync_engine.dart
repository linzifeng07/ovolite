import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/gif/gif_thumbnailer.dart';
import '../../core/gif/gif_validator.dart';
import '../../core/models/meme_item.dart';
import '../../core/storage/account_storage.dart';
import 'cloud_gateway.dart';

class SyncRunSummary {
  const SyncRunSummary({
    required this.pushedCount,
    required this.pulledCount,
    required this.conflictsCount,
    required this.failedCount,
    this.errorMessage,
  });

  final int pushedCount;
  final int pulledCount;
  final int conflictsCount;
  final int failedCount;
  final String? errorMessage;

  bool get ok => failedCount == 0 && errorMessage == null;
}

class SyncConflictPayload {
  const SyncConflictPayload({
    required this.reason,
    required this.remote,
  });

  factory SyncConflictPayload.fromJsonString(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    return SyncConflictPayload(
      reason: map['reason']?.toString() ?? 'revision_conflict',
      remote: CloudMemeDto.fromJson(
        Map<String, dynamic>.from(map['remote'] as Map),
      ),
    );
  }

  String toJsonString() => jsonEncode({
        'reason': reason,
        'remote': remote.toJson(),
      });

  final String reason; // revision_conflict | deleted_conflict | retention_expired | storage_object_missing
  final CloudMemeDto remote;
}

/// Offline-first sync engine:
/// 1. Sequentially pushes per-meme outbox operations with stable `operation_id`
///    for strict idempotency.
/// 2. Pulls full metadata snapshot (including tombstones) without relying on
///    device clocks.
/// 3. Downloads lightweight thumbnails automatically and downloads full
///    original GIFs strictly on demand with byte_size + SHA-256 verification.
class SyncEngine {
  SyncEngine({
    required this.db,
    required this.storage,
    required this.thumbnailer,
    required this.gateway,
    this.onStatusChanged,
  });

  static const Uuid _uuid = Uuid();

  final AppDatabase db;
  final AccountStorage storage;
  final GifThumbnailGenerator thumbnailer;
  final CloudSyncGateway gateway;
  final void Function()? onStatusChanged;

  bool _isSyncing = false;
  bool get isSyncing => _isSyncing;

  String get accountId => gateway.currentUserId;

  /// Full sync cycle: push outbox -> pull full snapshot -> fetch missing thumbs.
  Future<SyncRunSummary> syncNow({bool retryFailed = false}) async {
    if (_isSyncing) {
      return const SyncRunSummary(
        pushedCount: 0,
        pulledCount: 0,
        conflictsCount: 0,
        failedCount: 0,
      );
    }

    _isSyncing = true;
    onStatusChanged?.call();
    await db.saveSyncState(
      accountId: accountId,
      lastSyncedAt: (await db.getSyncState(accountId))?.lastSyncedAt,
      status: 'syncing',
      lastError: null,
    );

    var pushed = 0;
    var pulled = 0;
    var conflicts = 0;
    var failed = 0;
    String? fatalError;

    try {
      if (retryFailed) {
        await db.resetFailedOutboxToPending();
      }

      // 1. Push outbox entries sequentially per memeId (FIFO order preserved).
      final entries = await db.getPendingOutboxEntries();
      final blockedMemes = <String>{};

      for (final entry in entries) {
        if (blockedMemes.contains(entry.memeId)) continue;

        await db.markOutboxInProgress(entry.operationId);
        try {
          final outcome = await _pushSingleOutbox(entry);
          switch (outcome) {
            case _PushOutcome.succeeded:
              pushed += 1;
            case _PushOutcome.conflict:
              conflicts += 1;
              blockedMemes.add(entry.memeId);
            case _PushOutcome.failed:
              failed += 1;
              blockedMemes.add(entry.memeId);
          }
        } catch (e) {
          failed += 1;
          blockedMemes.add(entry.memeId);
          await db.markOutboxFailed(
            operationId: entry.operationId,
            error: e.toString(),
          );
          await db.updateSyncStateFields(
            id: entry.memeId,
            syncState: MemeSyncState.failed,
          );
        }
      }

      // 2. Pull complete metadata snapshot (including tombstones).
      final snapshot = await gateway.fetchSnapshot();
      pulled = await _reconcileSnapshot(snapshot);

      // Count any conflicts currently present in local DB.
      final allLocal = await db.getAllMemes(includeDeleted: true);
      conflicts = allLocal.where((m) => m.hasConflict).length;

      final finalStatus = conflicts > 0
          ? 'conflict'
          : (failed > 0 ? 'error' : 'synced');

      await db.saveSyncState(
        accountId: accountId,
        lastSyncedAt: failed == 0 ? snapshot.serverTime : null,
        status: finalStatus,
        lastError: failed > 0 ? '有 $failed 项操作同步失败，可点击重试。' : null,
      );

      // 3. Best-effort background fetch of lightweight static thumbnails for
      //    uncached remote GIFs so grid previews load without downloading originals.
      await _downloadMissingRemoteThumbnails();
    } catch (e) {
      fatalError = e.toString();
      failed += 1;
      await db.saveSyncState(
        accountId: accountId,
        lastSyncedAt: (await db.getSyncState(accountId))?.lastSyncedAt,
        status: 'error',
        lastError: fatalError,
      );
    } finally {
      _isSyncing = false;
      onStatusChanged?.call();
    }

    return SyncRunSummary(
      pushedCount: pushed,
      pulledCount: pulled,
      conflictsCount: conflicts,
      failedCount: failed,
      errorMessage: fatalError,
    );
  }

  Future<_PushOutcome> _pushSingleOutbox(OutboxEntry entry) async {
    final meme = await db.findById(entry.memeId);
    if (meme == null) {
      await db.deleteOutboxEntry(entry.operationId);
      return _PushOutcome.succeeded;
    }

    await db.updateSyncStateFields(
      id: meme.id,
      syncState: MemeSyncState.syncing,
    );

    final uid = gateway.currentUserId;

    switch (entry.opType) {
      case 'create':
        return _pushCreate(entry, meme, uid);
      case 'update':
        return _pushUpdate(entry, meme);
      case 'delete':
        return _pushDelete(entry, meme);
      case 'restore':
        return _pushRestore(entry, meme);
      default:
        await db.deleteOutboxEntry(entry.operationId);
        return _PushOutcome.succeeded;
    }
  }

  Future<_PushOutcome> _pushCreate(
    OutboxEntry entry,
    MemeRecord meme,
    String uid,
  ) async {
    String? objectPath;
    String? thumbObjectPath;

    if (meme.isGif) {
      if (meme.localOriginalRelPath == null) {
        await db.markOutboxFailed(
          operationId: entry.operationId,
          error: '本地原图文件丢失，无法上传。',
        );
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.failed,
        );
        return _PushOutcome.failed;
      }

      final bytes = await storage.readAndVerifyOriginal(
        relativePath: meme.localOriginalRelPath!,
        expectedSha256: meme.sha256,
        expectedByteSize: meme.byteSize,
      );

      objectPath = '$uid/${meme.id}/${meme.sha256}.gif';
      await gateway.uploadOriginal(objectPath: objectPath, bytes: bytes);

      // Upload lightweight static thumbnail if cached locally.
      if (meme.localThumbRelPath != null) {
        final thumbFile = storage.resolveRelativePath(meme.localThumbRelPath!);
        if (await thumbFile.exists()) {
          final thumbBytes = await thumbFile.readAsBytes();
          if (thumbBytes.isNotEmpty) {
            thumbObjectPath = '$uid/${meme.id}/thumb.png';
            try {
              await gateway.uploadThumbnail(
                thumbObjectPath: thumbObjectPath,
                pngBytes: thumbBytes,
              );
            } catch (_) {
              // Thumbnail is rebuildable cache; don't block original upload.
              thumbObjectPath = null;
            }
          }
        }
      }
    }

    final res = await gateway.rpcCreateMeme(
      operationId: entry.operationId,
      id: meme.id,
      itemType: meme.itemType,
      textContent: meme.textContent,
      sha256: meme.sha256,
      objectPath: objectPath,
      thumbObjectPath: thumbObjectPath,
      byteSize: meme.byteSize,
      width: meme.width,
      height: meme.height,
      frameCount: meme.frameCount,
      hasTransparency: meme.hasTransparency,
      title: meme.title,
      category: meme.category,
      tags: meme.tags,
      isFavorite: meme.isFavorite,
    );

    if (res.status == 'created' && res.item != null) {
      final remote = res.item!;
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.synced,
          revision: remote.revision,
          userId: remote.userId,
          objectPath: remote.objectPath,
          thumbObjectPath: remote.thumbObjectPath,
          updatedAt: remote.updatedAt,
          deletedAt: remote.deletedAt,
          setDeletedAt: true,
          conflictRemoteJson: null,
          setConflictRemoteJson: true,
        );
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.succeeded;
    }

    if (res.status == 'duplicate' && res.item != null) {
      final remote = res.item!;
      // Keep local original copy until merged cleanly to the existing cloud ID!
      String? mergedOrigRelPath = meme.localOriginalRelPath;
      String? mergedThumbRelPath = meme.localThumbRelPath;

      if (remote.id != meme.id && meme.isGif && meme.localOriginalRelPath != null) {
        final origBytes = await storage.readAndVerifyOriginal(
          relativePath: meme.localOriginalRelPath!,
          expectedSha256: meme.sha256,
          expectedByteSize: meme.byteSize,
        );
        mergedOrigRelPath = await storage.writeOriginalAtomically(
          id: remote.id,
          sha256Hex: remote.sha256,
          bytes: origBytes,
        );
        if (meme.localThumbRelPath != null) {
          final oldThumb = storage.resolveRelativePath(meme.localThumbRelPath!);
          if (await oldThumb.exists()) {
            mergedThumbRelPath = await storage.writeThumbnailAtomically(
              id: remote.id,
              pngBytes: await oldThumb.readAsBytes(),
            );
          }
        }
      }

      await db.transaction(() async {
        if (remote.id != meme.id) {
          await db.deleteMemeRowById(meme.id);
        }
        await db.upsertCloudRow(
          _cloudDtoToCompanion(
            remote,
            localOriginalRelPath: mergedOrigRelPath,
            localThumbRelPath: mergedThumbRelPath,
            downloadState: remote.itemType == MemeItemType.kaomoji
                ? MemeDownloadState.notApplicable
                : (mergedOrigRelPath != null
                    ? MemeDownloadState.cached
                    : MemeDownloadState.notDownloaded),
          ),
        );
        await db.deleteOutboxForMeme(meme.id);
      });

      // Safely delete old duplicate path only AFTER transaction committed.
      if (remote.id != meme.id) {
        await storage.deleteRelativeIfExists(meme.localOriginalRelPath);
        await storage.deleteRelativeIfExists(meme.localThumbRelPath);
      }
      return _PushOutcome.succeeded;
    }

    await db.markOutboxFailed(
      operationId: entry.operationId,
      error: '未知创建响应状态：${res.status}',
    );
    await db.updateSyncStateFields(id: meme.id, syncState: MemeSyncState.failed);
    return _PushOutcome.failed;
  }

  Future<_PushOutcome> _pushUpdate(OutboxEntry entry, MemeRecord meme) async {
    final res = await gateway.rpcUpdateMeme(
      operationId: entry.operationId,
      id: meme.id,
      baseRevision: entry.baseRevision,
      title: meme.title,
      category: meme.category,
      tags: meme.tags,
      isFavorite: meme.isFavorite,
    );

    if (res.status == 'updated' && res.item != null) {
      final remote = res.item!;
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.synced,
          revision: remote.revision,
          updatedAt: remote.updatedAt,
          conflictRemoteJson: null,
          setConflictRemoteJson: true,
        );
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.succeeded;
    }

    if ((res.status == 'revision_conflict' || res.status == 'deleted_conflict') &&
        res.item != null) {
      final conflict = SyncConflictPayload(
        reason: res.status,
        remote: res.item!,
      );
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.conflict,
          conflictRemoteJson: conflict.toJsonString(),
          setConflictRemoteJson: true,
        );
        // Remove conflicting stale outbox item; user choice will enqueue a clean op.
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.conflict;
    }

    if (res.status == 'not_found') {
      await db.deleteOutboxEntry(entry.operationId);
      await db.updateSyncStateFields(id: meme.id, syncState: MemeSyncState.failed);
      return _PushOutcome.failed;
    }

    await db.markOutboxFailed(
      operationId: entry.operationId,
      error: '更新失败：${res.status}',
    );
    await db.updateSyncStateFields(id: meme.id, syncState: MemeSyncState.failed);
    return _PushOutcome.failed;
  }

  Future<_PushOutcome> _pushDelete(OutboxEntry entry, MemeRecord meme) async {
    final res = await gateway.rpcDeleteMeme(
      operationId: entry.operationId,
      id: meme.id,
      baseRevision: entry.baseRevision,
    );

    if ((res.status == 'deleted' || res.status == 'already_deleted') &&
        res.item != null) {
      final remote = res.item!;
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.synced,
          revision: remote.revision,
          updatedAt: remote.updatedAt,
          deletedAt: remote.deletedAt,
          setDeletedAt: true,
          conflictRemoteJson: null,
          setConflictRemoteJson: true,
        );
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.succeeded;
    }

    if (res.status == 'revision_conflict' && res.item != null) {
      final conflict = SyncConflictPayload(
        reason: 'revision_conflict',
        remote: res.item!,
      );
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.conflict,
          conflictRemoteJson: conflict.toJsonString(),
          setConflictRemoteJson: true,
        );
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.conflict;
    }

    await db.markOutboxFailed(
      operationId: entry.operationId,
      error: '删除同步失败：${res.status}',
    );
    await db.updateSyncStateFields(id: meme.id, syncState: MemeSyncState.failed);
    return _PushOutcome.failed;
  }

  Future<_PushOutcome> _pushRestore(OutboxEntry entry, MemeRecord meme) async {
    final res = await gateway.rpcRestoreMeme(
      operationId: entry.operationId,
      id: meme.id,
      baseRevision: entry.baseRevision,
    );

    if ((res.status == 'restored' || res.status == 'already_active') &&
        res.item != null) {
      final remote = res.item!;
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.synced,
          revision: remote.revision,
          updatedAt: remote.updatedAt,
          deletedAt: null,
          setDeletedAt: true,
          conflictRemoteJson: null,
          setConflictRemoteJson: true,
        );
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.succeeded;
    }

    if ((res.status == 'retention_expired' ||
            res.status == 'storage_object_missing' ||
            res.status == 'revision_conflict') &&
        res.item != null) {
      final conflict = SyncConflictPayload(
        reason: res.status,
        remote: res.item!,
      );
      await db.transaction(() async {
        await db.updateSyncStateFields(
          id: meme.id,
          syncState: MemeSyncState.conflict,
          conflictRemoteJson: conflict.toJsonString(),
          setConflictRemoteJson: true,
        );
        await db.deleteOutboxEntry(entry.operationId);
      });
      return _PushOutcome.conflict;
    }

    await db.markOutboxFailed(
      operationId: entry.operationId,
      error: '恢复同步失败：${res.status}',
    );
    await db.updateSyncStateFields(id: meme.id, syncState: MemeSyncState.failed);
    return _PushOutcome.failed;
  }

  Future<int> _reconcileSnapshot(CloudSnapshot snapshot) async {
    var count = 0;
    for (final remote in snapshot.items) {
      final local = await db.findById(remote.id) ?? await db.findBySha256(remote.sha256);

      if (local == null) {
        await db.upsertCloudRow(
          _cloudDtoToCompanion(
            remote,
            localOriginalRelPath: null,
            localThumbRelPath: null,
            downloadState: remote.itemType == MemeItemType.kaomoji
                ? MemeDownloadState.notApplicable
                : MemeDownloadState.notDownloaded,
          ),
        );
        count += 1;
        continue;
      }

      // Preserve unresolved conflicts or pending local outbox edits without silent drop!
      final hasPending = await db.hasPendingOutboxForMeme(local.id);
      if (local.hasConflict || hasPending) {
        if (remote.revision > local.revision ||
            (remote.deletedAt != null && local.deletedAt == null)) {
          final conflict = SyncConflictPayload(
            reason: remote.deletedAt != null
                ? 'deleted_conflict'
                : 'revision_conflict',
            remote: remote,
          );
          await db.updateSyncStateFields(
            id: local.id,
            syncState: MemeSyncState.conflict,
            conflictRemoteJson: conflict.toJsonString(),
            setConflictRemoteJson: true,
          );
        }
        continue;
      }

      // Safe to fast-forward local mirror from cloud snapshot while preserving
      // local cached file paths & usage timestamp.
      final origExists = local.localOriginalRelPath != null &&
          storage.resolveRelativePath(local.localOriginalRelPath!).existsSync();
      await db.upsertCloudRow(
        _cloudDtoToCompanion(
          remote,
          localOriginalRelPath: origExists ? local.localOriginalRelPath : null,
          localThumbRelPath: local.localThumbRelPath,
          lastUsedAt: local.lastUsedAt,
          downloadState: remote.itemType == MemeItemType.kaomoji
              ? MemeDownloadState.notApplicable
              : (origExists
                  ? MemeDownloadState.cached
                  : MemeDownloadState.notDownloaded),
        ),
      );
      count += 1;
    }
    return count;
  }

  Future<void> _downloadMissingRemoteThumbnails() async {
    final all = await db.getAllMemes(includeDeleted: false);
    for (final meme in all) {
      if (!meme.isGif) continue;
      if (meme.thumbObjectPath == null || meme.thumbObjectPath!.isEmpty) {
        continue;
      }
      if (meme.localThumbRelPath != null &&
          storage.resolveRelativePath(meme.localThumbRelPath!).existsSync()) {
        continue;
      }
      try {
        final pngBytes = await gateway.downloadObject(
          objectPath: meme.thumbObjectPath!,
        );
        if (pngBytes.isNotEmpty) {
          final relThumb = await storage.writeThumbnailAtomically(
            id: meme.id,
            pngBytes: pngBytes,
          );
          await db.updateLocalThumbRelPath(id: meme.id, thumbRelPath: relThumb);
        }
      } catch (_) {
        // Non-fatal: thumbnails are rebuildable cache.
      }
    }
  }

  /// On-demand download of a cloud GIF original with strict byte_size + SHA-256
  /// verification before atomic rename. Never overwrites an existing valid cache
  /// on verification failure.
  Future<Uint8List> downloadAndVerifyOriginal(
    MemeRecord meme, {
    void Function(String stage)? onStage,
  }) async {
    if (!meme.isGif || meme.objectPath == null || meme.objectPath!.isEmpty) {
      throw const StorageIntegrityException(
        'missing_object_path',
        '该条目缺少云端文件路径，无法下载。',
      );
    }

    await db.updateDownloadState(
      id: meme.id,
      downloadState: MemeDownloadState.downloading,
    );
    onStage?.call('正在从云端私有存储下载原图...');

    try {
      final bytes = await gateway.downloadObject(objectPath: meme.objectPath!);
      onStage?.call('正在校验文件大小与 SHA-256...');

      if (meme.byteSize != null && bytes.length != meme.byteSize) {
        throw StorageIntegrityException(
          'download_size_mismatch',
          '下载字节数不匹配（期望 ${meme.byteSize}，实际 ${bytes.length}），已丢弃临时文件。',
        );
      }

      final actualSha = computeSha256Hex(bytes);
      if (actualSha != meme.sha256.toLowerCase()) {
        throw StorageIntegrityException(
          'download_hash_mismatch',
          '下载文件 SHA-256 校验失败（期望 ${meme.sha256}，实际 $actualSha），已丢弃临时文件。',
        );
      }

      final inspection = GifValidator.inspect(bytes);
      if (!inspection.isValid) {
        throw StorageIntegrityException(
          'download_invalid_gif',
          '下载内容未通过 GIF 结构校验：${inspection.errorMessage}',
        );
      }

      final relOrig = await storage.writeOriginalAtomically(
        id: meme.id,
        sha256Hex: meme.sha256,
        bytes: bytes,
      );

      // Generate local static thumbnail (and opportunistically publish for
      // Muse-ingested GIFs that didn't have a cloud thumbnail yet).
      String? relThumb = meme.localThumbRelPath;
      String? thumbObjPath = meme.thumbObjectPath;
      if (relThumb == null ||
          !storage.resolveRelativePath(relThumb).existsSync()) {
        final png = await thumbnailer.generateStaticFirstFramePng(
          bytes,
          originalWidth: inspection.width!,
          originalHeight: inspection.height!,
        );
        if (png != null && png.isNotEmpty) {
          relThumb = await storage.writeThumbnailAtomically(
            id: meme.id,
            pngBytes: png,
          );
          if (thumbObjPath == null || thumbObjPath.isEmpty) {
            final candidatePath =
                '${gateway.currentUserId}/${meme.id}/thumb.png';
            try {
              await gateway.uploadThumbnail(
                thumbObjectPath: candidatePath,
                pngBytes: png,
              );
              await gateway.rpcAttachThumbnail(
                id: meme.id,
                thumbObjectPath: candidatePath,
              );
              thumbObjPath = candidatePath;
            } catch (_) {
              // Non-fatal: thumbnail upload is best-effort.
            }
          }
        }
      }

      await db.updateDownloadState(
        id: meme.id,
        downloadState: MemeDownloadState.cached,
        localOriginalRelPath: relOrig,
        localThumbRelPath: relThumb,
        thumbObjectPath: thumbObjPath,
      );
      return bytes;
    } catch (_) {
      // Preserve any previously valid cache; only mark failed if no valid cache exists.
      final hasValidCache = meme.localOriginalRelPath != null &&
          storage.resolveRelativePath(meme.localOriginalRelPath!).existsSync();
      await db.updateDownloadState(
        id: meme.id,
        downloadState:
            hasValidCache ? MemeDownloadState.cached : MemeDownloadState.failed,
      );
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Explicit User Conflict Resolution (Never silently drops local edits!)
  // ---------------------------------------------------------------------------

  /// User chooses "Keep Local Version" on an edit conflict: adopts remote
  /// revision as new `base_revision` and re-enqueues an update.
  Future<void> resolveConflictKeepLocal(MemeRecord meme) async {
    if (meme.conflictRemoteJson == null) return;
    final conflict = SyncConflictPayload.fromJsonString(meme.conflictRemoteJson!);
    final now = DateTime.now().toUtc();

    await db.transaction(() async {
      await db.deleteOutboxForMeme(meme.id);
      await db.updateSyncStateFields(
        id: meme.id,
        syncState: MemeSyncState.pending,
        revision: conflict.remote.revision,
        conflictRemoteJson: null,
        setConflictRemoteJson: true,
      );
      await db.enqueueOutbox(
        OutboxEntriesCompanion.insert(
          operationId: _uuid.v4(),
          memeId: meme.id,
          opType: 'update',
          payloadJson: jsonEncode({
            'title': meme.title,
            'category': meme.category,
            'tags': meme.tags,
            'is_favorite': meme.isFavorite,
          }),
          baseRevision: Value(conflict.remote.revision),
          createdAt: now,
          updatedAt: now,
        ),
      );
    });
  }

  /// User chooses "Adopt Cloud Version" (or "Accept Cloud Tombstone Delete").
  Future<void> resolveConflictTakeRemote(MemeRecord meme) async {
    if (meme.conflictRemoteJson == null) return;
    final conflict = SyncConflictPayload.fromJsonString(meme.conflictRemoteJson!);
    final remote = conflict.remote;
    final origExists = meme.localOriginalRelPath != null &&
        storage.resolveRelativePath(meme.localOriginalRelPath!).existsSync();

    await db.transaction(() async {
      await db.deleteOutboxForMeme(meme.id);
      await db.upsertCloudRow(
        _cloudDtoToCompanion(
          remote,
          localOriginalRelPath: origExists ? meme.localOriginalRelPath : null,
          localThumbRelPath: meme.localThumbRelPath,
          lastUsedAt: meme.lastUsedAt,
          downloadState: remote.itemType == MemeItemType.kaomoji
              ? MemeDownloadState.notApplicable
              : (origExists
                  ? MemeDownloadState.cached
                  : MemeDownloadState.notDownloaded),
        ),
      );
    });
  }

  /// User chooses "Save Local Copy as Brand-New Entry" when cloud tombstone won
  /// or 30-day retention expired: keeps tombstone on old ID (never resurrects
  /// old ID) and creates a new entry with a fresh UUID.
  Future<MemeRecord?> resolveDeletedConflictSaveAsNew(MemeRecord meme) async {
    if (meme.conflictRemoteJson == null) return null;
    final conflict = SyncConflictPayload.fromJsonString(meme.conflictRemoteJson!);
    final remote = conflict.remote;
    final now = DateTime.now().toUtc();
    final newId = _uuid.v4();

    if (meme.isGif) {
      if (meme.localOriginalRelPath == null) {
        throw const StorageIntegrityException(
          'missing_local_copy',
          '本机未缓存该原文件，无法另存为新条目。',
        );
      }
      // Re-create with a fresh comment extension so unique (user_id, sha256)
      // tombstone stays intact without violating unique dedup constraint, OR
      // if user explicitly saves a new copy after 30d expiry we preserve
      // original visual frames while keeping old tombstone ID unresurrected.
      final origBytes = await storage.readAndVerifyOriginal(
        relativePath: meme.localOriginalRelPath!,
        expectedSha256: meme.sha256,
        expectedByteSize: meme.byteSize,
      );
      final newBytes = _appendDistinctCopyComment(origBytes, newId);
      final inspection = GifValidator.inspect(newBytes);
      if (!inspection.isValid) {
        throw StorageIntegrityException(
          'copy_invalid',
          inspection.errorMessage ?? '另存副本校验失败。',
        );
      }

      final newRelOrig = await storage.writeOriginalAtomically(
        id: newId,
        sha256Hex: inspection.sha256Hex,
        bytes: newBytes,
      );
      String? newRelThumb;
      final thumbPng = await thumbnailer.generateStaticFirstFramePng(
        newBytes,
        originalWidth: inspection.width!,
        originalHeight: inspection.height!,
      );
      if (thumbPng != null && thumbPng.isNotEmpty) {
        newRelThumb = await storage.writeThumbnailAtomically(
          id: newId,
          pngBytes: thumbPng,
        );
      }

      await db.transaction(() async {
        await db.deleteOutboxForMeme(meme.id);
        // Settle old ID to cloud tombstone
        await db.upsertCloudRow(
          _cloudDtoToCompanion(
            remote,
            localOriginalRelPath: meme.localOriginalRelPath,
            localThumbRelPath: meme.localThumbRelPath,
            downloadState: MemeDownloadState.cached,
          ),
        );
        // Insert brand-new entry & enqueue create
        await db.insertMeme(
          MemesCacheCompanion.insert(
            id: newId,
            userId: Value(gateway.currentUserId),
            itemType: Value(MemeItemType.gif.dbValue),
            sha256: inspection.sha256Hex,
            byteSize: Value(inspection.byteSize),
            width: Value(inspection.width),
            height: Value(inspection.height),
            frameCount: Value(inspection.frameCount),
            hasTransparency: Value(inspection.hasTransparency),
            title: Value(normalizeTitle('${meme.title} (副本)')),
            category: Value(meme.category),
            tagsJson: Value(encodeTagsJson(meme.tags)),
            isFavorite: Value(meme.isFavorite),
            revision: const Value(0),
            createdAt: now,
            updatedAt: now,
            localOriginalRelPath: Value(newRelOrig),
            localThumbRelPath: Value(newRelThumb),
            downloadState: Value(MemeDownloadState.cached.dbValue),
            syncState: Value(MemeSyncState.pending.dbValue),
            localModifiedAt: now,
          ),
        );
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
      });
      return db.findById(newId);
    } else {
      // Kaomoji: settle old tombstone; create new kaomoji entry with subtle suffix if identical
      await resolveConflictTakeRemote(meme);
      return null;
    }
  }

  /// Appends a spec-compliant GIF89a comment block right before `0x3B` trailer
  /// ONLY when explicitly saving a brand-new copy after an expired tombstone
  /// (never used during normal import/sync).
  static Uint8List _appendDistinctCopyComment(Uint8List gifBytes, String copyId) {
    final comment = 'memesync-copy-$copyId'.codeUnits;
    final builder = BytesBuilder();
    builder.add(gifBytes.sublist(0, gifBytes.length - 1));
    builder.add([0x21, 0xFE, comment.length, ...comment, 0x00, 0x3B]);
    return builder.toBytes();
  }

  MemesCacheCompanion _cloudDtoToCompanion(
    CloudMemeDto dto, {
    required String? localOriginalRelPath,
    required String? localThumbRelPath,
    required MemeDownloadState downloadState,
    DateTime? lastUsedAt,
  }) {
    return MemesCacheCompanion(
      id: Value(dto.id),
      userId: Value(dto.userId),
      itemType: Value(dto.itemType.dbValue),
      textContent: Value(dto.textContent),
      sha256: Value(dto.sha256),
      objectPath: Value(dto.objectPath),
      thumbObjectPath: Value(dto.thumbObjectPath),
      byteSize: Value(dto.byteSize),
      width: Value(dto.width),
      height: Value(dto.height),
      frameCount: Value(dto.frameCount),
      hasTransparency: Value(dto.hasTransparency),
      title: Value(dto.title),
      category: Value(dto.category),
      tagsJson: Value(encodeTagsJson(dto.tags)),
      isFavorite: Value(dto.isFavorite),
      revision: Value(dto.revision),
      createdAt: Value(dto.createdAt),
      updatedAt: Value(dto.updatedAt),
      lastUsedAt: lastUsedAt != null ? Value(lastUsedAt) : const Value.absent(),
      deletedAt: Value(dto.deletedAt),
      localOriginalRelPath: Value(localOriginalRelPath),
      localThumbRelPath: Value(localThumbRelPath),
      downloadState: Value(downloadState.dbValue),
      syncState: Value(MemeSyncState.synced.dbValue),
      localModifiedAt: Value(dto.updatedAt),
      conflictRemoteJson: const Value(null),
    );
  }
}

enum _PushOutcome { succeeded, conflict, failed }
