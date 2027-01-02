import 'package:flutter/services.dart';

class PickedPhotoGif {
  const PickedPhotoGif({required this.path, required this.name});

  final String path;
  final String name;
}

class PhotoGifPickResult {
  const PhotoGifPickResult({
    required this.ok,
    required this.cancelled,
    required this.files,
    required this.skippedNonGifCount,
    required this.failedMessages,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final bool cancelled;
  final List<PickedPhotoGif> files;
  final int skippedNonGifCount;
  final List<String> failedMessages;
  final String? errorCode;
  final String? errorMessage;
}

class PhotoGifSaveResult {
  const PhotoGifSaveResult({
    required this.ok,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final String? errorCode;
  final String? errorMessage;
}

/// Bridges the iOS `PHPickerViewController` lossless raw GIF importer and
/// minimal `.addOnly` lossless Photos saver.
class IosPhotosGifPicker {
  IosPhotosGifPicker({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.memesync/media_import';

  final MethodChannel _channel;

  Future<PhotoGifPickResult> pickGifsFromPhotos() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'pickGifsFromPhotos',
      );
      if (raw == null) {
        return const PhotoGifPickResult(
          ok: false,
          cancelled: false,
          files: [],
          skippedNonGifCount: 0,
          failedMessages: [],
          errorCode: 'null_response',
          errorMessage: '相册选择器返回空响应。',
        );
      }

      if (raw['ok'] != true) {
        return PhotoGifPickResult(
          ok: false,
          cancelled: false,
          files: const [],
          skippedNonGifCount: 0,
          failedMessages: const [],
          errorCode: raw['errorCode']?.toString() ?? 'picker_failed',
          errorMessage: raw['errorMessage']?.toString() ?? '从相册选择 GIF 失败。',
        );
      }

      final rawFiles = raw['files'] as List<dynamic>? ?? const [];
      final files = <PickedPhotoGif>[];
      for (final entry in rawFiles) {
        if (entry is Map) {
          final path = entry['path']?.toString() ?? '';
          final name = entry['name']?.toString() ?? 'photo_gif';
          if (path.isNotEmpty) {
            files.add(PickedPhotoGif(path: path, name: name));
          }
        }
      }

      final failed = (raw['failedMessages'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(growable: false);

      return PhotoGifPickResult(
        ok: true,
        cancelled: raw['cancelled'] == true,
        files: files,
        skippedNonGifCount: (raw['skippedNonGifCount'] as int?) ?? 0,
        failedMessages: failed,
      );
    } on PlatformException catch (e) {
      return PhotoGifPickResult(
        ok: false,
        cancelled: false,
        files: const [],
        skippedNonGifCount: 0,
        failedMessages: const [],
        errorCode: e.code,
        errorMessage: e.message ?? '调起相册选择器失败。',
      );
    } on MissingPluginException {
      return const PhotoGifPickResult(
        ok: false,
        cancelled: false,
        files: [],
        skippedNonGifCount: 0,
        failedMessages: [],
        errorCode: 'unsupported_platform',
        errorMessage: '仅 iPhone / iPad 支持从系统相册直接无损导入 GIF。',
      );
    }
  }

  /// Explicitly writes unmodified GIF bytes to the iOS Photos library via
  /// `.addOnly` permission. Never invoked automatically on import.
  Future<PhotoGifSaveResult> saveGifToPhotos(String filePath) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'saveGifToPhotos',
        <String, dynamic>{'filePath': filePath},
      );
      if (raw == null) {
        return const PhotoGifSaveResult(
          ok: false,
          errorCode: 'null_response',
          errorMessage: '保存到相册返回空响应。',
        );
      }
      if (raw['ok'] == true) {
        return const PhotoGifSaveResult(ok: true);
      }
      return PhotoGifSaveResult(
        ok: false,
        errorCode: raw['errorCode']?.toString() ?? 'save_failed',
        errorMessage: raw['errorMessage']?.toString() ?? '保存到相册失败。',
      );
    } on PlatformException catch (e) {
      return PhotoGifSaveResult(
        ok: false,
        errorCode: e.code,
        errorMessage: e.message ?? '保存到相册失败。',
      );
    } on MissingPluginException {
      return const PhotoGifSaveResult(
        ok: false,
        errorCode: 'unsupported_platform',
        errorMessage: '仅 iPhone / iPad 支持无损保存到系统相册。',
      );
    }
  }
}
