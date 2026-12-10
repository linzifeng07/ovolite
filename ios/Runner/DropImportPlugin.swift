import Flutter
import UIKit
import UniformTypeIdentifiers

/// Native iOS drag-and-drop bridge for ovolite via `UIDropInteraction`.
///
/// Accepts GIFs dragged from Photos, Files, Safari, or split-screen apps onto
/// the ovolite window and copies unmodified raw `com.compuserve.gif` bytes.
final class DropImportPlugin: NSObject, FlutterPlugin, UIDropInteractionDelegate {
  static let channelName = "com.memesync/drag_drop"

  private var channel: FlutterMethodChannel?
  private weak var attachedView: UIView?
  private var dropInteraction: UIDropInteraction?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = DropImportPlugin()
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "attachDropTarget":
      DispatchQueue.main.async {
        self.ensureAttachedToActiveWindow()
        result(true)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func ensureAttachedToActiveWindow() {
    guard let targetView = Self.activeRootView() else { return }
    if attachedView === targetView, dropInteraction != nil {
      return
    }
    if let oldView = attachedView, let oldInteraction = dropInteraction {
      oldView.removeInteraction(oldInteraction)
    }
    let interaction = UIDropInteraction(delegate: self)
    targetView.addInteraction(interaction)
    attachedView = targetView
    dropInteraction = interaction
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    return session.hasItemsConforming(toTypeIdentifiers: [
      UTType.gif.identifier,
      UTType.fileURL.identifier,
      UTType.image.identifier,
    ])
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
    DispatchQueue.main.async {
      self.channel?.invokeMethod("onDragEntered", arguments: nil)
    }
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
    DispatchQueue.main.async {
      self.channel?.invokeMethod("onDragExited", arguments: nil)
    }
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
    DispatchQueue.main.async {
      self.channel?.invokeMethod("onDragExited", arguments: nil)
    }
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    return UIDropProposal(operation: .copy)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    let gifTypeId = UTType.gif.identifier
    let fileUrlTypeId = UTType.fileURL.identifier

    let stagingDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ovolite_ios_drop_\(UUID().uuidString)", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    } catch {
      DispatchQueue.main.async {
        self.channel?.invokeMethod("onDropFiles", arguments: [
          "files": [],
          "skippedNonGifCount": 0,
          "failedMessages": ["创建拖放暂存目录失败：\(error.localizedDescription)"],
        ])
      }
      return
    }

    let lock = NSLock()
    let group = DispatchGroup()
    var stagedFiles: [[String: Any]] = []
    var skippedNonGifCount = 0
    var failedMessages: [String] = []

    for (idx, dragItem) in session.items.enumerated() {
      let provider = dragItem.itemProvider
      let suggestedName = provider.suggestedName ?? "dropped_gif_\(idx + 1)"

      if provider.hasItemConformingToTypeIdentifier(gifTypeId) {
        group.enter()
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
            failedMessages.append("\(suggestedName): 无法读取拖放的原始 GIF 文件")
            lock.unlock()
            return
          }
          let safeName = suggestedName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
          let destURL = stagingDir.appendingPathComponent("\(idx)_\(UUID().uuidString.prefix(8))_\(safeName).gif")
          do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            lock.lock()
            stagedFiles.append([
              "path": destURL.path,
              "name": safeName,
              "deleteAfterImport": true,
            ])
            lock.unlock()
          } catch {
            lock.lock()
            failedMessages.append("\(suggestedName): 拷贝原始字节失败 (\(error.localizedDescription))")
            lock.unlock()
          }
        }
      } else if provider.hasItemConformingToTypeIdentifier(fileUrlTypeId) {
        group.enter()
        provider.loadFileRepresentation(forTypeIdentifier: fileUrlTypeId) { tempURL, error in
          defer { group.leave() }
          guard error == nil, let sourceURL = tempURL else {
            lock.lock()
            skippedNonGifCount += 1
            lock.unlock()
            return
          }
          let safeName = sourceURL.lastPathComponent
          let destURL = stagingDir.appendingPathComponent("\(idx)_\(UUID().uuidString.prefix(8))_\(safeName)")
          do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            lock.lock()
            stagedFiles.append([
              "path": destURL.path,
              "name": safeName,
              "deleteAfterImport": true,
            ])
            lock.unlock()
          } catch {
            lock.lock()
            failedMessages.append("\(safeName): 读取拖放文件失败 (\(error.localizedDescription))")
            lock.unlock()
          }
        }
      } else {
        lock.lock()
        skippedNonGifCount += 1
        lock.unlock()
      }
    }

    group.notify(queue: .main) {
      self.channel?.invokeMethod("onDropFiles", arguments: [
        "files": stagedFiles,
        "skippedNonGifCount": skippedNonGifCount,
        "failedMessages": failedMessages,
      ])
    }
  }

  private static func activeRootView() -> UIView? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

    let keyWindow = scenes
      .flatMap { $0.windows }
      .first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first

    return keyWindow?.rootViewController?.view
  }
}
