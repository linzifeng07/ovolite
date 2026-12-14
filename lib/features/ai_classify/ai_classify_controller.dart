import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/models/meme_item.dart';
import '../auth/cloud_auth_controller.dart';
import '../sync/cloud_gateway.dart';
import 'ai_classify_config.dart';
import 'gif_frame_collage.dart';
import 'vision_classifier_client.dart';

class AiClassifyState {
  const AiClassifyState({
    this.initialized = false,
    this.settings = const AiClassifySettings(),
    this.organizeTokens = const <IngestTokenInfo>[],
    this.loadingTokens = false,
    this.justCreatedOrganizeToken,
    this.testingConnection = false,
    this.isRunningBatch = false,
    this.batchCompleted = 0,
    this.batchTotal = 0,
    this.lastStatusNote,
  });

  final bool initialized;
  final AiClassifySettings settings;
  final List<IngestTokenInfo> organizeTokens;
  final bool loadingTokens;
  final CreatedIngestToken? justCreatedOrganizeToken;
  final bool testingConnection;
  final bool isRunningBatch;
  final int batchCompleted;
  final int batchTotal;
  final String? lastStatusNote;

  AiClassifyState copyWith({
    bool? initialized,
    AiClassifySettings? settings,
    List<IngestTokenInfo>? organizeTokens,
    bool? loadingTokens,
    CreatedIngestToken? justCreatedOrganizeToken,
    bool clearJustCreatedToken = false,
    bool? testingConnection,
    bool? isRunningBatch,
    int? batchCompleted,
    int? batchTotal,
    String? lastStatusNote,
    bool clearLastStatusNote = false,
  }) {
    return AiClassifyState(
      initialized: initialized ?? this.initialized,
      settings: settings ?? this.settings,
      organizeTokens: organizeTokens ?? this.organizeTokens,
      loadingTokens: loadingTokens ?? this.loadingTokens,
      justCreatedOrganizeToken: clearJustCreatedToken
          ? null
          : (justCreatedOrganizeToken ?? this.justCreatedOrganizeToken),
      testingConnection: testingConnection ?? this.testingConnection,
      isRunningBatch: isRunningBatch ?? this.isRunningBatch,
      batchCompleted: batchCompleted ?? this.batchCompleted,
      batchTotal: batchTotal ?? this.batchTotal,
      lastStatusNote: clearLastStatusNote
          ? null
          : (lastStatusNote ?? this.lastStatusNote),
    );
  }
}

class AiClassifyController extends Notifier<AiClassifyState> {
  final AiClassifyConfigStore _store = AiClassifyConfigStore();
  final VisionClassifierClient _client = VisionClassifierClient();
  bool _cancelRequested = false;

  @override
  AiClassifyState build() {
    Future.microtask(_bootstrap);
    return const AiClassifyState();
  }

  Future<void> _bootstrap() async {
    final loaded = await _store.load();
    state = state.copyWith(initialized: true, settings: loaded);
    await syncCloudOrganizeStateIfSignedIn();
  }

  Future<void> syncCloudOrganizeStateIfSignedIn() async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) return;
    try {
      final remote = await gw.getAiOrganizeSettings();
      if (remote != null) {
        final merged = state.settings.copyWith(
          museBridgeEnabled: remote.organizeApiEnabled,
          allowNewCategories: remote.allowNewCategories,
          primaryProvider: AiClassifyProviderKind.fromWire(remote.priorityPrimary),
        );
        state = state.copyWith(settings: merged);
        await _store.save(merged);
      }
    } catch (_) {
      // Migration 202612140001 might not be applied on Supabase yet; stay graceful.
    }
    await refreshOrganizeTokens();
  }

  Future<void> _persistAndSyncRemote(AiClassifySettings next) async {
    state = state.copyWith(settings: next);
    await _store.save(next);
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw != null) {
      try {
        await gw.setAiOrganizeSettings(
          organizeApiEnabled: next.museBridgeEnabled,
          allowNewCategories: next.allowNewCategories,
          priorityPrimary: next.primaryProvider.wireValue,
        );
      } catch (_) {
        // Offline or migration not yet applied; local preference still takes effect.
      }
    }
  }

  /// Scheme B independent toggle.
  Future<void> setAppApiEnabled(bool enabled) async {
    await _persistAndSyncRemote(state.settings.copyWith(appApiEnabled: enabled));
  }

  /// Scheme A independent toggle (also syncs to Supabase `user_ai_settings`).
  Future<void> setMuseBridgeEnabled(bool enabled) async {
    await _persistAndSyncRemote(
      state.settings.copyWith(museBridgeEnabled: enabled),
    );
  }

  /// Swap priority between B > A and A > B.
  Future<void> swapPriority() async {
    final nextPrimary =
        state.settings.primaryProvider == AiClassifyProviderKind.appVisionApi
            ? AiClassifyProviderKind.museBridge
            : AiClassifyProviderKind.appVisionApi;
    await _persistAndSyncRemote(
      state.settings.copyWith(primaryProvider: nextPrimary),
    );
  }

  Future<void> setPrimaryProvider(AiClassifyProviderKind provider) async {
    await _persistAndSyncRemote(
      state.settings.copyWith(primaryProvider: provider),
    );
  }

  Future<void> saveAppApiConfig({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    await _persistAndSyncRemote(
      state.settings.copyWith(
        baseUrl: baseUrl.trim(),
        apiKey: apiKey.trim(),
        model: model.trim(),
      ),
    );
  }

  Future<void> updateOptions({
    bool? allowNewCategories,
    bool? onlyUnclassified,
    bool? autoClassifyOnImport,
    bool? use4FrameCollage,
  }) async {
    await _persistAndSyncRemote(
      state.settings.copyWith(
        allowNewCategories: allowNewCategories,
        onlyUnclassified: onlyUnclassified,
        autoClassifyOnImport: autoClassifyOnImport,
        use4FrameCollage: use4FrameCollage,
      ),
    );
  }

  Future<({bool ok, String message})> testAppApiConnection() async {
    state = state.copyWith(testingConnection: true);
    try {
      return await _client.testConnection(state.settings);
    } finally {
      state = state.copyWith(testingConnection: false);
    }
  }

  // ---------------------------------------------------------------------------
  // Scheme A: Organize Token Management (`ms_org_...`)
  // ---------------------------------------------------------------------------

  Future<void> refreshOrganizeTokens() async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) return;
    state = state.copyWith(loadingTokens: true);
    try {
      final list = await gw.listOrganizeTokens();
      state = state.copyWith(organizeTokens: list, loadingTokens: false);
    } catch (_) {
      state = state.copyWith(loadingTokens: false);
    }
  }

  Future<CreatedIngestToken> createOrganizeToken(String label) async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) {
      throw StateError('请先登录 Supabase 云同步账户。');
    }
    final created = await gw.createOrganizeToken(
      label.trim().isEmpty ? 'Muse 分类整理' : label.trim(),
    );
    state = state.copyWith(justCreatedOrganizeToken: created);
    await refreshOrganizeTokens();
    return created;
  }

  Future<void> revokeOrganizeToken(String tokenId) async {
    final gw = ref.read(cloudAuthProvider.notifier).gateway;
    if (gw == null) return;
    await gw.revokeOrganizeToken(tokenId);
    if (state.justCreatedOrganizeToken?.id == tokenId) {
      state = state.copyWith(clearJustCreatedToken: true);
    }
    await refreshOrganizeTokens();
  }

  /// Selects items eligible for classification under current settings.
  List<MemeRecord> selectCandidates(
    List<MemeRecord> allMemes, {
    int maxItems = 30,
  }) {
    final onlyUnclassified = state.settings.onlyUnclassified;
    final active = allMemes.where((m) => !m.isDeleted);
    final matched = active.where((m) {
      if (!onlyUnclassified) return true;
      return m.category.trim().isEmpty ||
          m.tags.isEmpty ||
          looksLikeMessyAutoTitle(m.title);
    }).toList(growable: false);
    if (matched.length <= maxItems) return matched;
    return matched.sublist(0, maxItems);
  }

  void cancelActiveBatch() {
    _cancelRequested = true;
  }

  /// Runs Scheme B (App Vision API) across [candidates] with bounded 2-way
  /// concurrency and streams live progress via [onItemFinished].
  Future<List<AiClassifySuggestion>> runAppApiBatch({
    required List<MemeRecord> candidates,
    required List<String> existingCategories,
    void Function(int completed, int total, AiClassifySuggestion latest)?
        onItemFinished,
  }) async {
    if (candidates.isEmpty) return const <AiClassifySuggestion>[];
    final settings = state.settings;
    final service = ref.read(libraryServiceProvider);

    _cancelRequested = false;
    state = state.copyWith(
      isRunningBatch: true,
      batchCompleted: 0,
      batchTotal: candidates.length,
    );

    final results = List<AiClassifySuggestion?>.filled(candidates.length, null);
    var nextIndex = 0;
    var completed = 0;

    Future<void> worker() async {
      while (!_cancelRequested) {
        final idx = nextIndex++;
        if (idx >= candidates.length) return;
        final meme = candidates[idx];

        Uint8List? imagePngBytes;
        if (meme.isGif) {
          imagePngBytes = await _prepareGifVisionPayload(
            meme: meme,
            service: service,
            use4FrameCollage: settings.use4FrameCollage,
          );
        }

        final suggestion = await _client.classifyMeme(
          meme: meme,
          existingCategories: existingCategories,
          settings: settings,
          imagePngBytes: imagePngBytes,
        );
        results[idx] = suggestion;
        completed++;
        state = state.copyWith(batchCompleted: completed);
        onItemFinished?.call(completed, candidates.length, suggestion);
      }
    }

    try {
      const concurrency = 2;
      await Future.wait([
        for (var i = 0; i < concurrency; i++) worker(),
      ]);
    } finally {
      state = state.copyWith(isRunningBatch: false);
    }

    return results.whereType<AiClassifySuggestion>().toList(growable: false);
  }

  /// Silently auto-classifies freshly imported items when Scheme B is enabled,
  /// configured, and `autoClassifyOnImport` is switched on.
  Future<int> maybeAutoClassifyImported(List<MemeRecord> imported) async {
    final s = state.settings;
    if (!s.appApiEnabled ||
        !s.autoClassifyOnImport ||
        !s.isAppApiConfigured ||
        imported.isEmpty) {
      return 0;
    }

    final candidates = imported.where((m) {
      if (m.isDeleted) return false;
      return m.category.trim().isEmpty ||
          m.tags.isEmpty ||
          looksLikeMessyAutoTitle(m.title);
    }).toList(growable: false);
    if (candidates.isEmpty) return 0;

    final counts = ref.read(libraryCountsProvider);
    final suggestions = await runAppApiBatch(
      candidates: candidates,
      existingCategories: counts.allCategories,
    );
    final valid = suggestions
        .where((s) => !s.hasError && s.hasMeaningfulChange)
        .toList(growable: false);
    if (valid.isEmpty) return 0;
    return applySuggestions(valid);
  }

  /// Persists approved AI suggestions into local SQLite (and queues SyncEngine
  /// outbox mutations automatically for cross-device sync).
  Future<int> applySuggestions(List<AiClassifySuggestion> suggestions) async {
    final service = ref.read(libraryServiceProvider);
    final uiNotifier = ref.read(libraryUiProvider.notifier);
    var applied = 0;

    for (final s in suggestions) {
      if (!s.selected || s.hasError || !s.hasMeaningfulChange) continue;
      await service.updateMetadata(
        id: s.meme.id,
        title: s.suggestedTitle,
        category: s.suggestedCategory,
        tags: s.suggestedTags,
        isFavorite: s.meme.isFavorite,
      );
      if (s.suggestedCategory.trim().isNotEmpty) {
        await uiNotifier.addCustomCategory(s.suggestedCategory);
      }
      applied++;
    }
    return applied;
  }

  Future<Uint8List?> _prepareGifVisionPayload({
    required MemeRecord meme,
    required dynamic service,
    required bool use4FrameCollage,
  }) async {
    final File? orig = service.resolveOriginalFile(meme) as File?;
    if (orig != null && await orig.exists()) {
      final bytes = await orig.readAsBytes();
      final collage = await buildGifVisionInputPng(
        bytes,
        use4FrameCollage: use4FrameCollage,
      );
      if (collage != null) return collage;
    }
    // Fallback to static thumbnail PNG when full GIF hasn't been downloaded yet.
    final File? thumb = service.resolveThumbFile(meme) as File?;
    if (thumb != null && await thumb.exists()) {
      return thumb.readAsBytes();
    }
    return null;
  }

  static String buildMuseOrganizePrompt({
    required String endpointUrl,
    required String token,
    required List<String> existingCategories,
    required bool allowNewCategories,
    required int pendingCount,
  }) {
    final catRule = allowNewCategories
        ? '优先归入现有分类（${existingCategories.join("、")}），不合适可新建简短中文分类'
        : '严格从现有分类中选择（${existingCategories.join("、")}），不要新建分类';

    return '''
请帮我整理 ovolite 表情包库里待分类的条目（当前约 $pendingCount 条，仅限整理元数据，不可删库）：

- 整理接口：$endpointUrl
- 请求头：X-MemeSync-Organize-Token: $token
- 分类规则：$catRule

步骤 1：拉取待分类列表与 5 分钟有效签名预览图：
curl -sG "$endpointUrl" \\
  -H "X-MemeSync-Organize-Token: $token" \\
  --data-urlencode "filter=unclassified" \\
  --data-urlencode "limit=15"

步骤 2：看完每张图（优先看 gif_signed_url 了解完整动图，或 thumb_signed_url）后，先给我列一份简明预览或直接批量写回 title / category / tags（带 base_revision 防冲突）：
curl -X POST "$endpointUrl" \\
  -H "X-MemeSync-Organize-Token: $token" \\
  -H "Content-Type: application/json" \\
  -d '{"items":[{"id":"条目UUID","base_revision":1,"title":"生动中文名","category":"猫猫","tags":["猫猫","可爱","表情"],"only_if_empty":true}]}'
''';
  }
}

final aiClassifyProvider =
    NotifierProvider<AiClassifyController, AiClassifyState>(
  AiClassifyController.new,
);
