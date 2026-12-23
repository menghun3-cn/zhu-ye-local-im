#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "firewall_probe.h"
#include "host_shell.h"
#include "win32_window.h"

// A window that hosts a Flutter view, and that answers the small set of
// "behave like a desktop application" requests the Dart side makes of it.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  bool SetScreenshotHotkey(const flutter::EncodableValue* arguments,
                           bool check_only);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      hotkey_channel_;
  int hotkey_id_ = 0;
  UINT hotkey_modifiers_ = 0;
  UINT hotkey_key_ = 0;

  // Answers kHostChannelName.
  void HandleHostMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Answers kFirewallChannelName.
  void HandleFirewallMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // The channel Dart reaches the host behaviours through.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      host_channel_;

  // The channel Dart asks the firewall snapshot through.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      firewall_channel_;

  // The host behaviours themselves.
  HostShell host_shell_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
