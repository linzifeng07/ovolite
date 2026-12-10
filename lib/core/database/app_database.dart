import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../models/meme_item.dart';

part 'app_database.g.dart';

@TableIndex(name: 'idx_memes_deleted_updated', columns: {#deletedAt, #updatedAt})
@TableIndex(name: 'idx_memes_type_deleted', columns: {#itemType, #deletedAt})
@TableIndex(name: 'idx_memes_fav_deleted', columns: {#isFavorite, #deletedAt})
class MemesCache extends Table {
  TextColumn get id => text()();
  TextColumn get userId => text().nullable()();
  TextColumn get itemType => text().withDefault(const Constant('gif'))();
  TextColumn get textContent => text().nullable()();
  TextColumn get sha256 => text().unique()();
  TextColumn get objectPath => text().nullable()();
  IntColumn get byteSize => integer().nullable()();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  IntColumn get frameCount => integer().nullable()();
  BoolColumn get hasTransparency => boolean().withDefault(const Constant(false))();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant(''))();
  TextColumn get tagsJson => text().withDefault(const Constant('[]'))();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  IntColumn get revision => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get lastUsedAt => dateTime().nullable()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get localOriginalRelPath => text().nullable()();
  TextColumn get localThumbRelPath => text().nullable()();
  TextColumn get downloadState => text().withDefault(const Constant('cached'))();
  TextColumn get syncState => text().withDefault(const Constant('local_only'))();
  DateTimeColumn get localModifiedAt => dateTime()();
  TextColumn get conflictRemoteJson => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@TableIndex(name: 'idx_outbox_meme_created', columns: {#memeId, #createdAt})
class OutboxEntries extends Table {
  TextColumn get operationId => text()();
  TextColumn get memeId => text()();
  TextColumn get opType => text()();
  TextColumn get payloadJson => text()();
  IntColumn get baseRevision => integer().withDefault(const Constant(0))();
  IntColumn get retryCount => integer().withDefault(const Constant(0))();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {operationId};
}

class SyncStates extends Table {
  TextColumn get accountId => text()();
  DateTimeColumn get lastSyncedAt => dateTime().nullable()();
  TextColumn get lastSnapshotCursor => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('offline'))();
  TextColumn get lastError => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {accountId};
}

class AppPreferences extends Table {
  TextColumn get prefKey => text()();
  TextColumn get prefValue => text()();

  @override
  Set<Column<Object>> get primaryKey => {prefKey};
}

@DriftDatabase(tables: [MemesCache, OutboxEntries, SyncStates, AppPreferences])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  factory AppDatabase.forFile(File dbFile) {
    return AppDatabase(
      NativeDatabase.createInBackground(
        dbFile,
        setup: (db) {
          db.execute('PRAGMA journal_mode=WAL;');
          db.execute('PRAGMA foreign_keys=ON;');
        },
      ),
    );
  }

  factory AppDatabase.inMemory() {
    return AppDatabase(
      NativeDatabase.memory(
        setup: (db) {
          db.execute('PRAGMA foreign_keys=ON;');
        },
      ),
    );
  }

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
        },
        onUpgrade: (m, from, to) async {
          // Reserved for future schema migrations (Stage 2+).
        },
      );

  static MemeRecord toRecord(MemesCacheData row) {
    return MemeRecord(
      id: row.id,
      userId: row.userId,
      itemType: MemeItemType.fromDb(row.itemType),
      textContent: row.textContent,
      sha256: row.sha256,
      objectPath: row.objectPath,
      byteSize: row.byteSize,
      width: row.width,
      height: row.height,
      frameCount: row.frameCount,
      hasTransparency: row.hasTransparency,
      title: row.title,
      category: row.category,
      tags: decodeTagsJson(row.tagsJson),
      isFavorite: row.isFavorite,
      revision: row.revision,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      lastUsedAt: row.lastUsedAt,
      deletedAt: row.deletedAt,
      localOriginalRelPath: row.localOriginalRelPath,
      localThumbRelPath: row.localThumbRelPath,
      downloadState: MemeDownloadState.fromDb(row.downloadState),
      syncState: MemeSyncState.fromDb(row.syncState),
      localModifiedAt: row.localModifiedAt,
      conflictRemoteJson: row.conflictRemoteJson,
    );
  }

  /// Watches all items in the local account cache ordered by most recently updated.
  Stream<List<MemeRecord>> watchAllMemes() {
    final query = select(memesCache)
      ..orderBy([
        (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc),
        (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc),
      ]);
    return query.watch().map((rows) => rows.map(toRecord).toList(growable: false));
  }

  Future<List<MemeRecord>> getAllMemes({bool includeDeleted = true}) async {
    final query = select(memesCache)
      ..orderBy([
        (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc),
      ]);
    if (!includeDeleted) {
      query.where((t) => t.deletedAt.isNull());
    }
    final rows = await query.get();
    return rows.map(toRecord).toList(growable: false);
  }

  Future<MemeRecord?> findById(String id) async {
    final row = await (select(memesCache)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    return row == null ? null : toRecord(row);
  }

  Future<MemeRecord?> findBySha256(String sha256Hex) async {
    final row = await (select(memesCache)
          ..where((t) => t.sha256.equals(sha256Hex.toLowerCase())))
        .getSingleOrNull();
    return row == null ? null : toRecord(row);
  }

  Future<void> insertMeme(MemesCacheCompanion entry) async {
    await into(memesCache).insert(entry);
  }

  Future<void> updateMetadata({
    required String id,
    required String title,
    required String category,
    required List<String> tags,
    required bool isFavorite,
    required DateTime modifiedAt,
  }) async {
    await (update(memesCache)..where((t) => t.id.equals(id))).write(
      MemesCacheCompanion(
        title: Value(normalizeTitle(title)),
        category: Value(normalizeCategory(category)),
        tagsJson: Value(encodeTagsJson(tags)),
        isFavorite: Value(isFavorite),
        updatedAt: Value(modifiedAt),
        localModifiedAt: Value(modifiedAt),
      ),
    );
  }

  Future<void> markUsed({
    required String id,
    required DateTime usedAt,
  }) async {
    await (update(memesCache)..where((t) => t.id.equals(id))).write(
      MemesCacheCompanion(
        lastUsedAt: Value(usedAt),
      ),
    );
  }

  Future<void> setFavorite({
    required String id,
    required bool isFavorite,
    required DateTime modifiedAt,
  }) async {
    await (update(memesCache)..where((t) => t.id.equals(id))).write(
      MemesCacheCompanion(
        isFavorite: Value(isFavorite),
        updatedAt: Value(modifiedAt),
        localModifiedAt: Value(modifiedAt),
      ),
    );
  }

  Future<void> updateLocalThumbRelPath({
    required String id,
    required String? thumbRelPath,
  }) async {
    await (update(memesCache)..where((t) => t.id.equals(id))).write(
      MemesCacheCompanion(
        localThumbRelPath: Value(thumbRelPath),
      ),
    );
  }

  Future<void> softDelete({
    required String id,
    required DateTime deletedAt,
  }) async {
    await (update(memesCache)..where((t) => t.id.equals(id))).write(
      MemesCacheCompanion(
        deletedAt: Value(deletedAt),
        updatedAt: Value(deletedAt),
        localModifiedAt: Value(deletedAt),
      ),
    );
  }

  Future<void> restoreFromTrash({
    required String id,
    required DateTime restoredAt,
  }) async {
    await (update(memesCache)..where((t) => t.id.equals(id))).write(
      MemesCacheCompanion(
        deletedAt: const Value(null),
        updatedAt: Value(restoredAt),
        localModifiedAt: Value(restoredAt),
      ),
    );
  }

  Future<String?> getPreference(String key) async {
    final row = await (select(appPreferences)
          ..where((t) => t.prefKey.equals(key)))
        .getSingleOrNull();
    return row?.prefValue;
  }

  Future<void> setPreference(String key, String value) async {
    await into(appPreferences).insertOnConflictUpdate(
      AppPreferencesCompanion(
        prefKey: Value(key),
        prefValue: Value(value),
      ),
    );
  }
}
