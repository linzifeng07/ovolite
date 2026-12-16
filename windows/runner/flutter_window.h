#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <windows.h>
#include <shellapi.h>

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "autostart_plugin.h"
#include "clipboard_plugin.h"
#include "drop_import_plugin.h"
#include "win32_window.h"

// A window that hosts the Flutter view and native Win32 bridges.
class FlutterWindow : public Win32Window {
 public:
  static constexpr UINT kTrayCallbackMessage = WM_APP + 1;
  static constexpr UINT kShowExistingInstanceMessage = WM_APP + 2;

  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool start_minimized = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void CreateTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayContextMenu();
  void RestoreAndFocusWindow();

  // The project to run.
  flutter::DartProject project_;

  // Whether the window was launched via Windows startup (`--autostart`).
  bool start_minimized_ = false;

  // System tray state.
  NOTIFYICONDATAW tray_icon_data_{};
  bool tray_icon_created_ = false;
  UINT taskbar_created_message_ = 0;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Native Win32 GIF clipboard bridge.
  std::unique_ptr<ClipboardPlugin> clipboard_plugin_;

  // Native Win32 drag-and-drop file import bridge.
  std::unique_ptr<DropImportPlugin> drop_import_plugin_;

  // Native Win32 HKCU\...\Run autostart bridge.
  std::unique_ptr<AutostartPlugin> autostart_plugin_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
