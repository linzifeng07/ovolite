import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memesync/app/app.dart';
import 'package:memesync/app/providers.dart';
import 'package:memesync/core/clipboard/gif_clipboard.dart';
import 'package:memesync/core/database/app_database.dart';
import 'package:memesync/core/gif/gif_thumbnailer.dart';
import 'package:memesync/core/models/meme_item.dart';
import 'package:memesync/core/storage/account_storage.dart';
import 'package:memesync/core/storage/backup_service.dart';
import 'package:memesync/core/storage/ios_photos_picker.dart';
import 'package:memesync/features/library/library_service.dart';
import 'package:memesync/features/library/widgets/meme_card.dart';
import 'package:memesync/features/library/widgets/mobile_gif_preview.dart';

final Uint8List _kTinyStaticPng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _FakeStaticThumbnailGenerator implements GifThumbnailGenerator {
  const _FakeStaticThumbnailGenerator();

  @override
  Future<Uint8List?> generateStaticFirstFramePng(
    Uint8List gifBytes, {
    required int originalWidth,
    required int originalHeight,
    int maxEdge = 320,
  }) async {
    return _kTinyStaticPng;
  }
}

Uint8List _uniqueGif(Uint8List baseGif, int idx) {
  final c = 'grid_test_$idx'.codeUnits;
  final b = BytesBuilder();
  b.add(baseGif.sublist(0, baseGif.length - 1));
  b.add([0x21, 0xFE, c.length, ...c, 0x00, 0x3B]);
  return b.toBytes();
}

Future<void> _pumpRealAsync(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump();
}

Future<void> _disposeTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 10));
}

void main() {
  late Directory tempDir;
  late AppDatabase db;
  late AccountStorage storage;
  late LibraryService service;
  late AppEnvironment env;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('memesync_widget_test_');
    storage = AccountStorage(rootDir: tempDir, accountScope: 'test');
    await storage.ensureInitialized();
    db = AppDatabase.inMemory();
    const thumb = _FakeStaticThumbnailGenerator();
    service = LibraryService(
      db: db,
      storage: storage,
      thumbnailer: thumb,
      clipboard: GifClipboard(),
      backupService: BackupService(db: db, storage: storage, thumbnailer: thumb),
      iosPhotosPicker: IosPhotosGifPicker(),
    );
    env = AppEnvironment(
      storage: storage,
      db: db,
      libraryService: service,
      initialTheme: AppThemePreference.dark,
      initialDesktopCopyMode: DesktopCopyMode.rawGifBytes,
      initialCategories: kDefaultStarterCategories,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('Desktop layout renders sidebar, search, import, filter pills and items', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.runAsync(() async {
      final multiBytes =
          File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
      await service.importGifBytes(
        bytes: multiBytes,
        sourceName: 'cute_cat.gif',
        category: '猫猫',
        runInIsolate: false,
      );
      await service.importKaomoji(
        rawText: '(=^･ω･^=)',
        title: '小猫',
        category: '猫猫',
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appEnvironmentProvider.overrideWith((ref) async => env),
        ],
        child: const MemeSyncApp(),
      ),
    );
    await _pumpRealAsync(tester);

    expect(find.text('ovolite'), findsOneWidget);
    expect(find.text('表情库'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('最近使用'), findsOneWidget);
    expect(find.text('分类'), findsOneWidget);
    expect(find.text('猫猫'), findsOneWidget);
    expect(find.text('导入'), findsOneWidget);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('GIF'), findsWidgets);
    expect(find.text('颜文字'), findsWidgets);
    expect(find.text('(=^･ω･^=)'), findsOneWidget);
    await _disposeTree(tester);
  });

  testWidgets('Mobile layout renders top underline tabs, 3-col grid, and bottom bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.runAsync(() async {
      await service.importKaomoji(
        rawText: '(｡•̀ᴗ-)✧',
        title: '眨眼',
        category: '日常',
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appEnvironmentProvider.overrideWith((ref) async => env),
        ],
        child: const MemeSyncApp(),
      ),
    );
    await _pumpRealAsync(tester);

    expect(find.text('ovolite'), findsOneWidget);
    expect(find.text('全部'), findsWidgets);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('分类'), findsOneWidget);
    expect(find.text('表情库'), findsOneWidget);
    expect(find.text('最近'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('(｡•̀ᴗ-)✧'), findsOneWidget);
    await _disposeTree(tester);
  });

  testWidgets('100-item grid scrolls cleanly without exceptions', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.runAsync(() async {
      final baseGif =
          File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
      await service.importGifByteBatch(
        [
          for (var i = 0; i < 100; i++)
            (name: 'item_$i.gif', bytes: _uniqueGif(baseGif, i)),
        ],
        runInIsolate: false,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appEnvironmentProvider.overrideWith((ref) async => env),
        ],
        child: const MemeSyncApp(),
      ),
    );
    await _pumpRealAsync(tester);

    final grid = find.byType(GridView);
    expect(grid, findsOneWidget);

    for (var s = 0; s < 5; s++) {
      await tester.drag(grid, const Offset(0, -600));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    await _disposeTree(tester);
  });

  testWidgets('Mobile light-hold opens GIF preview, scrubs to neighbor, and dwells to open menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.runAsync(() async {
      final baseGif =
          File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
      await service.importGifBytes(
        bytes: _uniqueGif(baseGif, 1),
        sourceName: 'first_cat.gif',
        category: '猫猫',
        runInIsolate: false,
      );
      await service.importKaomoji(
        rawText: '(=^･ω･^=)',
        title: '第二张颜文字',
        category: '猫猫',
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appEnvironmentProvider.overrideWith((ref) async => env),
        ],
        child: const MemeSyncApp(),
      ),
    );
    await _pumpRealAsync(tester);

    // Find the two MemeCard tiles inside the grid (not the top 'GIF' filter pill!).
    final gifCard = find.ancestor(
      of: find.descendant(
        of: find.byType(MemeCard),
        matching: find.text('GIF'),
      ),
      matching: find.byType(MemeCard),
    );
    final kaomojiCard = find.ancestor(
      of: find.text('(=^･ω･^=)'),
      matching: find.byType(MemeCard),
    );
    expect(gifCard, findsOneWidget);
    expect(kaomojiCard, findsOneWidget);

    final gifCenter = tester.getCenter(gifCard);
    final kaomojiCenter = tester.getCenter(kaomojiCard);

    // 1. Light-hold (260ms) on the GIF card -> enlarged GIF preview opens!
    final gesture = await tester.startGesture(gifCenter);
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('GIF 预览'), findsOneWidget);
    expect(find.textContaining('160×160 · 8 帧'), findsOneWidget);
    expect(find.textContaining('继续按住展开更多操作'), findsOneWidget);

    // 2. Scrub finger without lifting onto the neighboring Kaomoji card -> preview switches & dwell resets!
    await gesture.moveTo(kaomojiCenter);
    await tester.pump(const Duration(milliseconds: 160));

    expect(
      find.descendant(
        of: find.byType(MobileGifPreviewOverlay),
        matching: find.text('第二张颜文字'),
      ),
      findsOneWidget,
    );
    expect(find.text('GIF 预览'), findsNothing);

    // 3. Release before dwell finishes -> preview immediately closes without opening menu!
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('继续按住展开更多操作'), findsNothing);
    expect(find.text('编辑名称、分类与标签'), findsNothing);

    // 4. Hold again (260ms) and keep dwelling (~700ms) -> action sheet opens cleanly!
    final gesture2 = await tester.startGesture(gifCenter);
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('GIF 预览'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('编辑名称、分类与标签'), findsOneWidget);

    await gesture2.up();
    await tester.pump(const Duration(milliseconds: 50));

    await _disposeTree(tester);
  });

  test('IosPhotosGifPicker.saveGifToPhotos handles success and permission denied', () async {
    const channel = MethodChannel(IosPhotosGifPicker.channelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    String? capturedMethod;
    Map<Object?, Object?>? capturedArgs;

    messenger.setMockMethodCallHandler(channel, (call) async {
      capturedMethod = call.method;
      capturedArgs = call.arguments as Map<Object?, Object?>?;
      return <String, dynamic>{'ok': true};
    });

    final picker = IosPhotosGifPicker(channel: channel);
    final okRes = await picker.saveGifToPhotos('/tmp/cat.gif');
    expect(okRes.ok, isTrue);
    expect(capturedMethod, 'saveGifToPhotos');
    expect(capturedArgs?['filePath'], '/tmp/cat.gif');

    messenger.setMockMethodCallHandler(channel, (call) async {
      return <String, dynamic>{
        'ok': false,
        'errorCode': 'photo_permission_denied',
        'errorMessage': '未获得「添加照片」权限',
      };
    });

    final deniedRes = await picker.saveGifToPhotos('/tmp/cat.gif');
    expect(deniedRes.ok, isFalse);
    expect(deniedRes.errorCode, 'photo_permission_denied');
    expect(deniedRes.errorMessage, contains('权限'));
  });

  test('iosStickerSendModeProvider defaults to sticker and persists changes', () async {
    final container = ProviderContainer(
      overrides: [
        appEnvironmentProvider.overrideWith((ref) async => env),
      ],
    );
    addTearDown(container.dispose);

    await container.read(appEnvironmentProvider.future);
    expect(container.read(iosStickerSendModeProvider), 'sticker');

    await container.read(iosStickerSendModeProvider.notifier).setMode('lossless');
    expect(container.read(iosStickerSendModeProvider), 'lossless');
    expect(await db.getPreference('ios_imessage_sticker_mode'), 'lossless');
  });
}
