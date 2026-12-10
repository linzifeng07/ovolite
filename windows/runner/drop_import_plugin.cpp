#include "drop_import_plugin.h"

#include <shellapi.h>

#include <flutter/standard_method_codec.h>

#include <string>
#include <vector>

namespace {

constexpr char kDropChannelName[] = "com.memesync/drag_drop";

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return std::string();
  const int required = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
      nullptr, 0, nullptr, nullptr);
  if (required <= 0) return std::string();
  std::string out(static_cast<size_t>(required), '\0');
  const int converted = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
      out.data(), required, nullptr, nullptr);
  if (converted <= 0) return std::string();
  return out;
}

std::string BasenameFromPath(const std::string& path) {
  const size_t pos = path.find_last_of("\\/");
  if (pos == std::string::npos) return path;
  return path.substr(pos + 1);
}

}  // namespace

DropImportPlugin::DropImportPlugin(flutter::BinaryMessenger* messenger) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kDropChannelName, &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "attachDropTarget") {
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}

DropImportPlugin::~DropImportPlugin() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
  }
}

void DropImportPlugin::HandleDropFiles(HDROP h_drop) {
  if (h_drop == nullptr || !channel_) {
    return;
  }

  const UINT file_count = DragQueryFileW(h_drop, 0xFFFFFFFF, nullptr, 0);
  flutter::EncodableList files;

  for (UINT i = 0; i < file_count; ++i) {
    const UINT chars = DragQueryFileW(h_drop, i, nullptr, 0);
    if (chars == 0) continue;

    std::wstring wide_path(static_cast<size_t>(chars) + 1, L'\0');
    const UINT copied = DragQueryFileW(h_drop, i, wide_path.data(), chars + 1);
    if (copied == 0) continue;
    wide_path.resize(static_cast<size_t>(copied));

    const DWORD attrs = GetFileAttributesW(wide_path.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES ||
        (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
      continue;
    }

    const std::string utf8_path = WideToUtf8(wide_path);
    if (utf8_path.empty()) continue;

    flutter::EncodableMap item;
    item[flutter::EncodableValue("path")] = flutter::EncodableValue(utf8_path);
    item[flutter::EncodableValue("name")] =
        flutter::EncodableValue(BasenameFromPath(utf8_path));
    item[flutter::EncodableValue("deleteAfterImport")] =
        flutter::EncodableValue(false);
    files.push_back(flutter::EncodableValue(item));
  }

  DragFinish(h_drop);

  if (files.empty()) {
    return;
  }

  flutter::EncodableMap args;
  args[flutter::EncodableValue("files")] = flutter::EncodableValue(files);
  args[flutter::EncodableValue("skippedNonGifCount")] =
      flutter::EncodableValue(0);
  args[flutter::EncodableValue("failedMessages")] =
      flutter::EncodableValue(flutter::EncodableList());

  channel_->InvokeMethod(
      "onDropFiles",
      std::make_unique<flutter::EncodableValue>(args));
}
