import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memesync/core/clipboard/gif_clipboard.dart';
import 'package:memesync/core/gif/gif_validator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(GifClipboard.channelName);
  late GifClipboard clipboard;
  late Uint8List validGifBytes;
  late String validGifSha256;

  setUp(() {
    clipboard = GifClipboard(channel: channel);
    validGifBytes = File('assets/test_fixtures/sample_multiframe.gif').readAsBytesSync();
    validGifSha256 = computeSha256Hex(validGifBytes);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('rejects corrupted GIF before invoking native clipboard bridge', () async {
    var nativeCalled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      nativeCalled = true;
      return {'ok': true};
    });

    final corrupted = File('assets/test_fixtures/sample_corrupted.gif').readAsBytesSync();
    final res = await clipboard.copyGifBytes(bytes: corrupted);

    expect(res.ok, isFalse);
    expect(res.errorCode, 'invalid_gif_invalidSignature');
    expect(nativeCalled, isFalse);
  });

  test('rejects SHA-256 mismatch before invoking native bridge', () async {
    var nativeCalled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      nativeCalled = true;
      return {'ok': true};
    });

    final res = await clipboard.copyGifBytes(
      bytes: validGifBytes,
      expectedSha256: '0' * 64,
    );

    expect(res.ok, isFalse);
    expect(res.errorCode, 'hash_mismatch');
    expect(nativeCalled, isFalse);
  });

  test('writes unmodified GIF bytes and verifies round-trip SHA-256 match', () async {
    Uint8List? storedBytes;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'copyGifBytes') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        storedBytes = args['bytes'] as Uint8List;
        return {
          'ok': true,
          'formatUsed': 'com.compuserve.gif',
          'bytesWritten': storedBytes!.length,
        };
      }
      if (call.method == 'readGifBytes') {
        return {
          'ok': true,
          'formatFound': 'com.compuserve.gif',
          'bytes': storedBytes,
          'availableFormats': ['com.compuserve.gif'],
        };
      }
      return null;
    });

    final writeRes = await clipboard.copyGifBytes(
      bytes: validGifBytes,
      expectedSha256: validGifSha256,
    );
    expect(writeRes.ok, isTrue);
    expect(writeRes.formatUsed, 'com.compuserve.gif');
    expect(writeRes.bytesProcessed, validGifBytes.length);

    final readRes = await clipboard.readAndVerifyGifBytes(
      expectedSha256: validGifSha256,
      expectedBytes: validGifBytes,
    );
    expect(readRes.ok, isTrue);
    expect(readRes.sha256Hex, validGifSha256);
    expect(readRes.matchesExpectedHash, isTrue);
    expect(readRes.matchesExpectedBytes, isTrue);
  });

  test('detects byte tampering on clipboard read-back', () async {
    final tampered = Uint8List.fromList(validGifBytes);
    tampered[tampered.length - 2] ^= 0xFF;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readGifBytes') {
        return {
          'ok': true,
          'formatFound': 'com.compuserve.gif',
          'bytes': tampered,
          'availableFormats': ['com.compuserve.gif'],
        };
      }
      return null;
    });

    final readRes = await clipboard.readAndVerifyGifBytes(
      expectedSha256: validGifSha256,
      expectedBytes: validGifBytes,
    );
    expect(readRes.ok, isTrue);
    expect(readRes.matchesExpectedHash, isFalse);
    expect(readRes.matchesExpectedBytes, isFalse);
  });

  test('surfaces clipboard_busy error visibly without faking success', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      return {
        'ok': false,
        'errorCode': 'clipboard_busy',
        'errorMessage': 'Clipboard is busy.',
      };
    });

    final res = await clipboard.copyGifBytes(bytes: validGifBytes);
    expect(res.ok, isFalse);
    expect(res.errorCode, 'clipboard_busy');
    expect(res.errorMessage, contains('busy'));
  });
}
