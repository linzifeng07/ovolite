import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/models/meme_item.dart';
import '../../core/storage/drag_drop_importer.dart';
import '../ai_classify/ai_classify_preview_dialog.dart';
import '../auth/cloud_auth_controller.dart';
import '../settings/settings_view.dart';
import 'library_actions.dart';
import 'widgets/brand_logo.dart';
import 'widgets/desktop_hover_preview.dart';
import 'widgets/dialogs.dart';
import 'widgets/liquid_glass.dart';
import 'widgets/meme_card.dart';
import 'widgets/mobile_gif_preview.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage>
    with WidgetsBindingObserver {
  final TextEditingController _searchCtrl = TextEditingController();
  late final MobileHoldPreviewController _mobilePreviewCtrl;
  late final DesktopHoverPreviewController _desktopHoverPreviewCtrl;
  StreamSubscription<bool>? _dragHoverSub;
  StreamSubscription<DragDropPayload>? _dropSub;
  bool _isDraggingFiles = false;

  @override
  void initState() {
    super.initState();
    Future<void> ensureLocalOriginal(MemeRecord meme) async {
      final engine = ref.read(cloudAuthProvider.notifier).activeEngine;
      if (engine == null) return;
      try {
        await engine.downloadAndVerifyOriginal(meme);
      } catch (_) {
        // Silent failure during quick preview; full error shows on explicit copy.
      }
    }

    _mobilePreviewCtrl = MobileHoldPreviewController(
      onEnsureLocalOriginal: ensureLocalOriginal,
    );
    _desktopHoverPreviewCtrl = DesktopHoverPreviewController(
      onEnsureLocalOriginal: ensureLocalOriginal,
    );
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    WidgetsBinding.instance.addObserver(this);
    DragDropImporter.instance.attach();
    _dragHoverSub = DragDropImporter.instance.draggingStream.listen((active) {
      if (active) _desktopHoverPreviewCtrl.dismiss();
      if (mounted && _isDraggingFiles != active) {
        setState(() => _isDraggingFiles = active);
      }
    });
    _dropSub = DragDropImporter.instance.dropStream.listen((payload) {
      if (!mounted) return;
      setState(() => _isDraggingFiles = false);
      final ui = ref.read(libraryUiProvider);
      final targetCategory =
          (ui.selectedCategory != null && ui.selectedCategory != '__TRASH__')
              ? ui.selectedCategory!
              : '';
      LibraryActions.importDroppedPayload(
        context,
        ref,
        payload,
        category: targetCategory,
      );
    });
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _desktopHoverPreviewCtrl.isVisible) {
      _desktopHoverPreviewCtrl.dismiss();
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      DragDropImporter.instance.attach();
      ref.read(cloudAuthProvider.notifier).triggerSync();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _desktopHoverPreviewCtrl.dismiss();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _desktopHoverPreviewCtrl.dispose();
    _mobilePreviewCtrl.dispose();
    _dragHoverSub?.cancel();
    _dropSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final envAsync = ref.watch(appEnvironmentProvider);

    return envAsync.when(
      loading: () => Scaffold(
        backgroundColor: MemeSyncPalette.of(context).canvas,
        body: const SizedBox.shrink(),
      ),
      error: (err, _) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('本地数据库初始化失败：$err'),
          ),
        ),
      ),
      data: (_) {
        ref.listen<bool>(desktopHoverPreviewProvider, (_, next) {
          _desktopHoverPreviewCtrl.setEnabled(next);
        });
        ref.listen<LibraryUiState>(libraryUiProvider, (prev, next) {
          if (prev?.showSettingsDesktop != next.showSettingsDesktop ||
              prev?.section != next.section ||
              prev?.selectedCategory != next.selectedCategory ||
              prev?.selectedTag != next.selectedTag ||
              prev?.searchQuery != next.searchQuery) {
            _desktopHoverPreviewCtrl.dismiss();
          }
        });
        final hoverPreviewEnabled = ref.watch(desktopHoverPreviewProvider);
        if (_desktopHoverPreviewCtrl.enabled != hoverPreviewEnabled) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _desktopHoverPreviewCtrl.setEnabled(hoverPreviewEnabled);
            }
          });
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final isDesktopLayout = constraints.maxWidth >= 760;
            final showSettingsDesktop = ref.watch(
              libraryUiProvider.select((s) => s.showSettingsDesktop),
            );
            if ((!isDesktopLayout || showSettingsDesktop) &&
                _desktopHoverPreviewCtrl.isVisible) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _desktopHoverPreviewCtrl.dismiss();
              });
            }

            final shell = isDesktopLayout
                ? _buildDesktopShell(context, constraints.maxWidth)
                : _buildMobileShell(context);

            return Stack(
              fit: StackFit.expand,
              children: [
                shell,
                if (isDesktopLayout && !showSettingsDesktop)
                  DesktopHoverPreviewOverlay(
                    controller: _desktopHoverPreviewCtrl,
                  ),
                if (_isDraggingFiles) _buildDragDropOverlay(context),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildDragDropOverlay(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final ui = ref.watch(libraryUiProvider);
    final cat =
        (ui.selectedCategory != null && ui.selectedCategory != '__TRASH__')
            ? ui.selectedCategory!
            : '';

    return IgnorePointer(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.22),
        child: Center(
          child: LiquidGlass(
            blurSigma: 28,
            borderRadius: BorderRadius.circular(28),
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MemeSyncLogoIcon(size: 64),
                const SizedBox(height: 16),
                Text(
                  '松手自动无损导入到 ovolite',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  cat.isNotEmpty
                      ? '将直接导入至分类「$cat」· 原字节不重编码'
                      : '支持多张 GIF 同时拖入 · 自动校验与去重',
                  style: TextStyle(fontSize: 13, color: p.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // DESKTOP SHELL (Apple Liquid Glass Floating Sidebar & Frosted Top Bar)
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

    final mainWidth = totalWidth - 260;
    final crossAxisCount = ui.compactGrid
        ? (mainWidth / 138).floor().clamp(4, 8)
        : (mainWidth / 192).floor().clamp(3, 6);

    final macTopInset = Platform.isMacOS ? 28.0 : 12.0;
    final hasExtraBanner = (ui.section == LibrarySection.tags &&
            counts.tagCounts.isNotEmpty) ||
        ui.section == LibrarySection.trash ||
        allMemes.any((m) => m.hasConflict) ||
        ref.watch(cloudAuthProvider).authNotice != null;

    // Leave top room so cards start below the floating Liquid Glass header
    // and scroll smoothly behind it with real Gaussian blur refraction!
    final gridTopPadding = macTopInset + (hasExtraBanner ? 170.0 : 126.0);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: LiquidGlassCanvasBackdrop(
        child: Row(
          children: [
            // Floating Liquid Glass Sidebar
            Padding(
              padding: EdgeInsets.fromLTRB(12, macTopInset, 0, 12),
              child: _buildDesktopSidebar(context, p, ui, counts),
            ),
            Expanded(
              child: ui.showSettingsDesktop
                  ? Padding(
                      padding: EdgeInsets.only(top: macTopInset - 8),
                      child: SettingsView(
                        onCloseDesktop: () => ref
                            .read(libraryUiProvider.notifier)
                            .selectDesktopSection(ui.section),
                      ),
                    )
                  : Stack(
                      children: [
                        // Scrollable content flowing smoothly behind floating glass chrome
                        Positioned.fill(
                          child: items.isEmpty
                              ? Padding(
                                  padding: EdgeInsets.only(top: gridTopPadding * 0.6),
                                  child: _buildEmptyState(
                                    context,
                                    p,
                                    ui,
                                    isMobile: false,
                                  ),
                                )
                              : NotificationListener<ScrollNotification>(
                                  onNotification: (notification) {
                                    if (notification is ScrollStartNotification ||
                                        notification is ScrollUpdateNotification) {
                                      _desktopHoverPreviewCtrl.dismiss();
                                    }
                                    return false;
                                  },
                                  child: _buildMemeGrid(
                                    context,
                                    items: items,
                                    crossAxisCount: crossAxisCount,
                                    spacing: ui.compactGrid ? 10 : 14,
                                    borderRadius: ui.compactGrid ? 13 : 18,
                                    padding: EdgeInsets.fromLTRB(
                                      22,
                                      gridTopPadding,
                                      22,
                                      28,
                                    ),
                                    desktopHoverPreviewController:
                                        _desktopHoverPreviewCtrl,
                                  ),
                                ),
                        ),

                        // Floating Liquid Glass Header over the top of the grid
                        Positioned(
                          top: macTopInset,
                          left: 20,
                          right: 20,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LiquidGlass(
                                blurSigma: 26,
                                borderRadius: BorderRadius.circular(22),
                                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _buildDesktopTopBarRow(context, p, ui),
                                    const SizedBox(height: 10),
                                    _buildDesktopFilterBarRow(context, p, ui),
                                  ],
                                ),
                              ),
                              _buildSyncAlertBanner(
                                context,
                                p,
                                allMemes,
                                isMobile: false,
                              ),
                              if (ui.section == LibrarySection.tags &&
                                  counts.tagCounts.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: _buildTagStrip(context, p, ui, counts),
                                ),
                              if (ui.section == LibrarySection.trash)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: _buildTrashBanner(p),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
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

    return SizedBox(
      width: 242,
      child: LiquidGlass(
        blurSigma: 26,
        borderRadius: BorderRadius.circular(24),
        child: Column(
          children: [
            // Cute Kitten Brand Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 14, 14),
              child: Row(
                children: [
                  const MemeSyncLogoIcon(size: 42),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ovolite',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: p.textPrimary,
                            letterSpacing: -0.4,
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

            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  _SidebarNavItem(
                    icon: Icons.home_rounded,
                    label: '表情库',
                    count: counts.totalActive,
                    selected: !ui.showSettingsDesktop &&
                        ui.section == LibrarySection.all,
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

                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: notifier.toggleCategoriesExpanded,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.folder_outlined,
                            size: 17,
                            color: p.textSecondary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '分类',
                              style: TextStyle(
                                fontSize: 13,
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
                        padding: const EdgeInsets.only(left: 12, top: 2),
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
                    onTap: () =>
                        notifier.selectDesktopSection(LibrarySection.tags),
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

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Divider(height: 1, color: p.border.withValues(alpha: 0.7)),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: _SidebarNavItem(
                icon: Icons.settings_outlined,
                label: '设置',
                selected: ui.showSettingsDesktop,
                onTap: notifier.openDesktopSettings,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopTopBarRow(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    final activeCategory = ui.section == LibrarySection.category
        ? (ui.selectedCategory ?? '')
        : '';

    return Row(
      children: [
        Expanded(
          child: Container(
            height: 40,
            decoration: BoxDecoration(
              color: p.inputFill.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: p.border.withValues(alpha: 0.75)),
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: notifier.setSearchQuery,
              style: TextStyle(fontSize: 13.5, color: p.textPrimary),
              decoration: InputDecoration(
                hintText: '搜索表情包（支持标签、分类、颜文字 · 可直接拖入 GIF）',
                hintStyle: TextStyle(color: p.textSecondary, fontSize: 13),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: p.textSecondary,
                  size: 19,
                ),
                suffixIcon: ui.searchQuery.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          size: 17,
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
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),

        PopupMenuButton<String>(
          tooltip: '导入 GIF 或新建颜文字',
          offset: const Offset(0, 44),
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
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              gradient: p.brandGradient,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, color: p.onAccent, size: 18),
                const SizedBox(width: 4),
                Text(
                  '导入',
                  style: TextStyle(
                    color: p.onAccent,
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: p.onAccent,
                  size: 17,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),

        Tooltip(
          message: 'AI 自动分类整理（按方案 B / A 优先级）',
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: () => triggerAiClassificationFlow(context, ref),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: p.inputFill.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: p.border.withValues(alpha: 0.75)),
              ),
              child: Icon(
                Icons.auto_awesome_rounded,
                size: 19,
                color: p.textSecondary,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),

        Tooltip(
          message: ui.compactGrid ? '切换为标准网格' : '切换为紧凑网格',
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: notifier.toggleCompactGrid,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: p.inputFill.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: p.border.withValues(alpha: 0.75)),
              ),
              child: Icon(
                ui.compactGrid ? Icons.apps_rounded : Icons.grid_view_rounded,
                size: 19,
                color: p.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDesktopFilterBarRow(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);

    return Row(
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
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _sortModeLabel(ui.sortMode),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: p.textSecondary,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 17,
                  color: p.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ],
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
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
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

    return Padding(
      padding: EdgeInsets.only(top: isMobile ? 8 : 8),
      child: LiquidGlass(
        blurSigma: 20,
        borderRadius: BorderRadius.circular(14),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, size: 17, color: p.warningAmber),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                conflicts.isNotEmpty
                    ? '有 ${conflicts.length} 个条目存在云同步冲突，请手动选择保留版本。'
                    : auth.authNotice!,
                style: TextStyle(fontSize: 12, color: p.textPrimary),
              ),
            ),
            if (conflicts.isNotEmpty)
              TextButton(
                onPressed: () =>
                    LibraryActions.resolveConflict(context, ref, conflicts.first),
                child: const Text('处理'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrashBanner(MemeSyncPalette p) {
    return LiquidGlass(
      blurSigma: 20,
      borderRadius: BorderRadius.circular(14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Row(
        children: [
          Icon(Icons.delete_outline_rounded, size: 17, color: p.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '回收站中的条目保留 30 天，点击或右键即可恢复到表情库。',
              style: TextStyle(fontSize: 12.5, color: p.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MOBILE SHELL (Authentic Apple iOS 26 Floating Liquid Glass Architecture)
  // ---------------------------------------------------------------------------
  Widget _buildMobileShell(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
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
    final topSafe = MediaQuery.paddingOf(context).top;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;

    // Clearance so the first row of cards begins neatly beneath the separated
    // floating Liquid Glass pills and scrolls directly behind them with real
    // iOS 26 UIGlassEffect optical refraction!
    final double headerClearance = topSafe +
        (ui.mobileBottomTab == 0 ? 152.0 : 108.0) +
        (ui.mobileSearchVisible ? 52.0 : 0.0);

    final overlayStyle = isDark
        ? SystemUiOverlayStyle.light.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          )
        : SystemUiOverlayStyle.dark.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        extendBody: true,
        extendBodyBehindAppBar: true,
        body: LiquidGlassCanvasBackdrop(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Layer 1: Edge-to-edge scrolling content flowing behind Liquid Glass chrome
              if (isSettingsTab)
                Padding(
                  padding: EdgeInsets.only(top: topSafe),
                  child: const SettingsView(),
                )
              else if (items.isEmpty)
                Padding(
                  padding: EdgeInsets.only(top: headerClearance * 0.55),
                  child: _buildEmptyState(context, p, ui, isMobile: true),
                )
              else
                _buildMemeGrid(
                  context,
                  items: items,
                  crossAxisCount: 3,
                  spacing: 10,
                  borderRadius: 16,
                  padding: EdgeInsets.fromLTRB(
                    14,
                    headerClearance,
                    14,
                    bottomSafe + 102,
                  ),
                  holdPreviewController: _mobilePreviewCtrl,
                ),

              // Subtle top & bottom safe-area scroll edge softeners (Apple iOS 26 scrollEdgeEffect)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: topSafe + 42,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          p.canvas.withValues(alpha: isDark ? 0.72 : 0.78),
                          p.canvas.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: bottomSafe + 48,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          p.canvas.withValues(alpha: isDark ? 0.62 : 0.68),
                          p.canvas.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Layer 2: Separated Airy Apple iOS 26 Floating Liquid Glass Top Chrome
              if (!isSettingsTab)
                Positioned(
                  top: topSafe + 8,
                  left: 14,
                  right: 14,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Row 1: Floating Brand Liquid Glass Capsule + Circular Native Glass Search Orb
                      Row(
                        children: [
                          LiquidGlass(
                            isCapsule: true,
                            blurSigma: 26,
                            style: LiquidGlassStyle.regular,
                            padding: const EdgeInsets.fromLTRB(7, 5, 13, 5),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const MemeSyncLogoIcon(size: 30),
                                const SizedBox(width: 9),
                                Text(
                                  'ovolite',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: p.textPrimary,
                                    letterSpacing: -0.4,
                                  ),
                                ),
                                const SizedBox(width: 7),
                                CloudStatusBadge(
                                  status: ref.watch(cloudBadgeStatusProvider),
                                  size: 17,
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
                              ],
                            ),
                          ),
                          const Spacer(),
                          IosLiquidGlassButton(
                            sfSymbol: ui.mobileSearchVisible
                                ? 'xmark'
                                : 'magnifyingglass',
                            fallbackIcon: ui.mobileSearchVisible
                                ? Icons.close_rounded
                                : Icons.search_rounded,
                            tooltip: ui.mobileSearchVisible ? '关闭搜索' : '搜索',
                            size: 42,
                            pointSize: 16.5,
                            onPressed: () {
                              if (ui.mobileSearchVisible) {
                                _searchCtrl.clear();
                              }
                              notifier.toggleMobileSearch();
                            },
                          ),
                        ],
                      ),

                      // Expandable Liquid Glass Search Capsule
                      if (ui.mobileSearchVisible)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: LiquidGlass(
                            isCapsule: true,
                            blurSigma: 26,
                            style: LiquidGlassStyle.regular,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: SizedBox(
                              height: 40,
                              child: TextField(
                                controller: _searchCtrl,
                                autofocus: true,
                                onChanged: notifier.setSearchQuery,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: p.textPrimary,
                                ),
                                decoration: InputDecoration(
                                  hintText: '搜索表情包、分类或标签...',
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
                        ),

                      // Row 2: Native iOS 26 Liquid Glass Segmented Control (全部 / 收藏 / 分类)
                      if (ui.mobileBottomTab == 0) ...[
                        const SizedBox(height: 10),
                        IosLiquidGlassSegmented(
                          items: const ['全部', '收藏', '分类'],
                          selectedIndex: ui.mobileTopTab,
                          onChanged: notifier.setMobileTopTab,
                        ),
                      ],

                      // Row 3: Compact Floating Liquid Glass Filter Strip
                      const SizedBox(height: 8),
                      if (ui.mobileBottomTab == 0 && ui.mobileTopTab == 2)
                        _buildMobileCategoryChips(context, p, ui, counts)
                      else
                        _buildMobileTypeChips(context, p, ui),

                      _buildSyncAlertBanner(
                        context,
                        p,
                        allMemes,
                        isMobile: true,
                      ),
                    ],
                  ),
                ),

              // Layer 3: Signature Native iOS 26 UIGlassContainerEffect Floating Dock + '+' Orb
              // Smoothly fades out while hold-preview is active so the bottom drop pill owns the slot.
              Positioned(
                left: 16,
                right: 16,
                bottom: bottomSafe + 10,
                child: ListenableBuilder(
                  listenable: _mobilePreviewCtrl,
                  builder: (_, child) => IgnorePointer(
                    ignoring: _mobilePreviewCtrl.isActive,
                    child: AnimatedOpacity(
                      opacity: _mobilePreviewCtrl.isActive ? 0.0 : 1.0,
                      duration: const Duration(milliseconds: 140),
                      child: child,
                    ),
                  ),
                  child: IosLiquidGlassDock(
                    selectedIndex: ui.mobileBottomTab,
                    showAddButton: !isSettingsTab,
                    onTabSelected: notifier.setMobileBottomTab,
                    onAddPressed: () => _showMobileImportSheet(context, ui),
                  ),
                ),
              ),

              // Layer 4: Light-Hold Enlarged Animated GIF Preview + Scrub-to-Switch Overlay
              Positioned.fill(
                child: MobileGifPreviewOverlay(controller: _mobilePreviewCtrl),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTypeChips(
    BuildContext context,
    MemeSyncPalette p,
    LibraryUiState ui,
  ) {
    final notifier = ref.read(libraryUiProvider.notifier);
    return LiquidGlass(
      isCapsule: true,
      blurSigma: 22,
      style: LiquidGlassStyle.regular,
      padding: const EdgeInsets.all(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _FilterPill(
            label: '全部',
            compact: true,
            glassChild: true,
            selected: ui.typeFilter == LibraryTypeFilter.all,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.all),
          ),
          const SizedBox(width: 4),
          _FilterPill(
            label: 'GIF',
            compact: true,
            glassChild: true,
            selected: ui.typeFilter == LibraryTypeFilter.gif,
            onTap: () => notifier.setTypeFilter(LibraryTypeFilter.gif),
          ),
          const SizedBox(width: 4),
          _FilterPill(
            label: '颜文字',
            compact: true,
            glassChild: true,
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

    return LiquidGlass(
      isCapsule: true,
      blurSigma: 22,
      style: LiquidGlassStyle.regular,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: SizedBox(
        height: 30,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            _FilterPill(
              label: '全部',
              compact: true,
              glassChild: true,
              selected: ui.selectedCategory == null,
              onTap: () => notifier.setMobileTopTab(2),
            ),
            const SizedBox(width: 4),
            for (final cat in counts.allCategories) ...[
              _FilterPill(
                label: '$cat (${counts.categoryCounts[cat] ?? 0})',
                compact: true,
                glassChild: true,
                selected: ui.selectedCategory == cat,
                onTap: () => notifier.selectCategory(cat),
              ),
              const SizedBox(width: 4),
            ],
            _FilterPill(
              label: '回收站 (${counts.trashCount})',
              compact: true,
              glassChild: true,
              selected: ui.selectedCategory == '__TRASH__',
              onTap: () => notifier.selectCategory('__TRASH__'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showMobileImportSheet(
    BuildContext context,
    LibraryUiState ui,
  ) async {
    final p = MemeSyncPalette.of(context);
    final activeCat =
        (ui.selectedCategory != null && ui.selectedCategory != '__TRASH__')
            ? ui.selectedCategory!
            : '';
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: 0.24),
      builder: (ctx) {
        final bottomInset = MediaQuery.paddingOf(ctx).bottom;
        return Padding(
          padding: EdgeInsets.fromLTRB(12, 0, 12, bottomInset + 10),
          child: LiquidGlass(
            blurSigma: 28,
            style: LiquidGlassStyle.regular,
            borderRadius: BorderRadius.circular(30),
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 38,
                  height: 4.5,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: p.textSecondary.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                if (Platform.isIOS)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    leading: const Icon(Icons.photo_library_outlined),
                    title: const Text('从系统相册导入 GIF（无损原字节）'),
                    subtitle: const Text('不重编码、不写回相册，支持多选与跨应用拖拽'),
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
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                  leading: const Icon(Icons.folder_open_rounded),
                  title: Text(Platform.isAndroid ? '从系统文件 / 相册导入 GIF' : '从“文件”导入 GIF'),
                  subtitle: Text(
                    Platform.isAndroid
                        ? '选择本地或相册中的 .gif 原图（不重编码，支持多选）'
                        : '选择本地或 iCloud Drive 中的 .gif 文件',
                  ),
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
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Divider(
                    height: 1,
                    color: p.border.withValues(alpha: 0.55),
                  ),
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                  leading: const Icon(Icons.auto_fix_high_rounded),
                  title: const Text('AI 自动分类与打标'),
                  subtitle: const Text('按方案 B / A 优先级一键识别未分类表情包'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    triggerAiClassificationFlow(context, ref);
                  },
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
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
        );
      },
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
    MobileHoldPreviewController? holdPreviewController,
    DesktopHoverPreviewController? desktopHoverPreviewController,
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
          holdPreviewController: holdPreviewController,
          desktopHoverPreviewController: desktopHoverPreviewController,
          onPreviewOpenMenu: (targetMeme) =>
              LibraryActions.showItemContextMenu(context, ref, targetMeme, null),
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
    final isTrash = (!isMobile && ui.section == LibrarySection.trash) ||
        (isMobile && ui.selectedCategory == '__TRASH__');
    final isRecent = (!isMobile && ui.section == LibrarySection.recent) ||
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
                : '直接把 GIF 拖进窗口，或点击下方按钮导入本地 GIF / 颜文字。');

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: LiquidGlass(
            blurSigma: 22,
            useNativeIosGlass: false,
            borderRadius: BorderRadius.circular(26),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MemeSyncLogoIcon(size: 60),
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
                    fontSize: 13,
                    height: 1.5,
                    color: p.textSecondary,
                  ),
                ),
                if (!isTrash && !isRecent && ui.searchQuery.isEmpty) ...[
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      if (Platform.isIOS)
                        FilledButton.icon(
                          onPressed: () =>
                              LibraryActions.importGifFromIosPhotos(
                                  context, ref),
                          icon:
                              const Icon(Icons.photo_library_outlined, size: 17),
                          label: const Text('从相册导入'),
                        ),
                      FilledButton.icon(
                        onPressed: () =>
                            LibraryActions.importGifFromFiles(context, ref),
                        icon: const Icon(Icons.gif_box_outlined, size: 17),
                        label: const Text('导入 GIF'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            LibraryActions.addKaomoji(context, ref),
                        icon: const Icon(Icons.emoji_emotions_outlined, size: 17),
                        label: const Text('新建颜文字'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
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
      color: selected
          ? p.activeNavBg.withValues(alpha: 0.88)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9.5),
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
                    fontSize: 12,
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
    this.glassChild = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;
  final bool glassChild;

  @override
  Widget build(BuildContext context) {
    final p = MemeSyncPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return GestureDetector(
      onTap: onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 13 : 16,
            vertical: compact ? 5 : 7,
          ),
          decoration: BoxDecoration(
            gradient: selected && !glassChild ? p.brandGradient : null,
            color: selected
                ? (glassChild
                    ? (isDark
                        ? Colors.white.withValues(alpha: 0.22)
                        : Colors.black.withValues(alpha: 0.11))
                    : null)
                : (glassChild
                    ? Colors.transparent
                    : p.pillInactiveBg.withValues(alpha: 0.72)),
            borderRadius: BorderRadius.circular(999),
            border: (selected || glassChild)
                ? null
                : Border.all(color: p.border.withValues(alpha: 0.75)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: compact ? 12 : 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? (glassChild ? p.textPrimary : p.onAccent)
                  : p.pillInactiveFg,
            ),
          ),
        ),
      ),
    );
  }
}
