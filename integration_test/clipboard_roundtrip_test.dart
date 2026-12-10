import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:memesync/core/clipboard/gif_clipboard.dart';
import 'package:memesync/core/gif/gif_validator.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final clipboard = GifClipboard();

  Future<Uint8List> loadAssetBytes(String assetPath) async {
    final data = await rootBundle.load(assetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  testWidgets('Layer 1 native clipboard GIF byte round-trip preserves SHA-256', (
    tester,
  ) async {
    final fixtures = <({String path, int expectedFrames, int expectedW, int expectedH})>[
      (
        path: 'assets/test_fixtures/sample_multiframe.gif',
        expectedFrames: 8,
        expectedW: 160,
        expectedH: 160,
      ),
      (
        path: 'assets/test_fixtures/sample_transparent.gif',
        expectedFrames: 8,
        expectedW: 160,
        expectedH: 160,
      ),
      (
        path: 'assets/test_fixtures/sample_large.gif',
        expectedFrames: 30,
        expectedW: 400,
        expectedH: 400,
      ),
    ];

    for (final fixture in fixtures) {
      final bytes = await loadAssetBytes(fixture.path);
      final inspection = GifValidator.inspect(bytes);
      expect(inspection.isValid, isTrue, reason: '${fixture.path} must be valid');

      // Verify Flutter's real image decoder decodes the exact frame count & size.
      final codec = await ui.instantiateImageCodec(bytes);
      expect(codec.frameCount, fixture.expectedFrames);
      final firstFrame = await codec.getNextFrame();
      expect(firstFrame.image.width, fixture.expectedW);
      expect(firstFrame.image.height, fixture.expectedH);
      firstFrame.image.dispose();
      codec.dispose();

      final writeRes = await clipboard.copyGifBytes(
        bytes: bytes,
        expectedSha256: inspection.sha256Hex,
      );
      expect(writeRes.ok, isTrue, reason: '${fixture.path}: ${writeRes.errorMessage}');
      expect(writeRes.bytesProcessed, bytes.length);

      final readRes = await clipboard.readAndVerifyGifBytes(
        expectedSha256: inspection.sha256Hex,
        expectedBytes: bytes,
      );
      expect(readRes.ok, isTrue, reason: '${fixture.path}: ${readRes.errorMessage}');
      expect(readRes.byteSize, bytes.length);
      expect(readRes.sha256Hex, inspection.sha256Hex);
      expect(readRes.matchesExpectedHash, isTrue);
      expect(readRes.matchesExpectedBytes, isTrue);

      if (Platform.isIOS || Platform.isMacOS) {
        expect(readRes.formatFound, 'com.compuserve.gif');
      }
    }
  });

  testWidgets('Corrupted GIF fixture is rejected before writing to clipboard', (
    tester,
  ) async {
    final corrupted = await loadAssetBytes('assets/test_fixtures/sample_corrupted.gif');
    final res = await clipboard.copyGifBytes(bytes: corrupted);
    expect(res.ok, isFalse);
    expect(res.errorCode, 'invalid_gif_invalidSignature');
  });

  testWidgets('macOS explicit file reference copy writes public.file-url', (
    tester,
  ) async {
    if (!Platform.isMacOS) return;

    final bytes = await loadAssetBytes('assets/test_fixtures/sample_multiframe.gif');
    final inspection = GifValidator.inspect(bytes);
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/integration_test_sample.gif');
    await file.writeAsBytes(bytes, flush: true);

    final fileCopyRes = await clipboard.copyGifFile(
      filePath: file.path,
      expectedSha256: inspection.sha256Hex,
    );
    expect(fileCopyRes.ok, isTrue, reason: fileCopyRes.errorMessage);
    expect(fileCopyRes.formatUsed, 'public.file-url');

    final formats = await clipboard.listClipboardFormats();
    expect(formats, contains('public.file-url'));

    // Also verify Stage 0 experimental combined mode writes both formats cleanly.
    final bothRes = await clipboard.copyGifMacExperimentalBoth(
      filePath: file.path,
      expectedSha256: inspection.sha256Hex,
    );
    expect(bothRes.ok, isTrue, reason: bothRes.errorMessage);
    final bothFormats = await clipboard.listClipboardFormats();
    expect(bothFormats, contains('public.file-url'));
    expect(bothFormats, contains('com.compuserve.gif'));

    final readBack = await clipboard.readAndVerifyGifBytes(
      expectedSha256: inspection.sha256Hex,
      expectedBytes: bytes,
    );
    expect(readBack.ok, isTrue);
    expect(readBack.matchesExpectedHash, isTrue);
    expect(readBack.matchesExpectedBytes, isTrue);
  });
}
