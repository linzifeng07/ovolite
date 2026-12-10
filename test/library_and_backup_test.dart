import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:memesync/app/providers.dart';
import 'package:memesync/core/clipboard/gif_clipboard.dart';
import 'package:memesync/core/database/app_database.dart';
import 'package:memesync/core/gif/gif_thumbnailer.dart';
import 'package:memesync/core/gif/gif_validator.dart';
import 'package:memesync/core/models/meme_item.dart';
import 'package:memesync/core/storage/account_storage.dart';
import 'package:memesync/core/storage/backup_service.dart';
import 'package:memesync/core/storage/ios_photos_picker.dart';
import 'package:memesync/features/library/library_service.dart';
import 'package:path/path.dart' as p;

/// Creates a distinct valid GIF by inserting a GIF89a Comment Extension right
/// before the trailing `0x3B` byte so each variant has a unique SHA-256.
Uint8List _makeUniqueGifVariant(Uint8List baseGif, int index) {
  assert(baseGif.last == 0x3B);
  final comment = 'memesync_stress_item_$index'.codeUnits;
  final builder = BytesBuilder();
  builder.add(baseGif.sublist(0, baseGif.length - 1));
  builder.add([0x21, 0xFE, comment.length, ...comment, 0x00, 0x3B]);
  return builder.toBytes();
}

void main() {
  late Directory tempRoot;
  late AccountStorage storage;
  late AppDatabase db;
  late LibraryService service;
  late Uint8List sampleMulti;
  late Uint8List sampleTransparent;
  late Uint8List sampleCorrupted;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('memesync_stage1_test_');
    storage = AccountStorage(
      rootDir: Directory(p.join(tempRoot.path, 'account_a')),
      accountScope: 'account_a',
    );
    await storage.ensureInitialized();
    db = AppDatabase.inMemory();
    const thumb = NoopGifThumbnailGenerator();
    service = LibraryService(
      db: db,
      storage: storage,
      thumbnailer: thumb,
      clipboard: GifClipboard(),
      backupService: BackupService(db: db, storage: storage, thumbnailer: thumb),
      iosPhotosPicker: IosPhotosGifPicker(),
    );

    sampleMulti =
        File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
    sampleTransparent =
        File('assets/test_fixtures/sample_transparent.gif').readAsBytesSync();
    sampleCorrupted =
        File('assets/test_fixtures/sample_corrupted.gif').readAsBytesSync();
  });

  tearDown(() async {
    await db.close();
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('imports GIF byte-for-byte, deduplicates active & trashed items', () async {
    final res1 = await service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'cat_dance.gif',
      category: '猫猫',
      tags: ['猫猫', '搞笑', '猫猫'], // duplicate tag should normalize
      runInIsolate: false,
    );
    expect(res1.status, ImportOutcomeStatus.imported);
    final rec = res1.record!;
    expect(rec.title, 'cat_dance');
    expect(rec.category, '猫猫');
    expect(rec.tags, ['猫猫', '搞笑']);
    expect(rec.sha256, computeSha256Hex(sampleMulti));

    // Original file bytes on disk must match source byte-for-byte.
    final diskBytes = await storage.readAndVerifyOriginal(
      relativePath: rec.localOriginalRelPath!,
      expectedSha256: rec.sha256,
      expectedByteSize: rec.byteSize,
    );
    expect(diskBytes, equals(sampleMulti));

    // Importing the same bytes again reuses existing entry.
    final dup = await service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'renamed_same.gif',
      runInIsolate: false,
    );
    expect(dup.status, ImportOutcomeStatus.duplicateActive);
    expect(dup.record!.id, rec.id);

    // Soft-delete -> re-import reports duplicateInTrash -> restore succeeds.
    await service.softDelete(rec);
    final dupTrash = await service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'another_copy.gif',
      runInIsolate: false,
    );
    expect(dupTrash.status, ImportOutcomeStatus.duplicateInTrash);

    await service.restoreFromTrash(rec);
    final restored = await db.findById(rec.id);
    expect(restored!.isDeleted, isFalse);
  });

  test('imports GIF via real background Isolate without capturing LibraryService', () async {
    final res = await service.importGifBytes(
      bytes: sampleTransparent,
      sourceName: 'isolate_ok.gif',
      category: '动漫',
      runInIsolate: true,
    );
    expect(res.status, ImportOutcomeStatus.imported);
    expect(res.record, isNotNull);
    expect(res.record!.hasTransparency, isTrue);
  });

  test('rejects corrupted GIF without leaving orphaned files or DB rows', () async {
    final res = await service.importGifBytes(
      bytes: sampleCorrupted,
      sourceName: 'fake.gif',
      runInIsolate: false,
    );
    expect(res.status, ImportOutcomeStatus.failed);
    expect(await db.getAllMemes(), isEmpty);
    final stats = await storage.computeUsageStats();
    expect(stats.originalsCount, 0);
  });

  test('supports kaomoji import, normalization, dedup, and search filters', () async {
    final k1 = await service.importKaomoji(
      rawText: '  (╯°□°）╯︵ ┻━┻  ',
      title: '掀桌',
      category: '搞笑',
      tags: ['生气', '颜文字'],
    );
    expect(k1.status, ImportOutcomeStatus.imported);
    expect(k1.record!.isKaomoji, isTrue);
    expect(k1.record!.textContent, '(╯°□°）╯︵ ┻━┻');

    // Duplicate trimmed kaomoji is detected.
    final kDup = await service.importKaomoji(rawText: '(╯°□°）╯︵ ┻━┻');
    expect(kDup.status, ImportOutcomeStatus.duplicateActive);

    // Filter test
    await service.importGifBytes(
      bytes: sampleTransparent,
      sourceName: 'anime_wave.gif',
      category: '动漫',
      tags: ['透明'],
      runInIsolate: false,
    );

    final all = await db.getAllMemes();
    final onlyKaomoji = applyLibraryFilters(
      all: all,
      ui: const LibraryUiState(typeFilter: LibraryTypeFilter.kaomoji),
      isMobileLayout: false,
    );
    expect(onlyKaomoji.length, 1);
    expect(onlyKaomoji.first.title, '掀桌');

    final searchByTag = applyLibraryFilters(
      all: all,
      ui: const LibraryUiState(searchQuery: '透明'),
      isMobileLayout: false,
    );
    expect(searchByTag.length, 1);
    expect(searchByTag.first.title, 'anime_wave');
  });

  test('full backup export and clean-environment restore verifies SHA-256', () async {
    final g1 = (await service.importGifBytes(
      bytes: sampleMulti,
      sourceName: 'hero_cat.gif',
      category: '猫猫',
      tags: ['可爱', '动图'],
      runInIsolate: false,
    ))
        .record!;
    await service.toggleFavorite(g1);

    await service.importKaomoji(
      rawText: '(=^･ω･^=)',
      title: '猫猫颜文字',
      category: '猫猫',
      tags: ['猫猫'],
    );

    final backupDir = Directory(p.join(tempRoot.path, 'backup_export'));
    final exportReport = await service.backupService.exportFullBackup(
      backupDir: backupDir,
    );
    expect(exportReport.exportedGifs, 1);
    expect(exportReport.exportedKaomoji, 1);
    expect(File(exportReport.manifestPath).existsSync(), isTrue);

    // Clean environment restore
    final cleanStorage = AccountStorage(
      rootDir: Directory(p.join(tempRoot.path, 'clean_env')),
      accountScope: 'clean_env',
    );
    await cleanStorage.ensureInitialized();
    final cleanDb = AppDatabase.inMemory();
    addTearDown(cleanDb.close);

    final cleanBackup = BackupService(
      db: cleanDb,
      storage: cleanStorage,
      thumbnailer: const NoopGifThumbnailGenerator(),
    );
    final restoreReport = await cleanBackup.restoreFromBackup(
      backupDir: backupDir,
    );
    expect(restoreReport.restoredGifs, 1);
    expect(restoreReport.restoredKaomoji, 1);
    expect(restoreReport.failures, isEmpty);

    final restoredAll = await cleanDb.getAllMemes();
    expect(restoredAll.length, 2);
    final restoredGif = restoredAll.firstWhere((e) => e.isGif);
    expect(restoredGif.title, 'hero_cat');
    expect(restoredGif.category, '猫猫');
    expect(restoredGif.isFavorite, isTrue);
    expect(restoredGif.tags, ['可爱', '动图']);
    expect(restoredGif.sha256, g1.sha256);

    final restoredDiskBytes = await cleanStorage.readAndVerifyOriginal(
      relativePath: restoredGif.localOriginalRelPath!,
      expectedSha256: g1.sha256,
    );
    expect(restoredDiskBytes, equals(sampleMulti));

    // Tamper with backed-up GIF and confirm clean restore rejects it!
    final tamperedGifFile = File(
      p.join(backupDir.path, 'originals', '${g1.id}_${g1.sha256}.gif'),
    );
    final tamperedBytes = Uint8List.fromList(await tamperedGifFile.readAsBytes());
    tamperedBytes[tamperedBytes.length - 5] ^= 0xAA;
    await tamperedGifFile.writeAsBytes(tamperedBytes, flush: true);

    final cleanDb2 = AppDatabase.inMemory();
    addTearDown(cleanDb2.close);
    final cleanStorage2 = AccountStorage(
      rootDir: Directory(p.join(tempRoot.path, 'clean_env_2')),
      accountScope: 'clean_env_2',
    );
    await cleanStorage2.ensureInitialized();
    final tamperedReport = await BackupService(
      db: cleanDb2,
      storage: cleanStorage2,
      thumbnailer: const NoopGifThumbnailGenerator(),
    ).restoreFromBackup(backupDir: backupDir);

    expect(tamperedReport.restoredGifs, 0);
    expect(tamperedReport.restoredKaomoji, 1);
    expect(tamperedReport.failures.length, 1);
  });

  test('imports 100 distinct GIFs reliably and records elapsed time', () async {
    final batch = <({String name, Uint8List bytes})>[
      for (var i = 0; i < 100; i++)
        (
          name: 'stress_gif_$i.gif',
          bytes: _makeUniqueGifVariant(sampleMulti, i),
        ),
    ];

    final sw = Stopwatch()..start();
    final report = await service.importGifByteBatch(
      batch,
      category: '日常',
      runInIsolate: false,
    );
    sw.stop();

    expect(report.imported.length, 100);
    expect(report.duplicateActive, isEmpty);
    expect(report.failures, isEmpty);

    final all = await db.getAllMemes();
    expect(all.length, 100);
    final stats = await storage.computeUsageStats();
    expect(stats.originalsCount, 100);

    // Emit timing metric for Stage 1 verification logs.
    // ignore: avoid_print
    print(
      'Stage 1 100-GIF batch import elapsed: ${sw.elapsedMilliseconds} ms '
      '(${stats.originalsBytes} bytes on disk)',
    );
  });
}
