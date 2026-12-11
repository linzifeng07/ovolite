import 'dart:io';

import 'package:flutter/services.dart';

import '../gif/gif_validator.dart';

/// Modes explicitly distinguish raw GIF bytes from file references or OS share.
enum ClipboardActionMode {
  rawGifBytes,
  fileReference,
  macExperimentalFileAndRawGif,
  iosSystemShare,
  plainTextKaomoji,
}

class ClipboardOperationResult {
  const ClipboardOperationResult({
    required this.ok,
    required this.mode,
    this.formatUsed,
    this.bytesProcessed,
    this.sha256Hex,
    this.notice,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final ClipboardActionMode mode;
  final String? formatUsed;
  final int? bytesProcessed;
  final String? sha256Hex;
  final String? notice;
  final String? errorCode;
  final String? errorMessage;
}

class ClipboardReadResult {
  const ClipboardReadResult({
    required this.ok,
    this.formatFound,
    this.bytes,
    this.byteSize,
    this.sha256Hex,
    this.matchesExpectedHash,
    this.matchesExpectedBytes,
    this.availableFormats = const [],
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final String? formatFound;
  final Uint8List? bytes;
  final int? byteSize;
  final String? sha256Hex;
  final bool? matchesExpectedHash;
  final bool? matchesExpectedBytes;
  final List<String> availableFormats;
  final String? errorCode;
  final String? errorMessage;
}

/// Platform-agnostic bridge for copying and verifying raw GIF clipboard data.
///
/// Strictly separates raw GIF bytes from file references and never silently
/// substitutes static bitmaps, PNGs, or file paths for raw GIF bytes.
class GifClipboard {
  GifClipboard({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.memesync/clipboard';

  final MethodChannel _channel;

  /// Validates [bytes] as a spec-compliant GIF, checks [expectedSha256] when
  /// provided, and writes the unmodified original GIF bytes to the OS clipboard.
  Future<ClipboardOperationResult> copyGifBytes({
    required Uint8List bytes,
    String? expectedSha256,
  }) async {
    final inspection = GifValidator.inspect(bytes);
    if (!inspection.isValid) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        bytesProcessed: inspection.byteSize,
        sha256Hex: inspection.sha256Hex,
        errorCode: 'invalid_gif_${inspection.error?.name ?? 'unknown'}',
        errorMessage: inspection.errorMessage ?? 'GIF 校验失败，拒绝写入剪贴板。',
      );
    }

    if (expectedSha256 != null &&
        inspection.sha256Hex.toLowerCase() != expectedSha256.toLowerCase()) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        bytesProcessed: inspection.byteSize,
        sha256Hex: inspection.sha256Hex,
        errorCode: 'hash_mismatch',
        errorMessage:
            '写入前 SHA-256 校验失败：期望 $expectedSha256，实际 ${inspection.sha256Hex}。',
      );
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'copyGifBytes',
        <String, dynamic>{'bytes': bytes},
      );
      return _parseWriteResponse(
        raw: raw,
        mode: ClipboardActionMode.rawGifBytes,
        bytesProcessed: inspection.byteSize,
        sha256Hex: inspection.sha256Hex,
        successNotice:
            '已向系统剪贴板写入完整 GIF 原始字节（${inspection.byteSize} 字节）。接收软件是否作为动图粘贴由接收软件决定。',
      );
    } on PlatformException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        bytesProcessed: inspection.byteSize,
        sha256Hex: inspection.sha256Hex,
        errorCode: e.code,
        errorMessage: e.message ?? '原生剪贴板写入失败。',
      );
    } on MissingPluginException {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        bytesProcessed: inspection.byteSize,
        sha256Hex: inspection.sha256Hex,
        errorCode: 'missing_plugin',
        errorMessage: '当前平台未注册 com.memesync/clipboard 原生桥接。',
      );
    }
  }

  /// Reads raw GIF bytes from disk, validates existence/length/SHA-256, and
  /// writes the raw GIF bytes to the system clipboard.
  Future<ClipboardOperationResult> copyGifFromFile({
    required String filePath,
    String? expectedSha256,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.rawGifBytes,
        errorCode: 'file_not_found',
        errorMessage: '源文件不存在：$filePath',
      );
    }
    final bytes = await file.readAsBytes();
    return copyGifBytes(bytes: bytes, expectedSha256: expectedSha256);
  }

  /// Reads raw GIF bytes back from the system clipboard and compares both
  /// SHA-256 digest and byte-for-byte equality against the source.
  Future<ClipboardReadResult> readAndVerifyGifBytes({
    String? expectedSha256,
    Uint8List? expectedBytes,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'readGifBytes',
      );
      if (raw == null) {
        return const ClipboardReadResult(
          ok: false,
          errorCode: 'null_response',
          errorMessage: '原生剪贴板读取返回空响应。',
        );
      }

      final availableFormats = (raw['availableFormats'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(growable: false);

      final ok = raw['ok'] == true;
      if (!ok) {
        return ClipboardReadResult(
          ok: false,
          availableFormats: availableFormats,
          errorCode: raw['errorCode']?.toString() ?? 'read_failed',
          errorMessage: raw['errorMessage']?.toString() ?? '剪贴板中未读取到原始 GIF 数据。',
        );
      }

      final data = raw['bytes'];
      if (data is! Uint8List || data.isEmpty) {
        return ClipboardReadResult(
          ok: false,
          availableFormats: availableFormats,
          errorCode: 'empty_clipboard_bytes',
          errorMessage: '剪贴板返回的 GIF 字节为空或类型无效。',
        );
      }

      final actualHash = computeSha256Hex(data);
      final hashMatches = expectedSha256 == null
          ? null
          : actualHash.toLowerCase() == expectedSha256.toLowerCase();
      final bytesMatch = expectedBytes == null
          ? null
          : _bytesEqual(data, expectedBytes);

      return ClipboardReadResult(
        ok: true,
        formatFound: raw['formatFound']?.toString(),
        bytes: data,
        byteSize: data.length,
        sha256Hex: actualHash,
        matchesExpectedHash: hashMatches,
        matchesExpectedBytes: bytesMatch,
        availableFormats: availableFormats,
      );
    } on PlatformException catch (e) {
      return ClipboardReadResult(
        ok: false,
        errorCode: e.code,
        errorMessage: e.message ?? '读取系统剪贴板失败。',
      );
    } on MissingPluginException {
      return const ClipboardReadResult(
        ok: false,
        errorCode: 'missing_plugin',
        errorMessage: '当前平台未注册 com.memesync/clipboard 原生桥接。',
      );
    }
  }

  /// Explicitly copies a `.gif` file reference (`CF_HDROP` on Windows,
  /// `public.file-url` on macOS). Clearly separated from raw GIF bytes.
  Future<ClipboardOperationResult> copyGifFile({
    required String filePath,
    String? expectedSha256,
  }) async {
    final preflight = await _validateFilePreflight(
      filePath: filePath,
      expectedSha256: expectedSha256,
      mode: ClipboardActionMode.fileReference,
    );
    if (preflight.failure != null) {
      return preflight.failure!;
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'copyGifFile',
        <String, dynamic>{'filePath': filePath},
      );
      return _parseWriteResponse(
        raw: raw,
        mode: ClipboardActionMode.fileReference,
        bytesProcessed: preflight.inspection!.byteSize,
        sha256Hex: preflight.inspection!.sha256Hex,
        successNotice:
            '已复制 GIF 文件引用（不是原始 GIF 字节格式）。粘贴完成前请勿删除本地文件。',
      );
    } on PlatformException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.fileReference,
        bytesProcessed: preflight.inspection!.byteSize,
        sha256Hex: preflight.inspection!.sha256Hex,
        errorCode: e.code,
        errorMessage: e.message ?? '复制 GIF 文件引用失败。',
      );
    } on MissingPluginException {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.fileReference,
        errorCode: 'missing_plugin',
        errorMessage: '当前平台未注册 com.memesync/clipboard 原生桥接。',
      );
    }
  }

  /// Stage 0 macOS-only comparison experiment writing both `fileURL` and
  /// `com.compuserve.gif` onto a single `NSPasteboardItem`.
  Future<ClipboardOperationResult> copyGifMacExperimentalBoth({
    required String filePath,
    String? expectedSha256,
  }) async {
    final preflight = await _validateFilePreflight(
      filePath: filePath,
      expectedSha256: expectedSha256,
      mode: ClipboardActionMode.macExperimentalFileAndRawGif,
    );
    if (preflight.failure != null) {
      return preflight.failure!;
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'copyGifMacExperimentalBoth',
        <String, dynamic>{
          'filePath': filePath,
          'bytes': preflight.bytes!,
        },
      );
      return _parseWriteResponse(
        raw: raw,
        mode: ClipboardActionMode.macExperimentalFileAndRawGif,
        bytesProcessed: preflight.inspection!.byteSize,
        sha256Hex: preflight.inspection!.sha256Hex,
        successNotice:
            '【阶段 0 实验】已向 macOS 剪贴板同一条目同时写入 fileURL + com.compuserve.gif，请对照记录目标软件实际读取行为。',
      );
    } on PlatformException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.macExperimentalFileAndRawGif,
        errorCode: e.code,
        errorMessage: e.message ?? 'macOS 组合写入实验失败。',
      );
    } on MissingPluginException {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.macExperimentalFileAndRawGif,
        errorCode: 'missing_plugin',
        errorMessage: '当前平台未注册 com.memesync/clipboard 原生桥接。',
      );
    }
  }

  /// iOS fallback path: opens the native system Share Sheet (`UIActivityViewController`)
  /// with the local `.gif` file URL. Does NOT save back to Photos.
  Future<ClipboardOperationResult> shareGifFile({
    required String filePath,
    String? expectedSha256,
  }) async {
    final preflight = await _validateFilePreflight(
      filePath: filePath,
      expectedSha256: expectedSha256,
      mode: ClipboardActionMode.iosSystemShare,
    );
    if (preflight.failure != null) {
      return preflight.failure!;
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'shareGifFile',
        <String, dynamic>{'filePath': filePath},
      );
      return _parseWriteResponse(
        raw: raw,
        mode: ClipboardActionMode.iosSystemShare,
        bytesProcessed: preflight.inspection!.byteSize,
        sha256Hex: preflight.inspection!.sha256Hex,
        successNotice: Platform.isAndroid
            ? '已调起 Android 系统分享面板传递原始 GIF 文件。'
            : '已调起 iOS 系统分享面板传递原始 GIF 文件。',
      );
    } on PlatformException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.iosSystemShare,
        errorCode: e.code,
        errorMessage: e.message ?? '调起系统分享失败。',
      );
    } on MissingPluginException {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.iosSystemShare,
        errorCode: 'missing_plugin',
        errorMessage: '当前平台未注册 com.memesync/clipboard 原生桥接。',
      );
    }
  }

  /// Android SAF export path: opens `ACTION_CREATE_DOCUMENT` (`image/gif`)
  /// and writes the verified unmodified GIF bytes to the user-chosen location.
  Future<ClipboardOperationResult> saveGifFileAndroid({
    required String sourcePath,
    required String suggestedName,
    String? expectedSha256,
  }) async {
    final preflight = await _validateFilePreflight(
      filePath: sourcePath,
      expectedSha256: expectedSha256,
      mode: ClipboardActionMode.fileReference,
    );
    if (preflight.failure != null) {
      return preflight.failure!;
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'saveGifFile',
        <String, dynamic>{
          'sourcePath': sourcePath,
          'suggestedName': suggestedName,
        },
      );
      if (raw == null) {
        return const ClipboardOperationResult(
          ok: false,
          mode: ClipboardActionMode.fileReference,
          errorCode: 'null_response',
          errorMessage: '导出原图返回空响应。',
        );
      }
      if (raw['cancelled'] == true) {
        return const ClipboardOperationResult(
          ok: false,
          mode: ClipboardActionMode.fileReference,
          errorCode: 'cancelled',
          errorMessage: '已取消导出。',
        );
      }
      return _parseWriteResponse(
        raw: raw,
        mode: ClipboardActionMode.fileReference,
        bytesProcessed: preflight.inspection!.byteSize,
        sha256Hex: preflight.inspection!.sha256Hex,
        successNotice: '原图已导出并校验 SHA-256 一致：$suggestedName',
      );
    } on PlatformException catch (e) {
      return ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.fileReference,
        errorCode: e.code,
        errorMessage: e.message ?? '导出原始 GIF 失败。',
      );
    } on MissingPluginException {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.fileReference,
        errorCode: 'missing_plugin',
        errorMessage: '当前平台未注册 com.memesync/clipboard 原生桥接。',
      );
    }
  }

  /// Lists clipboard format/UTI names currently present on the OS clipboard.
  Future<List<String>> listClipboardFormats() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>(
        'listClipboardTypes',
      );
      return (raw ?? const []).map((e) => e.toString()).toList(growable: false);
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// Copies a plain-text kaomoji (颜文字). Explicitly labeled separately from GIF.
  Future<ClipboardOperationResult> copyPlainTextKaomoji(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return const ClipboardOperationResult(
        ok: false,
        mode: ClipboardActionMode.plainTextKaomoji,
        errorCode: 'empty_kaomoji',
        errorMessage: '颜文字内容为空。',
      );
    }
    await Clipboard.setData(ClipboardData(text: trimmed));
    return ClipboardOperationResult(
      ok: true,
      mode: ClipboardActionMode.plainTextKaomoji,
      formatUsed: 'text/plain',
      bytesProcessed: trimmed.codeUnits.length,
      notice: '已复制颜文字纯文本：$trimmed',
    );
  }

  Future<({Uint8List? bytes, GifInspectionResult? inspection, ClipboardOperationResult? failure})>
      _validateFilePreflight({
    required String filePath,
    required String? expectedSha256,
    required ClipboardActionMode mode,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return (
        bytes: null,
        inspection: null,
        failure: ClipboardOperationResult(
          ok: false,
          mode: mode,
          errorCode: 'file_not_found',
          errorMessage: '目标文件不存在：$filePath',
        ),
      );
    }

    final bytes = await file.readAsBytes();
    final inspection = GifValidator.inspect(bytes);
    if (!inspection.isValid) {
      return (
        bytes: null,
        inspection: null,
        failure: ClipboardOperationResult(
          ok: false,
          mode: mode,
          bytesProcessed: inspection.byteSize,
          sha256Hex: inspection.sha256Hex,
          errorCode: 'invalid_gif_${inspection.error?.name ?? 'unknown'}',
          errorMessage: inspection.errorMessage ?? 'GIF 校验失败。',
        ),
      );
    }

    if (expectedSha256 != null &&
        inspection.sha256Hex.toLowerCase() != expectedSha256.toLowerCase()) {
      return (
        bytes: null,
        inspection: null,
        failure: ClipboardOperationResult(
          ok: false,
          mode: mode,
          bytesProcessed: inspection.byteSize,
          sha256Hex: inspection.sha256Hex,
          errorCode: 'hash_mismatch',
          errorMessage:
              '操作前 SHA-256 不匹配：期望 $expectedSha256，实际 ${inspection.sha256Hex}。',
        ),
      );
    }

    return (bytes: bytes, inspection: inspection, failure: null);
  }

  ClipboardOperationResult _parseWriteResponse({
    required Map<String, dynamic>? raw,
    required ClipboardActionMode mode,
    required int bytesProcessed,
    required String sha256Hex,
    required String successNotice,
  }) {
    if (raw == null) {
      return ClipboardOperationResult(
        ok: false,
        mode: mode,
        bytesProcessed: bytesProcessed,
        sha256Hex: sha256Hex,
        errorCode: 'null_response',
        errorMessage: '原生桥接返回空响应。',
      );
    }
    final ok = raw['ok'] == true;
    if (!ok) {
      return ClipboardOperationResult(
        ok: false,
        mode: mode,
        bytesProcessed: bytesProcessed,
        sha256Hex: sha256Hex,
        formatUsed: raw['formatUsed']?.toString(),
        errorCode: raw['errorCode']?.toString() ?? 'native_failed',
        errorMessage: raw['errorMessage']?.toString() ?? '原生操作失败。',
      );
    }
    return ClipboardOperationResult(
      ok: true,
      mode: mode,
      formatUsed: raw['formatUsed']?.toString(),
      bytesProcessed: (raw['bytesWritten'] as int?) ?? bytesProcessed,
      sha256Hex: sha256Hex,
      notice: raw['notice']?.toString() ?? successNotice,
    );
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
