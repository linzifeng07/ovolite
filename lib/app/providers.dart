import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/clipboard/gif_clipboard.dart';
import '../core/database/app_database.dart';
import '../core/gif/gif_thumbnailer.dart';
import '../core/models/meme_item.dart';
import '../core/platform/windows_autostart.dart';
import '../core/storage/account_storage.dart';
import '../core/storage/backup_service.dart';
import '../core/storage/ios_photos_picker.dart';
import '../features/auth/cloud_auth_controller.dart';
import '../features/library/library_service.dart';
import '../features/library/widgets/brand_logo.dart';

const String _kPrefTheme = 'app_theme_mode';
const String _kPrefDesktopCopyMode = 'desktop_copy_mode';
const String _kPrefDesktopHoverPreview = 'desktop_hover_preview_enabled';
const String _kPrefIosStickerSendMode = 'ios_imessage_sticker_mode';
const String _kPrefCustomCategories = 'custom_categories_json';

const List<String> kDefaultStarterCategories = ['猫猫', '动漫', '搞笑', '日常'];

class AppEnvironment {
  const AppEnvironment({
    required this.storage,
    required this.db,
    required this.libraryService,
    required this.initialTheme,
    required this.initialDesktopCopyMode,
    this.initialDesktopHoverPreview = true,
    this.initialIosStickerSendMode = 'sticker',
    required this.initialCategories,
  });

  final AccountStorage storage;
  final AppDatabase db;
  final LibraryService libraryService;
  final AppThemePreference initialTheme;
  final DesktopCopyMode initialDesktopCopyMode;
  final bool initialDesktopHoverPreview;
  final String initialIosStickerSendMode;
  final List<String> initialCategories;
}

/// Initializes account-isolated local storage & Drift SQLite database.
///
/// Cold-start guardrail:
/// - Waits for the fast pure-local auth bootstrap (`~10–20ms`, zero network)
///   before picking an `accountScope`, so signed-in users NEVER briefly flash
///   the legacy `local_offline` database on startup.
/// - ONLY rebuilds when `(initialized, userId)` changes — sync progress,
///   `isSyncing`, `lastSyncedAt`, and `syncError` updates never reopen SQLite.
final appEnvironmentProvider = FutureProvider<AppEnvironment>((ref) async {
  var disposed = false;
  ref.onDispose(() => disposed = true);

  final authScope = ref.watch(
    cloudAuthProvider.select((s) => (initialized: s.initialized, userId: s.userId)),
  );
  final authController = ref.read(cloudAuthProvider.notifier);

  if (!authScope.initialized) {
    await authController.waitForLocalAuthReady();
    // Yield one microtask so Riverpod's re-evaluation with `initialized == true`
    // supersedes this run cleanly without ever opening SQLite twice.
    await Future<void>.microtask(() {});
    if (disposed) {
      return Completer<AppEnvironment>().future;
    }
  }

  final resolvedAuth = ref.read(cloudAuthProvider);
  final activeUserId = resolvedAuth.userId;
  final isSignedIn = activeUserId != null && activeUserId.isNotEmpty;
  final accountScope =
      isSignedIn ? activeUserId : AccountStorage.defaultOfflineScope;

  final storage = await AccountStorage.openDefault(accountScope: accountScope);
  if (disposed) {
    return Completer<AppEnvironment>().future;
  }
  final db = AppDatabase.forFile(storage.databaseFile);

  ref.onDispose(() {
    authController.detachAccountStorage(db);
    db.close();
  });

  const thumbnailer = FlutterGifThumbnailGenerator();
  final clipboard = GifClipboard();
  final backupService = BackupService(
    db: db,
    storage: storage,
    thumbnailer: thumbnailer,
  );

  if (isSignedIn) {
    authController.attachAccountStorage(
      db: db,
      storage: storage,
      thumbnailer: thumbnailer,
    );
  }

  final service = LibraryService(
    db: db,
    storage: storage,
    thumbnailer: thumbnailer,
    clipboard: clipboard,
    backupService: backupService,
    iosPhotosPicker: IosPhotosGifPicker(),
    accountUserId: isSignedIn ? activeUserId : null,
    syncEngineGetter: () => ref.read(cloudAuthProvider.notifier).activeEngine,
    syncEngineAsyncGetter: () =>
        ref.read(cloudAuthProvider.notifier).waitForActiveEngine(),
    onMutationQueued: () {
      Future.microtask(() => ref.read(cloudAuthProvider.notifier).triggerSync());
    },
  );

  final themeRaw = await db.getPreference(_kPrefTheme);
  final copyModeRaw = await db.getPreference(_kPrefDesktopCopyMode);
  final hoverPreviewRaw = await db.getPreference(_kPrefDesktopHoverPreview);
  final iosStickerModeRaw = await db.getPreference(_kPrefIosStickerSendMode);
  final catsRaw = await db.getPreference(_kPrefCustomCategories);

  List<String> categories = kDefaultStarterCategories;
  if (catsRaw != null && catsRaw.isNotEmpty) {
    try {
      final list = jsonDecode(catsRaw);
      if (list is List) {
        categories = normalizeTags(list.map((e) => e.toString()));
      }
    } catch (_) {}
  }

  final defaultDesktopCopyMode = Platform.isMacOS
      ? DesktopCopyMode.fileReference
      : DesktopCopyMode.rawGifBytes;

  return AppEnvironment(
    storage: storage,
    db: db,
    libraryService: service,
    initialTheme: AppThemePreference.fromPref(themeRaw),
    initialDesktopCopyMode: DesktopCopyMode.fromPref(
      copyModeRaw,
      fallback: defaultDesktopCopyMode,
    ),
    initialDesktopHoverPreview: hoverPreviewRaw != 'false',
    initialIosStickerSendMode:
        iosStickerModeRaw == 'lossless' ? 'lossless' : 'sticker',
    initialCategories: categories,
  );
});

final libraryServiceProvider = Provider<LibraryService>((ref) {
  final env = ref.watch(appEnvironmentProvider).requireValue;
  return env.libraryService;
});

final allMemesProvider = StreamProvider<List<MemeRecord>>((ref) {
  final env = ref.watch(appEnvironmentProvider).asData?.value;
  if (env == null) return const Stream.empty();
  return env.db.watchAllMemes();
});

final pendingOutboxCountProvider = StreamProvider<int>((ref) {
  final env = ref.watch(appEnvironmentProvider).asData?.value;
  if (env == null) return Stream.value(0);
  return env.db.watchPendingOutboxCount();
});

final cloudBadgeStatusProvider = Provider<CloudBadgeStatus>((ref) {
  final auth = ref.watch(cloudAuthProvider);
  if (!auth.isSignedIn) return CloudBadgeStatus.offline;
  if (auth.isSyncing) return CloudBadgeStatus.syncing;

  final memes = ref.watch(allMemesProvider).asData?.value ?? const [];
  if (memes.any((m) => m.hasConflict)) return CloudBadgeStatus.conflict;
  if (auth.syncError != null ||
      memes.any((m) => m.syncState == MemeSyncState.failed)) {
    return CloudBadgeStatus.error;
  }
  final pending = ref.watch(pendingOutboxCountProvider).asData?.value ?? 0;
  if (pending > 0 || memes.any((m) => m.syncState == MemeSyncState.pending)) {
    return CloudBadgeStatus.pending;
  }
  return CloudBadgeStatus.synced;
});

class ThemePreferenceNotifier extends Notifier<AppThemePreference> {
  @override
  AppThemePreference build() {
    final envAsync = ref.watch(appEnvironmentProvider);
    return envAsync.asData?.value.initialTheme ?? AppThemePreference.system;
  }

  Future<void> setTheme(AppThemePreference pref) async {
    state = pref;
    final env = ref.read(appEnvironmentProvider).asData?.value;
    if (env != null) {
      await env.db.setPreference(_kPrefTheme, pref.prefValue);
    }
  }
}

final themePreferenceProvider =
    NotifierProvider<ThemePreferenceNotifier, AppThemePreference>(
  ThemePreferenceNotifier.new,
);

class DesktopCopyModeNotifier extends Notifier<DesktopCopyMode> {
  @override
  DesktopCopyMode build() {
    final envAsync = ref.watch(appEnvironmentProvider);
    final fallback = Platform.isMacOS
        ? DesktopCopyMode.fileReference
        : DesktopCopyMode.rawGifBytes;
    return envAsync.asData?.value.initialDesktopCopyMode ?? fallback;
  }

  Future<void> setMode(DesktopCopyMode mode) async {
    state = mode;
    final env = ref.read(appEnvironmentProvider).asData?.value;
    if (env != null) {
      await env.db.setPreference(_kPrefDesktopCopyMode, mode.prefValue);
    }
  }
}

final desktopCopyModeProvider =
    NotifierProvider<DesktopCopyModeNotifier, DesktopCopyMode>(
  DesktopCopyModeNotifier.new,
);

class DesktopHoverPreviewNotifier extends Notifier<bool> {
  @override
  bool build() {
    final envAsync = ref.watch(appEnvironmentProvider);
    return envAsync.asData?.value.initialDesktopHoverPreview ?? true;
  }

  Future<void> setEnabled(bool enabled) async {
    state = enabled;
    final env = ref.read(appEnvironmentProvider).asData?.value;
    if (env != null) {
      await env.db.setPreference(
        _kPrefDesktopHoverPreview,
        enabled ? 'true' : 'false',
      );
    }
  }
}

final desktopHoverPreviewProvider =
    NotifierProvider<DesktopHoverPreviewNotifier, bool>(
  DesktopHoverPreviewNotifier.new,
);

class IosStickerSendModeNotifier extends Notifier<String> {
  @override
  String build() {
    final envAsync = ref.watch(appEnvironmentProvider);
    final raw = envAsync.asData?.value.initialIosStickerSendMode;
    return raw == 'lossless' ? 'lossless' : 'sticker';
  }

  Future<void> setMode(String mode) async {
    final normalized = mode == 'lossless' ? 'lossless' : 'sticker';
    state = normalized;
    final env = ref.read(appEnvironmentProvider).asData?.value;
    if (env != null) {
      await env.db.setPreference(_kPrefIosStickerSendMode, normalized);
    }
  }
}

final iosStickerSendModeProvider =
    NotifierProvider<IosStickerSendModeNotifier, String>(
  IosStickerSendModeNotifier.new,
);

final windowsAutostartServiceProvider = Provider<WindowsAutostartService>(
  (ref) => WindowsAutostartService(),
);

class WindowsAutostartState {
  const WindowsAutostartState({
    this.loading = false,
    this.busy = false,
    this.status = const WindowsAutostartStatus.unsupported(),
  });

  final bool loading;
  final bool busy;
  final WindowsAutostartStatus status;

  WindowsAutostartState copyWith({
    bool? loading,
    bool? busy,
    WindowsAutostartStatus? status,
  }) {
    return WindowsAutostartState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      status: status ?? this.status,
    );
  }
}

class WindowsAutostartNotifier extends Notifier<WindowsAutostartState> {
  @override
  WindowsAutostartState build() {
    final service = ref.watch(windowsAutostartServiceProvider);
    if (!service.isSupported) {
      return const WindowsAutostartState();
    }
    Future<void>.microtask(_loadInitial);
    return const WindowsAutostartState(loading: true);
  }

  Future<void> _loadInitial() async {
    final service = ref.read(windowsAutostartServiceProvider);
    final status = await service.getStatus();
    if (!ref.mounted) return;
    state = state.copyWith(loading: false, status: status);
  }

  Future<void> refresh() async {
    final service = ref.read(windowsAutostartServiceProvider);
    if (!service.isSupported) return;
    final status = await service.getStatus();
    if (!ref.mounted) return;
    state = state.copyWith(loading: false, status: status);
  }

  Future<WindowsAutostartStatus> setEnabled(bool enabled) async {
    final service = ref.read(windowsAutostartServiceProvider);
    if (!service.isSupported) {
      return const WindowsAutostartStatus.unsupported();
    }
    state = state.copyWith(busy: true);
    final result = await service.setEnabled(enabled);
    if (!ref.mounted) return result;
    state = state.copyWith(loading: false, busy: false, status: result);
    return result;
  }

  Future<WindowsAutostartStatus> syncCurrentPath() async {
    final service = ref.read(windowsAutostartServiceProvider);
    if (!service.isSupported) {
      return const WindowsAutostartStatus.unsupported();
    }
    state = state.copyWith(busy: true);
    final result = await service.syncPathIfEnabled();
    if (!ref.mounted) return result;
    state = state.copyWith(loading: false, busy: false, status: result);
    return result;
  }
}

final windowsAutostartProvider =
    NotifierProvider<WindowsAutostartNotifier, WindowsAutostartState>(
  WindowsAutostartNotifier.new,
);

class LibraryUiState {
  const LibraryUiState({
    this.section = LibrarySection.all,
    this.selectedCategory,
    this.selectedTag,
    this.typeFilter = LibraryTypeFilter.all,
    this.sortMode = LibrarySortMode.addedTime,
    this.searchQuery = '',
    this.compactGrid = false,
    this.categoriesExpanded = true,
    this.showSettingsDesktop = false,
    this.mobileBottomTab = 0, // 0 = 表情库, 1 = 最近, 2 = 设置
    this.mobileTopTab = 0, // 0 = 全部, 1 = 收藏, 2 = 分类
    this.mobileSearchVisible = false,
    this.customCategories = kDefaultStarterCategories,
  });

  final LibrarySection section;
  final String? selectedCategory;
  final String? selectedTag;
  final LibraryTypeFilter typeFilter;
  final LibrarySortMode sortMode;
  final String searchQuery;
  final bool compactGrid;
  final bool categoriesExpanded;
  final bool showSettingsDesktop;
  final int mobileBottomTab;
  final int mobileTopTab;
  final bool mobileSearchVisible;
  final List<String> customCategories;

  LibraryUiState copyWith({
    LibrarySection? section,
    String? selectedCategory,
    bool clearSelectedCategory = false,
    String? selectedTag,
    bool clearSelectedTag = false,
    LibraryTypeFilter? typeFilter,
    LibrarySortMode? sortMode,
    String? searchQuery,
    bool? compactGrid,
    bool? categoriesExpanded,
    bool? showSettingsDesktop,
    int? mobileBottomTab,
    int? mobileTopTab,
    bool? mobileSearchVisible,
    List<String>? customCategories,
  }) {
    return LibraryUiState(
      section: section ?? this.section,
      selectedCategory: clearSelectedCategory
          ? null
          : (selectedCategory ?? this.selectedCategory),
      selectedTag:
          clearSelectedTag ? null : (selectedTag ?? this.selectedTag),
      typeFilter: typeFilter ?? this.typeFilter,
      sortMode: sortMode ?? this.sortMode,
      searchQuery: searchQuery ?? this.searchQuery,
      compactGrid: compactGrid ?? this.compactGrid,
      categoriesExpanded: categoriesExpanded ?? this.categoriesExpanded,
      showSettingsDesktop: showSettingsDesktop ?? this.showSettingsDesktop,
      mobileBottomTab: mobileBottomTab ?? this.mobileBottomTab,
      mobileTopTab: mobileTopTab ?? this.mobileTopTab,
      mobileSearchVisible: mobileSearchVisible ?? this.mobileSearchVisible,
      customCategories: customCategories ?? this.customCategories,
    );
  }
}

class LibraryUiNotifier extends Notifier<LibraryUiState> {
  @override
  LibraryUiState build() {
    final env = ref.watch(appEnvironmentProvider).asData?.value;
    return LibraryUiState(
      customCategories: env?.initialCategories ?? kDefaultStarterCategories,
    );
  }

  void selectDesktopSection(LibrarySection section) {
    state = state.copyWith(
      section: section,
      showSettingsDesktop: false,
      clearSelectedCategory: section != LibrarySection.category,
      clearSelectedTag: section != LibrarySection.tags,
    );
  }

  void selectCategory(String category) {
    state = state.copyWith(
      section: LibrarySection.category,
      selectedCategory: category,
      showSettingsDesktop: false,
      clearSelectedTag: true,
    );
  }

  void selectTag(String? tag) {
    state = state.copyWith(
      section: LibrarySection.tags,
      selectedTag: tag,
      clearSelectedTag: tag == null,
      showSettingsDesktop: false,
      clearSelectedCategory: true,
    );
  }

  void openDesktopSettings() {
    state = state.copyWith(showSettingsDesktop: true);
  }

  void setTypeFilter(LibraryTypeFilter filter) {
    state = state.copyWith(typeFilter: filter);
  }

  void setSortMode(LibrarySortMode mode) {
    state = state.copyWith(sortMode: mode);
  }

  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }

  void toggleCompactGrid() {
    state = state.copyWith(compactGrid: !state.compactGrid);
  }

  void toggleCategoriesExpanded() {
    state = state.copyWith(categoriesExpanded: !state.categoriesExpanded);
  }

  void setMobileBottomTab(int index) {
    state = state.copyWith(mobileBottomTab: index);
  }

  void setMobileTopTab(int index) {
    state = state.copyWith(
      mobileTopTab: index,
      clearSelectedCategory: index != 2,
    );
  }

  void toggleMobileSearch() {
    final next = !state.mobileSearchVisible;
    state = state.copyWith(
      mobileSearchVisible: next,
      searchQuery: next ? state.searchQuery : '',
    );
  }

  Future<void> addCustomCategory(String rawName) async {
    final normalized = normalizeCategory(rawName);
    if (normalized.isEmpty) return;
    final merged = normalizeTags([...state.customCategories, normalized]);
    state = state.copyWith(customCategories: merged);
    final env = ref.read(appEnvironmentProvider).asData?.value;
    if (env != null) {
      await env.db.setPreference(_kPrefCustomCategories, jsonEncode(merged));
    }
  }
}

final libraryUiProvider = NotifierProvider<LibraryUiNotifier, LibraryUiState>(
  LibraryUiNotifier.new,
);

class LibraryCounts {
  const LibraryCounts({
    required this.totalActive,
    required this.favoritesCount,
    required this.recentCount,
    required this.trashCount,
    required this.categoryCounts,
    required this.tagCounts,
    required this.allCategories,
  });

  final int totalActive;
  final int favoritesCount;
  final int recentCount;
  final int trashCount;
  final Map<String, int> categoryCounts;
  final Map<String, int> tagCounts;
  final List<String> allCategories;
}

final libraryCountsProvider = Provider<LibraryCounts>((ref) {
  final all = ref.watch(allMemesProvider).asData?.value ?? const <MemeRecord>[];
  final customCats = ref.watch(libraryUiProvider).customCategories;

  var totalActive = 0;
  var favorites = 0;
  var recent = 0;
  var trash = 0;
  final catCounts = <String, int>{};
  final tagCounts = <String, int>{};

  for (final item in all) {
    if (item.isDeleted) {
      trash += 1;
      continue;
    }
    totalActive += 1;
    if (item.isFavorite) favorites += 1;
    if (item.lastUsedAt != null) recent += 1;
    if (item.category.isNotEmpty) {
      catCounts[item.category] = (catCounts[item.category] ?? 0) + 1;
    }
    for (final tag in item.tags) {
      tagCounts[tag] = (tagCounts[tag] ?? 0) + 1;
    }
  }

  final orderedCategories = normalizeTags([
    ...customCats,
    ...catCounts.keys,
  ]);

  return LibraryCounts(
    totalActive: totalActive,
    favoritesCount: favorites,
    recentCount: recent,
    trashCount: trash,
    categoryCounts: catCounts,
    tagCounts: tagCounts,
    allCategories: orderedCategories,
  );
});

/// Computes filtered & sorted list for either desktop or mobile viewports.
List<MemeRecord> applyLibraryFilters({
  required List<MemeRecord> all,
  required LibraryUiState ui,
  required bool isMobileLayout,
}) {
  Iterable<MemeRecord> list = all;

  if (isMobileLayout) {
    if (ui.mobileBottomTab == 1) {
      // Mobile "最近" tab
      list = list.where((m) => !m.isDeleted && m.lastUsedAt != null);
    } else {
      // Mobile "表情库" tab -> top tabs: 0=全部, 1=收藏, 2=分类
      if (ui.mobileTopTab == 1) {
        list = list.where((m) => !m.isDeleted && m.isFavorite);
      } else if (ui.mobileTopTab == 2) {
        if (ui.selectedCategory == '__TRASH__') {
          list = list.where((m) => m.isDeleted);
        } else if (ui.selectedCategory != null &&
            ui.selectedCategory!.isNotEmpty) {
          list = list.where(
            (m) => !m.isDeleted && m.category == ui.selectedCategory,
          );
        } else {
          list = list.where((m) => !m.isDeleted);
        }
      } else {
        list = list.where((m) => !m.isDeleted);
      }
    }
  } else {
    switch (ui.section) {
      case LibrarySection.all:
        list = list.where((m) => !m.isDeleted);
      case LibrarySection.favorites:
        list = list.where((m) => !m.isDeleted && m.isFavorite);
      case LibrarySection.recent:
        list = list.where((m) => !m.isDeleted && m.lastUsedAt != null);
      case LibrarySection.category:
        list = list.where(
          (m) => !m.isDeleted && m.category == (ui.selectedCategory ?? ''),
        );
      case LibrarySection.tags:
        if (ui.selectedTag != null && ui.selectedTag!.isNotEmpty) {
          list = list.where(
            (m) => !m.isDeleted && m.tags.contains(ui.selectedTag),
          );
        } else {
          list = list.where((m) => !m.isDeleted);
        }
      case LibrarySection.trash:
        list = list.where((m) => m.isDeleted);
    }
  }

  switch (ui.typeFilter) {
    case LibraryTypeFilter.all:
      break;
    case LibraryTypeFilter.gif:
      list = list.where((m) => m.isGif);
    case LibraryTypeFilter.kaomoji:
      list = list.where((m) => m.isKaomoji);
  }

  if (ui.searchQuery.trim().isNotEmpty) {
    list = list.where((m) => m.matchesQuery(ui.searchQuery));
  }

  final sorted = list.toList();
  final effectiveSort = (isMobileLayout && ui.mobileBottomTab == 1) ||
          (!isMobileLayout && ui.section == LibrarySection.recent)
      ? LibrarySortMode.recentlyUsed
      : ui.sortMode;

  sorted.sort((a, b) {
    switch (effectiveSort) {
      case LibrarySortMode.addedTime:
        return b.createdAt.compareTo(a.createdAt);
      case LibrarySortMode.recentlyUsed:
        final aUsed = a.lastUsedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bUsed = b.lastUsedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final cmp = bUsed.compareTo(aUsed);
        return cmp != 0 ? cmp : b.updatedAt.compareTo(a.updatedAt);
      case LibrarySortMode.titleAsc:
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    }
  });

  return sorted;
}
