#include "autostart_plugin.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cwctype>
#include <string>
#include <vector>

namespace {

constexpr char kAutostartChannelName[] = "com.memesync/windows_autostart";
constexpr wchar_t kRunSubKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunValueName[] = L"ovolite";
constexpr wchar_t kAutostartFlag[] = L"--autostart";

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
  std::string out(static_cast<size_t>(required), '\0');
  const int converted = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
      out.data(), required, nullptr, nullptr);
  if (converted <= 0) {
    return std::string();
  }
  return out;
}

std::wstring ToLowerCopy(std::wstring text) {
  std::transform(text.begin(), text.end(), text.begin(),
                 [](wchar_t ch) { return static_cast<wchar_t>(towlower(ch)); });
  return text;
}

std::wstring ExtractExecutableFromCommand(const std::wstring& raw_command) {
  size_t start = 0;
  while (start < raw_command.size() && iswspace(raw_command[start])) {
    ++start;
  }
  if (start >= raw_command.size()) {
    return std::wstring();
  }
  if (raw_command[start] == L'"') {
    const size_t close_quote = raw_command.find(L'"', start + 1);
    if (close_quote != std::wstring::npos) {
      return raw_command.substr(start + 1, close_quote - start - 1);
    }
    return raw_command.substr(start + 1);
  }
  size_t end = start;
  while (end < raw_command.size() && !iswspace(raw_command[end])) {
    ++end;
  }
  return raw_command.substr(start, end - start);
}

}  // namespace

AutostartPlugin::AutostartPlugin(flutter::BinaryMessenger* messenger) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kAutostartChannelName,
      &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMethodCall(call, std::move(result));
      });
}

AutostartPlugin::~AutostartPlugin() {
  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
  }
}

void AutostartPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "getStatus") {
    result->Success(flutter::EncodableValue(BuildStatusMap(true)));
    return;
  }

  if (method == "setEnabled") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args == nullptr) {
      result->Success(flutter::EncodableValue(
          BuildStatusMap(false, "invalid_arguments", "Missing arguments map.")));
      return;
    }
    auto it = args->find(flutter::EncodableValue("enabled"));
    if (it == args->end()) {
      result->Success(flutter::EncodableValue(
          BuildStatusMap(false, "invalid_arguments", "Missing 'enabled' flag.")));
      return;
    }
    const auto* enabled = std::get_if<bool>(&it->second);
    if (enabled == nullptr) {
      result->Success(flutter::EncodableValue(
          BuildStatusMap(false, "invalid_arguments", "'enabled' must be bool.")));
      return;
    }

    DWORD win_err = ERROR_SUCCESS;
    if (*enabled) {
      const std::wstring exe_path = GetCurrentExecutablePath();
      if (exe_path.empty()) {
        result->Success(flutter::EncodableValue(BuildStatusMap(
            false, "exe_path_failed",
            "Failed to resolve current ovolite.exe path.")));
        return;
      }
      if (!WriteRegisteredCommand(BuildExpectedCommand(exe_path), &win_err)) {
        result->Success(flutter::EncodableValue(BuildStatusMap(
            false, "registry_write_failed",
            "Failed to write Windows autostart registry entry (Win32 error " +
                std::to_string(win_err) + ").")));
        return;
      }
    } else {
      if (!DeleteRegisteredCommand(&win_err)) {
        result->Success(flutter::EncodableValue(BuildStatusMap(
            false, "registry_delete_failed",
            "Failed to remove Windows autostart registry entry (Win32 error " +
                std::to_string(win_err) + ").")));
        return;
      }
    }

    result->Success(flutter::EncodableValue(BuildStatusMap(true)));
    return;
  }

  if (method == "syncPathIfEnabled") {
    std::wstring existing;
    DWORD read_err = ERROR_SUCCESS;
    if (ReadRegisteredCommand(&existing, &read_err) && !existing.empty()) {
      const std::wstring exe_path = GetCurrentExecutablePath();
      const std::wstring expected = BuildExpectedCommand(exe_path);
      if (!exe_path.empty() && ToLowerCopy(existing) != ToLowerCopy(expected)) {
        DWORD write_err = ERROR_SUCCESS;
        if (!WriteRegisteredCommand(expected, &write_err)) {
          result->Success(flutter::EncodableValue(BuildStatusMap(
              false, "registry_write_failed",
              "Failed to sync Windows autostart path (Win32 error " +
                  std::to_string(write_err) + ").")));
          return;
        }
      }
    }
    result->Success(flutter::EncodableValue(BuildStatusMap(true)));
    return;
  }

  result->NotImplemented();
}

flutter::EncodableMap AutostartPlugin::BuildStatusMap(
    bool ok, const std::string& error_code,
    const std::string& error_message) const {
  const std::wstring exe_path = GetCurrentExecutablePath();
  std::wstring registered_command;
  DWORD read_err = ERROR_SUCCESS;
  const bool has_value =
      ReadRegisteredCommand(&registered_command, &read_err) &&
      !registered_command.empty();

  bool matches_current = false;
  if (has_value && !exe_path.empty()) {
    const std::wstring registered_exe =
        ExtractExecutableFromCommand(registered_command);
    matches_current = ToLowerCopy(registered_exe) == ToLowerCopy(exe_path);
  }

  flutter::EncodableMap map;
  map[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
  map[flutter::EncodableValue("supported")] = flutter::EncodableValue(true);
  map[flutter::EncodableValue("enabled")] = flutter::EncodableValue(has_value);
  map[flutter::EncodableValue("registeredCommand")] =
      flutter::EncodableValue(WideToUtf8(registered_command));
  map[flutter::EncodableValue("currentExecutablePath")] =
      flutter::EncodableValue(WideToUtf8(exe_path));
  map[flutter::EncodableValue("matchesCurrentExecutable")] =
      flutter::EncodableValue(matches_current);
  if (!error_code.empty()) {
    map[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue(error_code);
  }
  if (!error_message.empty()) {
    map[flutter::EncodableValue("errorMessage")] =
        flutter::EncodableValue(error_message);
  }
  return map;
}

std::wstring AutostartPlugin::GetCurrentExecutablePath() const {
  std::vector<wchar_t> buffer(MAX_PATH, L'\0');
  while (true) {
    const DWORD copied = GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (copied == 0) {
      return std::wstring();
    }
    if (copied < buffer.size() - 1) {
      return std::wstring(buffer.data(), copied);
    }
    if (buffer.size() >= 32768) {
      return std::wstring();
    }
    buffer.resize(buffer.size() * 2, L'\0');
  }
}

std::wstring AutostartPlugin::BuildExpectedCommand(
    const std::wstring& exe_path) const {
  return L"\"" + exe_path + L"\" " + kAutostartFlag;
}

bool AutostartPlugin::ReadRegisteredCommand(std::wstring* command_out,
                                            DWORD* error_out) const {
  HKEY key = nullptr;
  LSTATUS status =
      RegOpenKeyExW(HKEY_CURRENT_USER, kRunSubKey, 0, KEY_READ, &key);
  if (status != ERROR_SUCCESS) {
    if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
    return false;
  }

  DWORD type = 0;
  DWORD byte_size = 0;
  status = RegQueryValueExW(key, kRunValueName, nullptr, &type, nullptr,
                            &byte_size);
  if (status != ERROR_SUCCESS ||
      (type != REG_SZ && type != REG_EXPAND_SZ) || byte_size == 0) {
    RegCloseKey(key);
    if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
    return false;
  }

  std::vector<wchar_t> buf((byte_size / sizeof(wchar_t)) + 1, L'\0');
  status = RegQueryValueExW(key, kRunValueName, nullptr, &type,
                            reinterpret_cast<LPBYTE>(buf.data()), &byte_size);
  RegCloseKey(key);
  if (status != ERROR_SUCCESS) {
    if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
    return false;
  }

  std::wstring value(buf.data());
  if (command_out != nullptr) {
    *command_out = value;
  }
  if (error_out != nullptr) *error_out = ERROR_SUCCESS;
  return true;
}

bool AutostartPlugin::WriteRegisteredCommand(const std::wstring& command,
                                             DWORD* error_out) const {
  HKEY key = nullptr;
  LSTATUS status = RegCreateKeyExW(HKEY_CURRENT_USER, kRunSubKey, 0, nullptr,
                                   REG_OPTION_NON_VOLATILE, KEY_SET_VALUE,
                                   nullptr, &key, nullptr);
  if (status != ERROR_SUCCESS) {
    if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
    return false;
  }

  const DWORD byte_len =
      static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t));
  status = RegSetValueExW(
      key, kRunValueName, 0, REG_SZ,
      reinterpret_cast<const BYTE*>(command.c_str()), byte_len);
  RegCloseKey(key);

  if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
  return status == ERROR_SUCCESS;
}

bool AutostartPlugin::DeleteRegisteredCommand(DWORD* error_out) const {
  HKEY key = nullptr;
  LSTATUS status =
      RegOpenKeyExW(HKEY_CURRENT_USER, kRunSubKey, 0, KEY_SET_VALUE, &key);
  if (status == ERROR_FILE_NOT_FOUND) {
    if (error_out != nullptr) *error_out = ERROR_SUCCESS;
    return true;
  }
  if (status != ERROR_SUCCESS) {
    if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
    return false;
  }

  status = RegDeleteValueW(key, kRunValueName);
  RegCloseKey(key);
  if (status == ERROR_FILE_NOT_FOUND) {
    if (error_out != nullptr) *error_out = ERROR_SUCCESS;
    return true;
  }
  if (error_out != nullptr) *error_out = static_cast<DWORD>(status);
  return status == ERROR_SUCCESS;
}
