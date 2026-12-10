import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models/meme_item.dart';
import '../features/library/library_page.dart';
import 'providers.dart';
import 'theme.dart';

class MemeSyncApp extends ConsumerWidget {
  const MemeSyncApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themePref = ref.watch(themePreferenceProvider);

    final themeMode = switch (themePref) {
      AppThemePreference.dark => ThemeMode.dark,
      AppThemePreference.light => ThemeMode.light,
      AppThemePreference.system => ThemeMode.system,
    };

    return MaterialApp(
      title: 'MemeSync',
      debugShowCheckedModeBanner: false,
      theme: MemeSyncTheme.light(),
      darkTheme: MemeSyncTheme.dark(),
      themeMode: themeMode,
      home: const LibraryPage(),
    );
  }
}
