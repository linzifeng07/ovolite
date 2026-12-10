import 'dart:typed_data';
import 'dart:ui' as ui;

/// Generates a rebuildable static first-frame PNG thumbnail from original GIF
/// bytes without modifying the original bytes.
abstract class GifThumbnailGenerator {
  Future<Uint8List?> generateStaticFirstFramePng(
    Uint8List gifBytes, {
    required int originalWidth,
    required int originalHeight,
    int maxEdge = 320,
  });
}

class FlutterGifThumbnailGenerator implements GifThumbnailGenerator {
  const FlutterGifThumbnailGenerator();

  @override
  Future<Uint8List?> generateStaticFirstFramePng(
    Uint8List gifBytes, {
    required int originalWidth,
    required int originalHeight,
    int maxEdge = 320,
  }) async {
    int? targetWidth;
    int? targetHeight;
    if (originalWidth > maxEdge || originalHeight > maxEdge) {
      if (originalWidth >= originalHeight) {
        targetWidth = maxEdge;
      } else {
        targetHeight = maxEdge;
      }
    }

    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(
        gifBytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }
}

/// Lightweight no-op generator for pure headless Dart tests where Skia/Impeller
/// image encoding is not required.
class NoopGifThumbnailGenerator implements GifThumbnailGenerator {
  const NoopGifThumbnailGenerator();

  @override
  Future<Uint8List?> generateStaticFirstFramePng(
    Uint8List gifBytes, {
    required int originalWidth,
    required int originalHeight,
    int maxEdge = 320,
  }) async {
    return null;
  }
}
