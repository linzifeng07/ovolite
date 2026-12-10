import 'dart:convert';
import 'dart:typed_data';

import '../gif/gif_validator.dart';

class MemeConstraints {
  const MemeConstraints._();

  static const int maxTitleLength = 100;
  static const int maxTagCount = 20;
  static const int maxTagLength = 30;
  static const int maxKaomojiLength = 500;
  static const int trashRetentionDays = 30;
}

enum MemeItemType {
  gif('gif'),
  kaomoji('kaomoji');

  const MemeItemType(this.dbValue);
  final String dbValue;

  static MemeItemType fromDb(String value) {
    return value == 'kaomoji' ? MemeItemType.kaomoji : MemeItemType.gif;
  }
}

enum MemeDownloadState {
  cached('cached'),
  notDownloaded('not_downloaded'),
  downloading('downloading'),
  failed('failed'),
  notApplicable('not_applicable');

  const MemeDownloadState(this.dbValue);
  final String dbValue;

  static MemeDownloadState fromDb(String value) {
    return MemeDownloadState.values.firstWhere(
      (e) => e.dbValue == value,
      orElse: () => MemeDownloadState.notDownloaded,
    );
  }
}

enum MemeSyncState {
  localOnly('local_only'),
  pending('pending'),
  syncing('syncing'),
  synced('synced'),
  conflict('conflict'),
  failed('failed');

  const MemeSyncState(this.dbValue);
  final String dbValue;

  String get displayLabel {
    switch (this) {
      case MemeSyncState.localOnly:
        return '仅本地';
      case MemeSyncState.pending:
        return '等待同步';
      case MemeSyncState.syncing:
        return '同步中';
      case MemeSyncState.synced:
        return '已同步';
      case MemeSyncState.conflict:
        return '存在冲突';
      case MemeSyncState.failed:
        return '同步失败';
    }
  }

  static MemeSyncState fromDb(String value) {
    return MemeSyncState.values.firstWhere(
      (e) => e.dbValue == value,
      orElse: () => MemeSyncState.localOnly,
    );
  }
}

enum LibrarySection {
  all,
  favorites,
  recent,
  category,
  tags,
  trash,
}

enum LibraryTypeFilter {
  all,
  gif,
  kaomoji,
}

enum LibrarySortMode {
  addedTime,
  recentlyUsed,
  titleAsc,
}

enum AppThemePreference {
  system('system'),
  dark('dark'),
  light('light');

  const AppThemePreference(this.prefValue);
  final String prefValue;

  static AppThemePreference fromPref(String? value) {
    return AppThemePreference.values.firstWhere(
      (e) => e.prefValue == value,
      orElse: () => AppThemePreference.system,
    );
  }
}

enum DesktopCopyMode {
  rawGifBytes('raw_gif_bytes'),
  fileReference('file_reference');

  const DesktopCopyMode(this.prefValue);
  final String prefValue;

  static DesktopCopyMode fromPref(
    String? value, {
    DesktopCopyMode fallback = DesktopCopyMode.rawGifBytes,
  }) {
    if (value == fileReference.prefValue) return DesktopCopyMode.fileReference;
    if (value == rawGifBytes.prefValue) return DesktopCopyMode.rawGifBytes;
    return fallback;
  }
}

/// Normalizes a category name (empty string means uncategorized, max 30 chars).
String normalizeCategory(String? raw) {
  if (raw == null) return '';
  final collapsed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (collapsed.length <= MemeConstraints.maxTagLength) {
    return collapsed;
  }
  return collapsed.substring(0, MemeConstraints.maxTagLength);
}

/// Normalizes a title: trims, collapses newlines/whitespace, caps at 100 chars.
String normalizeTitle(String raw) {
  final collapsed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (collapsed.length <= MemeConstraints.maxTitleLength) {
    return collapsed;
  }
  return collapsed.substring(0, MemeConstraints.maxTitleLength);
}

/// Normalizes tags: trims, removes empties, deduplicates case-insensitively,
/// truncates each tag to 30 chars, and caps count at 20.
List<String> normalizeTags(Iterable<String> rawTags) {
  final seenLower = <String>{};
  final result = <String>[];
  for (final raw in rawTags) {
    var tag = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (tag.isEmpty) continue;
    if (tag.length > MemeConstraints.maxTagLength) {
      tag = tag.substring(0, MemeConstraints.maxTagLength);
    }
    final key = tag.toLowerCase();
    if (seenLower.add(key)) {
      result.add(tag);
      if (result.length >= MemeConstraints.maxTagCount) {
        break;
      }
    }
  }
  return result;
}

/// Parses comma / Chinese-comma / newline separated tag input.
List<String> parseTagInput(String rawInput) {
  return normalizeTags(rawInput.split(RegExp(r'[,，\n]')));
}

/// Normalizes kaomoji text (trims outer whitespace, validates non-empty & <= 500 chars).
String normalizeKaomoji(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('颜文字内容不能为空。');
  }
  if (trimmed.length > MemeConstraints.maxKaomojiLength) {
    throw const FormatException(
      '颜文字长度超过上限（最多 ${MemeConstraints.maxKaomojiLength} 个字符）。',
    );
  }
  return trimmed;
}

/// Computes deterministic UTF-8 SHA-256 of a normalized kaomoji string.
String computeKaomojiSha256(String normalizedKaomoji) {
  return computeSha256Hex(Uint8List.fromList(utf8.encode(normalizedKaomoji)));
}

List<String> decodeTagsJson(String tagsJson) {
  try {
    final decoded = jsonDecode(tagsJson);
    if (decoded is List) {
      return normalizeTags(decoded.map((e) => e.toString()));
    }
  } catch (_) {
    // Fallback to empty tags on malformed JSON.
  }
  return const [];
}

String encodeTagsJson(Iterable<String> tags) => jsonEncode(normalizeTags(tags));

class MemeRecord {
  const MemeRecord({
    required this.id,
    this.userId,
    required this.itemType,
    this.textContent,
    required this.sha256,
    this.objectPath,
    this.thumbObjectPath,
    this.byteSize,
    this.width,
    this.height,
    this.frameCount,
    this.hasTransparency = false,
    required this.title,
    this.category = '',
    required this.tags,
    required this.isFavorite,
    required this.revision,
    required this.createdAt,
    required this.updatedAt,
    this.lastUsedAt,
    this.deletedAt,
    this.localOriginalRelPath,
    this.localThumbRelPath,
    required this.downloadState,
    required this.syncState,
    required this.localModifiedAt,
    this.conflictRemoteJson,
  });

  final String id;
  final String? userId;
  final MemeItemType itemType;
  final String? textContent;
  final String sha256;
  final String? objectPath;
  final String? thumbObjectPath;
  final int? byteSize;
  final int? width;
  final int? height;
  final int? frameCount;
  final bool hasTransparency;
  final String title;
  final String category;
  final List<String> tags;
  final bool isFavorite;
  final int revision;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? lastUsedAt;
  final DateTime? deletedAt;
  final String? localOriginalRelPath;
  final String? localThumbRelPath;
  final MemeDownloadState downloadState;
  final MemeSyncState syncState;
  final DateTime localModifiedAt;
  final String? conflictRemoteJson;

  bool get isGif => itemType == MemeItemType.gif;
  bool get isKaomoji => itemType == MemeItemType.kaomoji;
  bool get isDeleted => deletedAt != null;
  bool get hasConflict => syncState == MemeSyncState.conflict;
  bool get needsDownload =>
      isGif &&
      (downloadState != MemeDownloadState.cached ||
          localOriginalRelPath == null ||
          localOriginalRelPath!.isEmpty);

  int get remainingTrashDays {
    final deleted = deletedAt;
    if (deleted == null) return MemeConstraints.trashRetentionDays;
    final elapsedDays = DateTime.now().toUtc().difference(deleted.toUtc()).inDays;
    final remaining = MemeConstraints.trashRetentionDays - elapsedDays;
    return remaining < 0 ? 0 : remaining;
  }

  bool get isWithinTrashRetention {
    final deleted = deletedAt;
    if (deleted == null) return false;
    return DateTime.now().toUtc().difference(deleted.toUtc()) <=
        const Duration(days: MemeConstraints.trashRetentionDays);
  }

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (title.toLowerCase().contains(q)) return true;
    if (category.toLowerCase().contains(q)) return true;
    if (tags.any((t) => t.toLowerCase().contains(q))) return true;
    if (textContent != null && textContent!.toLowerCase().contains(q)) {
      return true;
    }
    return false;
  }
}
