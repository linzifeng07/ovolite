import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // Refined Apple macOS Liquid Glass unified transparent titlebar
    self.title = "ovolite"
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)
    self.isMovableByWindowBackground = false

    RegisterGeneratedPlugins(registry: flutterViewController)
    ClipboardPlugin.register(with: flutterViewController.registrar(forPlugin: "ClipboardPlugin"))
    DropImportPlugin.register(with: flutterViewController.registrar(forPlugin: "DropImportPlugin"))

    self.registerForDraggedTypes(DropImportPlugin.supportedDraggedTypes)

    super.awakeFromNib()
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    return DropImportPlugin.handleDraggingEntered(sender)
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    DropImportPlugin.handleDraggingExited()
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    DropImportPlugin.handleDraggingExited()
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    return DropImportPlugin.handlePerformDrop(sender)
  }
}
