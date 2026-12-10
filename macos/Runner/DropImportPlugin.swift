import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// Native macOS drag-and-drop bridge for ovolite.
///
/// Invoked directly by `MainFlutterWindow`'s `NSDraggingDestination` methods so
/// `FlutterViewController` remains untouched as the window's contentViewController.
final class DropImportPlugin: NSObject, FlutterPlugin {
  static let channelName = "com.memesync/drag_drop"
  static let gifPasteboardType = NSPasteboard.PasteboardType(UTType.gif.identifier)
  static var sharedChannel: FlutterMethodChannel?

  private static let filePromiseQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "com.memesync.ovolite.filePromiseQueue"
    queue.qualityOfService = .userInitiated
    return queue
  }()

  static var supportedDraggedTypes: [NSPasteboard.PasteboardType] {
    var types: [NSPasteboard.PasteboardType] = [.fileURL, gifPasteboardType]
    types.append(
      contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map {
        NSPasteboard.PasteboardType($0)
      }
    )
    return types
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger
    )
    sharedChannel = channel
    let instance = DropImportPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "attachDropTarget":
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func handleDraggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let pb = sender.draggingPasteboard
    let hasFiles = pb.canReadObject(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    )
    let hasGifData = pb.data(forType: gifPasteboardType) != nil
    let hasPromises = pb.canReadObject(
      forClasses: [NSFilePromiseReceiver.self],
      options: nil
    )
    if hasFiles || hasGifData || hasPromises {
      DispatchQueue.main.async {
        sharedChannel?.invokeMethod("onDragEntered", arguments: nil)
      }
      return .copy
    }
    return []
  }

  static func handleDraggingExited() {
    DispatchQueue.main.async {
      sharedChannel?.invokeMethod("onDragExited", arguments: nil)
    }
  }

  static func handlePerformDrop(_ sender: NSDraggingInfo) -> Bool {
    let pb = sender.draggingPasteboard
    var payloadFiles: [[String: Any]] = []
    var failedMessages: [String] = []

    if let urls = pb.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL], !urls.isEmpty {
      for url in urls {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
           !isDir.boolValue {
          payloadFiles.append([
            "path": url.path,
            "name": url.lastPathComponent,
            "deleteAfterImport": false,
          ])
        }
      }
    } else if let rawGifData = pb.data(forType: gifPasteboardType), !rawGifData.isEmpty {
      let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ovolite_drop_\(UUID().uuidString)", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("dropped_\(Int(Date().timeIntervalSince1970)).gif")
        try rawGifData.write(to: target, options: .atomic)
        payloadFiles.append([
          "path": target.path,
          "name": target.lastPathComponent,
          "deleteAfterImport": true,
        ])
      } catch {
        failedMessages.append("暂存拖拽 GIF 失败：\(error.localizedDescription)")
      }
    } else if let receivers = pb.readObjects(
      forClasses: [NSFilePromiseReceiver.self],
      options: nil
    ) as? [NSFilePromiseReceiver], !receivers.isEmpty {
      let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ovolite_promise_\(UUID().uuidString)", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      } catch {
        DispatchQueue.main.async {
          sharedChannel?.invokeMethod(
            "onDropFiles",
            arguments: [
              "files": [],
              "skippedNonGifCount": 0,
              "failedMessages": ["创建拖拽临时目录失败：\(error.localizedDescription)"],
            ]
          )
        }
        return true
      }

      let group = DispatchGroup()
      let lock = NSLock()
      var promisedFiles: [[String: Any]] = []
      var promiseFailures: [String] = []

      for receiver in receivers {
        group.enter()
        receiver.receivePromisedFiles(
          atDestination: dir,
          options: [:],
          operationQueue: filePromiseQueue
        ) { fileURL, error in
          defer { group.leave() }
          lock.lock()
          defer { lock.unlock() }
          if let error = error {
            promiseFailures.append("接收拖拽文件失败：\(error.localizedDescription)")
            return
          }
          promisedFiles.append([
            "path": fileURL.path,
            "name": fileURL.lastPathComponent,
            "deleteAfterImport": true,
          ])
        }
      }

      group.notify(queue: .main) {
        guard !promisedFiles.isEmpty || !promiseFailures.isEmpty else { return }
        sharedChannel?.invokeMethod(
          "onDropFiles",
          arguments: [
            "files": promisedFiles,
            "skippedNonGifCount": 0,
            "failedMessages": promiseFailures,
          ]
        )
      }
      return true
    }

    guard !payloadFiles.isEmpty || !failedMessages.isEmpty else {
      return false
    }

    DispatchQueue.main.async {
      sharedChannel?.invokeMethod(
        "onDropFiles",
        arguments: [
          "files": payloadFiles,
          "skippedNonGifCount": 0,
          "failedMessages": failedMessages,
        ]
      )
    }
    return true
  }
}
