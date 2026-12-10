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
class CloudAuthController extends Notifier<CloudAuthState> {
  final SupabaseConfigStore _configStore = const SupabaseConfigStore();

  SupabaseClient? _client;
  SecureSupabaseLocalStorage? _sessionStorage;
  StreamSubscription<AuthState>? _authSub;
  RealtimeChannel? _realtimeChannel;
  Timer? _periodicSyncTimer;
  SyncEngine? _activeEngine;

  SupabaseClient? get client => _client;
  SyncEngine? get activeEngine => _activeEngine;

  @override
  CloudAuthState build() {
    ref.onDispose(_disposeResources);
    Future.microtask(_bootstrap);
    return const CloudAuthState();
  }

  Future<void> _bootstrap() async {
    final config = await _configStore.load();
    if (config == null) {
      state = state.copyWith(initialized: true);
      return;
    }
    await _initClientWithConfig(config);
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

    // Attempt to restore persisted session from OS Keychain / sandbox vault.
    // IMPORTANT: Never delete credentials on transient network/offline errors!
    ({String id, String? email})? offlineFallbackUser;
    final persisted = await storage.accessToken();
    if (persisted != null && persisted.isNotEmpty) {
      try {
        final recovered = await client.auth.recoverSession(persisted);
        if (recovered.session != null) {
          await storage.persistSession(recovered.session!.toJsonString());
        }
      } on AuthException catch (e) {
        final msg = e.message.toLowerCase();
        final isDefinitelyRevoked = msg.contains('invalid_grant') ||
            msg.contains('refresh_token_not_found') ||
            msg.contains('session_missing') ||
            msg.contains('invalid refresh token');
        if (isDefinitelyRevoked) {
          await storage.removePersistedSession();
          state = state.copyWith(
            authNotice: '登录凭证已失效，请重新登录（本地文件不受影响）。',
          );
        } else {
          offlineFallbackUser = _extractCachedUser(persisted);
          if (offlineFallbackUser != null) {
            state = state.copyWith(
              authNotice: '当前离线，已使用本机缓存登录状态，联网后自动刷新令牌。',
            );
          }
        }
      } catch (_) {
        offlineFallbackUser = _extractCachedUser(persisted);
        if (offlineFallbackUser != null) {
          state = state.copyWith(
            authNotice: '当前离线，已保留本机登录状态，联网后自动同步。',
          );
        }
      }
    } else if (storage.hadReadRecovery) {
      state = state.copyWith(
        authNotice: '检测到签名证书变化导致 Keychain 凭证不可读，请重新登录（本地文件不受影响）。',
      );
    }

    _authSub = client.auth.onAuthStateChange.listen((authEvent) async {
      final session = authEvent.session;
      if (session != null) {
        try {
          await storage.persistSession(session.toJsonString());
        } catch (_) {}
      } else if (authEvent.event == AuthChangeEvent.signedOut) {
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
        authNotice: authEvent.event == AuthChangeEvent.signedOut && prevUid != null
            ? '已退出云端登录。'
            : state.authNotice,
      );

      if (user == null) {
        _detachSyncEngine();
      }
    });

    final currentUser = client.auth.currentUser;
    final effectiveUid = currentUser?.id ?? offlineFallbackUser?.id;
    final effectiveEmail = currentUser?.email ?? offlineFallbackUser?.email;
    state = state.copyWith(
      initialized: true,
      config: config,
      userId: effectiveUid,
      userEmail: effectiveEmail,
      clearUser: effectiveUid == null,
    );
  }

  /// Called by `appEnvironmentProvider` when the account-scoped DB & storage are ready.
  void attachAccountStorage({
    required AppDatabase db,
    required AccountStorage storage,
    required GifThumbnailGenerator thumbnailer,
  }) {
    final client = _client;
    final uid = state.userId;
    if (client == null || uid == null || uid.isEmpty) {
      _detachSyncEngine();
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

    // Kick off initial sync on startup / login.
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
        try {
          await _sessionStorage?.persistSession(session.toJsonString());
        } catch (_) {
          // Keep active in-memory session even if unsigned macOS Keychain rejects write.
        }
      }
      state = state.copyWith(
        userId: response.user?.id,
        userEmail: response.user?.email,
        clearAuthNotice: true,
      );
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
    final engine = _activeEngine;
    if (engine == null || !state.isSignedIn) return null;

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
    if (c == null || !state.isSignedIn) return null;
    return SupabaseCloudGateway(c);
  }

  /// Detaches the active sync engine if it was bound to [db] (called before closing [db]).
  void detachAccountStorage(AppDatabase db) {
    if (_activeEngine != null && identical(_activeEngine!.db, db)) {
      _detachSyncEngine();
    }
  }

  static ({String id, String? email})? _extractCachedUser(String sessionJson) {
    try {
      final map = jsonDecode(sessionJson);
      if (map is Map<String, dynamic>) {
        final user = map['user'];
        if (user is Map<String, dynamic>) {
          final id = user['id']?.toString();
          if (id != null && id.isNotEmpty) {
            return (id: id, email: user['email']?.toString());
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
