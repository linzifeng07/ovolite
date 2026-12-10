import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// Native macOS pasteboard bridge for MemeSync.
///
/// Strictly separates:
/// 1. `copyGifBytes`: raw unmodified GIF bytes under `UTType.gif.identifier` (`com.compuserve.gif`)
/// 2. `copyGifFile`: explicit file URL reference (`public.file-url`)
/// 3. `copyGifMacExperimentalBoth`: Stage 0 comparison mode writing both representations to one item
final class ClipboardPlugin: NSObject, FlutterPlugin {
  static let channelName = "com.memesync/clipboard"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger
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
    case "copyGifFile":
      handleCopyGifFile(call, result: result)
    case "copyGifMacExperimentalBoth":
      handleCopyExperimentalBoth(call, result: result)
    case "listClipboardTypes":
      let types = NSPasteboard.general.types?.map { $0.rawValue } ?? []
      result(types)
    case "shareGifFile":
      result([
        "ok": false,
        "errorCode": "unsupported_platform",
        "errorMessage": "macOS 请使用原始 GIF 复制或复制文件引用。",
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

    let gifIdentifier = UTType.gif.identifier // "com.compuserve.gif"
    let gifType = NSPasteboard.PasteboardType(gifIdentifier)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let success = pasteboard.setData(data, forType: gifType)

    guard success else {
      result([
        "ok": false,
        "formatUsed": gifIdentifier,
        "errorCode": "write_failed",
        "errorMessage": "NSPasteboard.setData 返回 false，写入 \(gifIdentifier) 失败。",
      ])
      return
    }

    result([
      "ok": true,
      "formatUsed": gifIdentifier,
      "bytesWritten": data.count,
    ])
  }

  private func handleReadGifBytes(result: @escaping FlutterResult) {
    let gifIdentifier = UTType.gif.identifier // "com.compuserve.gif"
    let gifType = NSPasteboard.PasteboardType(gifIdentifier)
    let pasteboard = NSPasteboard.general
    let availableTypes = pasteboard.types?.map { $0.rawValue } ?? []

    guard let data = pasteboard.data(forType: gifType) else {
      result([
        "ok": false,
        "availableFormats": availableTypes,
        "errorCode": "no_gif_data",
        "errorMessage":
          "macOS 剪贴板中未找到 \(gifIdentifier) 原始数据。当前可用类型：\(availableTypes.isEmpty ? "无" : availableTypes.joined(separator: ", "))",
      ])
      return
    }

    result([
      "ok": true,
      "formatFound": gifIdentifier,
      "bytes": FlutterStandardTypedData(bytes: data),
      "availableFormats": availableTypes,
    ])
  }

  private func handleCopyGifFile(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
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
        "errorMessage": "本地 GIF 文件不存在：\(filePath)",
      ])
      return
    }

    let fileURL = URL(fileURLWithPath: filePath)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let success = pasteboard.writeObjects([fileURL as NSURL])

    guard success else {
      result([
        "ok": false,
        "formatUsed": NSPasteboard.PasteboardType.fileURL.rawValue,
        "errorCode": "write_failed",
        "errorMessage": "NSPasteboard.writeObjects 写入 fileURL 失败。",
      ])
      return
    }

    result([
      "ok": true,
      "formatUsed": NSPasteboard.PasteboardType.fileURL.rawValue,
    ])
  }

  private func handleCopyExperimentalBoth(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let filePath = args["filePath"] as? String,
      !filePath.isEmpty,
      let typedData = args["bytes"] as? FlutterStandardTypedData,
      !typedData.data.isEmpty
    else {
      result([
        "ok": false,
        "errorCode": "invalid_arguments",
        "errorMessage": "实验组合模式需要同时提供有效 filePath 与 GIF 原始字节。",
      ])
      return
    }

    guard FileManager.default.fileExists(atPath: filePath) else {
      result([
        "ok": false,
        "errorCode": "file_not_found",
        "errorMessage": "本地 GIF 文件不存在：\(filePath)",
      ])
      return
    }

    let gifIdentifier = UTType.gif.identifier // "com.compuserve.gif"
    let gifType = NSPasteboard.PasteboardType(gifIdentifier)
    let fileURL = URL(fileURLWithPath: filePath)

    let item = NSPasteboardItem()
    let setUrlOk = item.setString(fileURL.absoluteString, forType: .fileURL)
    let setDataOk = item.setData(typedData.data, forType: gifType)

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let writeOk = setUrlOk && setDataOk && pasteboard.writeObjects([item])

    guard writeOk else {
      result([
        "ok": false,
        "formatUsed": "\(NSPasteboard.PasteboardType.fileURL.rawValue) + \(gifIdentifier)",
        "errorCode": "write_failed",
        "errorMessage": "组合写入 fileURL + \(gifIdentifier) 失败。",
      ])
      return
    }

    result([
      "ok": true,
      "formatUsed": "\(NSPasteboard.PasteboardType.fileURL.rawValue) + \(gifIdentifier)",
      "bytesWritten": typedData.data.count,
    ])
  }
}
