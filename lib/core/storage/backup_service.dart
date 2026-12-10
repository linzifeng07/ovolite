import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';
import '../gif/gif_thumbnailer.dart';
import '../gif/gif_validator.dart';
import '../models/meme_item.dart';
import 'account_storage.dart';

class BackupExportReport {
  const BackupExportReport({
    required this.backupDirPath,
    required this.manifestPath,
    required this.exportedGifs,
    required this.exportedKaomoji,
    required this.skippedUncachedGifs,
    required this.totalOriginalBytes,
  });

  final String backupDirPath;
  final String manifestPath;
  final int exportedGifs;
  final int exportedKaomoji;
  final int skippedUncachedGifs;
  final int totalOriginalBytes;
}

class BackupRestoreFailure {
  const BackupRestoreFailure({required this.label, required this.reason});

  final String label;
  final String reason;
}

class BackupRestoreReport {
  const BackupRestoreReport({
    required this.restoredGifs,
    required this.restoredKaomoji,
    required this.skippedDuplicates,
    required this.failures,
  });

  final int restoredGifs;
  final int restoredKaomoji;
  final int skippedDuplicates;
  final List<BackupRestoreFailure> failures;

  int get totalRestored => restoredGifs + restoredKaomoji;
}

/// Handles verified single-GIF original exports and full manifest + originals
/// backup/restore cycles.
class BackupService {
  BackupService({
    required this.db,
    required this.storage,
    required this.thumbnailer,
  });

  static const int manifestSchemaVersion = 1;
  static const Uuid _uuid = Uuid();

  final AppDatabase db;
  final AccountStorage storage;
  final GifThumbnailGenerator thumbnailer;

  /// Exports a single original GIF byte-for-byte with pre- and post-write
  /// SHA-256 integrity checks.
  Future<void> exportSingleOriginal({
    required MemeRecord meme,
    required String destinationPath,
  }) async {
    if (!meme.isGif || meme.localOriginalRelPath == null) {
      throw const StorageIntegrityException(
        'not_cached_gif',
        '该条目不是已缓存的本地 GIF，无法导出原图。',
      );
    }

    final bytes = await storage.readAndVerifyOriginal(
      relativePath: meme.localOriginalRelPath!,
      expectedSha256: meme.sha256,
      expectedByteSize: meme.byteSize,
    );

    final destFile = File(destinationPath);
    final tmpFile = File(
      '$destinationPath.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await destFile.parent.create(recursive: true);
      await tmpFile.writeAsBytes(bytes, flush: true);
      final verifyBytes = await tmpFile.readAsBytes();
      if (computeSha256Hex(verifyBytes) != meme.sha256.toLowerCase()) {
        throw const StorageIntegrityException(
          'export_hash_mismatch',
          '导出后 SHA-256 校验不一致，已取消写入。',
        );
      }
      if (await destFile.exists()) {
        await destFile.delete();
      }
      await tmpFile.rename(destFile.path);
    } catch (_) {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Exports all items and cached original GIF files to [backupDir] along with
  /// a SHA-256 verified `manifest.json`.
  Future<BackupExportReport> exportFullBackup({
    required Directory backupDir,
    bool includeTrash = true,
  }) async {
    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
    }
    final originalsOutDir = Directory(p.join(backupDir.path, 'originals'));
    if (!await originalsOutDir.exists()) {
      await originalsOutDir.create(recursive: true);
    }

    final memes = await db.getAllMemes(includeDeleted: includeTrash);
    var exportedGifs = 0;
    var exportedKaomoji = 0;
    var skippedUncachedGifs = 0;
    var totalOriginalBytes = 0;
    final manifestItems = <Map<String, dynamic>>[];

    for (final meme in memes) {
      if (meme.isKaomoji) {
        manifestItems.add({
          'id': meme.id,
          'item_type': MemeItemType.kaomoji.dbValue,
          'text_content': meme.textContent,
          'sha256': meme.sha256,
          'title': meme.title,
          'category': meme.category,
          'tags': meme.tags,
          'is_favorite': meme.isFavorite,
          'created_at': meme.createdAt.toUtc().toIso8601String(),
          'updated_at': meme.updatedAt.toUtc().toIso8601String(),
          'last_used_at': meme.lastUsedAt?.toUtc().toIso8601String(),
          'deleted_at': meme.deletedAt?.toUtc().toIso8601String(),
        });
        exportedKaomoji += 1;
        continue;
      }

      if (meme.localOriginalRelPath == null) {
        skippedUncachedGifs += 1;
        continue;
      }

      final bytes = await storage.readAndVerifyOriginal(
        relativePath: meme.localOriginalRelPath!,
        expectedSha256: meme.sha256,
        expectedByteSize: meme.byteSize,
      );

      final relBackupFile = 'originals/${meme.id}_${meme.sha256}.gif';
      final outFile = File(p.join(backupDir.path, 'originals', '${meme.id}_${meme.sha256}.gif'));
      await outFile.writeAsBytes(bytes, flush: true);

      // Post-write verification
      final writtenHash = computeSha256Hex(await outFile.readAsBytes());
      if (writtenHash != meme.sha256.toLowerCase()) {
        throw StorageIntegrityException(
          'backup_write_mismatch',
          '备份文件 ${meme.title} 写入后校验失败。',
        );
      }

      manifestItems.add({
        'id': meme.id,
        'item_type': MemeItemType.gif.dbValue,
        'sha256': meme.sha256,
        'byte_size': meme.byteSize ?? bytes.length,
        'width': meme.width,
        'height': meme.height,
        'frame_count': meme.frameCount,
        'has_transparency': meme.hasTransparency,
        'title': meme.title,
        'category': meme.category,
        'tags': meme.tags,
        'is_favorite': meme.isFavorite,
        'created_at': meme.createdAt.toUtc().toIso8601String(),
        'updated_at': meme.updatedAt.toUtc().toIso8601String(),
        'last_used_at': meme.lastUsedAt?.toUtc().toIso8601String(),
        'deleted_at': meme.deletedAt?.toUtc().toIso8601String(),
        'relative_file': relBackupFile,
      });
      exportedGifs += 1;
      totalOriginalBytes += bytes.length;
    }

    final manifest = {
      'schema_version': manifestSchemaVersion,
      'app': 'MemeSync',
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'item_count': manifestItems.length,
      'items': manifestItems,
    };

    final manifestFile = File(p.join(backupDir.path, 'manifest.json'));
    final manifestTmp = File(
      '${manifestFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );
    await manifestTmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(manifest),
      flush: true,
    );
    if (await manifestFile.exists()) {
      await manifestFile.delete();
    }
    await manifestTmp.rename(manifestFile.path);

    return BackupExportReport(
      backupDirPath: backupDir.path,
      manifestPath: manifestFile.path,
      exportedGifs: exportedGifs,
      exportedKaomoji: exportedKaomoji,
      skippedUncachedGifs: skippedUncachedGifs,
      totalOriginalBytes: totalOriginalBytes,
    );
  }

  /// Restores GIFs and kaomoji from a MemeSync backup directory containing
  /// `manifest.json` + `originals/`. Every GIF is fully re-validated and
  /// verified against its manifest SHA-256 before entering local storage.
  Future<BackupRestoreReport> restoreFromBackup({
    required Directory backupDir,
  }) async {
    final manifestFile = File(p.join(backupDir.path, 'manifest.json'));
    if (!await manifestFile.exists()) {
      throw const StorageIntegrityException(
        'manifest_not_found',
        '所选目录中未找到 manifest.json 备份清单文件。',
      );
    }

    final decoded = jsonDecode(await manifestFile.readAsString());
    if (decoded is! Map<String, dynamic> || decoded['items'] is! List) {
      throw const StorageIntegrityException(
        'invalid_manifest',
        'manifest.json 格式无效。',
      );
    }

    final items = decoded['items'] as List<dynamic>;
    var restoredGifs = 0;
    var restoredKaomoji = 0;
    var skippedDuplicates = 0;
    final failures = <BackupRestoreFailure>[];

    for (final raw in items) {
      if (raw is! Map<String, dynamic>) {
        failures.add(const BackupRestoreFailure(label: '(未知项)', reason: '清单条目格式无效'));
        continue;
      }

      final type = MemeItemType.fromDb(raw['item_type']?.toString() ?? 'gif');
      final title = normalizeTitle(raw['title']?.toString() ?? '');
      final category = normalizeCategory(raw['category']?.toString());
      final label = title.isEmpty ? (raw['id']?.toString() ?? '(未命名)') : title;
      final expectedSha = (raw['sha256']?.toString() ?? '').toLowerCase();
      final tags = normalizeTags(
        (raw['tags'] as List<dynamic>? ?? const []).map((e) => e.toString()),
      );
      final isFavorite = raw['is_favorite'] == true;
      final createdAt = _parseDateOrNow(raw['created_at']);
      final updatedAt = _parseDateOrNow(raw['updated_at'], fallback: createdAt);
      final lastUsedAt = _parseNullableDate(raw['last_used_at']);
      final deletedAt = _parseNullableDate(raw['deleted_at']);

      if (type == MemeItemType.kaomoji) {
        try {
          final normalizedText = normalizeKaomoji(raw['text_content']?.toString() ?? '');
          final actualSha = computeKaomojiSha256(normalizedText);
          if (expectedSha.isNotEmpty && actualSha != expectedSha) {
            failures.add(BackupRestoreFailure(
              label: label,
              reason: '颜文字内容 SHA-256 与清单不一致，已跳过。',
            ));
            continue;
          }

          final existing = await db.findBySha256(actualSha);
          if (existing != null) {
            skippedDuplicates += 1;
            continue;
          }

          final newId = await _chooseUniqueId(raw['id']?.toString());
          await db.insertMeme(
            MemesCacheCompanion.insert(
              id: newId,
              itemType: Value(MemeItemType.kaomoji.dbValue),
              textContent: Value(normalizedText),
              sha256: actualSha,
              title: Value(title.isEmpty ? normalizedText : title),
              category: Value(category),
              tagsJson: Value(encodeTagsJson(tags)),
              isFavorite: Value(isFavorite),
              createdAt: createdAt,
              updatedAt: updatedAt,
              lastUsedAt: Value(lastUsedAt),
              deletedAt: Value(deletedAt),
              downloadState: Value(MemeDownloadState.notApplicable.dbValue),
              syncState: Value(MemeSyncState.localOnly.dbValue),
              localModifiedAt: DateTime.now().toUtc(),
            ),
          );
          restoredKaomoji += 1;
        } catch (e) {
          failures.add(BackupRestoreFailure(label: label, reason: '$e'));
        }
        continue;
      }

      // GIF restoration
      try {
        final relFile = raw['relative_file']?.toString() ?? '';
        final normalizedRel = p.posix.normalize(relFile);
        if (normalizedRel.isEmpty ||
            normalizedRel.startsWith('/') ||
            normalizedRel == '..' ||
            normalizedRel.startsWith('../')) {
          failures.add(BackupRestoreFailure(
            label: label,
            reason: '备份清单中的文件路径非法：$relFile',
          ));
          continue;
        }
        final sourcePath = p.joinAll([backupDir.path, ...normalizedRel.split('/')]);
        if (!p.isWithin(backupDir.path, sourcePath)) {
          failures.add(BackupRestoreFailure(
            label: label,
            reason: '备份文件路径越界：$relFile',
          ));
          continue;
        }

        final sourceFile = File(sourcePath);
        if (!await sourceFile.exists()) {
          failures.add(BackupRestoreFailure(
            label: label,
            reason: '备份目录缺少原文件：$relFile',
          ));
          continue;
        }

        final bytes = await sourceFile.readAsBytes();
        final inspection = GifValidator.inspect(bytes);
        if (!inspection.isValid) {
          failures.add(BackupRestoreFailure(
            label: label,
            reason: 'GIF 校验失败：${inspection.errorMessage}',
          ));
          continue;
        }
        if (expectedSha.isNotEmpty && inspection.sha256Hex != expectedSha) {
          failures.add(BackupRestoreFailure(
            label: label,
            reason:
                '原图 SHA-256 校验失败（清单 $expectedSha，实际 ${inspection.sha256Hex}）。',
          ));
          continue;
        }

        final existing = await db.findBySha256(inspection.sha256Hex);
        if (existing != null) {
          skippedDuplicates += 1;
          continue;
        }

        final newId = await _chooseUniqueId(raw['id']?.toString());
        final storedRelPath = await storage.writeOriginalAtomically(
          id: newId,
          sha256Hex: inspection.sha256Hex,
          bytes: bytes,
        );

        String? thumbRelPath;
        final thumbBytes = await thumbnailer.generateStaticFirstFramePng(
          bytes,
          originalWidth: inspection.width!,
          originalHeight: inspection.height!,
        );
        if (thumbBytes != null && thumbBytes.isNotEmpty) {
          thumbRelPath = await storage.writeThumbnailAtomically(
            id: newId,
            pngBytes: thumbBytes,
          );
        }

        await db.insertMeme(
          MemesCacheCompanion.insert(
            id: newId,
            itemType: Value(MemeItemType.gif.dbValue),
            sha256: inspection.sha256Hex,
            byteSize: Value(inspection.byteSize),
            width: Value(inspection.width),
            height: Value(inspection.height),
            frameCount: Value(inspection.frameCount),
            hasTransparency: Value(inspection.hasTransparency),
            title: Value(title.isEmpty ? p.basenameWithoutExtension(sourcePath) : title),
            category: Value(category),
            tagsJson: Value(encodeTagsJson(tags)),
            isFavorite: Value(isFavorite),
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastUsedAt: Value(lastUsedAt),
            deletedAt: Value(deletedAt),
            localOriginalRelPath: Value(storedRelPath),
            localThumbRelPath: Value(thumbRelPath),
            downloadState: Value(MemeDownloadState.cached.dbValue),
            syncState: Value(MemeSyncState.localOnly.dbValue),
            localModifiedAt: DateTime.now().toUtc(),
          ),
        );
        restoredGifs += 1;
      } catch (e) {
        failures.add(BackupRestoreFailure(label: label, reason: '$e'));
      }
    }

    return BackupRestoreReport(
      restoredGifs: restoredGifs,
      restoredKaomoji: restoredKaomoji,
      skippedDuplicates: skippedDuplicates,
      failures: failures,
    );
  }

  Future<String> _chooseUniqueId(String? preferred) async {
    if (preferred != null && preferred.trim().isNotEmpty) {
      final candidate = preferred.trim();
      final taken = await db.findById(candidate);
      if (taken == null) return candidate;
    }
    return _uuid.v4();
  }

  static DateTime _parseDateOrNow(dynamic raw, {DateTime? fallback}) {
    if (raw is String) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed.toUtc();
    }
    return fallback ?? DateTime.now().toUtc();
  }

  static DateTime? _parseNullableDate(dynamic raw) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw)?.toUtc();
    }
    return null;
  }
}
