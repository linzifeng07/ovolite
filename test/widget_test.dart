import 'package:flutter_test/flutter_test.dart';
import 'package:memesync/app/app.dart';

void main() {
  testWidgets('MemeSync Stage 0 PoC renders main controls', (tester) async {
    await tester.pumpWidget(const MemeSyncPocApp());

    expect(find.text('MemeSync · 阶段 0 剪贴板技术验证'), findsOneWidget);
    expect(find.text('从本地文件选择 GIF'), findsOneWidget);
    expect(find.text('读取剪贴板并比对 SHA-256'), findsOneWidget);
  });
}
