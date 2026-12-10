#ifndef RUNNER_DROP_IMPORT_PLUGIN_H_
#define RUNNER_DROP_IMPORT_PLUGIN_H_

#include <windows.h>
#include <shellapi.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

// Native Win32 WM_DROPFILES bridge for drag-and-drop GIF auto-import on Windows.
class DropImportPlugin {
 public:
  explicit DropImportPlugin(flutter::BinaryMessenger* messenger);
  ~DropImportPlugin();

  DropImportPlugin(const DropImportPlugin&) = delete;
  DropImportPlugin& operator=(const DropImportPlugin&) = delete;

  void HandleDropFiles(HDROP h_drop);

 private:
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_DROP_IMPORT_PLUGIN_H_
