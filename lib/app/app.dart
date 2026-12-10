import 'package:material_ui/material_ui.dart';

import '../features/clipboard_poc/clipboard_poc_page.dart';

class MemeSyncPocApp extends StatelessWidget {
  const MemeSyncPocApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MemeSync Stage 0 — GIF Clipboard PoC',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1D4ED8),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      home: const ClipboardPocPage(),
    );
  }
}
