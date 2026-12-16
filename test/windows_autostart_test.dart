import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memesync/core/platform/windows_autostart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(WindowsAutostartService.channelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('returns unsupported cleanly on non-Windows platforms', () async {
    final service = WindowsAutostartService(
      channel: channel,
      isWindowsOverride: false,
    );
    expect(service.isSupported, isFalse);

    final status = await service.getStatus();
    expect(status.ok, isTrue);
    expect(status.supported, isFalse);
    expect(status.enabled, isFalse);
    expect(status.needsPathSync, isFalse);
  });

  test('parses getStatus, setEnabled, and detects path mismatch + sync', () async {
    var registeredCmd = '';
    const currentExe = r'D:\ovolite\ovolite.exe';

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getStatus':
          return <String, dynamic>{
            'ok': true,
            'supported': true,
            'enabled': registeredCmd.isNotEmpty,
            'registeredCommand': registeredCmd,
            'currentExecutablePath': currentExe,
            'matchesCurrentExecutable':
                registeredCmd.toLowerCase().contains(currentExe.toLowerCase()),
          };
        case 'setEnabled':
          final enabled = (call.arguments as Map)['enabled'] == true;
          registeredCmd = enabled ? '"$currentExe" --autostart' : '';
          return <String, dynamic>{
            'ok': true,
            'supported': true,
            'enabled': enabled,
            'registeredCommand': registeredCmd,
            'currentExecutablePath': currentExe,
            'matchesCurrentExecutable': enabled,
          };
        case 'syncPathIfEnabled':
          if (registeredCmd.isNotEmpty) {
            registeredCmd = '"$currentExe" --autostart';
          }
          return <String, dynamic>{
            'ok': true,
            'supported': true,
            'enabled': registeredCmd.isNotEmpty,
            'registeredCommand': registeredCmd,
            'currentExecutablePath': currentExe,
            'matchesCurrentExecutable': registeredCmd.isNotEmpty,
          };
      }
      return null;
    });

    final service = WindowsAutostartService(
      channel: channel,
      isWindowsOverride: true,
    );

    final initial = await service.getStatus();
    expect(initial.ok, isTrue);
    expect(initial.enabled, isFalse);

    final enabledRes = await service.setEnabled(true);
    expect(enabledRes.ok, isTrue);
    expect(enabledRes.enabled, isTrue);
    expect(enabledRes.registeredCommand, '"$currentExe" --autostart');
    expect(enabledRes.matchesCurrentExecutable, isTrue);
    expect(enabledRes.needsPathSync, isFalse);

    // Simulate moved portable folder where registry points to old path.
    registeredCmd = r'"C:\old\ovolite.exe" --autostart';
    final movedStatus = await service.getStatus();
    expect(movedStatus.enabled, isTrue);
    expect(movedStatus.matchesCurrentExecutable, isFalse);
    expect(movedStatus.needsPathSync, isTrue);

    final synced = await service.syncPathIfEnabled();
    expect(synced.ok, isTrue);
    expect(synced.matchesCurrentExecutable, isTrue);
    expect(synced.needsPathSync, isFalse);

    final disabled = await service.setEnabled(false);
    expect(disabled.ok, isTrue);
    expect(disabled.enabled, isFalse);
  });

  test('handles MissingPluginException gracefully without throwing', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);

    final service = WindowsAutostartService(
      channel: channel,
      isWindowsOverride: true,
    );
    final status = await service.getStatus();
    expect(status.ok, isFalse);
    expect(status.errorCode, 'missing_plugin');
  });
}
