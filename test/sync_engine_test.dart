import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memesync/core/clipboard/gif_clipboard.dart';
import 'package:memesync/core/config/supabase_config.dart';
import 'package:memesync/core/database/app_database.dart';
import 'package:memesync/core/gif/gif_thumbnailer.dart';
import 'package:memesync/core/models/meme_item.dart';
import 'package:memesync/core/storage/account_storage.dart';
import 'package:memesync/core/storage/backup_service.dart';
import 'package:memesync/core/storage/ios_photos_picker.dart';
import 'package:memesync/features/auth/cloud_auth_controller.dart';
import 'package:memesync/features/auth/secure_session_storage.dart';
import 'package:memesync/features/library/library_service.dart';
import 'package:memesync/features/sync/cloud_gateway.dart';
import 'package:memesync/features/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

/// In-memory fake mirroring the exact PostgreSQL RPC + Storage contract for
/// deterministic fault-injection testing.
class FakeCloudGateway implements CloudSyncGateway {
  FakeCloudGateway({required this.currentUserId});

  @override
  final String currentUserId;

  final Map<String, CloudMemeDto> rowsById = {};
  final Map<String, Uint8List> storageObjects = {};
  final Map<String, CloudMutationResult> opLog = {};

  bool failNextUpload = false;
  bool failNextCreateRpc = false;
  bool tamperNextDownload = false;
  bool forceRetentionExpiredOnRestore = false;

  @override
  Future<CloudSnapshot> fetchSnapshot() async {
    return CloudSnapshot(
      serverTime: DateTime.now().toUtc(),
      items: rowsById.values.toList(growable: false),
    );
  }

  @override
  Future<void> uploadOriginal({
    required String objectPath,
    required Uint8List bytes,
  }) async {
    if (failNextUpload) {
      failNextUpload = false;
      throw const SocketException('Simulated network drop during upload');
    }
    storageObjects.putIfAbsent(objectPath, () => Uint8List.fromList(bytes));
  }

  @override
  Future<void> uploadThumbnail({
    required String thumbObjectPath,
    required Uint8List pngBytes,
  }) async {
    storageObjects.putIfAbsent(
      thumbObjectPath,
      () => Uint8List.fromList(pngBytes),
    );
  }

  @override
  Future<Uint8List> downloadObject({required String objectPath}) async {
    final data = storageObjects[objectPath];
    if (data == null) throw StateError('Object not found: $objectPath');
    final copy = Uint8List.fromList(data);
    if (tamperNextDownload) {
      tamperNextDownload = false;
      copy[copy.length - 3] ^= 0xFF;
    }
    return copy;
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
    if (failNextCreateRpc) {
      failNextCreateRpc = false;
      throw const SocketException('Simulated timeout before RPC commit');
    }
    if (opLog.containsKey(operationId)) return opLog[operationId]!;

    if (itemType == MemeItemType.gif &&
        (objectPath == null || !storageObjects.containsKey(objectPath))) {
      throw StateError('storage_object_not_found');
    }

    for (final existing in rowsById.values) {
      if (existing.sha256 == sha256.toLowerCase()) {
        final res = CloudMutationResult(status: 'duplicate', item: existing);
        opLog[operationId] = res;
        return res;
      }
    }

    final now = DateTime.now().toUtc();
    final dto = CloudMemeDto(
      id: id,
      userId: currentUserId,
      itemType: itemType,
      textContent: textContent,
      sha256: sha256.toLowerCase(),
      objectPath: objectPath,
      thumbObjectPath: thumbObjectPath,
      byteSize: byteSize,
      width: width,
      height: height,
      frameCount: frameCount,
      hasTransparency: hasTransparency,
      title: title,
      category: category,
      tags: tags,
      isFavorite: isFavorite,
      revision: 1,
      createdAt: now,
      updatedAt: now,
    );
    rowsById[id] = dto;
    final res = CloudMutationResult(status: 'created', item: dto);
    opLog[operationId] = res;
    return res;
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
    if (opLog.containsKey(operationId)) return opLog[operationId]!;
    final cur = rowsById[id];
    if (cur == null) return const CloudMutationResult(status: 'not_found');
    if (cur.deletedAt != null) {
      return CloudMutationResult(status: 'deleted_conflict', item: cur);
    }
    if (cur.revision != baseRevision) {
      return CloudMutationResult(status: 'revision_conflict', item: cur);
    }
    final next = CloudMemeDto(
      id: cur.id,
      userId: cur.userId,
      itemType: cur.itemType,
      textContent: cur.textContent,
      sha256: cur.sha256,
      objectPath: cur.objectPath,
      thumbObjectPath: cur.thumbObjectPath,
      byteSize: cur.byteSize,
      width: cur.width,
      height: cur.height,
      frameCount: cur.frameCount,
      hasTransparency: cur.hasTransparency,
      title: title,
      category: category,
      tags: tags,
      isFavorite: isFavorite,
      revision: cur.revision + 1,
      createdAt: cur.createdAt,
      updatedAt: DateTime.now().toUtc(),
      deletedAt: cur.deletedAt,
    );
    rowsById[id] = next;
    final res = CloudMutationResult(status: 'updated', item: next);
    opLog[operationId] = res;
    return res;
  }

  @override
  Future<CloudMutationResult> rpcDeleteMeme({
    required String operationId,
    required String id,
    required int baseRevision,
  }) async {
    if (opLog.containsKey(operationId)) return opLog[operationId]!;
    final cur = rowsById[id];
    if (cur == null) return const CloudMutationResult(status: 'not_found');
    if (cur.deletedAt != null) {
      return CloudMutationResult(status: 'already_deleted', item: cur);
    }
    if (cur.revision != baseRevision) {
      return CloudMutationResult(status: 'revision_conflict', item: cur);
    }
    final now = DateTime.now().toUtc();
    final next = CloudMemeDto(
      id: cur.id,
      userId: cur.userId,
      itemType: cur.itemType,
      textContent: cur.textContent,
      sha256: cur.sha256,
      objectPath: cur.objectPath,
      thumbObjectPath: cur.thumbObjectPath,
      byteSize: cur.byteSize,
      width: cur.width,
      height: cur.height,
      frameCount: cur.frameCount,
      hasTransparency: cur.hasTransparency,
      title: cur.title,
      category: cur.category,
      tags: cur.tags,
      isFavorite: cur.isFavorite,
      revision: cur.revision + 1,
      createdAt: cur.createdAt,
      updatedAt: now,
      deletedAt: now,
    );
    rowsById[id] = next;
    final res = CloudMutationResult(status: 'deleted', item: next);
    opLog[operationId] = res;
    return res;
  }

  @override
  Future<CloudMutationResult> rpcRestoreMeme({
    required String operationId,
    required String id,
    required int baseRevision,
  }) async {
    final cur = rowsById[id];
    if (cur == null) return const CloudMutationResult(status: 'not_found');
    if (forceRetentionExpiredOnRestore) {
      return CloudMutationResult(status: 'retention_expired', item: cur);
    }
    final now = DateTime.now().toUtc();
    final next = CloudMemeDto(
      id: cur.id,
      userId: cur.userId,
      itemType: cur.itemType,
      textContent: cur.textContent,
      sha256: cur.sha256,
      objectPath: cur.objectPath,
      thumbObjectPath: cur.thumbObjectPath,
      byteSize: cur.byteSize,
      width: cur.width,
      height: cur.height,
      frameCount: cur.frameCount,
      hasTransparency: cur.hasTransparency,
      title: cur.title,
      category: cur.category,
      tags: cur.tags,
      isFavorite: cur.isFavorite,
      revision: cur.revision + 1,
      createdAt: cur.createdAt,
      updatedAt: now,
      deletedAt: null,
    );
    rowsById[id] = next;
    return CloudMutationResult(status: 'restored', item: next);
  }

  @override
  Future<void> rpcAttachThumbnail({
    required String id,
    required String thumbObjectPath,
  }) async {}

  @override
  Future<List<IngestTokenInfo>> listIngestTokens() async => const [];

  @override
  Future<CreatedIngestToken> createIngestToken(String label) async =>
      throw UnimplementedError();

  @override
  Future<void> revokeIngestToken(String tokenId) async {}
}

class _DeviceHarness {
  _DeviceHarness({
    required this.storage,
    required this.db,
    required this.engine,
    required this.service,
  });

  final AccountStorage storage;
  final AppDatabase db;
  final SyncEngine engine;
  final LibraryService service;

  Future<void> dispose() => db.close();
}

void main() {
  late Directory tempRoot;
  late Uint8List sampleMulti;
  late FakeCloudGateway cloud;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('memesync_sync_test_');
    sampleMulti =
        File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
    cloud = FakeCloudGateway(currentUserId: '11111111-1111-1111-1111-111111111111');
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<_DeviceHarness> createDevice(String name) async {
    final storage = AccountStorage(
      rootDir: Directory(p.join(tempRoot.path, name)),
      accountScope: cloud.currentUserId,
    );
    await storage.ensureInitialized();
    final db = AppDatabase.inMemory();
    const thumb = NoopGifThumbnailGenerator();
    final engine = SyncEngine(
      db: db,
      storage: storage,
      thumbnailer: thumb,
      gateway: cloud,
    );
    final service = LibraryService(
      db: db,
      storage: storage,
      thumbnailer: thumb,
      clipboard: GifClipboard(),
      backupService: BackupService(db: db, storage: storage, thumbnailer: thumb),
      iosPhotosPicker: IosPhotosGifPicker(),
      accountUserId: cloud.currentUserId,
      syncEngineGetter: () => engine,
    );
    return _DeviceHarness(
      storage: storage,
      db: db,
      engine: engine,
      service: service,
    );
  }

  test('SupabaseConfig hard-blocks service_role and sb_secret_ keys', () {
    // Construct a fake JWT whose payload has {"role":"service_role"}
    final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
    final payload =
        base64Url.encode(utf8.encode('{"role":"service_role","iss":"supabase"}'));
    final fakeServiceRoleJwt = '$header.$payload.signature';

    final bad1 = SupabaseConfig(
      url: 'https://demo.supabase.co',
      anonKey: fakeServiceRoleJwt,
    );
    expect(bad1.validate(), contains('service_role'));

    final bad2 = const SupabaseConfig(
      url: 'https://demo.supabase.co',
      anonKey: 'sb_secret_1234567890',
    );
    expect(bad2.validate(), contains('service_role'));

    final anonPayload =
        base64Url.encode(utf8.encode('{"role":"anon","iss":"supabase"}'));
    final ok = SupabaseConfig(
      url: 'https://demo.supabase.co',
      anonKey: '$header.$anonPayload.signature',
    );
    expect(ok.validate(), isNull);
  });

  test('upload interruption & RPC retry converge cleanly without duplicates', () async {
    final devA = await createDevice('device_a');
    addTearDown(devA.dispose);

    await devA.service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'retry_cat.gif',
      category: '猫猫',
      runInIsolate: false,
    );

    // 1st attempt: storage upload drops
    cloud.failNextUpload = true;
    final run1 = await devA.engine.syncNow();
    expect(run1.failedCount, 1);
    expect((await devA.db.getPendingOutboxEntries()).length, 1);

    // 2nd attempt: storage succeeds, RPC times out
    cloud.failNextCreateRpc = true;
    final run2 = await devA.engine.syncNow(retryFailed: true);
    expect(run2.failedCount, 1);
    expect(cloud.storageObjects.length, 1);
    expect(cloud.rowsById.length, 0);

    // 3rd attempt: reuses existing object & commits RPC idempotently
    final run3 = await devA.engine.syncNow(retryFailed: true);
    expect(run3.ok, isTrue);
    expect(cloud.rowsById.length, 1);
    expect((await devA.db.getPendingOutboxEntries()), isEmpty);
    final local = (await devA.db.getAllMemes()).single;
    expect(local.syncState, MemeSyncState.synced);
    expect(local.revision, 1);
  });

  test('two devices converge, detect edit conflict, and respect user resolution', () async {
    final devA = await createDevice('dev_a');
    final devB = await createDevice('dev_b');
    addTearDown(devA.dispose);
    addTearDown(devB.dispose);

    // Device A creates GIF & syncs
    final created = (await devA.service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'shared_cat.gif',
      category: '猫猫',
      runInIsolate: false,
    ))
        .record!;
    expect((await devA.engine.syncNow()).ok, isTrue);

    // Device B pulls snapshot -> starts uncached (not_downloaded)
    expect((await devB.engine.syncNow()).ok, isTrue);
    final bItem = await devB.db.findById(created.id);
    expect(bItem, isNotNull);
    expect(bItem!.downloadState, MemeDownloadState.notDownloaded);

    // Download tampering fails SHA-256 verification and never caches bad bytes!
    cloud.tamperNextDownload = true;
    await expectLater(
      devB.engine.downloadAndVerifyOriginal(bItem),
      throwsA(isA<StorageIntegrityException>()),
    );
    expect((await devB.db.findById(created.id))!.downloadState,
        MemeDownloadState.failed);

    // Clean on-demand download succeeds and matches source bytes!
    final downloaded = await devB.engine.downloadAndVerifyOriginal(bItem);
    expect(downloaded, equals(sampleMulti));
    expect((await devB.db.findById(created.id))!.downloadState,
        MemeDownloadState.cached);

    // Concurrent offline edit on BOTH devices at base_revision=1
    await devA.service.updateMetadata(
      id: created.id,
      title: 'A 的标题',
      category: '猫猫',
      tags: ['A'],
      isFavorite: true,
    );
    await devB.service.updateMetadata(
      id: created.id,
      title: 'B 的标题',
      category: '搞笑',
      tags: ['B'],
      isFavorite: false,
    );

    // Device A wins revision 2
    expect((await devA.engine.syncNow()).ok, isTrue);
    expect(cloud.rowsById[created.id]!.revision, 2);

    // Device B hits revision_conflict -> local edit preserved, marked conflict
    final bRun = await devB.engine.syncNow();
    expect(bRun.conflictsCount, 1);
    final bConflicted = (await devB.db.findById(created.id))!;
    expect(bConflicted.hasConflict, isTrue);
    expect(bConflicted.title, 'B 的标题');

    // User on B explicitly chooses "Keep Local" -> advances to revision 3!
    await devB.engine.resolveConflictKeepLocal(bConflicted);
    expect((await devB.engine.syncNow()).ok, isTrue);
    expect(cloud.rowsById[created.id]!.revision, 3);
    expect(cloud.rowsById[created.id]!.title, 'B 的标题');
  });

  test('cloud tombstone beats offline edit and supports save-as-new without resurrecting old ID', () async {
    final devA = await createDevice('dev_a');
    final devB = await createDevice('dev_b');
    addTearDown(devA.dispose);
    addTearDown(devB.dispose);

    final created = (await devA.service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'tombstone_cat.gif',
      runInIsolate: false,
    ))
        .record!;
    await devA.engine.syncNow();
    await devB.engine.syncNow();
    final bInitial = (await devB.db.findById(created.id))!;
    await devB.engine.downloadAndVerifyOriginal(bInitial);

    // Device A deletes item & syncs tombstone
    final aSynced = (await devA.db.findById(created.id))!;
    await devA.service.softDelete(aSynced);
    await devA.engine.syncNow();
    expect(cloud.rowsById[created.id]!.deletedAt, isNotNull);

    // Device B edits offline -> sync detects deleted_conflict
    await devB.service.updateMetadata(
      id: created.id,
      title: '离线编辑标题',
      category: '日常',
      tags: const [],
      isFavorite: true,
    );
    final res = await devB.engine.syncNow();
    expect(res.conflictsCount, 1);

    final conflicted = (await devB.db.findById(created.id))!;
    final payload = SyncConflictPayload.fromJsonString(conflicted.conflictRemoteJson!);
    expect(payload.reason, 'deleted_conflict');

    // User chooses Save As New Entry -> old ID stays tombstoned, new UUID uploaded!
    final savedCopy = await devB.engine.resolveDeletedConflictSaveAsNew(conflicted);
    expect(savedCopy, isNotNull);
    expect(savedCopy!.id, isNot(created.id));
    await devB.engine.syncNow();

    expect(cloud.rowsById[created.id]!.deletedAt, isNotNull);
    expect(cloud.rowsById[savedCopy.id]!.deletedAt, isNull);
  });

  test('duplicate GIF imported independently on two devices merges cleanly', () async {
    final devA = await createDevice('dev_a');
    final devB = await createDevice('dev_b');
    addTearDown(devA.dispose);
    addTearDown(devB.dispose);

    final a = (await devA.service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'a.gif',
      runInIsolate: false,
    ))
        .record!;
    await devA.engine.syncNow();

    // Device B imports exact same bytes offline before pulling
    await devB.service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'b.gif',
      runInIsolate: false,
    );
    final syncRes = await devB.engine.syncNow();
    expect(syncRes.ok, isTrue);

    final bAll = await devB.db.getAllMemes();
    expect(bAll.length, 1);
    expect(bAll.single.id, a.id);
    expect(bAll.single.downloadState, MemeDownloadState.cached);
  });

  test('sync status mutations do NOT trigger DB environment re-initialization', () {
    final fakeAuthProvider =
        NotifierProvider<_FakeAuthNotifier, CloudAuthState>(
      _FakeAuthNotifier.new,
    );

    var dbInitCount = 0;
    final scopedDbProvider = Provider<String>((ref) {
      final uid = ref.watch(fakeAuthProvider.select((s) => s.userId));
      dbInitCount += 1;
      return uid ?? AccountStorage.defaultOfflineScope;
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);

    // 1. Initial offline read -> 1 init
    expect(container.read(scopedDbProvider), AccountStorage.defaultOfflineScope);
    expect(dbInitCount, 1);

    // 2. Sign in -> userId changes -> exactly 1 more init (total 2)
    container.read(fakeAuthProvider.notifier).setState(
          const CloudAuthState(initialized: true, userId: 'user-1'),
        );
    expect(container.read(scopedDbProvider), 'user-1');
    expect(dbInitCount, 2);

    // 3. Repeated sync state changes MUST NOT re-initialize DB!
    container.read(fakeAuthProvider.notifier).setState(
          const CloudAuthState(
            initialized: true,
            userId: 'user-1',
            isSyncing: true,
          ),
        );
    container.read(fakeAuthProvider.notifier).setState(
          CloudAuthState(
            initialized: true,
            userId: 'user-1',
            isSyncing: false,
            lastSyncedAt: DateTime.now().toUtc(),
          ),
        );
    container.read(fakeAuthProvider.notifier).setState(
          const CloudAuthState(
            initialized: true,
            userId: 'user-1',
            isBusy: true,
            syncError: 'network glitch',
          ),
        );
    expect(container.read(scopedDbProvider), 'user-1');
    expect(dbInitCount, 2);

    // 4. Sign out -> userId becomes null -> exactly 1 more init (total 3)
    container.read(fakeAuthProvider.notifier).setState(
          const CloudAuthState(initialized: true),
        );
    expect(container.read(scopedDbProvider), AccountStorage.defaultOfflineScope);
    expect(dbInitCount, 3);
  });

  test('SecureSupabaseLocalStorage normalizes flat and legacy wrapped session JSON for gotrue', () {
    final flatSession = {
      'access_token': 'header.payload.sig',
      'token_type': 'bearer',
      'expires_in': 3600,
      'expires_at': 1999999999,
      'refresh_token': 'refresh_abc',
      'user': {
        'id': '11111111-1111-1111-1111-111111111111',
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
        'aud': 'authenticated',
        'created_at': '2026-12-10T00:00:00.000Z',
        'email': 'cat@example.com',
      },
    };

    // 1. Flat JSON parses directly with gotrue Session.fromJson
    final flatNormalized =
        SecureSupabaseLocalStorage.normalizeSessionJson(jsonEncode(flatSession));
    expect(flatNormalized, isNotNull);
    final parsedFlat = Session.fromJson(jsonDecode(flatNormalized!) as Map<String, dynamic>);
    expect(parsedFlat, isNotNull);
    expect(parsedFlat!.user.id, '11111111-1111-1111-1111-111111111111');
    expect(parsedFlat.refreshToken, 'refresh_abc');

    // 2. Legacy {"currentSession": ...} payload is seamlessly unwrapped without losing login!
    final legacyNormalized = SecureSupabaseLocalStorage.normalizeSessionJson(
      jsonEncode({'currentSession': flatSession}),
    );
    expect(legacyNormalized, isNotNull);
    final parsedLegacy =
        Session.fromJson(jsonDecode(legacyNormalized!) as Map<String, dynamic>);
    expect(parsedLegacy, isNotNull);
    expect(parsedLegacy!.user.email, 'cat@example.com');
  });

  test('CloudAuthController.extractCachedUser parses flat and wrapped sessions synchronously', () {
    final flat = jsonEncode({
      'access_token': 'tok',
      'user': {'id': 'u-instant-1', 'email': 'fast@ovolite.app'},
    });
    final wrapped = jsonEncode({
      'currentSession': {
        'access_token': 'tok',
        'user': {'id': 'u-instant-2', 'email': 'legacy@ovolite.app'},
      },
    });

    final u1 = CloudAuthController.extractCachedUser(flat);
    expect(u1?.id, 'u-instant-1');
    expect(u1?.email, 'fast@ovolite.app');

    final u2 = CloudAuthController.extractCachedUser(wrapped);
    expect(u2?.id, 'u-instant-2');
    expect(u2?.email, 'legacy@ovolite.app');

    expect(CloudAuthController.extractCachedUser('not-json'), isNull);
  });

  test('Cold start waits for local auth ready and opens real cloud DB directly without flashing local_offline', () async {
    final openedScopes = <String>[];
    final localReady = Completer<void>();

    final fakeAuthProvider =
        NotifierProvider<_ColdStartAuthNotifier, CloudAuthState>(
      () => _ColdStartAuthNotifier(localReady),
    );

    final gatedDbProvider = FutureProvider<String>((ref) async {
      var disposed = false;
      ref.onDispose(() => disposed = true);

      final scope = ref.watch(
        fakeAuthProvider.select((s) => (initialized: s.initialized, userId: s.userId)),
      );
      if (!scope.initialized) {
        await ref.read(fakeAuthProvider.notifier).waitForLocalReady();
        await Future<void>.microtask(() {});
        if (disposed) {
          return Completer<String>().future;
        }
      }

      final uid = ref.read(fakeAuthProvider).userId;
      final accountScope =
          (uid != null && uid.isNotEmpty) ? uid : AccountStorage.defaultOfflineScope;
      openedScopes.add(accountScope);
      return accountScope;
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);

    // Start reading DB while local Keychain restore is still in progress
    final sub = container.listen(gatedDbProvider, (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(openedScopes, isEmpty);

    // Local Keychain read finishes (~15ms) -> emits cached userId immediately
    container.read(fakeAuthProvider.notifier).completeLocalBootstrap(
          const CloudAuthState(
            initialized: true,
            userId: 'user-cloud-42',
            userEmail: 'cat@ovolite.app',
          ),
        );

    final resolvedScope = await container.read(gatedDbProvider.future);
    expect(resolvedScope, 'user-cloud-42');
    expect(openedScopes, ['user-cloud-42']);
    expect(openedScopes.contains(AccountStorage.defaultOfflineScope), isFalse);

    // Background network recoverSession & sync updates keep the same userId -> NEVER reopens DB!
    container.read(fakeAuthProvider.notifier).setState(
          const CloudAuthState(
            initialized: true,
            userId: 'user-cloud-42',
            userEmail: 'cat@ovolite.app',
            isSyncing: true,
          ),
        );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(openedScopes, ['user-cloud-42']);
  });
}

class _FakeAuthNotifier extends Notifier<CloudAuthState> {
  @override
  CloudAuthState build() => const CloudAuthState(initialized: true);

  void setState(CloudAuthState next) => state = next;
}

class _ColdStartAuthNotifier extends Notifier<CloudAuthState> {
  _ColdStartAuthNotifier(this._ready);

  final Completer<void> _ready;

  @override
  CloudAuthState build() => const CloudAuthState(initialized: false);

  Future<void> waitForLocalReady() => _ready.future;

  void completeLocalBootstrap(CloudAuthState next) {
    state = next;
    if (!_ready.isCompleted) _ready.complete();
  }

  void setState(CloudAuthState next) => state = next;
}
