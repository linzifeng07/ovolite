import 'dart:async';

import 'package:flutter/services.dart';

class DroppedGifFile {
  const DroppedGifFile({
    required this.path,
    required this.name,
    required this.deleteAfterImport,
  });

  final String path;
  final String name;
  final bool deleteAfterImport;
}

class DragDropPayload {
  const DragDropPayload({
    required this.files,
    this.skippedNonGifCount = 0,
    this.failedMessages = const [],
  });

  final List<DroppedGifFile> files;
  final int skippedNonGifCount;
  final List<String> failedMessages;
}

/// Receives native drag-and-drop GIF import events from macOS, iOS, and Windows.
class DragDropImporter {
  DragDropImporter._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const String channelName = 'com.memesync/drag_drop';
  static final DragDropImporter instance = DragDropImporter._();

  final MethodChannel _channel = const MethodChannel(channelName);
  final StreamController<bool> _draggingCtrl = StreamController<bool>.broadcast();
  final StreamController<DragDropPayload> _dropCtrl =
      StreamController<DragDropPayload>.broadcast();

  Stream<bool> get draggingStream => _draggingCtrl.stream;
  Stream<DragDropPayload> get dropStream => _dropCtrl.stream;

  /// Signals to native hosts (especially iOS UIScene) that Flutter is ready to
  /// receive drop events and ensures `UIDropInteraction` is attached.
  Future<void> attach() async {
    try {
      await _channel.invokeMethod<void>('attachDropTarget');
    } on MissingPluginException {
      // Headless tests or platform without drag-drop plugin.
    } on PlatformException {
      // Non-fatal.
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onDragEntered':
        _draggingCtrl.add(true);
      case 'onDragExited':
        _draggingCtrl.add(false);
      case 'onDropFiles':
        _draggingCtrl.add(false);
        final map = call.arguments is Map
            ? Map<String, dynamic>.from(call.arguments as Map)
            : <String, dynamic>{};
        final rawFiles = map['files'] as List<dynamic>? ?? const [];
        final files = <DroppedGifFile>[];
        for (final entry in rawFiles) {
          if (entry is Map) {
            final path = entry['path']?.toString() ?? '';
            final name = entry['name']?.toString() ?? 'dropped.gif';
            final deleteAfter = entry['deleteAfterImport'] == true;
            if (path.isNotEmpty) {
              files.add(
                DroppedGifFile(
                  path: path,
                  name: name,
                  deleteAfterImport: deleteAfter,
                ),
              );
            }
          }
        }
        final skipped = (map['skippedNonGifCount'] as int?) ?? 0;
        final failed = (map['failedMessages'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(growable: false);
        _dropCtrl.add(
          DragDropPayload(
            files: files,
            skippedNonGifCount: skipped,
            failedMessages: failed,
          ),
        );
    }
    return null;
  }
}
