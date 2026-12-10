import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Security and performance guardrails defined in MemeSync technical spec.
class GifLimits {
  const GifLimits._();

  static const int maxByteSize = 20 * 1024 * 1024; // 20 MiB
  static const int maxDimension = 2048; // longest edge in px
  static const int maxFrameCount = 500;
  static const int maxTotalDecodedPixels = 100000000; // 100,000,000 px
}

enum GifValidationError {
  emptyFile,
  exceedsMaxSize,
  invalidSignature,
  invalidDimensions,
  exceedsMaxDimensions,
  exceedsMaxFrames,
  exceedsPixelBudget,
  corruptedStructure,
  noFrames,
}

class GifInspectionResult {
  const GifInspectionResult._({
    required this.isValid,
    required this.byteSize,
    required this.sha256Hex,
    this.gifVersion,
    this.width,
    this.height,
    this.frameCount,
    this.totalDecodedPixels,
    this.hasTransparency = false,
    this.error,
    this.errorMessage,
  });

  factory GifInspectionResult.valid({
    required int byteSize,
    required String sha256Hex,
    required String gifVersion,
    required int width,
    required int height,
    required int frameCount,
    required int totalDecodedPixels,
    required bool hasTransparency,
  }) {
    return GifInspectionResult._(
      isValid: true,
      byteSize: byteSize,
      sha256Hex: sha256Hex,
      gifVersion: gifVersion,
      width: width,
      height: height,
      frameCount: frameCount,
      totalDecodedPixels: totalDecodedPixels,
      hasTransparency: hasTransparency,
    );
  }

  factory GifInspectionResult.invalid({
    required int byteSize,
    required String sha256Hex,
    required GifValidationError error,
    required String errorMessage,
  }) {
    return GifInspectionResult._(
      isValid: false,
      byteSize: byteSize,
      sha256Hex: sha256Hex,
      error: error,
      errorMessage: errorMessage,
    );
  }

  final bool isValid;
  final int byteSize;
  final String sha256Hex;
  final String? gifVersion;
  final int? width;
  final int? height;
  final int? frameCount;
  final int? totalDecodedPixels;
  final bool hasTransparency;
  final GifValidationError? error;
  final String? errorMessage;
}

/// Computes lowercase hex SHA-256 of raw bytes without modifying them.
String computeSha256Hex(Uint8List bytes) => sha256.convert(bytes).toString();

/// Inspects and validates raw GIF bytes without full pixel decompression.
///
/// Enforces signature, block integrity, size, dimension, frame count, and
/// total decoded pixel budget before any decoding or clipboard write occurs.
class GifValidator {
  const GifValidator._();

  static GifInspectionResult inspect(Uint8List bytes) {
    final byteSize = bytes.length;
    final digest = computeSha256Hex(bytes);

    if (byteSize == 0) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.emptyFile,
        errorMessage: '文件为空（0 字节），无法作为 GIF 处理。',
      );
    }

    if (byteSize > GifLimits.maxByteSize) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.exceedsMaxSize,
        errorMessage:
            '文件大小超过上限：${(byteSize / (1024 * 1024)).toStringAsFixed(2)} MiB（上限 20 MiB）。',
      );
    }

    // Header (6 bytes) + Logical Screen Descriptor (7 bytes) = 13 bytes minimum.
    if (byteSize < 14) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.invalidSignature,
        errorMessage: '文件过短，不是合法的 GIF 文件。',
      );
    }

    final header = String.fromCharCodes(bytes.sublist(0, 6));
    if (header != 'GIF87a' && header != 'GIF89a') {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.invalidSignature,
        errorMessage: '文件头签名非法（期望 GIF87a 或 GIF89a，请勿使用伪造扩展名文件）。',
      );
    }

    final width = bytes[6] | (bytes[7] << 8);
    final height = bytes[8] | (bytes[9] << 8);
    final packedLsd = bytes[10];

    if (width <= 0 || height <= 0) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.invalidDimensions,
        errorMessage: 'GIF 画布尺寸非法（${width}x$height）。',
      );
    }

    if (width > GifLimits.maxDimension || height > GifLimits.maxDimension) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.exceedsMaxDimensions,
        errorMessage:
            'GIF 尺寸超过上限（${width}x$height，最长边上限 ${GifLimits.maxDimension}px）。',
      );
    }

    var offset = 13;

    // Global Color Table
    final hasGct = (packedLsd & 0x80) != 0;
    if (hasGct) {
      final gctSize = 3 * (1 << ((packedLsd & 0x07) + 1));
      if (offset + gctSize > byteSize) {
        return GifInspectionResult.invalid(
          byteSize: byteSize,
          sha256Hex: digest,
          error: GifValidationError.corruptedStructure,
          errorMessage: 'GIF 全局调色板数据截断（偏移 $offset）。',
        );
      }
      offset += gctSize;
    }

    var frameCount = 0;
    var hasTransparency = false;
    var sawTrailer = false;

    while (offset < byteSize) {
      final blockId = bytes[offset++];

      if (blockId == 0x3B) {
        // GIF Trailer
        sawTrailer = true;
        break;
      }

      if (blockId == 0x21) {
        // Extension Introducer
        if (offset >= byteSize) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.corruptedStructure,
            errorMessage: 'GIF 扩展块意外截断（偏移 $offset）。',
          );
        }
        final label = bytes[offset++];

        if (label == 0xF9) {
          // Graphic Control Extension: blockSize(1) + packed(1) + delay(2) + transIdx(1) + terminator(1)
          if (offset + 6 > byteSize) {
            return GifInspectionResult.invalid(
              byteSize: byteSize,
              sha256Hex: digest,
              error: GifValidationError.corruptedStructure,
              errorMessage: 'GIF 图形控制扩展块截断（偏移 $offset）。',
            );
          }
          final gceSize = bytes[offset];
          if (gceSize != 4) {
            return GifInspectionResult.invalid(
              byteSize: byteSize,
              sha256Hex: digest,
              error: GifValidationError.corruptedStructure,
              errorMessage: 'GIF 图形控制扩展块长度非法（$gceSize）。',
            );
          }
          final gcePacked = bytes[offset + 1];
          if ((gcePacked & 0x01) != 0) {
            hasTransparency = true;
          }
          offset += 1 + gceSize;
          if (offset >= byteSize || bytes[offset] != 0x00) {
            return GifInspectionResult.invalid(
              byteSize: byteSize,
              sha256Hex: digest,
              error: GifValidationError.corruptedStructure,
              errorMessage: 'GIF 图形控制扩展块缺少终止符（偏移 $offset）。',
            );
          }
          offset += 1;
        } else {
          // Application / Comment / Plain Text / unknown extension: skip sub-blocks
          final nextOffset = _skipSubBlocks(bytes, offset);
          if (nextOffset == null) {
            return GifInspectionResult.invalid(
              byteSize: byteSize,
              sha256Hex: digest,
              error: GifValidationError.corruptedStructure,
              errorMessage: 'GIF 扩展子块截断（偏移 $offset）。',
            );
          }
          offset = nextOffset;
        }
      } else if (blockId == 0x2C) {
        // Image Descriptor (9 bytes following 0x2C)
        if (offset + 9 > byteSize) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.corruptedStructure,
            errorMessage: 'GIF 图像描述块截断（偏移 $offset）。',
          );
        }

        final frameWidth = bytes[offset + 4] | (bytes[offset + 5] << 8);
        final frameHeight = bytes[offset + 6] | (bytes[offset + 7] << 8);
        final packedImg = bytes[offset + 8];
        offset += 9;

        if (frameWidth <= 0 || frameHeight <= 0) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.invalidDimensions,
            errorMessage: 'GIF 第 ${frameCount + 1} 帧尺寸非法（${frameWidth}x$frameHeight）。',
          );
        }

        if (frameWidth > GifLimits.maxDimension ||
            frameHeight > GifLimits.maxDimension) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.exceedsMaxDimensions,
            errorMessage:
                'GIF 第 ${frameCount + 1} 帧尺寸超过上限（${frameWidth}x$frameHeight）。',
          );
        }

        // Local Color Table
        final hasLct = (packedImg & 0x80) != 0;
        if (hasLct) {
          final lctSize = 3 * (1 << ((packedImg & 0x07) + 1));
          if (offset + lctSize > byteSize) {
            return GifInspectionResult.invalid(
              byteSize: byteSize,
              sha256Hex: digest,
              error: GifValidationError.corruptedStructure,
              errorMessage: 'GIF 局部调色板截断（偏移 $offset）。',
            );
          }
          offset += lctSize;
        }

        // LZW Minimum Code Size
        if (offset >= byteSize) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.corruptedStructure,
            errorMessage: 'GIF 缺少 LZW 编码数据（偏移 $offset）。',
          );
        }
        final lzwMinCodeSize = bytes[offset++];
        if (lzwMinCodeSize < 2 || lzwMinCodeSize > 8) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.corruptedStructure,
            errorMessage: 'GIF LZW 最小码长非法（$lzwMinCodeSize）。',
          );
        }

        final nextOffset = _skipSubBlocks(bytes, offset);
        if (nextOffset == null) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.corruptedStructure,
            errorMessage: 'GIF 帧图像数据截断（第 ${frameCount + 1} 帧）。',
          );
        }
        offset = nextOffset;

        frameCount += 1;
        if (frameCount > GifLimits.maxFrameCount) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.exceedsMaxFrames,
            errorMessage: 'GIF 帧数超过上限（超过 ${GifLimits.maxFrameCount} 帧）。',
          );
        }

        final totalPixels = width * height * frameCount;
        if (totalPixels > GifLimits.maxTotalDecodedPixels) {
          return GifInspectionResult.invalid(
            byteSize: byteSize,
            sha256Hex: digest,
            error: GifValidationError.exceedsPixelBudget,
            errorMessage:
                'GIF 总解码像素超过预算（$totalPixels > ${GifLimits.maxTotalDecodedPixels}）。',
          );
        }
      } else {
        return GifInspectionResult.invalid(
          byteSize: byteSize,
          sha256Hex: digest,
          error: GifValidationError.corruptedStructure,
          errorMessage:
              'GIF 包含未知或损坏的数据块标识 0x${blockId.toRadixString(16)}（偏移 ${offset - 1}）。',
        );
      }
    }

    if (frameCount == 0) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.noFrames,
        errorMessage: 'GIF 不包含任何有效图像帧。',
      );
    }

    if (!sawTrailer) {
      return GifInspectionResult.invalid(
        byteSize: byteSize,
        sha256Hex: digest,
        error: GifValidationError.corruptedStructure,
        errorMessage: 'GIF 文件缺少结束标记（0x3B），文件可能已截断。',
      );
    }

    return GifInspectionResult.valid(
      byteSize: byteSize,
      sha256Hex: digest,
      gifVersion: header,
      width: width,
      height: height,
      frameCount: frameCount,
      totalDecodedPixels: width * height * frameCount,
      hasTransparency: hasTransparency,
    );
  }

  static int? _skipSubBlocks(Uint8List bytes, int offset) {
    final len = bytes.length;
    var cursor = offset;
    while (cursor < len) {
      final subSize = bytes[cursor++];
      if (subSize == 0) {
        return cursor;
      }
      if (cursor + subSize > len) {
        return null;
      }
      cursor += subSize;
    }
    return null;
  }
}
