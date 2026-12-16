#ifndef RUNNER_AUTOSTART_PLUGIN_H_
#define RUNNER_AUTOSTART_PLUGIN_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

// Native Win32 startup-at-login bridge for ovolite.
//
// Reads and writes HKCU\Software\Microsoft\Windows\CurrentVersion\Run\ovolite
// using the current executable path with `--autostart` so portable installs
// require no admin privileges and launch minimized cleanly.
class AutostartPlugin {
 public:
  explicit AutostartPlugin(flutter::BinaryMessenger* messenger);
  ~AutostartPlugin();

  AutostartPlugin(const AutostartPlugin&) = delete;
  AutostartPlugin& operator=(const AutostartPlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  flutter::EncodableMap BuildStatusMap(bool ok,
                                       const std::string& error_code = "",
                                       const std::string& error_message = "") const;

  std::wstring GetCurrentExecutablePath() const;
  std::wstring BuildExpectedCommand(const std::wstring& exe_path) const;
  bool ReadRegisteredCommand(std::wstring* command_out, DWORD* error_out) const;
  bool WriteRegisteredCommand(const std::wstring& command, DWORD* error_out) const;
  bool DeleteRegisteredCommand(DWORD* error_out) const;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_AUTOSTART_PLUGIN_H_
