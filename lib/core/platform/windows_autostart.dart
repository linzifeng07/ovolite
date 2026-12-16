import 'dart:io';

import 'package:flutter/services.dart';

class WindowsAutostartStatus {
  const WindowsAutostartStatus({
    required this.ok,
    required this.supported,
    required this.enabled,
    this.registeredCommand = '',
    this.currentExecutablePath = '',
    this.matchesCurrentExecutable = false,
    this.errorCode,
    this.errorMessage,
  });

  const WindowsAutostartStatus.unsupported()
      : ok = true,
        supported = false,
        enabled = false,
        registeredCommand = '',
        currentExecutablePath = '',
        matchesCurrentExecutable = false,
        errorCode = null,
        errorMessage = null;

  final bool ok;
  final bool supported;
  final bool enabled;
  final String registeredCommand;
  final String currentExecutablePath;
  final bool matchesCurrentExecutable;
  final String? errorCode;
  final String? errorMessage;

  bool get needsPathSync =>
      supported && enabled && !matchesCurrentExecutable;

  factory WindowsAutostartStatus.fromMap(Map<String, dynamic> map) {
    return WindowsAutostartStatus(
      ok: map['ok'] == true,
      supported: map['supported'] != false,
      enabled: map['enabled'] == true,
      registeredCommand: (map['registeredCommand'] ?? '').toString(),
      currentExecutablePath: (map['currentExecutablePath'] ?? '').toString(),
      matchesCurrentExecutable: map['matchesCurrentExecutable'] == true,
      errorCode: map['errorCode']?.toString(),
      errorMessage: map['errorMessage']?.toString(),
    );
  }
}

/// Bridge to the native Win32 HKCU\...\Run autostart registry manager.
class WindowsAutostartService {
  WindowsAutostartService({
    MethodChannel? channel,
    this.isWindowsOverride,
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.memesync/windows_autostart';

  final MethodChannel _channel;
  final bool? isWindowsOverride;

  bool get isSupported => isWindowsOverride ?? Platform.isWindows;

  Future<WindowsAutostartStatus> getStatus() async {
    if (!isSupported) {
      return const WindowsAutostartStatus.unsupported();
    }
    return _invoke('getStatus');
  }

  Future<WindowsAutostartStatus> setEnabled(bool enabled) async {
    if (!isSupported) {
      return const WindowsAutostartStatus.unsupported();
    }
    return _invoke('setEnabled', <String, dynamic>{'enabled': enabled});
  }

  Future<WindowsAutostartStatus> syncPathIfEnabled() async {
    if (!isSupported) {
      return const WindowsAutostartStatus.unsupported();
    }
    return _invoke('syncPathIfEnabled');
  }

  Future<WindowsAutostartStatus> _invoke(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        method,
        arguments,
      );
      if (raw == null) {
        return const WindowsAutostartStatus(
          ok: false,
          supported: true,
          enabled: false,
          errorCode: 'null_response',
          errorMessage: 'Windows 开机自启动原生桥接返回空响应。',
        );
      }
      return WindowsAutostartStatus.fromMap(raw);
    } on PlatformException catch (e) {
      return WindowsAutostartStatus(
        ok: false,
        supported: true,
        enabled: false,
        errorCode: e.code,
        errorMessage: e.message ?? '读写 Windows 开机自启动注册表失败。',
      );
    } on MissingPluginException {
      return const WindowsAutostartStatus(
        ok: false,
        supported: false,
        enabled: false,
        errorCode: 'missing_plugin',
        errorMessage: '当前运行环境未注册 Windows 开机自启动桥接。',
      );
    }
  }
}
