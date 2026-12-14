import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Public client configuration for Supabase (Project URL + Publishable/Anon key).
///
/// Security guardrail: strictly rejects `service_role` / secret keys so admin
/// keys can never accidentally be saved into client storage.
class SupabaseConfig {
  const SupabaseConfig({
    required this.url,
    required this.anonKey,
  });

  final String url;
  final String anonKey;

  bool get isConfigured => url.trim().isNotEmpty && anonKey.trim().isNotEmpty;

  String get ingestEndpointUrl {
    final base = url.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base/functions/v1/ingest-item';
  }

  String get organizeEndpointUrl {
    final base = url.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base/functions/v1/organize-items';
  }

  /// Validates URL & key format and blocks `service_role` / `sb_secret_` keys.
  String? validate() {
    final trimmedUrl = url.trim();
    final trimmedKey = anonKey.trim();

    if (trimmedUrl.isEmpty || trimmedKey.isEmpty) {
      return '请填写 Supabase Project URL 和 Publishable/Anon Key。';
    }

    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return 'Supabase Project URL 必须为合法的 https:// 地址。';
    }

    if (isForbiddenSecretKey(trimmedKey)) {
      return '安全拦截：检测到 service_role 或 secret key！客户端仅允许填写 publishable / anon key。';
    }
    return null;
  }

  static bool isForbiddenSecretKey(String key) {
    final trimmed = key.trim();
    if (trimmed.startsWith('sb_secret_')) return true;

    // Inspect JWT payload `role` claim without trusting signature.
    final parts = trimmed.split('.');
    if (parts.length == 3) {
      try {
        final normalized = base64Url.normalize(parts[1]);
        final decoded = utf8.decode(base64Url.decode(normalized));
        final map = jsonDecode(decoded);
        if (map is Map<String, dynamic>) {
          final role = map['role']?.toString().toLowerCase();
          if (role == 'service_role' || role == 'supabase_admin') {
            return true;
          }
        }
      } catch (_) {}
    }
    return false;
  }

  static const String _envUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _envAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  static SupabaseConfig? fromCompileTimeDefines() {
    if (_envUrl.trim().isEmpty || _envAnonKey.trim().isEmpty) return null;
    final cfg = SupabaseConfig(url: _envUrl.trim(), anonKey: _envAnonKey.trim());
    return cfg.validate() == null ? cfg : null;
  }
}

/// Persists public Supabase URL + anon key in app support directory so pre-built
/// macOS/iPhone/Windows binaries can be pointed at the user's Supabase project
/// from Settings without rebuilding.
class SupabaseConfigStore {
  const SupabaseConfigStore();

  Future<File> _configFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'supabase_public_config.json'));
  }

  Future<SupabaseConfig?> load() async {
    try {
      final file = await _configFile();
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map<String, dynamic>) {
          final cfg = SupabaseConfig(
            url: raw['url']?.toString() ?? '',
            anonKey: raw['anon_key']?.toString() ?? '',
          );
          if (cfg.validate() == null) return cfg;
        }
      }
    } catch (_) {
      // Gracefully fall back to compile-time defines (e.g. headless widget tests).
    }
    return SupabaseConfig.fromCompileTimeDefines();
  }

  Future<void> save(SupabaseConfig config) async {
    final err = config.validate();
    if (err != null) {
      throw FormatException(err);
    }
    final file = await _configFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'url': config.url.trim(),
        'anon_key': config.anonKey.trim(),
      }),
      flush: true,
    );
  }

  Future<void> clear() async {
    final file = await _configFile();
    if (await file.exists()) {
      await file.delete();
    }
  }
}
