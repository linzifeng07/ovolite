import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:memesync/core/gif/gif_validator.dart';

Uint8List _buildMinimalGif({
  int width = 10,
  int height = 10,
  int frameCount = 1,
  bool includeTrailer = true,
  bool withTransparency = false,
}) {
  final out = BytesBuilder();
  out.add('GIF89a'.codeUnits);
  // Logical screen descriptor: width, height, packed (GCT 2 colors: 0x80), bg, aspect
  out.add([
    width & 0xFF,
    (width >> 8) & 0xFF,
    height & 0xFF,
    (height >> 8) & 0xFF,
    0x80,
    0x00,
    0x00,
  ]);
  // 2-entry Global Color Table (6 bytes)
  out.add([0, 0, 0, 255, 255, 255]);

  for (var i = 0; i < frameCount; i++) {
    if (withTransparency) {
      out.add([0x21, 0xF9, 0x04, 0x09, 0x0A, 0x00, 0x00, 0x00]);
    }
    // Image descriptor: 1x1 frame at (0,0)
    out.add([0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0x00]);
    // LZW min code size = 2, 1 sub-block of 2 bytes (clear+0+eoi minimal stub), terminator
    out.add([0x02, 0x02, 0x4C, 0x01, 0x00]);
  }
  if (includeTrailer) {
    out.add([0x3B]);
  }
  return out.toBytes();
}

void main() {
  group('GifValidator — Stage 0 fixtures', () {
    test('accepts sample_multiframe.gif and reports metadata', () {
      final bytes = File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
      final res = GifValidator.inspect(bytes);

      expect(res.isValid, isTrue);
      expect(res.gifVersion, 'GIF89a');
      expect(res.width, 160);
      expect(res.height, 160);
      expect(res.frameCount, 8);
      expect(res.hasTransparency, isFalse);
      expect(res.totalDecodedPixels, 160 * 160 * 8);
      expect(res.sha256Hex, hasLength(64));
    });

    test('accepts sample_transparent.gif and detects transparency flag', () {
      final bytes = File('assets/test_fixtures/sample_transparent.gif').readAsBytesSync();
      final res = GifValidator.inspect(bytes);

      expect(res.isValid, isTrue);
      expect(res.width, 160);
      expect(res.height, 160);
      expect(res.frameCount, 8);
      expect(res.hasTransparency, isTrue);
    });

    test('accepts sample_large.gif within 20 MiB and 100M pixel budget', () {
      final bytes = File('assets/test_fixtures/sample_large.gif').readAsBytesSync();
      final res = GifValidator.inspect(bytes);

      expect(res.isValid, isTrue);
      expect(res.byteSize, greaterThan(4 * 1024 * 1024));
      expect(res.byteSize, lessThanOrEqualTo(GifLimits.maxByteSize));
      expect(res.width, 400);
      expect(res.height, 400);
      expect(res.frameCount, 30);
      expect(res.totalDecodedPixels, 400 * 400 * 30);
    });

    test('rejects sample_corrupted.gif with invalidSignature', () {
      final bytes = File('assets/test_fixtures/sample_corrupted.gif').readAsBytesSync();
      final res = GifValidator.inspect(bytes);

      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.invalidSignature);
      expect(res.errorMessage, isNotEmpty);
    });
  });

  group('GifValidator — guardrails and edge cases', () {
    test('rejects empty bytes', () {
      final res = GifValidator.inspect(Uint8List(0));
      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.emptyFile);
    });

    test('rejects files over 20 MiB', () {
      final oversized = Uint8List(GifLimits.maxByteSize + 1);
      oversized.setRange(0, 6, 'GIF89a'.codeUnits);
      final res = GifValidator.inspect(oversized);
      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.exceedsMaxSize);
    });

    test('rejects longest edge > 2048px', () {
      final gif = _buildMinimalGif(width: 2049, height: 100, frameCount: 1);
      final res = GifValidator.inspect(gif);
      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.exceedsMaxDimensions);
    });

    test('rejects > 500 frames', () {
      final gif = _buildMinimalGif(width: 10, height: 10, frameCount: 501);
      final res = GifValidator.inspect(gif);
      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.exceedsMaxFrames);
    });

    test('rejects total decoded pixel budget > 100,000,000', () {
      // 1000 x 1000 x 101 = 101,000,000 > 100,000,000
      final gif = _buildMinimalGif(width: 1000, height: 1000, frameCount: 101);
      final res = GifValidator.inspect(gif);
      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.exceedsPixelBudget);
    });

    test('rejects truncated GIF missing trailer', () {
      final gif = _buildMinimalGif(includeTrailer: false);
      final res = GifValidator.inspect(gif);
      expect(res.isValid, isFalse);
      expect(res.error, GifValidationError.corruptedStructure);
    });
  });
}
