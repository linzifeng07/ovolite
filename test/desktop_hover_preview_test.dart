import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memesync/app/theme.dart';
import 'package:memesync/core/models/meme_item.dart';
import 'package:memesync/features/library/widgets/desktop_hover_preview.dart';
import 'package:memesync/features/library/widgets/meme_card.dart';

MemeRecord _gifMeme({
  required String id,
  required String title,
  String category = '猫猫',
  List<String> tags = const ['可爱', '动图'],
  int width = 480,
  int height = 360,
}) {
  final now = DateTime.now().toUtc();
  return MemeRecord(
    id: id,
    itemType: MemeItemType.gif,
    sha256: id.padRight(64, 'a').substring(0, 64),
    byteSize: 256 * 1024,
    width: width,
    height: height,
    frameCount: 16,
    hasTransparency: false,
    title: title,
    category: category,
    tags: tags,
    isFavorite: true,
    revision: 1,
    createdAt: now,
    updatedAt: now,
    localModifiedAt: now,
    syncState: MemeSyncState.synced,
    downloadState: MemeDownloadState.cached,
  );
}

MemeRecord _kaomojiMeme({required String id, required String title}) {
  final now = DateTime.now().toUtc();
  return MemeRecord(
    id: id,
    itemType: MemeItemType.kaomoji,
    textContent: '₌᳐⦁֊⦁₌᳐',
    sha256: id.padRight(64, 'b').substring(0, 64),
    byteSize: 16,
    title: title,
    category: '',
    tags: const [],
    isFavorite: false,
    revision: 1,
    createdAt: now,
    updatedAt: now,
    localModifiedAt: now,
    syncState: MemeSyncState.synced,
    downloadState: MemeDownloadState.cached,
  );
}

void main() {
  group('Smart side popover placement geometry', () {
    test('places popover on right by default without overlapping anchor', () {
      const anchor = Rect.fromLTWH(300, 320, 180, 180);
      const viewport = Size(1280, 820);
      const popover = Size(320, 340);

      final result = computeSmartPopoverRect(
        anchorRect: anchor,
        viewportSize: viewport,
        popoverSize: popover,
      );

      expect(result.placedOnRight, isTrue);
      expect(result.rect.left, greaterThan(anchor.right));
      expect(result.rect.right, lessThanOrEqualTo(viewport.width - 16));
      expect(result.rect.overlaps(anchor), isFalse);
    });

    test('flips cleanly to left side near right window edge and clamps vertically', () {
      const anchor = Rect.fromLTWH(1060, 660, 180, 180);
      const viewport = Size(1280, 820);
      const popover = Size(320, 340);

      final result = computeSmartPopoverRect(
        anchorRect: anchor,
        viewportSize: viewport,
        popoverSize: popover,
      );

      expect(result.placedOnRight, isFalse);
      expect(result.rect.right, lessThan(anchor.left));
      expect(result.rect.bottom, lessThanOrEqualTo(viewport.height - 16));
      expect(result.rect.overlaps(anchor), isFalse);
    });
  });

  group('DesktopHoverPreviewController & Overlay interactions', () {
    testWidgets('waits 280ms on first hover, warm-switches adjacent card immediately, and click passes through', (tester) async {
      final ctrl = DesktopHoverPreviewController();
      addTearDown(ctrl.dispose);

      final meme1 = _gifMeme(id: 'm1', title: '委屈小猫点头');
      final meme2 = _kaomojiMeme(id: 'm2', title: '小猫咪颜文字');
      int tapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: MemeSyncTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 1100,
              height: 720,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 80,
                    top: 120,
                    width: 180,
                    height: 180,
                    child: MemeCard(
                      meme: meme1,
                      thumbFile: null,
                      originalFile: null,
                      borderRadius: 18,
                      desktopHoverPreviewController: ctrl,
                      onTap: () => tapCount++,
                      onSecondaryAction: (_) {},
                      onToggleFavorite: () {},
                      onOpenDetail: () {},
                    ),
                  ),
                  Positioned(
                    left: 274,
                    top: 120,
                    width: 180,
                    height: 180,
                    child: MemeCard(
                      meme: meme2,
                      thumbFile: null,
                      originalFile: null,
                      borderRadius: 18,
                      desktopHoverPreviewController: ctrl,
                      onTap: () {},
                      onSecondaryAction: (_) {},
                      onToggleFavorite: () {},
                      onOpenDetail: () {},
                    ),
                  ),
                  DesktopHoverPreviewOverlay(controller: ctrl),
                ],
              ),
            ),
          ),
        ),
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      // Move onto card 1 -> must NOT appear immediately before 280ms delay
      await mouse.moveTo(const Offset(170, 210));
      await tester.pump(const Duration(milliseconds: 120));
      expect(ctrl.isVisible, isFalse);

      // After 280ms hover delay -> enlarged side preview appears!
      await tester.pump(const Duration(milliseconds: 220));
      expect(ctrl.isVisible, isTrue);
      expect(ctrl.activeMemeId, 'm1');
      expect(find.byKey(const ValueKey('desktop_hover_preview_card')), findsOneWidget);
      expect(find.text('委屈小猫点头'), findsWidgets);
      expect(find.text('480×360 · 256 KB'), findsOneWidget);

      // Glide onto adjacent card 2 -> switches immediately with 0ms delay!
      await mouse.moveTo(const Offset(360, 210));
      await tester.pump(const Duration(milliseconds: 20));
      expect(ctrl.isVisible, isTrue);
      expect(ctrl.activeMemeId, 'm2');
      expect(find.text('₌᳐⦁֊⦁₌᳐'), findsWidgets);

      // Move back to card 1 and click -> click passes through & dismisses preview
      await mouse.moveTo(const Offset(170, 210));
      await tester.pump(const Duration(milliseconds: 20));
      expect(ctrl.activeMemeId, 'm1');

      await tester.tapAt(const Offset(170, 210));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tapCount, 1);
      expect(ctrl.isVisible, isFalse);
    });

    testWidgets('cancels pending preview if mouse leaves before 280ms & respects disabled switch', (tester) async {
      final ctrl = DesktopHoverPreviewController();
      addTearDown(ctrl.dispose);

      final meme = _gifMeme(id: 'm3', title: '一闪而过', category: '', tags: const []);
      ctrl.onCardEnter(
        meme: meme,
        thumbFile: null,
        originalFile: null,
        anchorGlobalRect: const Rect.fromLTWH(100, 100, 180, 180),
      );
      await tester.pump(const Duration(milliseconds: 100));
      ctrl.onCardExit('m3');
      await tester.pump(const Duration(milliseconds: 300));
      expect(ctrl.isVisible, isFalse);

      // Disabling blocks future previews cleanly
      ctrl.setEnabled(false);
      ctrl.onCardEnter(
        meme: meme,
        thumbFile: null,
        originalFile: null,
        anchorGlobalRect: const Rect.fromLTWH(100, 100, 180, 180),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(ctrl.isVisible, isFalse);
    });
  });
}
