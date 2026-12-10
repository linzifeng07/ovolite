import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ClipboardPlugin") {
      ClipboardPlugin.register(with: registrar)
    }
    if let mediaRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "MediaImportPlugin") {
      MediaImportPlugin.register(with: mediaRegistrar)
    }
    if let dropRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "DropImportPlugin") {
      DropImportPlugin.register(with: dropRegistrar)
    }
    if let glassRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "LiquidGlassPlugin") {
      LiquidGlassPlugin.register(with: glassRegistrar)
    }
  }
}
