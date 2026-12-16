import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Identifies the two AI classification engines:
/// - [appVisionApi]: Scheme B (in-app OpenAI-compatible Vision API, default primary)
/// - [museBridge]: Scheme A (external Muse controlled organize API)
enum AiClassifyProviderKind {
  appVisionApi('app_api'),
  museBridge('muse_bridge');

  const AiClassifyProviderKind(this.wireValue);
  final String wireValue;

  String get displayName => switch (this) {
        AiClassifyProviderKind.appVisionApi => '方案 B · App 内置视觉 API',
        AiClassifyProviderKind.museBridge => '方案 A · Muse 外部整理接口',
      };

  String get shortLabel => switch (this) {
        AiClassifyProviderKind.appVisionApi => 'App 视觉 API（方案 B）',
        AiClassifyProviderKind.museBridge => 'Muse 接口（方案 A）',
      };

  static AiClassifyProviderKind fromWire(String? raw) {
    if (raw == museBridge.wireValue) return AiClassifyProviderKind.museBridge;
    return AiClassifyProviderKind.appVisionApi;
  }
}

class AiVisionPreset {
  const AiVisionPreset({
    required this.name,
    required this.baseUrl,
    required this.model,
    this.requiresApiKey = true,
  });

  final String name;
  final String baseUrl;
  final String model;
  final bool requiresApiKey;
}

const List<AiVisionPreset> kAiVisionPresets = <AiVisionPreset>[
  AiVisionPreset(
    name: 'Gemini (OpenAI 兼容)',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    model: 'gemini-3.5-flash-lite',
  ),
  AiVisionPreset(
    name: '硅基流动 Qwen-VL',
    baseUrl: 'https://api.siliconflow.cn/v1',
    model: 'Qwen/Qwen2.5-VL-7B-Instruct',
  ),
  AiVisionPreset(
    name: '阿里云百炼 Qwen-VL',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen-vl-plus',
  ),
  AiVisionPreset(
    name: 'OpenAI GPT-4o-mini',
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-4o-mini',
  ),
  AiVisionPreset(
    name: '本地 Ollama',
    baseUrl: 'http://127.0.0.1:11434/v1',
    model: 'qwen2.5vl:7b',
    requiresApiKey: false,
  ),
];

/// Unified configuration for Scheme B (App Vision API) and Scheme A (Muse Bridge).
///
/// Defaults to **B > A priority** with both independently toggleable and
/// swappable at any time.
class AiClassifySettings {
  const AiClassifySettings({
    this.appApiEnabled = true,
    this.museBridgeEnabled = true,
    this.primaryProvider = AiClassifyProviderKind.appVisionApi,
    this.baseUrl = 'https://generativelanguage.googleapis.com/v1beta/openai',
    this.model = 'gemini-3.5-flash-lite',
    this.apiKey = '',
    this.allowNewCategories = false,
    this.onlyUnclassified = true,
    this.autoClassifyOnImport = false,
    this.use4FrameCollage = true,
  });

  /// Scheme B switch (App built-in OpenAI-compatible vision API).
  final bool appApiEnabled;

  /// Scheme A switch (Muse controlled external organize-items API).
  final bool museBridgeEnabled;

  /// Which engine runs first when both are enabled (default: Scheme B > Scheme A).
  final AiClassifyProviderKind primaryProvider;

  final String baseUrl;
  final String model;

  /// Stored ONLY in local secure storage / 0600 sandbox vault, NEVER synced to Supabase.
  final String apiKey;

  final bool allowNewCategories;
  final bool onlyUnclassified;
  final bool autoClassifyOnImport;
  final bool use4FrameCollage;

  AiClassifyProviderKind get secondaryProvider =>
      primaryProvider == AiClassifyProviderKind.appVisionApi
          ? AiClassifyProviderKind.museBridge
          : AiClassifyProviderKind.appVisionApi;

  bool get isLocalEndpoint {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }

  bool get isAppApiConfigured {
    final urlOk = Uri.tryParse(baseUrl.trim())?.hasAbsolutePath == true &&
        (baseUrl.trim().startsWith('https://') ||
            baseUrl.trim().startsWith('http://'));
    final modelOk = model.trim().isNotEmpty;
    final keyOk = apiKey.trim().isNotEmpty || isLocalEndpoint;
    return urlOk && modelOk && keyOk;
  }

  /// Providers ordered by user priority (`[primary, secondary]`).
  List<AiClassifyProviderKind> get priorityOrder =>
      <AiClassifyProviderKind>[primaryProvider, secondaryProvider];

  bool isProviderEnabled(AiClassifyProviderKind kind) => switch (kind) {
        AiClassifyProviderKind.appVisionApi => appApiEnabled,
        AiClassifyProviderKind.museBridge => museBridgeEnabled,
      };

  /// Active enabled providers ordered by user priority.
  List<AiClassifyProviderKind> get enabledProvidersInPriorityOrder =>
      priorityOrder.where(isProviderEnabled).toList(growable: false);

  /// Resolves the highest-priority provider that is enabled AND currently ready.
  AiClassifyProviderKind? resolveActiveProvider({required bool cloudSignedIn}) {
    for (final kind in priorityOrder) {
      if (!isProviderEnabled(kind)) continue;
      if (kind == AiClassifyProviderKind.appVisionApi && isAppApiConfigured) {
        return kind;
      }
      if (kind == AiClassifyProviderKind.museBridge && cloudSignedIn) {
        return kind;
      }
    }
    return null;
  }

  AiClassifySettings copyWith({
    bool? appApiEnabled,
    bool? museBridgeEnabled,
    AiClassifyProviderKind? primaryProvider,
    String? baseUrl,
    String? model,
    String? apiKey,
    bool? allowNewCategories,
    bool? onlyUnclassified,
    bool? autoClassifyOnImport,
    bool? use4FrameCollage,
  }) {
    return AiClassifySettings(
      appApiEnabled: appApiEnabled ?? this.appApiEnabled,
      museBridgeEnabled: museBridgeEnabled ?? this.museBridgeEnabled,
      primaryProvider: primaryProvider ?? this.primaryProvider,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      apiKey: apiKey ?? this.apiKey,
      allowNewCategories: allowNewCategories ?? this.allowNewCategories,
      onlyUnclassified: onlyUnclassified ?? this.onlyUnclassified,
      autoClassifyOnImport: autoClassifyOnImport ?? this.autoClassifyOnImport,
      use4FrameCollage: use4FrameCollage ?? this.use4FrameCollage,
    );
  }

  Map<String, dynamic> toPublicJson() => <String, dynamic>{
        'app_api_enabled': appApiEnabled,
        'muse_bridge_enabled': museBridgeEnabled,
        'primary_provider': primaryProvider.wireValue,
        'base_url': baseUrl.trim(),
        'model': model.trim(),
        'allow_new_categories': allowNewCategories,
        'only_unclassified': onlyUnclassified,
        'auto_classify_on_import': autoClassifyOnImport,
        'use_4_frame_collage': use4FrameCollage,
      };

  static AiClassifySettings fromPublicJson(
    Map<String, dynamic> raw, {
    String apiKey = '',
  }) {
    return AiClassifySettings(
      appApiEnabled: raw['app_api_enabled'] != false,
      museBridgeEnabled: raw['muse_bridge_enabled'] != false,
      primaryProvider:
          AiClassifyProviderKind.fromWire(raw['primary_provider']?.toString()),
      baseUrl: raw['base_url']?.toString().trim().isNotEmpty == true
          ? raw['base_url'].toString().trim()
          : 'https://generativelanguage.googleapis.com/v1beta/openai',
      model: raw['model']?.toString().trim().isNotEmpty == true
          ? raw['model'].toString().trim()
          : 'gemini-3.5-flash-lite',
      apiKey: apiKey,
      allowNewCategories: raw['allow_new_categories'] == true,
      onlyUnclassified: raw['only_unclassified'] != false,
      autoClassifyOnImport: raw['auto_classify_on_import'] == true,
      use4FrameCollage: raw['use_4_frame_collage'] != false,
    );
  }
}

/// Persists non-secret AI settings in ApplicationSupport and the Vision API key
/// in Keychain/Keystore + an owner-only `0600` sandbox vault backup so updates
/// never wipe the user's configured key.
class AiClassifyConfigStore {
  AiClassifyConfigStore({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? _createSecureStorage();

  static const String _apiKeyStorageKey = 'ovolite_ai_vision_api_key_v1';
  final FlutterSecureStorage _secureStorage;

  static FlutterSecureStorage _createSecureStorage() {
    return const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
      mOptions: MacOsOptions(
        usesDataProtectionKeychain: false,
      ),
      aOptions: AndroidOptions(),
    );
  }

  Future<File> _settingsFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'ovolite_ai_classify_config.json'));
  }

  Future<File> _keyVaultFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, '.ovolite_ai_key_vault'));
  }

  Future<AiClassifySettings> load() async {
    String apiKey = '';
    try {
      apiKey = (await _secureStorage.read(key: _apiKeyStorageKey)) ?? '';
    } catch (_) {}

    if (apiKey.isEmpty) {
      try {
        final vault = await _keyVaultFile();
        if (await vault.exists()) {
          apiKey = (await vault.readAsString()).trim();
        }
      } catch (_) {}
    }

    try {
      final file = await _settingsFile();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          return AiClassifySettings.fromPublicJson(decoded, apiKey: apiKey);
        }
      }
    } catch (_) {
      // Headless tests or first launch fall back cleanly to defaults.
    }
    return AiClassifySettings(apiKey: apiKey);
  }

  Future<void> save(AiClassifySettings settings) async {
    final file = await _settingsFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(settings.toPublicJson()), flush: true);

    final trimmedKey = settings.apiKey.trim();
    try {
      if (trimmedKey.isEmpty) {
        await _secureStorage.delete(key: _apiKeyStorageKey);
      } else {
        await _secureStorage.write(key: _apiKeyStorageKey, value: trimmedKey);
      }
    } catch (_) {}

    try {
      final vault = await _keyVaultFile();
      if (trimmedKey.isEmpty) {
        if (await vault.exists()) await vault.delete();
      } else {
        await vault.parent.create(recursive: true);
        await vault.writeAsString(trimmedKey, flush: true);
        if (Platform.isMacOS || Platform.isLinux) {
          try {
            await Process.run('chmod', ['600', vault.path]);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}
