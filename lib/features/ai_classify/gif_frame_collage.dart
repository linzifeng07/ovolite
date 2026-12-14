import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Builds a compact visual payload from raw GIF bytes for Vision LLM analysis.
///
/// - When [use4FrameCollage] is true and the GIF has multiple frames, extracts
///   up to 4 chronological keyframes (`0%`, `33%`, `66%`, `95%`) and renders
///   them into a clean 2×2 PNG storyboard so the model understands motion,
///   punchlines, and mid/late-frame subtitles in one low-cost image call.
/// - For single-frame GIFs or when [use4FrameCollage] is false, renders a
///   single crisp PNG frame bounded by [canvasEdge].
Future<Uint8List?> buildGifVisionInputPng(
  Uint8List gifBytes, {
  bool use4FrameCollage = true,
  int canvasEdge = 512,
}) async {
  ui.Codec? codec;
  final List<ui.Image> decodedFrames = <ui.Image>[];
  ui.Image? composedImage;

  try {
    codec = await ui.instantiateImageCodec(gifBytes);
    final totalFrames = codec.frameCount;
    if (totalFrames <= 0) return null;

    final targetIndices = _selectKeyframeIndices(
      totalFrames: totalFrames,
      want4Frame: use4FrameCollage,
    );
    final indexSet = targetIndices.toSet();
    final maxNeeded = targetIndices.reduce(math.max);

    for (var i = 0; i <= maxNeeded; i++) {
      final frame = await codec.getNextFrame();
      if (indexSet.contains(i)) {
        decodedFrames.add(frame.image);
      } else {
        frame.image.dispose();
      }
    }

    if (decodedFrames.isEmpty) return null;

    if (decodedFrames.length == 1) {
      composedImage = await _renderSingleFrame(
        decodedFrames.first,
        maxEdge: canvasEdge,
      );
    } else {
      composedImage = await _render2x2Collage(
        decodedFrames,
        canvasEdge: canvasEdge,
      );
    }

    final byteData = await composedImage.toByteData(
      format: ui.ImageByteFormat.png,
    );
    return byteData?.buffer.asUint8List();
  } catch (_) {
    return null;
  } finally {
    composedImage?.dispose();
    for (final img in decodedFrames) {
      img.dispose();
    }
    codec?.dispose();
  }
}

List<int> _selectKeyframeIndices({
  required int totalFrames,
  required bool want4Frame,
}) {
  if (!want4Frame || totalFrames <= 1) return const <int>[0];
  if (totalFrames <= 4) {
    return List<int>.generate(totalFrames, (i) => i);
  }
  final last = totalFrames - 1;
  return <int>[
    0,
    (last * 0.33).round(),
    (last * 0.66).round(),
    last,
  ];
}

Future<ui.Image> _renderSingleFrame(
  ui.Image source, {
  required int maxEdge,
}) async {
  final srcW = source.width.toDouble();
  final srcH = source.height.toDouble();
  final scale = math.min(1.0, maxEdge / math.max(srcW, srcH));
  final outW = math.max(1, (srcW * scale).round());
  final outH = math.max(1, (srcH * scale).round());

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFAF7F2),
  );
  canvas.drawImageRect(
    source,
    ui.Rect.fromLTWH(0, 0, srcW, srcH),
    ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(outW, outH);
  } finally {
    picture.dispose();
  }
}

Future<ui.Image> _render2x2Collage(
  List<ui.Image> frames, {
  required int canvasEdge,
}) async {
  final size = canvasEdge.toDouble();
  final half = size / 2.0;

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);

  // Warm neutral backdrop so transparent GIFs remain clearly legible
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, size, size),
    ui.Paint()..color = const ui.Color(0xFFF4F0E8),
  );

  final imagePaint = ui.Paint()..filterQuality = ui.FilterQuality.medium;
  const padding = 4.0;

  for (var idx = 0; idx < math.min(4, frames.length); idx++) {
    final img = frames[idx];
    final col = idx % 2;
    final row = idx ~/ 2;
    final cellRect = ui.Rect.fromLTWH(
      col * half + padding,
      row * half + padding,
      half - padding * 2,
      half - padding * 2,
    );

    final srcW = img.width.toDouble();
    final srcH = img.height.toDouble();
    final scale = math.min(cellRect.width / srcW, cellRect.height / srcH);
    final drawW = srcW * scale;
    final drawH = srcH * scale;
    final dstRect = ui.Rect.fromLTWH(
      cellRect.left + (cellRect.width - drawW) / 2,
      cellRect.top + (cellRect.height - drawH) / 2,
      drawW,
      drawH,
    );

    canvas.drawImageRect(
      img,
      ui.Rect.fromLTWH(0, 0, srcW, srcH),
      dstRect,
      imagePaint,
    );
  }

  // Subtle cross divider between the 4 storyboard panels
  final dividerPaint = ui.Paint()
    ..color = const ui.Color(0xFFD0C8BC)
    ..strokeWidth = 1.5;
  canvas.drawLine(ui.Offset(half, 0), ui.Offset(half, size), dividerPaint);
  canvas.drawLine(ui.Offset(0, half), ui.Offset(size, half), dividerPaint);

  final picture = recorder.endRecording();
  try {
    return await picture.toImage(canvasEdge, canvasEdge);
  } finally {
    picture.dispose();
  }
}
