import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models/meme_item.dart';

class CloudMemeDto {
  const CloudMemeDto({
    required this.id,
    required this.userId,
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
    required this.category,
    required this.tags,
    required this.isFavorite,
    required this.revision,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });

  factory CloudMemeDto.fromJson(Map<String, dynamic> json) {
    return CloudMemeDto(
      id: json['id'].toString(),
      userId: json['user_id'].toString(),
      itemType: MemeItemType.fromDb(json['item_type']?.toString() ?? 'gif'),
      textContent: json['text_content']?.toString(),
      sha256: json['sha256'].toString().toLowerCase(),
      objectPath: json['object_path']?.toString(),
      thumbObjectPath: json['thumb_object_path']?.toString(),
      byteSize: (json['byte_size'] as num?)?.toInt(),
      width: (json['width'] as num?)?.toInt(),
      height: (json['height'] as num?)?.toInt(),
      frameCount: (json['frame_count'] as num?)?.toInt(),
      hasTransparency: json['has_transparency'] == true,
      title: json['title']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      tags: normalizeTags(
        (json['tags'] as List<dynamic>? ?? const []).map((e) => e.toString()),
      ),
      isFavorite: json['is_favorite'] == true,
      revision: (json['revision'] as num?)?.toInt() ?? 1,
      createdAt: DateTime.parse(json['created_at'].toString()).toUtc(),
      updatedAt: DateTime.parse(json['updated_at'].toString()).toUtc(),
      deletedAt: json['deleted_at'] != null
          ? DateTime.parse(json['deleted_at'].toString()).toUtc()
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'user_id': userId,
        'item_type': itemType.dbValue,
        'text_content': textContent,
        'sha256': sha256,
        'object_path': objectPath,
        'thumb_object_path': thumbObjectPath,
        'byte_size': byteSize,
        'width': width,
        'height': height,
        'frame_count': frameCount,
        'has_transparency': hasTransparency,
        'title': title,
        'category': category,
        'tags': tags,
        'is_favorite': isFavorite,
        'revision': revision,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
      };

  final String id;
  final String userId;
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
  final DateTime? deletedAt;
}

class CloudSnapshot {
  const CloudSnapshot({required this.serverTime, required this.items});

  final DateTime serverTime;
  final List<CloudMemeDto> items;
}

class CloudMutationResult {
  const CloudMutationResult({required this.status, this.item});

  final String status;
  final CloudMemeDto? item;
}

class IngestTokenInfo {
  const IngestTokenInfo({
    required this.id,
    required this.label,
    required this.createdAt,
    this.lastUsedAt,
    this.revokedAt,
  });

  factory IngestTokenInfo.fromJson(Map<String, dynamic> json) {
    return IngestTokenInfo(
      id: json['id'].toString(),
      label: json['label']?.toString() ?? '',
      createdAt: DateTime.parse(json['created_at'].toString()).toUtc(),
      lastUsedAt: json['last_used_at'] != null
          ? DateTime.parse(json['last_used_at'].toString()).toUtc()
          : null,
      revokedAt: json['revoked_at'] != null
          ? DateTime.parse(json['revoked_at'].toString()).toUtc()
          : null,
    );
  }

  final String id;
  final String label;
  final DateTime createdAt;
  final DateTime? lastUsedAt;
  final DateTime? revokedAt;

  bool get isRevoked => revokedAt != null;
}

class CreatedIngestToken {
  const CreatedIngestToken({
    required this.id,
    required this.label,
    required this.plaintextToken,
    required this.createdAt,
  });

  final String id;
  final String label;
  final String plaintextToken;
  final DateTime createdAt;
}

/// Abstract gateway isolating Supabase SDK calls so SyncEngine can be verified
/// exhaustively with fault-injection unit tests.
abstract class CloudSyncGateway {
  String get currentUserId;

  Future<CloudSnapshot> fetchSnapshot();

  Future<void> uploadOriginal({
    required String objectPath,
    required Uint8List bytes,
  });

  Future<void> uploadThumbnail({
    required String thumbObjectPath,
    required Uint8List pngBytes,
  });

  Future<Uint8List> downloadObject({required String objectPath});

  Future<CloudMutationResult> rpcCreateMeme({
    required String operationId,
    required String id,
    required MemeItemType itemType,
    String? textContent,
    required String sha256,
    String? objectPath,
    String? thumbObjectPath,
    int? byteSize,
    int? width,
    int? height,
    int? frameCount,
    bool hasTransparency = false,
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  });

  Future<CloudMutationResult> rpcUpdateMeme({
    required String operationId,
    required String id,
    required int baseRevision,
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  });

  Future<CloudMutationResult> rpcDeleteMeme({
    required String operationId,
    required String id,
    required int baseRevision,
  });

  Future<CloudMutationResult> rpcRestoreMeme({
    required String operationId,
    required String id,
    required int baseRevision,
  });

  Future<void> rpcAttachThumbnail({
    required String id,
    required String thumbObjectPath,
  });

  Future<List<IngestTokenInfo>> listIngestTokens();

  Future<CreatedIngestToken> createIngestToken(String label);

  Future<void> revokeIngestToken(String tokenId);
}

class SupabaseCloudGateway implements CloudSyncGateway {
  SupabaseCloudGateway(this.client);

  static const String bucketName = 'memes';
  final SupabaseClient client;

  @override
  String get currentUserId {
    final uid = client.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) {
      throw const AuthException('未登录云端账户');
    }
    return uid;
  }

  @override
  Future<CloudSnapshot> fetchSnapshot() async {
    final raw = await client.rpc<Map<String, dynamic>>('rpc_fetch_snapshot');
    final serverTime = DateTime.parse(raw['server_time'].toString()).toUtc();
    final rawItems = raw['items'] as List<dynamic>? ?? const [];
    final items = rawItems
        .map((e) => CloudMemeDto.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
    return CloudSnapshot(serverTime: serverTime, items: items);
  }

  @override
  Future<void> uploadOriginal({
    required String objectPath,
    required Uint8List bytes,
  }) async {
    try {
      await client.storage.from(bucketName).uploadBinary(
            objectPath,
            bytes,
            fileOptions: const FileOptions(
              contentType: 'image/gif',
              upsert: false,
            ),
          );
    } on StorageException catch (e) {
      // Immutable path already exists (e.g. previous upload succeeded before RPC completed).
      if (e.statusCode == '409' ||
          e.message.toLowerCase().contains('already exists') ||
          e.message.toLowerCase().contains('duplicate')) {
        return;
      }
      rethrow;
    }
  }

  @override
  Future<void> uploadThumbnail({
    required String thumbObjectPath,
    required Uint8List pngBytes,
  }) async {
    try {
      await client.storage.from(bucketName).uploadBinary(
            thumbObjectPath,
            pngBytes,
            fileOptions: const FileOptions(
              contentType: 'image/png',
              upsert: false,
            ),
          );
    } on StorageException catch (e) {
      if (e.statusCode == '409' ||
          e.message.toLowerCase().contains('already exists') ||
          e.message.toLowerCase().contains('duplicate')) {
        return;
      }
      rethrow;
    }
  }

  @override
  Future<Uint8List> downloadObject({required String objectPath}) async {
    return client.storage.from(bucketName).download(objectPath);
  }

  @override
  Future<CloudMutationResult> rpcCreateMeme({
    required String operationId,
    required String id,
    required MemeItemType itemType,
    String? textContent,
    required String sha256,
    String? objectPath,
    String? thumbObjectPath,
    int? byteSize,
    int? width,
    int? height,
    int? frameCount,
    bool hasTransparency = false,
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  }) async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_create_meme',
      params: {
        'p_operation_id': operationId,
        'p_id': id,
        'p_item_type': itemType.dbValue,
        'p_text_content': textContent,
        'p_sha256': sha256,
        'p_object_path': objectPath,
        'p_thumb_object_path': thumbObjectPath,
        'p_byte_size': byteSize,
        'p_width': width,
        'p_height': height,
        'p_frame_count': frameCount,
        'p_has_transparency': hasTransparency,
        'p_title': title,
        'p_category': category,
        'p_tags': tags,
        'p_is_favorite': isFavorite,
      },
    );
    return _parseMutation(raw);
  }

  @override
  Future<CloudMutationResult> rpcUpdateMeme({
    required String operationId,
    required String id,
    required int baseRevision,
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
  }) async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_update_meme',
      params: {
        'p_operation_id': operationId,
        'p_id': id,
        'p_base_revision': baseRevision,
        'p_title': title,
        'p_category': category,
        'p_tags': tags,
        'p_is_favorite': isFavorite,
      },
    );
    return _parseMutation(raw);
  }

  @override
  Future<CloudMutationResult> rpcDeleteMeme({
    required String operationId,
    required String id,
    required int baseRevision,
  }) async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_delete_meme',
      params: {
        'p_operation_id': operationId,
        'p_id': id,
        'p_base_revision': baseRevision,
      },
    );
    return _parseMutation(raw);
  }

  @override
  Future<CloudMutationResult> rpcRestoreMeme({
    required String operationId,
    required String id,
    required int baseRevision,
  }) async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_restore_meme',
      params: {
        'p_operation_id': operationId,
        'p_id': id,
        'p_base_revision': baseRevision,
      },
    );
    return _parseMutation(raw);
  }

  @override
  Future<void> rpcAttachThumbnail({
    required String id,
    required String thumbObjectPath,
  }) async {
    await client.rpc<Map<String, dynamic>>(
      'rpc_attach_thumbnail',
      params: {
        'p_id': id,
        'p_thumb_object_path': thumbObjectPath,
      },
    );
  }

  @override
  Future<List<IngestTokenInfo>> listIngestTokens() async {
    try {
      final raw = await client.rpc<dynamic>('rpc_list_ingest_tokens');
      if (raw is List) {
        return raw
            .map((e) => IngestTokenInfo.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false);
      }
    } catch (_) {
      // Fallback for projects running the initial schema before migration 202612140001.
    }
    final rows = await client
        .from('ingest_tokens')
        .select('id, label, created_at, last_used_at, revoked_at')
        .order('created_at', ascending: false);
    return (rows as List<dynamic>)
        .map((e) => IngestTokenInfo.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
  }

  @override
  Future<CreatedIngestToken> createIngestToken(String label) async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_create_ingest_token',
      params: {'p_label': label},
    );
    return CreatedIngestToken(
      id: raw['id'].toString(),
      label: raw['label']?.toString() ?? label,
      plaintextToken: raw['token'].toString(),
      createdAt: DateTime.parse(raw['created_at'].toString()).toUtc(),
    );
  }

  @override
  Future<void> revokeIngestToken(String tokenId) async {
    await client.rpc<Map<String, dynamic>>(
      'rpc_revoke_ingest_token',
      params: {'p_token_id': tokenId},
    );
  }

  Future<List<IngestTokenInfo>> listOrganizeTokens() async {
    final raw = await client.rpc<dynamic>('rpc_list_organize_tokens');
    if (raw is! List) return const [];
    return raw
        .map((e) => IngestTokenInfo.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(growable: false);
  }

  Future<CreatedIngestToken> createOrganizeToken(String label) async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_create_organize_token',
      params: {'p_label': label},
    );
    return CreatedIngestToken(
      id: raw['id'].toString(),
      label: raw['label']?.toString() ?? label,
      plaintextToken: raw['token'].toString(),
      createdAt: DateTime.parse(raw['created_at'].toString()).toUtc(),
    );
  }

  Future<void> revokeOrganizeToken(String tokenId) async {
    await client.rpc<Map<String, dynamic>>(
      'rpc_revoke_organize_token',
      params: {'p_token_id': tokenId},
    );
  }

  Future<({bool organizeApiEnabled, bool allowNewCategories, String priorityPrimary})?>
      getAiOrganizeSettings() async {
    final raw = await client.rpc<Map<String, dynamic>>(
      'rpc_get_ai_organize_settings',
    );
    return (
      organizeApiEnabled: raw['organize_api_enabled'] != false,
      allowNewCategories: raw['allow_new_categories'] == true,
      priorityPrimary: raw['priority_primary']?.toString() ?? 'app_api',
    );
  }

  Future<void> setAiOrganizeSettings({
    required bool organizeApiEnabled,
    required bool allowNewCategories,
    required String priorityPrimary,
  }) async {
    await client.rpc<Map<String, dynamic>>(
      'rpc_set_ai_organize_settings',
      params: {
        'p_organize_api_enabled': organizeApiEnabled,
        'p_allow_new_categories': allowNewCategories,
        'p_priority_primary': priorityPrimary,
      },
    );
  }

  static CloudMutationResult _parseMutation(Map<String, dynamic> raw) {
    final status = raw['status']?.toString() ?? 'unknown';
    final itemJson = raw['item'];
    return CloudMutationResult(
      status: status,
      item: itemJson is Map
          ? CloudMemeDto.fromJson(Map<String, dynamic>.from(itemJson))
          : null,
    );
  }
}
