import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../gif/gif_validator.dart';

class StorageIntegrityException implements Exception {
  const StorageIntegrityException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'StorageIntegrityException($code): $message';
}

class StorageUsageStats {
  const StorageUsageStats({
    required this.originalsCount,
    required this.originalsBytes,
    required this.thumbsCount,
    required this.thumbsBytes,
  });

  final int originalsCount;
  final int originalsBytes;
  final int thumbsCount;
  final int thumbsBytes;

  int get totalBytes => originalsBytes + thumbsBytes;
}

/// Manages account-isolated private local files (originals, rebuildable thumbs,
/// and SQLite database file). Only relative paths are stored in SQLite.
class AccountStorage {
  AccountStorage({required this.rootDir, required this.accountScope});

  static const String defaultOfflineScope = 'local_offline';

  final Directory rootDir;
  final String accountScope;

  Directory get originalsDir => Directory(p.join(rootDir.path, 'originals'));
  Directory get thumbsDir => Directory(p.join(rootDir.path, 'thumbs'));
  File get databaseFile => File(p.join(rootDir.path, 'memesync.sqlite'));

  static Future<AccountStorage> openDefault({
    String accountScope = defaultOfflineScope,
  }) async {
    final safeScope = _sanitizeScope(accountScope);
    final supportDir = await getApplicationSupportDirectory();
    final root = Directory(p.join(supportDir.path, 'accounts', safeScope));
    final storage = AccountStorage(rootDir: root, accountScope: safeScope);
    await storage.ensureInitialized();
    return storage;
  }

  static String _sanitizeScope(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? defaultOfflineScope : cleaned;
  }

  Future<void> ensureInitialized() async {
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
    }
    if (!await originalsDir.exists()) {
      await originalsDir.create(recursive: true);
    }
    if (!await thumbsDir.exists()) {
      await thumbsDir.create(recursive: true);
    }
  }

  /// Resolves a stored relative POSIX path (e.g. `originals/id_sha.gif`)
  /// safely inside [rootDir], blocking path traversal.
  File resolveRelativePath(String relativePath) {
    final normalized = p.posix.normalize(relativePath);
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized == '..' ||
        normalized.startsWith('../')) {
      throw StorageIntegrityException(
        'invalid_relative_path',
        '非法相对路径：$relativePath',
      );
    }
    final segments = normalized.split('/');
    final fullPath = p.joinAll([rootDir.path, ...segments]);
    if (!p.isWithin(rootDir.path, fullPath)) {
      throw StorageIntegrityException(
        'path_escape',
        '相对路径越出账户目录边界：$relativePath',
      );
    }
    return File(fullPath);
  }

  /// Atomically writes original GIF bytes to `originals/<id>_<sha256>.gif`
  /// via temp-file + read-back verification + atomic rename.
  Future<String> writeOriginalAtomically({
    required String id,
    required String sha256Hex,
    required Uint8List bytes,
  }) async {
    await ensureInitialized();
    final relPath = 'originals/${id}_${sha256Hex.toLowerCase()}.gif';
    final targetFile = resolveRelativePath(relPath);
    final tmpFile = File(
      '${targetFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );

    try {
      await tmpFile.writeAsBytes(bytes, flush: true);

      // Verify written bytes on disk before atomic rename.
      final writtenLength = await tmpFile.length();
      if (writtenLength != bytes.length) {
        throw StorageIntegrityException(
          'write_length_mismatch',
          '磁盘写入字节数不一致（期望 ${bytes.length}，实际 $writtenLength），可能磁盘空间不足。',
        );
      }
      final writtenBytes = await tmpFile.readAsBytes();
      final actualHash = computeSha256Hex(writtenBytes);
      if (actualHash != sha256Hex.toLowerCase()) {
        throw StorageIntegrityException(
          'write_hash_mismatch',
          '磁盘写入后 SHA-256 校验失败，已中止写入。',
        );
      }

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(targetFile.path);
      return relPath;
    } catch (_) {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Atomically writes a rebuildable PNG thumbnail to `thumbs/<id>.png`.
  Future<String> writeThumbnailAtomically({
    required String id,
    required Uint8List pngBytes,
  }) async {
    await ensureInitialized();
    final relPath = 'thumbs/$id.png';
    final targetFile = resolveRelativePath(relPath);
    final tmpFile = File(
      '${targetFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );

    try {
      await tmpFile.writeAsBytes(pngBytes, flush: true);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(targetFile.path);
      return relPath;
    } catch (_) {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Reads an original GIF from private storage and verifies existence,
  /// optional expected length, and SHA-256 digest before returning raw bytes.
  Future<Uint8List> readAndVerifyOriginal({
    required String relativePath,
    required String expectedSha256,
    int? expectedByteSize,
  }) async {
    final file = resolveRelativePath(relativePath);
    if (!await file.exists()) {
      throw StorageIntegrityException(
        'file_not_found',
        '本地缓存原文件不存在：$relativePath',
      );
    }

    final bytes = await file.readAsBytes();
    if (expectedByteSize != null && bytes.length != expectedByteSize) {
      throw StorageIntegrityException(
        'byte_size_mismatch',
        '本地原文件大小异常（期望 $expectedByteSize 字节，实际 ${bytes.length} 字节）。',
      );
    }

    final actualHash = computeSha256Hex(bytes);
    if (actualHash != expectedSha256.toLowerCase()) {
      throw StorageIntegrityException(
        'hash_mismatch',
        '本地原文件 SHA-256 校验不一致（期望 $expectedSha256，实际 $actualHash），文件可能已损坏。',
      );
    }
    return bytes;
  }

  Future<void> deleteRelativeIfExists(String? relativePath) async {
    if (relativePath == null || relativePath.isEmpty) return;
    final file = resolveRelativePath(relativePath);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<StorageUsageStats> computeUsageStats() async {
    await ensureInitialized();
    final orig = await _scanDir(originalsDir);
    final thumbs = await _scanDir(thumbsDir);
    return StorageUsageStats(
      originalsCount: orig.count,
      originalsBytes: orig.bytes,
      thumbsCount: thumbs.count,
      thumbsBytes: thumbs.bytes,
    );
  }

  Future<({int count, int bytes})> _scanDir(Directory dir) async {
    if (!await dir.exists()) return (count: 0, bytes: 0);
    var count = 0;
    var totalBytes = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && !p.basename(entity.path).contains('.tmp.')) {
        count += 1;
        totalBytes += await entity.length();
      }
    }
    return (count: count, bytes: totalBytes);
  }
}
