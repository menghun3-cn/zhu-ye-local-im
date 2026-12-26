#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <desktop_multi_window/desktop_multi_window_plugin.h>
#include <file_selector_windows/file_selector_windows.h>
#include <screen_retriever_windows/screen_retriever_windows_plugin_c_api.h>
#include <window_manager/window_manager_plugin.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "native_pin.h"
#include "screenshot_overlay_key.h"
#include "screenshot_uia.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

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
  screenshot_uia::RegisterChannel(flutter_controller_->engine()->messenger());
  screenshot_overlay_key::RegisterChannel(
      flutter_controller_->engine()->messenger(),
      flutter_controller_->engine()->GetRegistrarForPlugin(
          "ScreenshotOverlayKeyPlugin"));
  native_pin::RegisterHostChannel(
      flutter_controller_->engine()->messenger(),
      flutter_controller_->engine()->GetRegistrarForPlugin(
          "NativePinPlugin"));
  // desktop_multi_window registers itself in each child engine. Only add
  // the plugins used by the screenshot windows, never the main host.
  DesktopMultiWindowSetWindowCreatedCallback([](void* view) {
    if (view == nullptr) {
      return;
    }
    auto engine = static_cast<flutter::FlutterViewController*>(view)->engine();
    WindowManagerPluginRegisterWithRegistrar(
        engine->GetRegistrarForPlugin("WindowManagerPlugin"));
    FileSelectorWindowsRegisterWithRegistrar(
        engine->GetRegistrarForPlugin("FileSelectorWindows"));
    ScreenRetrieverWindowsPluginCApiRegisterWithRegistrar(
        engine->GetRegistrarForPlugin("ScreenRetrieverWindowsPluginCApi"));
    screenshot_uia::RegisterChannel(engine->messenger());
    screenshot_overlay_key::RegisterChannel(
        engine->messenger(),
        engine->GetRegistrarForPlugin("ScreenshotOverlayKeyPlugin"));
    native_pin::RegisterChannel(
        engine->messenger(), engine->GetRegistrarForPlugin("NativePinPlugin"));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  hotkey_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "local_transfer/screenshot_hotkey",
          &flutter::StandardMethodCodec::GetInstance());
  hotkey_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    if (method != "set" && method != "check") {
      result->NotImplemented();
      return;
    }
    result->Success(flutter::EncodableValue(
        SetScreenshotHotkey(call.arguments(), method == "check")));
  });

  host_shell_.Attach(GetHandle());
  // The window opens the way it was last left: maximized stays maximized.
  // Asked here, while the window is still invisible, because Show() runs on
  // the first frame and is the one place the decision can still be made.
  if (host_shell_.maximized()) {
    SetShowMaximized();
  }
  // The tray menu's "screenshot history" entry reaches Dart through the same
  // channel the other host calls use: the menu lives in HostShell, which has
  // no Flutter in it, so the window is the one that translates the command
  // into a method call.
  host_shell_.set_screenshot_history_handler([this]() {
    if (host_channel_) {
      host_channel_->InvokeMethod("screenshotHistory", nullptr);
    }
  });
  host_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kHostChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  host_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleHostMethodCall(call, std::move(result)); });
  firewall_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kFirewallChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  firewall_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleFirewallMethodCall(call, std::move(result)); });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

bool FlutterWindow::SetScreenshotHotkey(const flutter::EncodableValue* args,
                                        bool check_only) {
  if (!args || args->IsNull()) {
    if (check_only) return false;
    if (hotkey_id_ && !UnregisterHotKey(GetHandle(), hotkey_id_)) return false;
    hotkey_id_ = 0;
    return true;
  }
  const auto* pair = std::get_if<flutter::EncodableList>(args);
  if (!pair || pair->size() != 2) return false;
  const auto* mods = std::get_if<int32_t>(&(*pair)[0]);
  const auto* vk = std::get_if<int32_t>(&(*pair)[1]);
  if (!mods || !vk || *mods < 0 || *mods > 15) return false;
  const UINT modifiers = static_cast<UINT>(*mods);
  const UINT key = static_cast<UINT>(*vk);
  // Reject chords that hijack ordinary typing or shell actions: bare
  // Shift+letter/digit, bare Win+letter (Start menu / shell shortcuts), and
  // Alt+F4. Ctrl and Shift+Ctrl / Alt chords remain available for letters.
  const bool has_alt = (modifiers & 1) != 0;
  const bool has_ctrl = (modifiers & 2) != 0;
  const bool has_shift = (modifiers & 4) != 0;
  const bool has_win = (modifiers & 8) != 0;
  if (has_win) return false;
  const bool function_key = key >= VK_F1 && key <= VK_F24;
  const bool typing_key = (key >= 'A' && key <= 'Z') || (key >= '0' && key <= '9');
  if (typing_key && has_shift && !has_ctrl && !has_alt) return false;
  if (key == VK_F4 && has_alt) return false;
  if (!function_key && !(typing_key && modifiers)) return false;
  if (hotkey_id_ && modifiers == hotkey_modifiers_ && key == hotkey_key_) {
    return true;
  }

  // Reserve the replacement before releasing a working binding. Two IDs
  // let us ignore queued WM_HOTKEY messages for the previous binding.
  const int next_id = hotkey_id_ == 1 ? 2 : 1;
  if (!RegisterHotKey(GetHandle(), next_id, modifiers | MOD_NOREPEAT, key)) {
    return false;
  }
  if (check_only) return UnregisterHotKey(GetHandle(), next_id) != FALSE;
  if (hotkey_id_ && !UnregisterHotKey(GetHandle(), hotkey_id_)) {
    UnregisterHotKey(GetHandle(), next_id);
    return false;
  }
  hotkey_id_ = next_id;
  hotkey_modifiers_ = modifiers;
  hotkey_key_ = key;
  return true;
}

void FlutterWindow::OnDestroy() {
  // Before anything else: the notification-area icon refers to this window and
  // has to be gone by the time the window is.
  native_pin::Shutdown();
  host_shell_.Detach();
  if (hotkey_id_ && GetHandle()) UnregisterHotKey(GetHandle(), hotkey_id_);
  hotkey_id_ = 0;
  hotkey_channel_.reset();

  if (firewall_channel_) {
    firewall_channel_ = nullptr;
  }

  if (host_channel_) {
    host_channel_ = nullptr;
  }

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::HandleHostMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "setCloseToTray") {
    const bool* value = std::get_if<bool>(call.arguments());
    if (value == nullptr) {
      result->Error("bad_arguments", "setCloseToTray expects a bool");
      return;
    }
    host_shell_.set_close_to_tray(*value);
    result->Success();
    return;
  }

  if (method == "setScreenshotEnabled") {
    const bool* value = std::get_if<bool>(call.arguments());
    if (value == nullptr) {
      result->Error("bad_arguments", "setScreenshotEnabled expects a bool");
      return;
    }
    host_shell_.set_screenshot_enabled(*value);
    result->Success();
    return;
  }

  if (method == "autostartEnabled") {
    result->Success(
        flutter::EncodableValue(host_shell_.autostart_enabled()));
    return;
  }

  if (method == "setAutostart") {
    const bool* value = std::get_if<bool>(call.arguments());
    if (value == nullptr) {
      result->Error("bad_arguments", "setAutostart expects a bool");
      return;
    }
    host_shell_.set_autostart(*value);
    result->Success();
    return;
  }

  if (method == "setUnread") {
    const bool* value = std::get_if<bool>(call.arguments());
    if (value == nullptr) {
      result->Error("bad_arguments", "setUnread expects a bool");
      return;
    }
    host_shell_.set_unread(*value);
    result->Success();
    return;
  }

  result->NotImplemented();
}

void FlutterWindow::HandleFirewallMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "snapshot") {
    result->Success(FirewallSnapshot());
    return;
  }
  result->NotImplemented();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_HOTKEY && hotkey_channel_ && hotkey_id_ &&
      wparam == static_cast<WPARAM>(hotkey_id_) &&
      (LOWORD(lparam) & ~static_cast<UINT>(MOD_NOREPEAT)) == hotkey_modifiers_ &&
      HIWORD(lparam) == hotkey_key_) {
    hotkey_channel_->InvokeMethod("capture", nullptr);
    return 0;
  }

  // The host's own behaviour gets first refusal, and for a reason: a window that
  // has been closed to the notification area is hidden, not closed, and the
  // framework must not be told that a close happened when it did not.
  if (host_shell_.HandleMessage(hwnd, message, wparam, lparam)) {
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_ACTIVATE: {
      const bool active = LOWORD(wparam) != WA_INACTIVE;
      if (active) {
        // The taskbar marker is about a window the user is not looking at.
        // Clearing it here happens in the same message that gives the window
        // focus, rather than after a round trip through Dart.
        host_shell_.set_unread(false);
      }
      if (host_channel_) {
        host_channel_->InvokeMethod(
            "windowActive",
            std::make_unique<flutter::EncodableValue>(active));
      }
      break;
    }
    case WM_SIZE:
      // Only the two states that say something about maximized count:
      // SIZE_MINIMIZED is a window that is still maximized underneath, and
      // IsZoomed is asked rather than the wparam so that a restore from the
      // notification area reports what the window actually is.
      if (wparam == SIZE_MAXIMIZED || wparam == SIZE_RESTORED) {
        host_shell_.set_maximized(::IsZoomed(hwnd) == TRUE);
      }
      break;

    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
