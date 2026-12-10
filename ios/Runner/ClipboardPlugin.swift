import Flutter
import UIKit
import UniformTypeIdentifiers

/// Native iOS clipboard and system-share bridge for MemeSync.
///
/// Writes raw unmodified GIF bytes under `UTType.gif.identifier` (`com.compuserve.gif`)
/// without attaching static PNG/UIImage representations.
final class ClipboardPlugin: NSObject, FlutterPlugin {
  static let channelName = "com.memesync/clipboard"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = ClipboardPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "copyGifBytes":
      handleCopyGifBytes(call, result: result)
    case "readGifBytes":
      handleReadGifBytes(result: result)
    case "listClipboardTypes":
      result(UIPasteboard.general.types)
    case "shareGifFile":
      handleShareGifFile(call, result: result)
    case "copyGifFile", "copyGifMacExperimentalBoth":
      result([
        "ok": false,
        "errorCode": "unsupported_platform",
        "errorMessage": "iOS 不使用桌面文件引用复制；请使用原始 GIF 写入或系统分享。",
      ])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleCopyGifBytes(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let typedData = args["bytes"] as? FlutterStandardTypedData
    else {
      result([
        "ok": false,
        "errorCode": "invalid_arguments",
        "errorMessage": "缺少有效的 GIF 原始字节参数。",
      ])
      return
    }

    let data = typedData.data
    guard !data.isEmpty else {
      result([
        "ok": false,
        "errorCode": "empty_bytes",
        "errorMessage": "GIF 字节为空，拒绝写入剪贴板。",
      ])
      return
    }

    let gifType = UTType.gif.identifier // "com.compuserve.gif"
    UIPasteboard.general.setData(data, forPasteboardType: gifType)

    let present = UIPasteboard.general.contains(pasteboardTypes: [gifType])
    guard present else {
      result([
        "ok": false,
        "formatUsed": gifType,
        "errorCode": "write_verification_failed",
        "errorMessage": "写入 UIPasteboard 后未检测到 \(gifType) 类型。",
      ])
      return
    }

    result([
      "ok": true,
      "formatUsed": gifType,
      "bytesWritten": data.count,
    ])
  }

  private func handleReadGifBytes(result: @escaping FlutterResult) {
    let gifType = UTType.gif.identifier // "com.compuserve.gif"
    let availableTypes = UIPasteboard.general.types

    guard let data = UIPasteboard.general.data(forPasteboardType: gifType) else {
      result([
        "ok": false,
        "availableFormats": availableTypes,
        "errorCode": "no_gif_data",
        "errorMessage":
          "剪贴板中未找到 \(gifType) 原始数据。当前可用类型：\(availableTypes.isEmpty ? "无" : availableTypes.joined(separator: ", "))",
      ])
      return
    }

    result([
      "ok": true,
      "formatFound": gifType,
      "bytes": FlutterStandardTypedData(bytes: data),
      "availableFormats": availableTypes,
    ])
  }

  private func handleShareGifFile(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let filePath = args["filePath"] as? String,
      !filePath.isEmpty
    else {
      result([
        "ok": false,
        "errorCode": "invalid_arguments",
        "errorMessage": "缺少有效的文件路径。",
      ])
      return
    }

    guard FileManager.default.fileExists(atPath: filePath) else {
      result([
        "ok": false,
        "errorCode": "file_not_found",
        "errorMessage": "找不到待分享的 GIF 文件：\(filePath)",
      ])
      return
    }

    DispatchQueue.main.async {
      guard let presenter = Self.topViewController() else {
        result([
          "ok": false,
          "errorCode": "no_presenter",
          "errorMessage": "无法找到当前可弹出系统分享面板的视图控制器。",
        ])
        return
      }

      let fileURL = URL(fileURLWithPath: filePath)
      let activityVC = UIActivityViewController(
        activityItems: [fileURL],
        applicationActivities: nil
      )

      if let popover = activityVC.popoverPresentationController {
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(
          x: presenter.view.bounds.midX,
          y: presenter.view.bounds.midY,
          width: 1,
          height: 1
        )
        popover.permittedArrowDirections = []
      }

      var completedOnce = false
      activityVC.completionWithItemsHandler = { activityType, completed, _, error in
        guard !completedOnce else { return }
        completedOnce = true
        if let error = error {
          result([
            "ok": false,
            "formatUsed": "UIActivityViewController(fileURL)",
            "errorCode": "share_error",
            "errorMessage": "系统分享失败：\(error.localizedDescription)",
          ])
          return
        }
        let targetName = activityType?.rawValue ?? "未选择/取消"
        result([
          "ok": true,
          "formatUsed": "UIActivityViewController(fileURL)",
          "notice": completed
            ? "已通过系统分享发送原始 GIF 文件（目标：\(targetName)）。"
            : "已关闭系统分享面板（用户取消）。",
        ])
      }

      presenter.present(activityVC, animated: true)
    }
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

    let keyWindow = scenes
      .flatMap { $0.windows }
      .first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first

    var controller = keyWindow?.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }
}
