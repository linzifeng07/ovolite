#include "flutter_window.h"

#include <shellapi.h>

#include <cstring>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT_PTR kTrayMenuShowId = 1001;
constexpr UINT_PTR kTrayMenuExitId = 1002;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_minimized)
    : project_(project), start_minimized_(start_minimized) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  clipboard_plugin_ = std::make_unique<ClipboardPlugin>(
      flutter_controller_->engine()->messenger(), GetHandle());
  drop_import_plugin_ = std::make_unique<DropImportPlugin>(
      flutter_controller_->engine()->messenger());
  autostart_plugin_ = std::make_unique<AutostartPlugin>(
      flutter_controller_->engine()->messenger());
  DragAcceptFiles(GetHandle(), TRUE);
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  taskbar_created_message_ = RegisterWindowMessageW(L"TaskbarCreated");
  CreateTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    if (start_minimized_) {
      ShowWindow(GetHandle(), SW_SHOWMINNOACTIVE);
    } else {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  DragAcceptFiles(GetHandle(), FALSE);
  autostart_plugin_.reset();
  drop_import_plugin_.reset();
  clipboard_plugin_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::CreateTrayIcon() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  std::memset(&tray_icon_data_, 0, sizeof(tray_icon_data_));
  tray_icon_data_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_icon_data_.hWnd = hwnd;
  tray_icon_data_.uID = kTrayIconId;
  tray_icon_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_icon_data_.uCallbackMessage = kTrayCallbackMessage;
  tray_icon_data_.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR | LR_SHARED));
  if (tray_icon_data_.hIcon == nullptr) {
    tray_icon_data_.hIcon =
        LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  }
  wcscpy_s(tray_icon_data_.szTip, L"ovolite");
  tray_icon_created_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_data_) == TRUE;
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_icon_created_) {
    Shell_NotifyIconW(NIM_DELETE, &tray_icon_data_);
    tray_icon_created_ = false;
  }
  tray_icon_data_.hIcon = nullptr;
}

void FlutterWindow::RestoreAndFocusWindow() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  if (IsIconic(hwnd) || !IsWindowVisible(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else {
    ShowWindow(hwnd, SW_SHOW);
  }
  SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  // Localized Chinese tray menu labels: Open ovolite / Exit ovolite.
  AppendMenuW(menu, MF_STRING, kTrayMenuShowId, L"\u6253\u5F00 ovolite");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayMenuExitId, L"\u9000\u51FA ovolite");
  SetMenuDefaultItem(menu, static_cast<UINT>(kTrayMenuShowId), FALSE);

  POINT pt{};
  GetCursorPos(&pt);
  // Required by Win32 so clicking outside dismisses the tray popup menu.
  SetForegroundWindow(hwnd);
  const UINT selected = static_cast<UINT>(TrackPopupMenu(
      menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_RETURNCMD, pt.x, pt.y, 0,
      hwnd, nullptr));
  PostMessageW(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);

  if (selected == kTrayMenuShowId) {
    RestoreAndFocusWindow();
  } else if (selected == kTrayMenuExitId) {
    PostMessageW(hwnd, WM_CLOSE, 0, 0);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    tray_icon_created_ = false;
    CreateTrayIcon();
    return 0;
  }

  switch (message) {
    case kTrayCallbackMessage: {
      const UINT mouse_msg = LOWORD(lparam);
      if (mouse_msg == WM_LBUTTONUP || mouse_msg == WM_LBUTTONDBLCLK) {
        RestoreAndFocusWindow();
        return 0;
      }
      if (mouse_msg == WM_RBUTTONUP || mouse_msg == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
        return 0;
      }
      return 0;
    }
    case kShowExistingInstanceMessage:
      RestoreAndFocusWindow();
      return 0;
    case WM_DROPFILES:
      if (drop_import_plugin_) {
        drop_import_plugin_->HandleDropFiles(reinterpret_cast<HDROP>(wparam));
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
