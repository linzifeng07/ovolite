#include "clipboard_plugin.h"

#include <shlobj.h>

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace {

constexpr char kChannelName[] = "com.memesync/clipboard";
constexpr wchar_t kGifFormatName[] = L"GIF";
constexpr int kOpenClipboardMaxAttempts = 5;

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int required = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), nullptr, 0);
  if (required <= 0) {
    return std::wstring();
  }
  std::wstring wide(static_cast<size_t>(required), L'\0');
  const int converted = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), wide.data(), required);
  if (converted <= 0) {
    return std::wstring();
  }
  return wide;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int required = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
      nullptr, 0, nullptr, nullptr);
  if (required <= 0) {
    return std::string();
  }
  std::string utf8(static_cast<size_t>(required), '\0');
  const int converted = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
      utf8.data(), required, nullptr, nullptr);
  if (converted <= 0) {
    return std::string();
  }
  return utf8;
}

std::string DescribeClipboardFormat(UINT format) {
  switch (format) {
    case CF_TEXT:
      return "CF_TEXT";
    case CF_BITMAP:
      return "CF_BITMAP";
    case CF_DIB:
      return "CF_DIB";
    case CF_DIBV5:
      return "CF_DIBV5";
    case CF_UNICODETEXT:
      return "CF_UNICODETEXT";
    case CF_HDROP:
      return "CF_HDROP";
    default:
      break;
  }

  wchar_t name_buf[256] = {};
  const int len = GetClipboardFormatNameW(format, name_buf, 255);
  if (len > 0) {
    return WideToUtf8(std::wstring(name_buf, static_cast<size_t>(len))) +
           " (id=" + std::to_string(format) + ")";
  }
  return "format_" + std::to_string(format);
}

flutter::EncodableList CollectOpenClipboardFormats() {
  flutter::EncodableList formats;
  UINT fmt = 0;
  while ((fmt = EnumClipboardFormats(fmt)) != 0) {
    formats.push_back(flutter::EncodableValue(DescribeClipboardFormat(fmt)));
  }
  return formats;
}

flutter::EncodableMap MakeErrorMap(const std::string& code,
                                   const std::string& message) {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
  map[flutter::EncodableValue("errorCode")] = flutter::EncodableValue(code);
  map[flutter::EncodableValue("errorMessage")] =
      flutter::EncodableValue(message);
  return map;
}

}  // namespace

ClipboardPlugin::ClipboardPlugin(flutter::BinaryMessenger* messenger,
                                 HWND owner_window)
    : owner_window_(owner_window) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMethodCall(call, std::move(result));
      });
}

ClipboardPlugin::~ClipboardPlugin() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
  }
}

bool ClipboardPlugin::OpenClipboardWithRetry(DWORD* last_error_out) const {
  DWORD last_err = ERROR_SUCCESS;
  for (int attempt = 0; attempt < kOpenClipboardMaxAttempts; ++attempt) {
    if (OpenClipboard(owner_window_)) {
      if (last_error_out != nullptr) {
        *last_error_out = ERROR_SUCCESS;
      }
      return true;
    }
    last_err = GetLastError();
    Sleep(static_cast<DWORD>(20 * (attempt + 1)));
  }
  if (last_error_out != nullptr) {
    *last_error_out = last_err;
  }
  return false;
}

void ClipboardPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "copyGifBytes") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Success(flutter::EncodableValue(
          MakeErrorMap("invalid_arguments", "Missing map arguments.")));
      return;
    }
    HandleCopyGifBytes(*args, std::move(result));
    return;
  }

  if (method == "readGifBytes") {
    HandleReadGifBytes(std::move(result));
    return;
  }

  if (method == "copyGifFile") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Success(flutter::EncodableValue(
          MakeErrorMap("invalid_arguments", "Missing map arguments.")));
      return;
    }
    HandleCopyGifFile(*args, std::move(result));
    return;
  }

  if (method == "listClipboardTypes") {
    HandleListClipboardTypes(std::move(result));
    return;
  }

  if (method == "shareGifFile" || method == "copyGifMacExperimentalBoth") {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "unsupported_platform",
        "This operation is not applicable on Windows.")));
    return;
  }

  result->NotImplemented();
}

void ClipboardPlugin::HandleCopyGifBytes(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  auto it = args.find(flutter::EncodableValue("bytes"));
  if (it == args.end()) {
    result->Success(flutter::EncodableValue(
        MakeErrorMap("invalid_arguments", "Missing 'bytes' argument.")));
    return;
  }

  const auto* bytes = std::get_if<std::vector<uint8_t>>(&it->second);
  if (bytes == nullptr || bytes->empty()) {
    result->Success(flutter::EncodableValue(
        MakeErrorMap("empty_bytes", "GIF byte payload is empty.")));
    return;
  }

  const UINT gif_format = RegisterClipboardFormatW(kGifFormatName);
  if (gif_format == 0) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "register_format_failed",
        "RegisterClipboardFormatW(L\"GIF\") failed with Win32 error " +
            std::to_string(GetLastError()))));
    return;
  }

  DWORD open_err = ERROR_SUCCESS;
  if (!OpenClipboardWithRetry(&open_err)) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "clipboard_busy",
        "Clipboard is busy (OpenClipboard failed after retries, Win32 error " +
            std::to_string(open_err) + ").")));
    return;
  }

  if (!EmptyClipboard()) {
    const DWORD err = GetLastError();
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "empty_clipboard_failed",
        "EmptyClipboard failed with Win32 error " + std::to_string(err))));
    return;
  }

  HGLOBAL h_mem = GlobalAlloc(GMEM_MOVEABLE, bytes->size());
  if (h_mem == nullptr) {
    const DWORD err = GetLastError();
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "alloc_failed",
        "GlobalAlloc failed with Win32 error " + std::to_string(err))));
    return;
  }

  void* locked = GlobalLock(h_mem);
  if (locked == nullptr) {
    const DWORD err = GetLastError();
    GlobalFree(h_mem);
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "lock_failed",
        "GlobalLock failed with Win32 error " + std::to_string(err))));
    return;
  }

  std::memcpy(locked, bytes->data(), bytes->size());
  GlobalUnlock(h_mem);

  if (SetClipboardData(gif_format, h_mem) == nullptr) {
    const DWORD err = GetLastError();
    // Ownership remains with the application when SetClipboardData fails.
    GlobalFree(h_mem);
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "set_clipboard_failed",
        "SetClipboardData(GIF) failed with Win32 error " +
            std::to_string(err))));
    return;
  }

  // On success, the OS owns h_mem; do not call GlobalFree.
  CloseClipboard();

  flutter::EncodableMap response;
  response[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
  response[flutter::EncodableValue("formatUsed")] = flutter::EncodableValue(
      "RegisteredFormat(\"GIF\", id=" + std::to_string(gif_format) + ")");
  response[flutter::EncodableValue("bytesWritten")] =
      flutter::EncodableValue(static_cast<int64_t>(bytes->size()));
  result->Success(flutter::EncodableValue(response));
}

void ClipboardPlugin::HandleReadGifBytes(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const UINT gif_format = RegisterClipboardFormatW(kGifFormatName);
  if (gif_format == 0) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "register_format_failed",
        "RegisterClipboardFormatW(L\"GIF\") failed with Win32 error " +
            std::to_string(GetLastError()))));
    return;
  }

  DWORD open_err = ERROR_SUCCESS;
  if (!OpenClipboardWithRetry(&open_err)) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "clipboard_busy",
        "Clipboard is busy (OpenClipboard failed after retries, Win32 error " +
            std::to_string(open_err) + ").")));
    return;
  }

  flutter::EncodableList available_formats = CollectOpenClipboardFormats();
  HANDLE handle = GetClipboardData(gif_format);
  if (handle == nullptr) {
    CloseClipboard();
    flutter::EncodableMap response = MakeErrorMap(
        "no_gif_data",
        "Clipboard does not contain registered format \"GIF\".");
    response[flutter::EncodableValue("availableFormats")] =
        flutter::EncodableValue(available_formats);
    result->Success(flutter::EncodableValue(response));
    return;
  }

  const SIZE_T byte_size = GlobalSize(handle);
  if (byte_size == 0) {
    CloseClipboard();
    flutter::EncodableMap response = MakeErrorMap(
        "empty_clipboard_bytes",
        "Clipboard format \"GIF\" handle has size 0.");
    response[flutter::EncodableValue("availableFormats")] =
        flutter::EncodableValue(available_formats);
    result->Success(flutter::EncodableValue(response));
    return;
  }

  const void* locked = GlobalLock(handle);
  if (locked == nullptr) {
    const DWORD err = GetLastError();
    CloseClipboard();
    flutter::EncodableMap response = MakeErrorMap(
        "lock_failed",
        "GlobalLock failed while reading clipboard (Win32 error " +
            std::to_string(err) + ").");
    response[flutter::EncodableValue("availableFormats")] =
        flutter::EncodableValue(available_formats);
    result->Success(flutter::EncodableValue(response));
    return;
  }

  std::vector<uint8_t> output(static_cast<size_t>(byte_size));
  std::memcpy(output.data(), locked, output.size());
  GlobalUnlock(handle);
  CloseClipboard();

  flutter::EncodableMap response;
  response[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
  response[flutter::EncodableValue("formatFound")] = flutter::EncodableValue(
      "RegisteredFormat(\"GIF\", id=" + std::to_string(gif_format) + ")");
  response[flutter::EncodableValue("bytes")] =
      flutter::EncodableValue(std::move(output));
  response[flutter::EncodableValue("availableFormats")] =
      flutter::EncodableValue(available_formats);
  result->Success(flutter::EncodableValue(response));
}

void ClipboardPlugin::HandleCopyGifFile(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  auto it = args.find(flutter::EncodableValue("filePath"));
  if (it == args.end()) {
    result->Success(flutter::EncodableValue(
        MakeErrorMap("invalid_arguments", "Missing 'filePath' argument.")));
    return;
  }

  const auto* utf8_path = std::get_if<std::string>(&it->second);
  if (utf8_path == nullptr || utf8_path->empty()) {
    result->Success(flutter::EncodableValue(
        MakeErrorMap("invalid_arguments", "File path is empty.")));
    return;
  }

  const std::wstring wide_path = Utf8ToWide(*utf8_path);
  if (wide_path.empty()) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "invalid_path_encoding", "Failed to convert filePath to UTF-16.")));
    return;
  }

  const DWORD attrs = GetFileAttributesW(wide_path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES ||
      (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "file_not_found", "GIF file does not exist on disk: " + *utf8_path)));
    return;
  }

  // DROPFILES header + UTF-16 path + double null terminator.
  const size_t path_bytes = (wide_path.size() + 2) * sizeof(wchar_t);
  const size_t total_bytes = sizeof(DROPFILES) + path_bytes;

  DWORD open_err = ERROR_SUCCESS;
  if (!OpenClipboardWithRetry(&open_err)) {
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "clipboard_busy",
        "Clipboard is busy (OpenClipboard failed after retries, Win32 error " +
            std::to_string(open_err) + ").")));
    return;
  }

  if (!EmptyClipboard()) {
    const DWORD err = GetLastError();
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "empty_clipboard_failed",
        "EmptyClipboard failed with Win32 error " + std::to_string(err))));
    return;
  }

  HGLOBAL h_mem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, total_bytes);
  if (h_mem == nullptr) {
    const DWORD err = GetLastError();
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "alloc_failed",
        "GlobalAlloc failed for CF_HDROP (Win32 error " + std::to_string(err) +
            ").")));
    return;
  }

  auto* drop_files = static_cast<DROPFILES*>(GlobalLock(h_mem));
  if (drop_files == nullptr) {
    const DWORD err = GetLastError();
    GlobalFree(h_mem);
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "lock_failed",
        "GlobalLock failed for CF_HDROP (Win32 error " + std::to_string(err) +
            ").")));
    return;
  }

  drop_files->pFiles = sizeof(DROPFILES);
  drop_files->pt.x = 0;
  drop_files->pt.y = 0;
  drop_files->fNC = FALSE;
  drop_files->fWide = TRUE;

  auto* dest = reinterpret_cast<wchar_t*>(
      reinterpret_cast<uint8_t*>(drop_files) + sizeof(DROPFILES));
  std::memcpy(dest, wide_path.c_str(), wide_path.size() * sizeof(wchar_t));
  dest[wide_path.size()] = L'\0';
  dest[wide_path.size() + 1] = L'\0';

  GlobalUnlock(h_mem);

  if (SetClipboardData(CF_HDROP, h_mem) == nullptr) {
    const DWORD err = GetLastError();
    GlobalFree(h_mem);
    CloseClipboard();
    result->Success(flutter::EncodableValue(MakeErrorMap(
        "set_clipboard_failed",
        "SetClipboardData(CF_HDROP) failed with Win32 error " +
            std::to_string(err))));
    return;
  }

  CloseClipboard();

  flutter::EncodableMap response;
  response[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
  response[flutter::EncodableValue("formatUsed")] =
      flutter::EncodableValue("CF_HDROP (UTF-16 file reference)");
  result->Success(flutter::EncodableValue(response));
}

void ClipboardPlugin::HandleListClipboardTypes(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  DWORD open_err = ERROR_SUCCESS;
  if (!OpenClipboardWithRetry(&open_err)) {
    result->Success(flutter::EncodableValue(flutter::EncodableList()));
    return;
  }
  flutter::EncodableList formats = CollectOpenClipboardFormats();
  CloseClipboard();
  result->Success(flutter::EncodableValue(formats));
}
