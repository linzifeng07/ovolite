import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Stores Supabase Auth session tokens in OS secure storage (macOS/iOS Keychain,
/// Windows Credential protection).
///
/// Self-signed iOS resilience: if re-signing with a different certificate causes
/// Keychain read failures, gracefully clears the unreadable key and returns null
/// so the user is cleanly prompted to sign in again without crashing or losing
/// local files.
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

  @override
  Future<void> initialize() async {
    // Nothing required eagerly; reads are guarded individually.
  }

  @override
  Future<bool> hasAccessToken() async {
    final token = await accessToken();
    return token != null && token.isNotEmpty;
  }

  @override
  Future<String?> accessToken() async {
    try {
      return await _storage.read(key: storageKey);
    } on PlatformException {
      _hadReadRecovery = true;
      await _safeDelete();
      return null;
    } catch (_) {
      _hadReadRecovery = true;
      await _safeDelete();
      return null;
    }
  }

  @override
  Future<void> persistSession(String persistSessionString) async {
    try {
      await _storage.write(key: storageKey, value: persistSessionString);
    } on PlatformException {
      await _safeDelete();
      await _storage.write(key: storageKey, value: persistSessionString);
    }
  }

  @override
  Future<void> removePersistedSession() async {
    await _safeDelete();
  }

  Future<void> _safeDelete() async {
    try {
      await _storage.delete(key: storageKey);
    } catch (_) {}
  }
}
