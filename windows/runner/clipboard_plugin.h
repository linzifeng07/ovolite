#ifndef RUNNER_CLIPBOARD_PLUGIN_H_
#define RUNNER_CLIPBOARD_PLUGIN_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

// Native Win32 clipboard bridge for MemeSync.
//
// Strictly separates:
// 1. Experimental registered clipboard format "GIF" (raw unmodified GIF bytes)
// 2. Explicit file reference copy via CF_HDROP (DROPFILES, UTF-16)
// Never writes CF_DIB / CF_BITMAP / PNG as a substitute for animated GIFs.
class ClipboardPlugin {
 public:
  ClipboardPlugin(flutter::BinaryMessenger* messenger, HWND owner_window);
  ~ClipboardPlugin();

  ClipboardPlugin(const ClipboardPlugin&) = delete;
  ClipboardPlugin& operator=(const ClipboardPlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleCopyGifBytes(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleReadGifBytes(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleCopyGifFile(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleListClipboardTypes(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool OpenClipboardWithRetry(DWORD* last_error_out) const;

  HWND owner_window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_CLIPBOARD_PLUGIN_H_
