import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';
import '../../core/database/app_database.dart';
import '../../core/gif/gif_thumbnailer.dart';
import '../../core/storage/account_storage.dart';
import '../sync/cloud_gateway.dart';
import '../sync/sync_engine.dart';
import 'secure_session_storage.dart';

class CloudAuthState {
  const CloudAuthState({
    this.initialized = false,
    this.config,
    this.userId,
    this.userEmail,
    this.authNotice,
    this.isBusy = false,
    this.lastSyncSummary,
    this.isSyncing = false,
    this.lastSyncedAt,
    this.syncError,
  });

  final bool initialized;
  final SupabaseConfig? config;
  final String? userId;
  final String? userEmail;
  final String? authNotice;
  final bool isBusy;
  final SyncRunSummary? lastSyncSummary;
  final bool isSyncing;
  final DateTime? lastSyncedAt;
  final String? syncError;

  bool get isConfigured => config?.isConfigured == true;
  bool get isSignedIn => userId != null && userId!.isNotEmpty;

  CloudAuthState copyWith({
    bool? initialized,
    SupabaseConfig? config,
    bool clearConfig = false,
    String? userId,
    bool clearUser = false,
    String? userEmail,
    String? authNotice,
    bool clearAuthNotice = false,
    bool? isBusy,
    SyncRunSummary? lastSyncSummary,
    bool? isSyncing,
    DateTime? lastSyncedAt,
    String? syncError,
    bool clearSyncError = false,
  }) {
    return CloudAuthState(
      initialized: initialized ?? this.initialized,
      config: clearConfig ? null : (config ?? this.config),
      userId: clearUser ? null : (userId ?? this.userId),
      userEmail: clearUser ? null : (userEmail ?? this.userEmail),
      authNotice: clearAuthNotice ? null : (authNotice ?? this.authNotice),
      isBusy: isBusy ?? this.isBusy,
      lastSyncSummary: lastSyncSummary ?? this.lastSyncSummary,
      isSyncing: isSyncing ?? this.isSyncing,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      syncError: clearSyncError ? null : (syncError ?? this.syncError),
    );
  }
}

/// Manages Supabase configuration, Keychain-backed auth sessions, Realtime
/// hint channel, periodic foreground sync, and account switching.
///
/// Cold-start performance architecture:
/// 1. **Instant local phase (~10–20ms, zero network)**: loads public config and
///    persisted session JSON from Keychain/sandbox vault, extracts the cached
///    `user.id` synchronously, marks `initialized = true`, and unblocks
///    `appEnvironmentProvider` so the user's real account SQLite DB opens on
///    the very first frame (never flashing the old `local_offline` DB).
/// 2. **Background network phase (non-blocking)**: runs `recoverSession`
///    asynchronously over HTTPS to refresh expired JWTs; only once hydrated
///    does it subscribe Realtime and run incremental `SyncEngine.syncNow()`.
class CloudAuthController extends Notifier<CloudAuthState> {
  final SupabaseConfigStore _configStore = const SupabaseConfigStore();

  SupabaseClient? _client;
  SecureSupabaseLocalStorage? _sessionStorage;
  StreamSubscription<AuthState>? _authSub;
  RealtimeChannel? _realtimeChannel;
  Timer? _periodicSyncTimer;
  SyncEngine? _activeEngine;

  final Completer<void> _localBootstrapCompleter = Completer<void>();
  bool _sessionHydrated = false;
  int _clientGeneration = 0;
  Future<void>? _inFlightHydration;
  String? _lastPersistedSession;

  AppDatabase? _attachedDb;
  AccountStorage? _attachedStorage;
  GifThumbnailGenerator? _attachedThumbnailer;

  SupabaseClient? get client => _client;
  SyncEngine? get activeEngine => _activeEngine;
  bool get isSessionHydrated => _sessionHydrated;

  /// Returns the active [SyncEngine] immediately if ready, or awaits any
  /// in-flight cold-start background session hydration before returning.
  Future<SyncEngine?> waitForActiveEngine() async {
    if (_activeEngine != null) return _activeEngine;
    final pending = _inFlightHydration;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    return _activeEngine;
  }

  /// Resolves as soon as the pure-local config + Keychain/vault read finishes
  /// (~10–20ms, NEVER waits on network `recoverSession`).
  Future<void> waitForLocalAuthReady() => _localBootstrapCompleter.future;

  void _completeLocalBootstrap() {
    if (!_localBootstrapCompleter.isCompleted) {
      _localBootstrapCompleter.complete();
    }
  }

  @override
  CloudAuthState build() {
    ref.onDispose(_disposeResources);
    Future.microtask(_bootstrap);
    return const CloudAuthState();
  }

  Future<void> _bootstrap() async {
    try {
      final config = await _configStore.load();
      if (config == null) {
        state = state.copyWith(initialized: true);
        return;
      }
      await _initClientWithConfig(config);
    } catch (_) {
      state = state.copyWith(initialized: true);
    } finally {
      _completeLocalBootstrap();
    }
  }

  Future<void> saveAndConnectConfig(SupabaseConfig config) async {
    final validationErr = config.validate();
    if (validationErr != null) {
      throw FormatException(validationErr);
    }
    state = state.copyWith(isBusy: true, clearAuthNotice: true);
    try {
      await _configStore.save(config);
      await _initClientWithConfig(config);
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<void> _initClientWithConfig(SupabaseConfig config) async {
    await _disposeClientOnly();
    final gen = ++_clientGeneration;
    _sessionHydrated = false;
    _inFlightHydration = null;

    final storage = SecureSupabaseLocalStorage();
    _sessionStorage = storage;

    // Create an isolated SupabaseClient backed by Keychain session storage so
    // switching project config at runtime works cleanly without global singleton lock.
    final authOptions = FlutterAuthClientOptions(
      localStorage: storage,
      autoRefreshToken: true,
    );

    final client = SupabaseClient(
      config.url.trim(),
      config.anonKey.trim(),
      authOptions: authOptions,
    );
    _client = client;

    // Phase 1 (Pure local, ~5–15ms, ZERO network):
    // Read persisted session JSON and immediately restore the cached account
    // scope so the UI opens the real account SQLite DB on frame 1 without
    // flashing the legacy `local_offline` DB or waiting 3–4s for HTTPS refresh.
    final persisted = await storage.accessToken();
    _lastPersistedSession = persisted;
    final cachedUser = (persisted != null && persisted.isNotEmpty)
        ? extractCachedUser(persisted)
        : null;

    String? initialNotice;
    if ((persisted == null || persisted.isEmpty) && storage.hadReadRecovery) {
      initialNotice = '检测到签名证书变化导致 Keychain 凭证不可读，请重新登录（本地文件不受影响）。';
    }

    _authSub = client.auth.onAuthStateChange.listen((authEvent) async {
      if (gen != _clientGeneration) return;
      final session = authEvent.session;

      // Ignore the synthetic initialSession(null) fired before background
      // recoverSession completes so we never flash back to local_offline.
      if (authEvent.event == AuthChangeEvent.initialSession &&
          session == null) {
        return;
      }

      if (session != null) {
        _sessionHydrated = true;
        final jsonStr = session.toJsonString();
        _lastPersistedSession = jsonStr;
        try {
          await storage.persistSession(jsonStr);
        } catch (_) {}
      } else if (authEvent.event == AuthChangeEvent.signedOut) {
        _sessionHydrated = false;
        _lastPersistedSession = null;
        await storage.removePersistedSession();
      }

      final user = session?.user;
      final prevUid = state.userId;
      state = state.copyWith(
        initialized: true,
        config: config,
        userId: user?.id,
        userEmail: user?.email,
        clearUser: user == null,
        authNotice:
            authEvent.event == AuthChangeEvent.signedOut && prevUid != null
                ? '已退出云端登录。'
                : state.authNotice,
        clearAuthNotice: session != null,
      );

      if (user == null) {
        _detachSyncEngine();
      } else {
        _activateRealtimeAndSyncIfReady();
      }
    });

    // Immediately expose local cached userId and unblock appEnvironmentProvider!
    state = state.copyWith(
      initialized: true,
      config: config,
      userId: cachedUser?.id,
      userEmail: cachedUser?.email,
      clearUser: cachedUser == null,
      authNotice: initialNotice,
      clearAuthNotice: initialNotice == null,
    );
    _completeLocalBootstrap();

    // Phase 2 (Background network hydrate, non-blocking):
    if (persisted != null && persisted.isNotEmpty) {
      _inFlightHydration = _hydrateSessionInBackground(
        gen: gen,
        config: config,
        client: client,
        storage: storage,
        persisted: persisted,
      );
      unawaited(_inFlightHydration);
    }
  }

  Future<void> _hydrateSessionInBackground({
    required int gen,
    required SupabaseConfig config,
    required SupabaseClient client,
    required SecureSupabaseLocalStorage storage,
    required String persisted,
  }) async {
    try {
      final recovered = await client.auth.recoverSession(persisted);
      if (gen != _clientGeneration) return;

      final session = recovered.session;
      if (session != null) {
        _sessionHydrated = true;
        final serialized = session.toJsonString();
        _lastPersistedSession = serialized;
        try {
          await storage.persistSession(serialized);
        } catch (_) {}

        state = state.copyWith(
          initialized: true,
          config: config,
          userId: session.user.id,
          userEmail: session.user.email,
          clearAuthNotice: true,
        );
        _activateRealtimeAndSyncIfReady();
      }
    } on AuthException catch (e) {
      if (gen != _clientGeneration) return;
      final msg = e.message.toLowerCase();
      final isDefinitelyRevoked = msg.contains('invalid_grant') ||
          msg.contains('refresh_token_not_found') ||
          msg.contains('session_missing') ||
          msg.contains('invalid refresh token');
      if (isDefinitelyRevoked) {
        _sessionHydrated = false;
        _lastPersistedSession = null;
        await storage.removePersistedSession();
        _detachSyncEngine();
        state = state.copyWith(
          initialized: true,
          clearUser: true,
          authNotice: '登录凭证已失效，请重新登录（本地文件不受影响）。',
        );
      } else {
        // Transient server error: keep the user smoothly on their real local DB.
        state = state.copyWith(
          authNotice: '当前离线，已使用本机缓存登录状态，联网后自动刷新令牌。',
        );
      }
    } catch (_) {
      if (gen != _clientGeneration) return;
      // Offline / DNS / timeout: keep cached account open without disruption.
      state = state.copyWith(
        authNotice: '当前离线，已保留本机登录状态，联网后自动同步。',
      );
    } finally {
      if (gen == _clientGeneration) {
        _inFlightHydration = null;
      }
    }
  }

  /// Called by `appEnvironmentProvider` when the account-scoped DB & storage are ready.
  void attachAccountStorage({
    required AppDatabase db,
    required AccountStorage storage,
    required GifThumbnailGenerator thumbnailer,
  }) {
    final uid = state.userId;
    if (_client == null || uid == null || uid.isEmpty) {
      _attachedDb = null;
      _attachedStorage = null;
      _attachedThumbnailer = null;
      _detachSyncEngine();
      return;
    }

    _attachedDb = db;
    _attachedStorage = storage;
    _attachedThumbnailer = thumbnailer;

    // Wait for background recoverSession before starting Realtime/network sync
    // so we never issue 401 calls with an expired JWT during cold start.
    _activateRealtimeAndSyncIfReady();
  }

  void _activateRealtimeAndSyncIfReady() {
    final client = _client;
    final db = _attachedDb;
    final storage = _attachedStorage;
    final thumbnailer = _attachedThumbnailer;
    final uid = state.userId;

    if (client == null ||
        db == null ||
        storage == null ||
        thumbnailer == null ||
        uid == null ||
        uid.isEmpty ||
        !_sessionHydrated ||
        client.auth.currentUser == null) {
      return;
    }

    if (_activeEngine != null &&
        identical(_activeEngine!.db, db) &&
        _activeEngine!.accountId == uid) {
      return;
    }

    _detachSyncEngine();
    final gateway = SupabaseCloudGateway(client);
    final engine = SyncEngine(
      db: db,
      storage: storage,
      thumbnailer: thumbnailer,
      gateway: gateway,
      onStatusChanged: () {
        state = state.copyWith(isSyncing: _activeEngine?.isSyncing ?? false);
      },
    );
    _activeEngine = engine;

    // Subscribe to Realtime as a lightweight hint to trigger a full-snapshot pull.
    try {
      _realtimeChannel = client
          .channel('memesync_hint_$uid')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'memes',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: uid,
            ),
            callback: (_) {
              triggerSync();
            },
          )
          .subscribe();
    } catch (_) {
      // Realtime is strictly an optimization hint; periodic + manual sync remain authoritative.
    }

    _periodicSyncTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      triggerSync();
    });

    // Kick off background incremental sync without blocking UI.
    Future.microtask(triggerSync);
  }

  Future<void> signIn({
    required String email,
    required String password,
  }) async {
    final client = _client;
    if (client == null) {
      throw const AuthException('请先配置 Supabase Project URL 与 Anon Key。');
    }

    state = state.copyWith(isBusy: true, clearAuthNotice: true, clearSyncError: true);
    try {
      final response = await client.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );
      final session = response.session;
      if (session != null) {
        _sessionHydrated = true;
        final serialized = session.toJsonString();
        _lastPersistedSession = serialized;
        try {
          await _sessionStorage?.persistSession(serialized);
        } catch (_) {
          // Keep active in-memory session even if unsigned macOS Keychain rejects write.
        }
      }
      state = state.copyWith(
        initialized: true,
        userId: response.user?.id,
        userEmail: response.user?.email,
        clearAuthNotice: true,
      );
      _activateRealtimeAndSyncIfReady();
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<void> sendPasswordReset(String email) async {
    final client = _client;
    if (client == null) {
      throw const AuthException('请先配置 Supabase 项目信息。');
    }
    state = state.copyWith(isBusy: true);
    try {
      await client.auth.resetPasswordForEmail(email.trim());
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  /// Signs out cleanly; caller explicitly controls whether to delete local
  /// cached files for the signed-out account (default: keep local offline data).
  Future<void> signOut({
    required bool clearLocalAccountData,
    AccountStorage? currentAccountStorage,
  }) async {
    final uid = state.userId;
    state = state.copyWith(isBusy: true);
    try {
      _clientGeneration++;
      _sessionHydrated = false;
      _inFlightHydration = null;
      _lastPersistedSession = null;
      _attachedDb = null;
      _attachedStorage = null;
      _attachedThumbnailer = null;
      _detachSyncEngine();
      try {
        await _client?.auth.signOut();
      } catch (_) {
        // Proceed with local sign-out even when offline.
      }
      await _sessionStorage?.removePersistedSession();

      state = state.copyWith(
        clearUser: true,
        clearSyncError: true,
        isSyncing: false,
      );

      if (clearLocalAccountData &&
          uid != null &&
          currentAccountStorage != null &&
          currentAccountStorage.accountScope == uid) {
        // Give Drift a brief beat to close when provider rebuilds.
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (await currentAccountStorage.rootDir.exists()) {
          await currentAccountStorage.rootDir.delete(recursive: true);
        }
      }
    } finally {
      state = state.copyWith(isBusy: false);
    }
  }

  Future<SyncRunSummary?> triggerSync({bool retryFailed = false}) async {
    if (!state.isSignedIn) return null;

    // If background JWT refresh is still running (or failed earlier while offline),
    // complete/retry hydration before attempting network sync.
    if (!_sessionHydrated) {
      if (_inFlightHydration != null) {
        await _inFlightHydration;
      } else if (_client != null &&
          _sessionStorage != null &&
          state.config != null &&
          _lastPersistedSession != null &&
          _lastPersistedSession!.isNotEmpty) {
        final gen = _clientGeneration;
        _inFlightHydration = _hydrateSessionInBackground(
          gen: gen,
          config: state.config!,
          client: _client!,
          storage: _sessionStorage!,
          persisted: _lastPersistedSession!,
        );
        await _inFlightHydration;
      }
    }

    final engine = _activeEngine;
    if (engine == null || !state.isSignedIn || !_sessionHydrated) return null;

    final summary = await engine.syncNow(retryFailed: retryFailed);
    state = state.copyWith(
      lastSyncSummary: summary,
      isSyncing: false,
      lastSyncedAt: summary.ok ? DateTime.now().toUtc() : state.lastSyncedAt,
      syncError: summary.errorMessage ??
          (summary.failedCount > 0 ? '有 ${summary.failedCount} 项同步失败' : null),
      clearSyncError: summary.ok,
    );
    return summary;
  }

  SupabaseCloudGateway? get gateway {
    final c = _client;
    if (c == null || !state.isSignedIn || !_sessionHydrated) return null;
    return SupabaseCloudGateway(c);
  }

  /// Detaches the active sync engine if it was bound to [db] (called before closing [db]).
  void detachAccountStorage(AppDatabase db) {
    if (identical(_attachedDb, db)) {
      _attachedDb = null;
      _attachedStorage = null;
      _attachedThumbnailer = null;
    }
    if (_activeEngine != null && identical(_activeEngine!.db, db)) {
      _detachSyncEngine();
    }
  }

  /// Extracts `{id, email}` synchronously from a locally stored session JSON
  /// so cold start can immediately open the right account SQLite DB without
  /// waiting for a network round-trip.
  static ({String id, String? email})? extractCachedUser(String sessionJson) {
    try {
      final map = jsonDecode(sessionJson);
      if (map is Map<String, dynamic>) {
        final dynamic sessionMap =
            (map['currentSession'] is Map<String, dynamic>)
                ? map['currentSession']
                : map;
        if (sessionMap is Map<String, dynamic>) {
          final user = sessionMap['user'];
          if (user is Map<String, dynamic>) {
            final id = user['id']?.toString();
            if (id != null && id.isNotEmpty) {
              return (id: id, email: user['email']?.toString());
            }
          }
        }
      }
    } catch (_) {}
    return null;
  }

  void _detachSyncEngine() {
    _periodicSyncTimer?.cancel();
    _periodicSyncTimer = null;
    final ch = _realtimeChannel;
    _realtimeChannel = null;
    if (ch != null) {
      _client?.removeChannel(ch);
    }
    _activeEngine = null;
  }

  Future<void> _disposeClientOnly() async {
    _detachSyncEngine();
    await _authSub?.cancel();
    _authSub = null;
    await _client?.dispose();
    _client = null;
  }

  void _disposeResources() {
    _clientGeneration++;
    _completeLocalBootstrap();
    _periodicSyncTimer?.cancel();
    _authSub?.cancel();
    _client?.dispose();
  }
}

final cloudAuthProvider =
    NotifierProvider<CloudAuthController, CloudAuthState>(
  CloudAuthController.new,
);

extension _SessionSerialize on Session {
  /// Serializes directly to `Session.toJson()` (the exact flat JSON format
  /// expected by `gotrue`'s `recoverSession`).
  String toJsonString() {
    return jsonEncode(this.toJson());
  }
}
