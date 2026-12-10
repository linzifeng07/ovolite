import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import '../auth/cloud_auth_controller.dart';
import '../settings/settings_view.dart';
import 'library_actions.dart';
import 'widgets/brand_logo.dart';
import 'widgets/dialogs.dart';
import 'widgets/meme_card.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage>
    with WidgetsBindingObserver {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(cloudAuthProvider.notifier).triggerSync();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final envAsync = ref.watch(appEnvironmentProvider);

    return envAsync.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('本地数据库初始化失败：$err'),
          ),
        ),
      ),
      data: (_) => LayoutBuilder(
        builder: (context, constraints) {
          final isDesktopLayout = constraints.maxWidth >= 760;
          if (isDesktopLayout) {
            return _buildDesktopShell(context, constraints.maxWidth);
          }
          return _buildMobileShell(context);
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // DESKTOP SHELL (Left Sidebar + Top Search/Import + Filter Pills + 4/6 Grid)
  // ---------------------------------------------------------------------------
  Widget _buildDesktopShell(BuildContext context, double totalWidth) {
    final p = MemeSyncPalette.of(context);
    final ui = ref.watch(libraryUiProvider);
    final counts = ref.watch(libraryCountsProvider);
    final allMemes = ref.watch(allMemesProvider).asData?.value ?? const [];
    final items = applyLibraryFilters(
      all: allMemes,
      ui: ui,
      isMobileLayout: false,
    );

    final mainWidth = totalWidth - 244;
    final crossAxisCount = ui.compactGrid
        ? (mainWidth / 138).floor().clamp(4, 8)
        : (mainWidth / 192).floor().clamp(3, 6);

    return Scaffold(
      backgroundColor: p.canvas,
      body: Row(
        children: [
          _buildDesktopSidebar(context, p, ui, counts),
          Expanded(
            child: ui.showSettingsDesktop
                ? SettingsView(
                    onCloseDesktop: () => ref
                        .read(libraryUiProvider.notifier)
                        .selectDesktopSection(ui.section),
                  )
                : Column(
                    children: [
                      _buildDesktopTopBar(context, p, ui),
                      _buildDesktopFilterBar(context, p, ui, counts),
                      _buildSyncAlertBanner(context, p, allMemes, isMobile: false),
                      if (ui.section == LibrarySection.tags &&
                          counts.tagCounts.isNotEmpty)
                        _buildTagStrip(context, p, ui, counts),
                      if (ui.section == LibrarySection.trash)
                        _buildTrashBanner(p),
                      Expanded(
                        child: items.isEmpty
                            ? _buildEmptyState(context, p, ui, isMobile: false)
                            : _buildMemeGrid(
                                context,
                                items: items,
                                crossAxisCount: crossAxisCount,
                                spacing: ui.compactGrid ? 10 : 14,
                                borderRadius: ui.compactGrid ? 12 : 16,
                                padding: const EdgeInsets.fromLTRB(24, 6, 24, 24),
                              ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopSidebar(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
    LibraryCounts counts,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    final auth = ref.watch(cloudAuthProvider);
    final cloudStatus = ref.watch(cloudBadgeStatusProvider);

    return Container(
      width: 244,
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border(right: BorderSide(color: p.border, width: 1)),
      ),
      child: Column(
        children: [
          // Brand header
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 22, 16, 18),
            child: Row(
              children: [
                const MemeSyncLogoIcon(size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'MemeSync',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: p.textPrimary,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              auth.isSignedIn ? '我的表情库 · 云同步' : '我的表情库 · 离线',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: p.textSecondary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          CloudStatusBadge(
                            status: cloudStatus,
                            size: 15,
                            onTap: () {
                              if (auth.isSignedIn) {
                                ref
                                    .read(cloudAuthProvider.notifier)
                                    .triggerSync(retryFailed: true);
                              } else {
                                notifier.openDesktopSettings();
                              }
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Scrollable navigation list
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                _SidebarNavItem(
                  icon: Icons.home_rounded,
                  label: '表情库',
                  count: counts.totalActive,
                  selected:
                      !ui.showSettingsDesktop && ui.section == LibrarySection.all,
                  onTap: () => notifier.selectDesktopSection(LibrarySection.all),
                ),
                const SizedBox(height: 2),
                _SidebarNavItem(
                  icon: Icons.favorite_border_rounded,
                  label: '收藏',
                  count: counts.favoritesCount,
                  selected: !ui.showSettingsDesktop &&
                      ui.section == LibrarySection.favorites,
                  onTap: () =>
                      notifier.selectDesktopSection(LibrarySection.favorites),
                ),
                const SizedBox(height: 2),
                _SidebarNavItem(
                  icon: Icons.schedule_rounded,
                  label: '最近使用',
                  count: counts.recentCount,
                  selected: !ui.showSettingsDesktop &&
                      ui.section == LibrarySection.recent,
                  onTap: () =>
                      notifier.selectDesktopSection(LibrarySection.recent),
                ),
                const SizedBox(height: 12),

                // Collapsible Categories Header
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: notifier.toggleCategoriesExpanded,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 18,
                          color: p.textSecondary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '分类',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () async {
                            final name = await showAddCategoryDialog(context);
                            if (name != null && name.trim().isNotEmpty) {
                              await notifier.addCustomCategory(name);
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              Icons.add_rounded,
                              size: 17,
                              color: p.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          ui.categoriesExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: p.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
                if (ui.categoriesExpanded)
                  for (final cat in counts.allCategories)
                    Padding(
                      padding: const EdgeInsets.only(left: 14, top: 2),
                      child: _SidebarNavItem(
                        icon: Icons.folder_outlined,
                        label: cat,
                        count: counts.categoryCounts[cat] ?? 0,
                        selected: !ui.showSettingsDesktop &&
                            ui.section == LibrarySection.category &&
                            ui.selectedCategory == cat,
                        onTap: () => notifier.selectCategory(cat),
                      ),
                    ),

                const SizedBox(height: 10),
                _SidebarNavItem(
                  icon: Icons.local_offer_outlined,
                  label: '标签',
                  count: counts.tagCounts.length,
                  selected: !ui.showSettingsDesktop &&
                      ui.section == LibrarySection.tags,
                  onTap: () => notifier.selectDesktopSection(LibrarySection.tags),
                ),
                const SizedBox(height: 2),
                _SidebarNavItem(
                  icon: Icons.delete_outline_rounded,
                  label: '回收站',
                  count: counts.trashCount,
                  selected: !ui.showSettingsDesktop &&
                      ui.section == LibrarySection.trash,
                  onTap: () =>
                      notifier.selectDesktopSection(LibrarySection.trash),
                ),
              ],
            ),
          ),

          Divider(height: 1, color: p.border),
          Padding(
            padding: const EdgeInsets.all(12),
            child: _SidebarNavItem(
              icon: Icons.settings_outlined,
              label: '设置',
              selected: ui.showSettingsDesktop,
              onTap: notifier.openDesktopSettings,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopTopBar(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    final activeCategory = ui.section == LibrarySection.category
        ? (ui.selectedCategory ?? '')
        : '';

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 10),
      child: Row(
        children: [
          // Pill search field
          Expanded(
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: p.inputFill,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: p.border),
              ),
              child: TextField(
                controller: _searchCtrl,
                onChanged: notifier.setSearchQuery,
                style: TextStyle(fontSize: 14, color: p.textPrimary),
                decoration: InputDecoration(
                  hintText: '搜索表情包（支持标签、分类、颜文字）',
                  hintStyle: TextStyle(color: p.textSecondary, fontSize: 13.5),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    color: p.textSecondary,
                    size: 20,
                  ),
                  suffixIcon: ui.searchQuery.isNotEmpty
                      ? IconButton(
                          icon: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: p.textSecondary,
                          ),
                          onPressed: () {
                            _searchCtrl.clear();
                            notifier.setSearchQuery('');
                          },
                        )
                      : null,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),

          // Purple gradient "+ 导入 ▾" menu button matching mockup
          PopupMenuButton<String>(
            tooltip: '导入 GIF 或新建颜文字',
            offset: const Offset(0, 48),
            onSelected: (value) async {
              switch (value) {
                case 'gif_files':
                  await LibraryActions.importGifFromFiles(
                    context,
                    ref,
                    category: activeCategory,
                  );
                case 'kaomoji':
                  await LibraryActions.addKaomoji(
                    context,
                    ref,
                    initialCategory: activeCategory,
                  );
                case 'samples':
                  await LibraryActions.importStarterSamples(context, ref);
                case 'restore':
                  await LibraryActions.restoreFullBackup(context, ref);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'gif_files',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.gif_box_outlined),
                  title: Text('从本地文件导入 GIF'),
                ),
              ),
              PopupMenuItem(
                value: 'kaomoji',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.emoji_emotions_outlined),
                  title: Text('新建颜文字'),
                ),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'samples',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.auto_awesome_outlined),
                  title: Text('载入内置测试样本'),
                ),
              ),
              PopupMenuItem(
                value: 'restore',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.restore_page_outlined),
                  title: Text('从备份目录恢复'),
                ),
              ),
            ],
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              decoration: BoxDecoration(
                gradient: p.brandGradient,
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add_rounded, color: p.onAccent, size: 19),
                  const SizedBox(width: 4),
                  Text(
                    '导入',
                    style: TextStyle(
                      color: p.onAccent,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: p.onAccent,
                    size: 18,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),

          // Grid density toggle icon button matching mockup
          Tooltip(
            message: ui.compactGrid ? '切换为标准网格' : '切换为紧凑网格',
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: notifier.toggleCompactGrid,
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: p.inputFill,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.border),
                ),
                child: Icon(
                  ui.compactGrid
                      ? Icons.apps_rounded
                      : Icons.grid_view_rounded,
                  size: 20,
                  color: p.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopFilterBar(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
    LibraryCounts counts,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
      child: Row(
        children: [
          _FilterPill(
            label: '全部',
            selected: ui.typeFilter == LibraryTypeFilter.all,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.all),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            label: 'GIF',
            selected: ui.typeFilter == LibraryTypeFilter.gif,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.gif),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            label: '颜文字',
            selected: ui.typeFilter == LibraryTypeFilter.kaomoji,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.kaomoji),
          ),
          const Spacer(),
          PopupMenuButton<LibrarySortMode>(
            tooltip: '排序方式',
            onSelected: notifier.setSortMode,
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: LibrarySortMode.addedTime,
                child: Text('按添加时间'),
              ),
              PopupMenuItem(
                value: LibrarySortMode.recentlyUsed,
                child: Text('按最近使用'),
              ),
              PopupMenuItem(
                value: LibrarySortMode.titleAsc,
                child: Text('按名称 A-Z'),
              ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _sortModeLabel(ui.sortMode),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: p.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: p.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTagStrip(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
    LibraryCounts counts,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    final sortedTags = counts.tagCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: const Text('全部标签'),
              selected: ui.selectedTag == null,
              onSelected: (_) => notifier.selectTag(null),
            ),
          ),
          for (final entry in sortedTags)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text('#${entry.key} (${entry.value})'),
                selected: ui.selectedTag == entry.key,
                onSelected: (_) => notifier.selectTag(entry.key),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSyncAlertBanner(
    BuildContext context,
    MemeSyncPalette p,
    List<MemeRecord> allMemes, {
    required bool isMobile,
  }) {
    final conflicts = allMemes.where((m) => m.hasConflict).toList();
    final auth = ref.watch(cloudAuthProvider);
    if (conflicts.isEmpty && auth.authNotice == null) {
      return const SizedBox.shrink();
    }

    final pad = isMobile
        ? const EdgeInsets.fromLTRB(14, 6, 14, 4)
        : const EdgeInsets.fromLTRB(24, 0, 24, 10);

    return Padding(
      padding: pad,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: p.warningAmber.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.warningAmber.withValues(alpha: 0.5)),
        ),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, size: 18, color: p.warningAmber),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                conflicts.isNotEmpty
                    ? '有 ${conflicts.length} 个条目存在云同步冲突，请手动选择保留版本。'
                    : auth.authNotice!,
                style: TextStyle(fontSize: 12.5, color: p.textPrimary),
              ),
            ),
            if (conflicts.isNotEmpty)
              TextButton(
                onPressed: () =>
                    LibraryActions.resolveConflict(context, ref, conflicts.first),
                child: const Text('立即处理'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrashBanner(MemeSyncPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: p.cardSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.border),
        ),
        child: Row(
          children: [
            Icon(Icons.delete_outline_rounded, size: 18, color: p.textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '回收站中的条目保留 30 天，点击或右键即可恢复到表情库。',
                style: TextStyle(fontSize: 12.5, color: p.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MOBILE SHELL (Top Logo+Search, Underline Tabs, 3-Col Grid, Purple +, 3 Tabs)
  // ---------------------------------------------------------------------------
  Widget _buildMobileShell(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final ui = ref.watch(libraryUiProvider);
    final counts = ref.watch(libraryCountsProvider);
    final notifier = ref.read(libraryUiProvider.notifier);
    final allMemes = ref.watch(allMemesProvider).asData?.value ?? const [];
    final items = applyLibraryFilters(
      all: allMemes,
      ui: ui,
      isMobileLayout: true,
    );

    final isSettingsTab = ui.mobileBottomTab == 2;

    return Scaffold(
      backgroundColor: p.canvas,
      body: SafeArea(
        bottom: false,
        child: isSettingsTab
            ? const SettingsView()
            : Column(
                children: [
                  // Top header matching iPhone mockup
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 10, 6),
                    child: Row(
                      children: [
                        const MemeSyncLogoIcon(size: 32),
                        const SizedBox(width: 10),
                        Text(
                          'MemeSync',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: p.textPrimary,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(width: 8),
                        CloudStatusBadge(
                          status: ref.watch(cloudBadgeStatusProvider),
                          size: 18,
                          onTap: () {
                            if (ref.read(cloudAuthProvider).isSignedIn) {
                              ref
                                  .read(cloudAuthProvider.notifier)
                                  .triggerSync(retryFailed: true);
                            } else {
                              notifier.setMobileBottomTab(2);
                            }
                          },
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: '搜索',
                          onPressed: () {
                            if (ui.mobileSearchVisible) {
                              _searchCtrl.clear();
                            }
                            notifier.toggleMobileSearch();
                          },
                          icon: Icon(
                            ui.mobileSearchVisible
                                ? Icons.close_rounded
                                : Icons.search_rounded,
                            color: p.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Inline mobile search bar when toggled
                  if (ui.mobileSearchVisible)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                      child: Container(
                        height: 40,
                        decoration: BoxDecoration(
                          color: p.inputFill,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: p.border),
                        ),
                        child: TextField(
                          controller: _searchCtrl,
                          autofocus: true,
                          onChanged: notifier.setSearchQuery,
                          style: TextStyle(fontSize: 14, color: p.textPrimary),
                          decoration: InputDecoration(
                            hintText: '搜索表情包或标签...',
                            hintStyle: TextStyle(
                              color: p.textSecondary,
                              fontSize: 13.5,
                            ),
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: p.textSecondary,
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 10),
                          ),
                        ),
                      ),
                    ),

                  // Underline tabs: 全部 | 收藏 | 分类 (only on 表情库 bottom tab)
                  if (ui.mobileBottomTab == 0)
                    _buildMobileTopTabs(context, p, ui),

                  // Compact secondary pills (type filter or category chips)
                  if (ui.mobileBottomTab == 0 && ui.mobileTopTab == 2)
                    _buildMobileCategoryChips(context, p, ui, counts)
                  else
                    _buildMobileTypeChips(context, p, ui),

                  _buildSyncAlertBanner(context, p, allMemes, isMobile: true),

                  // 3-column square grid matching mockup
                  Expanded(
                    child: items.isEmpty
                        ? _buildEmptyState(context, p, ui, isMobile: true)
                        : _buildMemeGrid(
                            context,
                            items: items,
                            crossAxisCount: 3,
                            spacing: 10,
                            borderRadius: 14,
                            padding: const EdgeInsets.fromLTRB(14, 8, 14, 92),
                          ),
                  ),
                ],
              ),
      ),
      floatingActionButton: isSettingsTab
          ? null
          : Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                gradient: p.brandGradient,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.24),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => _showMobileImportSheet(context, ui),
                  child: Icon(
                    Icons.add_rounded,
                    color: p.onAccent,
                    size: 28,
                  ),
                ),
              ),
            ),
      bottomNavigationBar: _buildMobileBottomBar(p, ui),
    );
  }

  Widget _buildMobileTopTabs(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    const tabs = ['全部', '收藏', '分类'];

    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.border, width: 1)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => notifier.setMobileTopTab(i),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      child: Text(
                        tabs[i],
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: ui.mobileTopTab == i
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: ui.mobileTopTab == i
                              ? p.textPrimary
                              : p.textSecondary,
                        ),
                      ),
                    ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      height: 2.5,
                      width: ui.mobileTopTab == i ? 34 : 0,
                      decoration: BoxDecoration(
                        gradient: p.brandGradient,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMobileTypeChips(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Row(
        children: [
          _FilterPill(
            label: '全部',
            compact: true,
            selected: ui.typeFilter == LibraryTypeFilter.all,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.all),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            label: 'GIF',
            compact: true,
            selected: ui.typeFilter == LibraryTypeFilter.gif,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.gif),
          ),
          const SizedBox(width: 8),
          _FilterPill(
            label: '颜文字',
            compact: true,
            selected: ui.typeFilter == LibraryTypeFilter.kaomoji,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.kaomoji),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileCategoryChips(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
    LibraryCounts counts,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);

    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
        children: [
          _FilterPill(
            label: '全部',
            compact: true,
            selected: ui.selectedCategory == null,
            onTap: () => notifier.setMobileTopTab(2),
          ),
          const SizedBox(width: 8),
          for (final cat in counts.allCategories) ...[
            _FilterPill(
              label: '$cat (${counts.categoryCounts[cat] ?? 0})',
              compact: true,
              selected: ui.selectedCategory == cat,
              onTap: () => notifier.selectCategory(cat),
            ),
            const SizedBox(width: 8),
          ],
          _FilterPill(
            label: '回收站 (${counts.trashCount})',
            compact: true,
            selected: ui.selectedCategory == '__TRASH__',
            onTap: () => notifier.selectCategory('__TRASH__'),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileBottomBar(MemeSyncPalette p, LibraryUiState ui) {
    final notifier = ref.read(libraryUiProvider.notifier);
    const items = [
      (icon: Icons.home_rounded, label: '表情库'),
      (icon: Icons.schedule_rounded, label: '最近'),
      (icon: Icons.settings_outlined, label: '设置'),
    ];

    return Container(
      decoration: BoxDecoration(
        color: p.canvas,
        border: Border(top: BorderSide(color: p.border, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 60,
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: InkWell(
                    onTap: () => notifier.setMobileBottomTab(i),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          items[i].icon,
                          size: 23,
                          color: ui.mobileBottomTab == i
                              ? p.textPrimary
                              : p.textSecondary,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          items[i].label,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: ui.mobileBottomTab == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: ui.mobileBottomTab == i
                                ? p.textPrimary
                                : p.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showMobileImportSheet(
    BuildContext context,
    LibraryUiState ui,
  ) async {
    final activeCat =
        (ui.selectedCategory != null && ui.selectedCategory != '__TRASH__')
            ? ui.selectedCategory!
            : '';
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (Platform.isIOS)
                ListTile(
                  leading: const Icon(Icons.photo_library_outlined),
                  title: const Text('从系统相册导入 GIF（无损原字节）'),
                  subtitle: const Text('不重编码、不写回相册，支持多选'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    LibraryActions.importGifFromIosPhotos(
                      context,
                      ref,
                      category: activeCat,
                    );
                  },
                ),
              ListTile(
                leading: const Icon(Icons.folder_open_rounded),
                title: const Text('从“文件”导入 GIF'),
                subtitle: const Text('选择本地或 iCloud Drive 中的 .gif 文件'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  LibraryActions.importGifFromFiles(
                    context,
                    ref,
                    category: activeCat,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.emoji_emotions_outlined),
                title: const Text('新建颜文字'),
                subtitle: const Text('单击即复制纯文本，全平台聊天软件通用'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  LibraryActions.addKaomoji(
                    context,
                    ref,
                    initialCategory: activeCat,
                  );
                },
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.auto_awesome_outlined),
                title: const Text('载入内置测试样本'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  LibraryActions.importStarterSamples(context, ref);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // SHARED MEME GRID & EMPTY STATE
  // ---------------------------------------------------------------------------
  Widget _buildMemeGrid(
    BuildContext context, {
    required List<MemeRecord> items,
    required int crossAxisCount,
    required double spacing,
    required double borderRadius,
    required EdgeInsets padding,
  }) {
    final service = ref.read(libraryServiceProvider);

    return GridView.builder(
      padding: padding,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        crossAxisSpacing: spacing,
        mainAxisSpacing: spacing,
        childAspectRatio: 1.0,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final meme = items[index];
        return MemeCard(
          key: ValueKey(meme.id),
          meme: meme,
          thumbFile: service.resolveThumbFile(meme),
          originalFile: service.resolveOriginalFile(meme),
          borderRadius: borderRadius,
          onTap: () {
            if (meme.isDeleted) {
              LibraryActions.openDetail(context, ref, meme);
            } else {
              LibraryActions.copyPrimary(context, ref, meme);
            }
          },
          onSecondaryAction: (pos) =>
              LibraryActions.showItemContextMenu(context, ref, meme, pos),
          onToggleFavorite: () => service.toggleFavorite(meme),
          onOpenDetail: () => LibraryActions.openDetail(context, ref, meme),
        );
      },
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui, {
    required bool isMobile,
  }) {
    final isTrash =
        (!isMobile && ui.section == LibrarySection.trash) ||
        (isMobile && ui.selectedCategory == '__TRASH__');
    final isRecent =
        (!isMobile && ui.section == LibrarySection.recent) ||
        (isMobile && ui.mobileBottomTab == 1);

    final title = isTrash
        ? '回收站是空的'
        : isRecent
            ? '暂无最近使用记录'
            : (ui.searchQuery.isNotEmpty ? '没有找到匹配的表情包' : '还没有表情包');
    final subtitle = isTrash
        ? '删除的 GIF 和颜文字会在这里保留 30 天。'
        : isRecent
            ? '单击任意 GIF 或颜文字完成复制后，会自动出现在这里。'
            : (ui.searchQuery.isNotEmpty
                ? '换个关键词或清空筛选条件试试。'
                : '导入本地 GIF（原字节不压缩）或新建颜文字，点击一次即可复制粘贴。');

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MemeSyncLogoIcon(size: 56),
              const SizedBox(height: 16),
              Text(
                title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: p.textSecondary,
                ),
              ),
              if (!isTrash && !isRecent && ui.searchQuery.isEmpty) ...[
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    if (Platform.isIOS)
                      FilledButton.icon(
                        onPressed: () =>
                            LibraryActions.importGifFromIosPhotos(context, ref),
                        icon: const Icon(Icons.photo_library_outlined, size: 18),
                        label: const Text('从相册导入 GIF'),
                      ),
                    FilledButton.icon(
                      onPressed: () =>
                          LibraryActions.importGifFromFiles(context, ref),
                      icon: const Icon(Icons.gif_box_outlined, size: 18),
                      label: const Text('导入 GIF 文件'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => LibraryActions.addKaomoji(context, ref),
                      icon: const Icon(Icons.emoji_emotions_outlined, size: 18),
                      label: const Text('新建颜文字'),
                    ),
                    TextButton.icon(
                      onPressed: () =>
                          LibraryActions.importStarterSamples(context, ref),
                      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: const Text('一键载入测试样本'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String _sortModeLabel(LibrarySortMode mode) {
    switch (mode) {
      case LibrarySortMode.addedTime:
        return '按添加时间';
      case LibrarySortMode.recentlyUsed:
        return '按最近使用';
      case LibrarySortMode.titleAsc:
        return '按名称';
    }
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final fg = selected ? p.activeNavFg : p.textPrimary;

    return Material(
      color: selected ? p.activeNavBg : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: selected ? p.activeNavFg : p.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ),
              if (count != null)
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: selected
                        ? p.activeNavFg.withValues(alpha: 0.9)
                        : p.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);

    return GestureDetector(
      onTap: onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 13 : 16,
            vertical: compact ? 6 : 7,
          ),
          decoration: BoxDecoration(
            gradient: selected ? p.brandGradient : null,
            color: selected ? null : p.pillInactiveBg,
            borderRadius: BorderRadius.circular(999),
            border: selected ? null : Border.all(color: p.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: compact ? 12.5 : 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? p.onAccent : p.pillInactiveFg,
            ),
          ),
        ),
      ),
    );
  }
}
