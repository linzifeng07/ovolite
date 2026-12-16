import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Persists Supabase Auth session tokens in OS secure storage (Keychain /
/// Windows Credential protection) with transparent resilience across ad-hoc
/// macOS rebuilds and self-signed iOS overwrite updates.
///
/// Key invariants:
/// - Keeps `storageKey` (`memesync_supabase_session_v1`) stable across the
///   rename to `ovolite` so existing logins survive app updates untouched.
/// - Normalizes both flat `Session.toJson()` and legacy `{"currentSession":...}`
///   payloads before returning to `gotrue.recoverSession`.
/// - Never wipes credentials on transient read/network failures; only explicit
///   sign-out or explicit server invalidation removes stored credentials.
class SecureSupabaseLocalStorage extends LocalStorage {
  SecureSupabaseLocalStorage({
    FlutterSecureStorage? secureStorage,
    this.storageKey = 'memesync_supabase_session_v1',
  }) : _storage = secureStorage ??
            const FlutterSecureStorage(
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
              mOptions: MacOsOptions(
                usesDataProtectionKeychain: false,
              ),
              wOptions: WindowsOptions(),
            );

  final FlutterSecureStorage _storage;
  final String storageKey;

  bool _hadReadRecovery = false;
  bool get hadReadRecovery => _hadReadRecovery;

  /// Normalizes persisted JSON so `gotrue`'s `recoverSession` always receives
  /// the flat `Session.toJson()` object it expects.
  static String? normalizeSessionJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        if (decoded.containsKey('access_token') &&
            decoded.containsKey('user')) {
          return jsonEncode(decoded);
        }
        final nested = decoded['currentSession'];
        if (nested is Map<String, dynamic> &&
            nested.containsKey('access_token')) {
          return jsonEncode(nested);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<File?> _sandboxBackupFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File(p.join(dir.path, '.ovolite_session_vault.json'));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> hasAccessToken() async {
    final token = await accessToken();
    return token != null && token.isNotEmpty;
  }

  @override
  Future<String?> accessToken() async {
    // 1. Primary: OS Keychain / Credential protection
    try {
      final raw = await _storage.read(key: storageKey);
      final normalized = normalizeSessionJson(raw);
      if (normalized != null) {
        return normalized;
      }
    } on PlatformException {
      // Ad-hoc macOS CDHash rotation or self-signed cert change may reject Keychain read;
      // fall through to private sandbox container backup before giving up.
      _hadReadRecovery = true;
    } catch (_) {
      _hadReadRecovery = true;
    }

    // 2. Fallback: owner-only file inside the app's private OS-sandboxed container
    //    (preserved across overwrite updates as long as Bundle ID stays unchanged).
    try {
      final backup = await _sandboxBackupFile();
      if (backup != null && await backup.exists()) {
        final normalized = normalizeSessionJson(await backup.readAsString());
        if (normalized != null) {
          // Best-effort re-hydrate into Keychain for subsequent launches.
          try {
            await _storage.write(key: storageKey, value: normalized);
          } catch (_) {}
          _hadReadRecovery = false;
          return normalized;
        }
      }
    } catch (_) {}

    return null;
  }

  @override
  Future<void> persistSession(String persistSessionString) async {
    final normalized =
        normalizeSessionJson(persistSessionString) ?? persistSessionString;

    // 1. Write to OS Keychain
    try {
      await _storage.write(key: storageKey, value: normalized);
    } catch (_) {
      try {
        await _storage.delete(key: storageKey);
        await _storage.write(key: storageKey, value: normalized);
      } catch (_) {}
    }

    // 2. Mirror to owner-only private sandbox container file so ad-hoc macOS
    //    rebuilds and self-signed iOS overwrite updates seamlessly retain login.
    try {
      final backup = await _sandboxBackupFile();
      if (backup != null) {
        await backup.parent.create(recursive: true);
        final tmp = File(
          '${backup.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
        );
        await tmp.writeAsString(normalized, flush: true);
        // iOS sandbox forbids spawning subprocesses (chmod throws ProcessException);
        // the app container on iOS/Android is already strictly OS-isolated per app.
        if (Platform.isMacOS || Platform.isLinux) {
          try {
            await Process.run('chmod', ['600', tmp.path]);
          } catch (_) {}
        }
        if (await backup.exists()) {
          await backup.delete();
        }
        await tmp.rename(backup.path);
      }
    } catch (_) {}
  }

  @override
  Future<void> removePersistedSession() async {
    try {
      await _storage.delete(key: storageKey);
    } catch (_) {}
    try {
      final backup = await _sandboxBackupFile();
      if (backup != null && await backup.exists()) {
        await backup.delete();
      }
    } catch (_) {}
  }
}
