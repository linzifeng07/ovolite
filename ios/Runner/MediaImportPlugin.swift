import Flutter
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Lossless iOS Photos GIF importer via `PHPickerViewController`.
///
/// - Requires NO full photo library permission (privacy-preserving picker).
/// - Uses `preferredAssetRepresentationMode = .current` and loads raw
///   `UTType.gif.identifier` (`com.compuserve.gif`) bytes directly without
///   transcoding through `UIImage`.
/// - Never saves anything back to Photos.
final class MediaImportPlugin: NSObject, FlutterPlugin, PHPickerViewControllerDelegate {
  static let channelName = "com.memesync/media_import"

  private var pendingResult: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = MediaImportPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickGifsFromPhotos":
      handlePickGifsFromPhotos(result: result)
    case "saveGifToPhotos":
      handleSaveGifToPhotos(call: call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Writes unmodified raw GIF bytes into the user's Photos library using
  /// minimal `.addOnly` permission when explicitly triggered by the user.
  private func handleSaveGifToPhotos(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any],
          let filePath = args["filePath"] as? String,
          !filePath.isEmpty else {
      result([
        "ok": false,
        "errorCode": "file_missing",
        "errorMessage": "未提供要保存的 GIF 文件路径。",
      ])
      return
    }

    let fileURL = URL(fileURLWithPath: filePath)
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      result([
        "ok": false,
        "errorCode": "file_missing",
        "errorMessage": "本地 GIF 原文件不存在，请先下载或同步后重试。",
      ])
      return
    }

    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result([
            "ok": false,
            "errorCode": "photo_permission_denied",
            "errorMessage": "未获得「添加照片」权限，请在系统设置 → ovolite → 照片中开启「仅添加照片」。",
          ])
        }
        return
      }

      PHPhotoLibrary.shared().performChanges({
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: .photo, fileURL: fileURL, options: nil)
      }) { success, error in
        DispatchQueue.main.async {
          if success {
            result(["ok": true])
          } else {
            let msg = error?.localizedDescription ?? "未知系统错误"
            result([
              "ok": false,
              "errorCode": "save_failed",
              "errorMessage": "保存到相册失败：\(msg)",
            ])
          }
        }
      }
    }
  }

  private func handlePickGifsFromPhotos(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard self.pendingResult == nil else {
        result([
          "ok": false,
          "errorCode": "picker_busy",
          "errorMessage": "相册选择器已打开，请先完成当前选择。",
        ])
        return
      }

      guard let presenter = Self.topViewController() else {
        result([
          "ok": false,
          "errorCode": "no_presenter",
          "errorMessage": "无法找到当前可弹出相册选择器的视图控制器。",
        ])
        return
      }

      var config = PHPickerConfiguration()
      config.selectionLimit = 0 // Multi-select
      config.filter = .images
      config.preferredAssetRepresentationMode = .current

      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      self.pendingResult = result
      presenter.present(picker, animated: true)
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)

    guard let callback = pendingResult else { return }
    pendingResult = nil

    if results.isEmpty {
      callback([
        "ok": true,
        "cancelled": true,
        "files": [],
        "skippedNonGifCount": 0,
        "failedMessages": [],
      ])
      return
    }

    let gifTypeId = UTType.gif.identifier // "com.compuserve.gif"
    let stagingDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("memesync_photos_import_\(UUID().uuidString)", isDirectory: true)

    do {
      try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    } catch {
      callback([
        "ok": false,
        "errorCode": "staging_dir_failed",
        "errorMessage": "创建临时导入目录失败：\(error.localizedDescription)",
      ])
      return
    }

    let lock = NSLock()
    let group = DispatchGroup()
    var stagedFiles: [[String: String]] = []
    var skippedNonGifCount = 0
    var failedMessages: [String] = []

    for (index, item) in results.enumerated() {
      let provider = item.itemProvider
      guard provider.hasItemConformingToTypeIdentifier(gifTypeId) else {
        lock.lock()
        skippedNonGifCount += 1
        lock.unlock()
        continue
      }

      group.enter()
      let suggestedName = provider.suggestedName ?? "photo_gif_\(index + 1)"
      provider.loadFileRepresentation(forTypeIdentifier: gifTypeId) { tempURL, error in
        defer { group.leave() }

        if let error = error {
          lock.lock()
          failedMessages.append("\(suggestedName): \(error.localizedDescription)")
          lock.unlock()
          return
        }

        guard let sourceURL = tempURL else {
          lock.lock()
          failedMessages.append("\(suggestedName): 系统未返回原始 GIF 文件路径")
          lock.unlock()
          return
        }

        let safeBase = suggestedName
          .replacingOccurrences(of: "/", with: "_")
          .replacingOccurrences(of: ":", with: "_")
        let destName = "\(index)_\(UUID().uuidString.prefix(8))_\(safeBase).gif"
        let destURL = stagingDir.appendingPathComponent(destName)

        do {
          // Copy unmodified raw bytes before iOS deletes tempURL on closure return.
          try FileManager.default.copyItem(at: sourceURL, to: destURL)
          lock.lock()
          stagedFiles.append([
            "path": destURL.path,
            "name": safeBase,
          ])
          lock.unlock()
        } catch {
          lock.lock()
          failedMessages.append("\(suggestedName): 拷贝原始字节失败 (\(error.localizedDescription))")
          lock.unlock()
        }
      }
    }

    group.notify(queue: .main) {
      callback([
        "ok": true,
        "cancelled": false,
        "files": stagedFiles,
        "skippedNonGifCount": skippedNonGifCount,
        "failedMessages": failedMessages,
      ])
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
