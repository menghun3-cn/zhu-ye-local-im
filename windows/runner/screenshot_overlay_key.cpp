#include "screenshot_overlay_key.h"

#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <flutter_messenger.h>
#include <flutter_plugin_registrar.h>
#include <flutter_windows.h>

#include <imm.h>

#include <atomic>
#include <cstdint>

#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_set>

namespace screenshot_overlay_key {

namespace {

constexpr char kChannelName[] = "local_transfer/screenshot_overlay_key";

struct OverlayState {
  HWND root = nullptr;
  FlutterDesktopPluginRegistrarRef registrar = nullptr;
  // Owning reference to the core messenger of the overlay engine. Unlike the
  // client-wrapper BinaryMessengerImpl (owned and deleted by FlutterEngine),
  // this C API handle survives engine teardown and reports IsAvailable() ==
  // false while locked, so sending to it can never touch a freed wrapper.
  FlutterDesktopMessengerRef messenger = nullptr;
  std::unordered_set<std::string> bindings;
  bool enabled = false;
};

std::mutex g_mutex;
OverlayState g_state;
// Orthogonal to OverlayState::enabled/bindings: while inline text mode is on
// for the overlay root, HandleBeforeTranslate passes keys straight through to
// IME/Flutter except non-composing Enter accelerators (Enter, Shift+Enter,
// Ctrl+Enter) which are dispatched with their exact native WM_KEYDOWN modifier
// snapshot so fast modifier release before WM_CHAR cannot misroute pin vs
// newline, and IME composition never triggers text commit.
// Toggled synchronously via FFI from Dart on the platform thread.
std::atomic<bool> g_inline_text_mode{false};
std::atomic<int64_t> g_inline_text_root{0};
// Each engine has one plugin registrar. Each map entry holds one AddRef on
// that engine's core messenger so the messenger itself cannot be freed before
// teardown. Both maps are only touched while holding g_mutex.
std::map<FlutterDesktopPluginRegistrarRef, FlutterDesktopMessengerRef>
    g_core_messengers;
std::map<FlutterDesktopPluginRegistrarRef,
         std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>>
    g_channels;

bool HasActiveCompositionString(HWND hwnd) {
  if (hwnd == nullptr || !::IsWindow(hwnd)) return false;
  HIMC context = ::ImmGetContext(hwnd);
  if (context == nullptr) return false;
  LONG bytes = ::ImmGetCompositionStringW(context, GCS_COMPSTR, nullptr, 0);
  ::ImmReleaseContext(hwnd, context);
  // IMM returns IMM_ERROR_NODATA (-1) when composition is empty/inactive;
  // only a strictly positive byte count means real composition text exists.
  return bytes > 0;
}

HWND RegistrarRootWindow(FlutterDesktopPluginRegistrarRef registrar) {
  if (registrar == nullptr) return nullptr;
  FlutterDesktopViewRef view =
      FlutterDesktopPluginRegistrarGetViewById(registrar, 0);
  if (view == nullptr) return nullptr;
  HWND hwnd = FlutterDesktopViewGetHWND(view);
  if (hwnd == nullptr || !::IsWindow(hwnd)) return nullptr;
  HWND root = ::GetAncestor(hwnd, GA_ROOT);
  return root != nullptr ? root : hwnd;
}

void ClearOverlayStateLocked() {
  FlutterDesktopMessengerRef old_messenger = g_state.messenger;
  g_state.messenger = nullptr;
  g_state.root = nullptr;
  g_state.registrar = nullptr;
  g_state.enabled = false;
  g_state.bindings.clear();
  // Note: g_inline_text_mode is intentionally NOT cleared here. Dart disables
  // g_state.enabled asynchronously via setOverlayState(enabled:false) while
  // inline text is active; clearing the FFI-owned flag here would asynchronously
  // undo the synchronous inline pass-through. It is owned solely by
  // LocalTransferSetInlineTextMode and OnOverlayEngineDestroyed.
  if (old_messenger != nullptr) {
    FlutterDesktopMessengerRelease(old_messenger);
  }
}

bool IsOwnedWindow(HWND hwnd) {
  if (hwnd == nullptr || !::IsWindow(hwnd)) return false;
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  return pid == ::GetCurrentProcessId();
}

bool CoreMessengerAvailable(FlutterDesktopMessengerRef messenger) {
  if (messenger == nullptr) return false;
  FlutterDesktopMessengerLock(messenger);
  const bool available = FlutterDesktopMessengerIsAvailable(messenger);
  FlutterDesktopMessengerUnlock(messenger);
  return available;
}

// Prune engines whose messenger is no longer available so teardown still
// cleans up state even if destruction callbacks were skipped during a partial
// or failed engine start.
void PruneDeadMessengersLocked() {
  for (auto it = g_core_messengers.begin();
       it != g_core_messengers.end();) {
    if (CoreMessengerAvailable(it->second)) {
      ++it;
      continue;
    }
    FlutterDesktopMessengerRef dead = it->second;
    const bool was_bound = g_state.registrar == it->first;
    it = g_core_messengers.erase(it);
    FlutterDesktopMessengerRelease(dead);
    if (was_bound) {
      ClearOverlayStateLocked();
    }
  }
}

void OnOverlayEngineDestroyed(FlutterDesktopPluginRegistrarRef registrar) {
  FlutterDesktopMessengerRef removed_core = nullptr;
  const HWND registrar_root = RegistrarRootWindow(registrar);
  {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_inline_text_mode.load(std::memory_order_relaxed)) {
      const HWND inline_root = reinterpret_cast<HWND>(
          static_cast<LONG_PTR>(
              g_inline_text_root.load(std::memory_order_relaxed)));
      if (registrar_root == nullptr || registrar_root == inline_root ||
          g_state.registrar == registrar) {
        g_inline_text_mode.store(false, std::memory_order_relaxed);
        g_inline_text_root.store(0, std::memory_order_relaxed);
      }
    }
    const auto it = g_core_messengers.find(registrar);
    if (it != g_core_messengers.end()) {
      removed_core = it->second;
      g_core_messengers.erase(it);
    }
    if (g_state.registrar == registrar) {
      ClearOverlayStateLocked();
    }
    g_channels.erase(registrar);
  }
  if (removed_core != nullptr) {
    FlutterDesktopMessengerRelease(removed_core);
  }
}

bool IsModifierVk(WPARAM vk) {
  switch (vk) {
    case VK_SHIFT:
    case VK_LSHIFT:
    case VK_RSHIFT:
    case VK_CONTROL:
    case VK_LCONTROL:
    case VK_RCONTROL:
    case VK_MENU:
    case VK_LMENU:
    case VK_RMENU:
    case VK_LWIN:
    case VK_RWIN:
    case VK_CAPITAL:
    case VK_NUMLOCK:
    case VK_SCROLL:
      return true;
    default:
      return false;
  }
}

std::string KeyNameForVk(WPARAM vk) {
  if (vk >= 'A' && vk <= 'Z') {
    return std::string(1, static_cast<char>('a' + (vk - 'A')));
  }
  if (vk >= '0' && vk <= '9') {
    return std::string(1, static_cast<char>('0' + (vk - '0')));
  }
  if (vk >= VK_F1 && vk <= VK_F24) {
    return "f" + std::to_string(vk - VK_F1 + 1);
  }
  switch (vk) {
    case VK_RETURN:
      return "enter";
    case VK_ESCAPE:
      return "escape";
    case VK_SPACE:
      return "space";
    case VK_TAB:
      return "tab";
    case VK_BACK:
      return "backspace";
    case VK_DELETE:
      return "delete";
    case VK_INSERT:
      return "insert";
    case VK_HOME:
      return "home";
    case VK_END:
      return "end";
    case VK_PRIOR:
      return "pageup";
    case VK_NEXT:
      return "pagedown";
    case VK_UP:
      return "up";
    case VK_DOWN:
      return "down";
    case VK_LEFT:
      return "left";
    case VK_RIGHT:
      return "right";
    default:
      return "";
  }
}

// When a Chinese IME (Sogou, Microsoft Pinyin, etc.) is in Chinese mode,
// Windows rewrites WM_KEYDOWN wParam to VK_PROCESSKEY (229) before GetMessage.
// The physical key survives in lParam's scan code (bits 16-23) and extended
// flag (bit 24). For extended keys MapVirtualKeyEx MAPVK_VSC_TO_VK_EX expects
// scan_code | 0xE000; plain keys must use plain scan_code. Falling back to a
// fixed extended-key table avoids losing the extended bit when MapVirtualKey
// fails under a non-default layout. Uses the current thread's keyboard layout
// (the IME's HKL), never a hard-coded US layout handle.
WPARAM ResolveEffectiveVk(WPARAM vk, LPARAM lparam) {
  if (vk != VK_PROCESSKEY) return vk;
  const UINT scan_code = static_cast<UINT>((lparam >> 16) & 0xFF);
  if (scan_code == 0) return vk;
  const bool extended = (lparam & 0x01000000) != 0;
  const HKL layout = ::GetKeyboardLayout(::GetCurrentThreadId());
  const UINT vsc = extended ? (scan_code | 0xE000) : scan_code;
  UINT translated = ::MapVirtualKeyEx(vsc, MAPVK_VSC_TO_VK_EX, layout);
  if (translated == 0) {
    translated = ::MapVirtualKeyW(scan_code, 1 /* MAPVK_VSC_TO_VK */);
  }
  if (extended) {
    switch (scan_code) {
      case 0x1C: return VK_RETURN;       // keypad Enter
      case 0x1D: return VK_RCONTROL;
      case 0x35: return VK_DIVIDE;
      case 0x37: return VK_SNAPSHOT;     // PrintScreen
      case 0x38: return VK_RMENU;
      case 0x46: return VK_SCROLL;
      case 0x47: return VK_HOME;
      case 0x48: return VK_UP;
      case 0x49: return VK_PRIOR;
      case 0x4B: return VK_LEFT;
      case 0x4D: return VK_RIGHT;
      case 0x4F: return VK_END;
      case 0x50: return VK_DOWN;
      case 0x51: return VK_NEXT;
      case 0x52: return VK_INSERT;
      case 0x53: return VK_DELETE;
      case 0x5B: return VK_LWIN;
      case 0x5C: return VK_RWIN;
      case 0x5D: return VK_APPS;
      default: break;
    }
  }
  return translated == 0 ? vk : static_cast<WPARAM>(translated);
}

std::string BuildAccelerator(WPARAM vk) {
  const std::string key = KeyNameForVk(vk);
  if (key.empty()) return "";
  std::string out;
  if (::GetKeyState(VK_CONTROL) < 0) out += "ctrl+";
  if (::GetKeyState(VK_SHIFT) < 0) out += "shift+";
  if (::GetKeyState(VK_MENU) < 0) out += "alt+";
  if (::GetKeyState(VK_LWIN) < 0 || ::GetKeyState(VK_RWIN) < 0) out += "win+";
  return out + key;
}

int64_t ReadHwndValue(const flutter::EncodableValue& value) {
  if (const auto* v64 = std::get_if<int64_t>(&value)) return *v64;
  if (const auto* v32 = std::get_if<int32_t>(&value)) return *v32;
  return 0;
}

bool ConfigureNonResizableWindow(FlutterDesktopPluginRegistrarRef registrar,
                                 int64_t hwnd_value) {
  HWND expected_root = RegistrarRootWindow(registrar);
  HWND hwnd = reinterpret_cast<HWND>(static_cast<LONG_PTR>(hwnd_value));
  if (expected_root == nullptr || hwnd == nullptr) return false;
  HWND top_root = ::GetAncestor(hwnd, GA_ROOT);
  if (top_root == nullptr || top_root != expected_root) return false;
  hwnd = top_root;
  if (!IsOwnedWindow(hwnd)) return false;
  LONG_PTR style = ::GetWindowLongPtr(hwnd, GWL_STYLE);
  style &= ~(static_cast<LONG_PTR>(WS_THICKFRAME) |
             static_cast<LONG_PTR>(WS_MAXIMIZEBOX) |
             static_cast<LONG_PTR>(WS_MINIMIZEBOX));
  ::SetLastError(ERROR_SUCCESS);
  if (::SetWindowLongPtr(hwnd, GWL_STYLE, style) == 0 &&
      ::GetLastError() != ERROR_SUCCESS) {
    return false;
  }
  return ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                            SWP_NOOWNERZORDER | SWP_NOACTIVATE |
                            SWP_FRAMECHANGED) != FALSE;
}

void ClearInlineTextModeIfWindowInvalid() {
  if (!g_inline_text_mode.load(std::memory_order_acquire)) {
    return;
  }
  const HWND inline_root = reinterpret_cast<HWND>(static_cast<LONG_PTR>(
      g_inline_text_root.load(std::memory_order_acquire)));
  if (inline_root == nullptr || !IsOwnedWindow(inline_root)) {
    g_inline_text_mode.store(false, std::memory_order_release);
    g_inline_text_root.store(0, std::memory_order_release);
  }
}

}  // namespace

// Returns 1 when inline mode is active and applied (or cleared for enabled==0);
// returns 0 when enabling was requested with an invalid/foreign root HWND.
extern "C" __declspec(dllexport) int LocalTransferSetInlineTextMode(
    int enabled,
    int64_t root_hwnd) {
  if (enabled != 0) {
    HWND hwnd = root_hwnd > 0
                    ? reinterpret_cast<HWND>(static_cast<LONG_PTR>(root_hwnd))
                    : nullptr;
    if (hwnd != nullptr && IsOwnedWindow(hwnd)) {
      HWND root = ::GetAncestor(hwnd, GA_ROOT);
      if (root == nullptr) root = hwnd;
      g_inline_text_root.store(
          static_cast<int64_t>(reinterpret_cast<LONG_PTR>(root)),
          std::memory_order_release);
      g_inline_text_mode.store(true, std::memory_order_release);
      return 1;
    }
  }
  g_inline_text_mode.store(false, std::memory_order_release);
  g_inline_text_root.store(0, std::memory_order_release);
  return 0;
}

// Returns 1 if an IMM composition string is currently active for the inline
// overlay (focused HWND inside root_hwnd, falling back to root_hwnd itself).
extern "C" __declspec(dllexport) int LocalTransferIsInlineImeComposing(
    int64_t root_hwnd) {
  HWND root = root_hwnd > 0
                  ? reinterpret_cast<HWND>(static_cast<LONG_PTR>(root_hwnd))
                  : ::GetFocus();
  if (!IsOwnedWindow(root)) return 0;
  HWND focus = ::GetFocus();
  if (focus != nullptr && IsOwnedWindow(focus) &&
      ::GetAncestor(focus, GA_ROOT) ==
          ::GetAncestor(root, GA_ROOT)) {
    if (HasActiveCompositionString(focus)) return 1;
  }
  return HasActiveCompositionString(root) ? 1 : 0;
}

namespace {

bool SendOverlayKeyDown(FlutterDesktopMessengerRef messenger,
                        const std::string& accelerator) {
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("key")] =
      flutter::EncodableValue(accelerator);
  flutter::MethodCall<flutter::EncodableValue> call(
      "keyDown", std::make_unique<flutter::EncodableValue>(payload));
  const auto encoded =
      flutter::StandardMethodCodec::GetInstance().EncodeMethodCall(call);

  FlutterDesktopMessengerLock(messenger);
  bool sent = false;
  if (FlutterDesktopMessengerIsAvailable(messenger)) {
    sent = FlutterDesktopMessengerSend(
               messenger, kChannelName, encoded->data(), encoded->size()) !=
           FALSE;
  }
  FlutterDesktopMessengerUnlock(messenger);
  return sent;
}

}  // namespace

void RegisterChannel(flutter::BinaryMessenger* messenger,
                     FlutterDesktopPluginRegistrarRef registrar) {
  if (messenger == nullptr || registrar == nullptr) return;
  FlutterDesktopMessengerRef core =
      FlutterDesktopPluginRegistrarGetMessenger(registrar);
  {
    std::lock_guard<std::mutex> lock(g_mutex);
    PruneDeadMessengersLocked();
    if (g_core_messengers.find(registrar) == g_core_messengers.end()) {
      FlutterDesktopMessengerAddRef(core);
      g_core_messengers.emplace(registrar, core);
      FlutterDesktopPluginRegistrarSetDestructionHandler(
          registrar, &OnOverlayEngineDestroyed);
    }
  }

  auto channel = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [registrar](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        const std::string& method = call.method_name();
        if (method == "setOverlayState") {
          bool enabled = false;
          HWND root = nullptr;
          std::unordered_set<std::string> bindings;
          if (const auto* map = call.arguments() != nullptr
                                    ? std::get_if<flutter::EncodableMap>(
                                          call.arguments())
                                    : nullptr) {
            const auto en = map->find(flutter::EncodableValue("enabled"));
            if (en != map->end()) {
              if (const auto* b = std::get_if<bool>(&en->second)) enabled = *b;
            }
            const auto rt = map->find(flutter::EncodableValue("root"));
            if (rt != map->end()) {
              root = reinterpret_cast<HWND>(
                  static_cast<LONG_PTR>(ReadHwndValue(rt->second)));
            }
            const auto keys = map->find(flutter::EncodableValue("keys"));
            if (keys != map->end()) {
              if (const auto* list =
                      std::get_if<flutter::EncodableList>(&keys->second)) {
                for (const auto& item : *list) {
                  if (const auto* text = std::get_if<std::string>(&item)) {
                    if (!text->empty()) bindings.insert(*text);
                  }
                }
              }
            }
          }
          bool state_enabled = false;
          {
            std::lock_guard<std::mutex> lock(g_mutex);
            PruneDeadMessengersLocked();
            const auto it = g_core_messengers.find(registrar);
            const bool messenger_ok =
                it != g_core_messengers.end() &&
                CoreMessengerAvailable(it->second);
            const HWND registrar_root = RegistrarRootWindow(registrar);
            if (!enabled || root == nullptr || registrar_root == nullptr ||
                root != registrar_root || !IsOwnedWindow(root) ||
                !messenger_ok) {
              ClearOverlayStateLocked();
            } else {
              HWND top_root = ::GetAncestor(root, GA_ROOT);
              if (top_root == nullptr) top_root = root;
              FlutterDesktopMessengerRef next_core = it->second;
              FlutterDesktopMessengerAddRef(next_core);
              FlutterDesktopMessengerRef old_core = g_state.messenger;
              g_state.messenger = next_core;
              g_state.root = top_root;
              g_state.registrar = registrar;
              g_state.enabled = true;
              g_state.bindings = std::move(bindings);
              if (old_core != nullptr) {
                FlutterDesktopMessengerRelease(old_core);
              }
            }
            state_enabled = g_state.enabled;
          }
          result->Success(flutter::EncodableValue(state_enabled));
          return;
        }
        if (method == "configureNonResizableWindow") {
          int64_t hwnd_value = 0;
          if (const auto* args = call.arguments() != nullptr
                                     ? std::get_if<flutter::EncodableMap>(
                                           call.arguments())
                                     : nullptr) {
            const auto it = args->find(flutter::EncodableValue("hwnd"));
            if (it != args->end()) hwnd_value = ReadHwndValue(it->second);
          }
          result->Success(flutter::EncodableValue(
              ConfigureNonResizableWindow(registrar, hwnd_value)));
          return;
        }
        result->NotImplemented();
      });

  std::lock_guard<std::mutex> lock(g_mutex);
  g_channels[registrar] = std::move(channel);
}

bool HandleBeforeTranslate(const MSG& msg) {
  // Alt-modified keys arrive as WM_SYSKEYDOWN; swallowing them before
  // TranslateMessage also prevents WM_SYSCHAR and menu/SC_CLOSE activation.
  // Key-up messages are intentionally NOT swallowed: Flutter's embedder
  // ignores orphan key-ups (last_logical_record == 0) and returning 0 for
  // WM_SYSKEYUP avoids DefWindowProc. Globally swallowing key-ups caused
  // stuck keys in other windows whenever focus moved before release.
  if (msg.message != WM_KEYDOWN && msg.message != WM_SYSKEYDOWN) {
    return false;
  }
  if (g_inline_text_mode.load(std::memory_order_acquire)) {
    ClearInlineTextModeIfWindowInvalid();
    const HWND inline_root = reinterpret_cast<HWND>(
        static_cast<LONG_PTR>(
            g_inline_text_root.load(std::memory_order_acquire)));
    if (inline_root != nullptr && IsOwnedWindow(inline_root) &&
        msg.hwnd != nullptr &&
        ::GetAncestor(msg.hwnd, GA_ROOT) == inline_root) {
      // 1) Any key owned by an active IME composition (non-empty IMM comp
      //    string, or VK_PROCESSKEY destined for the IME) passes untouched:
      //    Enter/Escape/letters belong to candidate commit or cancel, never
      //    to inline commit or overlay cancel.
      if (msg.wParam == VK_PROCESSKEY || HasActiveCompositionString(msg.hwnd)) {
        return false;
      }
      // 2) Non-composing physical Enter is handled right here at WM_KEYDOWN
      //    with exact native modifier state. Flutter normally delivers Enter's
      //    KeyDownEvent via WM_CHAR after TranslateMessage; by that time a
      //    fast Ctrl/Shift release already cleared HardwareKeyboard modifier
      //    flags (misrouting Ctrl+Enter pin into plain commit, or Shift+Enter
      //    newline into commit). Swallowing WM_KEYDOWN here also prevents
      //    WM_CHAR from inserting a duplicate '\n' or '\r'.
      const WPARAM vk = ResolveEffectiveVk(msg.wParam, msg.lParam);
      if (vk == VK_RETURN && (msg.lParam & 0x40000000) == 0) {
        const bool ctrl = (::GetKeyState(VK_CONTROL) < 0);
        const bool shift = (::GetKeyState(VK_SHIFT) < 0);
        const bool alt = (::GetKeyState(VK_MENU) < 0);
        std::string accel;
        if (ctrl && !alt) {
          accel = "ctrl+enter";
        } else if (shift && !alt) {
          accel = "shift+enter";
        } else if (!ctrl && !shift && !alt) {
          accel = "enter";
        }
        if (!accel.empty()) {
          FlutterDesktopMessengerRef messenger_ref = nullptr;
          {
            std::lock_guard<std::mutex> lock(g_mutex);
            PruneDeadMessengersLocked();
            for (const auto& entry : g_core_messengers) {
              if (RegistrarRootWindow(entry.first) == inline_root &&
                  CoreMessengerAvailable(entry.second)) {
                FlutterDesktopMessengerAddRef(entry.second);
                messenger_ref = entry.second;
                break;
              }
            }
          }
          if (messenger_ref != nullptr) {
            const bool sent = SendOverlayKeyDown(messenger_ref, accel);
            FlutterDesktopMessengerRelease(messenger_ref);
            if (sent) return true;
          }
          // Channel unavailable: do not trap the user's Enter -- fall through
          // so TranslateMessage delivers it to the focused inline TextField.
        }
      }
      return false;
    }
  }
  // If an IME already owns a non-empty composition string, VK_PROCESSKEY
  // keys (letters, Enter, Escape, etc.) belong to the IME so the user can
  // finish or cancel that pinyin composition instead of triggering capture.
  if (msg.wParam == VK_PROCESSKEY && HasActiveCompositionString(msg.hwnd)) {
    return false;
  }
  const WPARAM effective_vk = ResolveEffectiveVk(msg.wParam, msg.lParam);
  if (effective_vk == VK_PROCESSKEY || IsModifierVk(effective_vk)) {
    return false;
  }
  FlutterDesktopMessengerRef messenger_to_use = nullptr;
  std::string accelerator_to_send;
  {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_state.enabled || g_state.messenger == nullptr ||
        !IsOwnedWindow(g_state.root) || !::IsWindowVisible(g_state.root)) {
      return false;
    }
    if (msg.hwnd == nullptr ||
        ::GetAncestor(msg.hwnd, GA_ROOT) != g_state.root) {
      return false;
    }
    // Never swallow Alt+F4 even if a hand-edited profile bound it.
    if (effective_vk == VK_F4 && ::GetKeyState(VK_MENU) < 0) {
      return false;
    }
    const std::string accelerator = BuildAccelerator(effective_vk);
    if (accelerator.empty() ||
        g_state.bindings.find(accelerator) == g_state.bindings.end()) {
      return false;
    }
    // Consume auto-repeat while the user keeps holding the key down.
    if ((msg.lParam & 0x40000000) == 0) {
      FlutterDesktopMessengerAddRef(g_state.messenger);
      messenger_to_use = g_state.messenger;
      accelerator_to_send = accelerator;
    }
  }
  if (messenger_to_use != nullptr) {
    const bool sent =
        SendOverlayKeyDown(messenger_to_use, accelerator_to_send);
    FlutterDesktopMessengerRelease(messenger_to_use);
    if (sent) return true;
  }
  // Auto-repeat or failed delivery is still consumed while enabled so a
  // repeat never falls through into the delayed framework key queue.
  std::lock_guard<std::mutex> lock(g_mutex);
  return g_state.enabled && g_state.root != nullptr &&
         ::IsWindow(g_state.root) && ::IsWindowVisible(g_state.root) &&
         msg.hwnd != nullptr &&
         ::GetAncestor(msg.hwnd, GA_ROOT) == g_state.root;
}

}  // namespace screenshot_overlay_key
