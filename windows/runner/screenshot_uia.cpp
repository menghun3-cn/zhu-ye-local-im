#include "screenshot_uia.h"

#include <windows.h>

#include <dwmapi.h>
#include <objbase.h>
#include <uiautomation.h>
#include <wrl/client.h>

#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>

#include <cmath>
#include <cwctype>
#include <cstdint>
#include <limits>
#include <algorithm>
#include <atomic>
#include <memory>
#include <optional>
#include <thread>
#include <utility>
#include <vector>

namespace screenshot_uia {

namespace {

using Microsoft::WRL::ComPtr;

constexpr char kChannelName[] = "local_transfer/screenshot_uia";
constexpr int kMinElementSide = 6;
constexpr int kMaxTreeDepth = 28;
constexpr int kMaxEnumeratedNodes = 1200;
constexpr size_t kMaxStackSize = 64;
constexpr int kMaxNativeChildDepth = 24;
// Cross-process UI Automation calls can block indefinitely when the target
// application stops pumping messages. Never run them on Flutter's platform
// thread, and cap concurrent probes so hung targets cannot spawn threads
// without bound. Extra probes receive UIA_BUSY so callers do not mistake
// overload for "no component found" and overwrite better in-flight results.
constexpr int kMaxConcurrentQueries = 2;
std::atomic<int> g_active_queries{0};

struct QuerySlotRelease {
  QuerySlotRelease() = default;
  QuerySlotRelease(const QuerySlotRelease&) = delete;
  QuerySlotRelease& operator=(const QuerySlotRelease&) = delete;

  ~QuerySlotRelease() {
    if (active_) {
      --g_active_queries;
    }
  }

  // Transfers the decrement obligation to the worker thread's own guard.
  void release_to_thread() { active_ = false; }

 private:
  bool active_ = true;
};

// Balances CoInitializeEx when it returned S_OK or S_FALSE (both increment
// the apartment refcount); RPC_E_CHANGED_MODE does not.
class ComApartmentScope {
 public:
  ComApartmentScope() : result_(::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED)) {}
  ~ComApartmentScope() {
    if (SUCCEEDED(result_)) {
      ::CoUninitialize();
    }
  }

  ComApartmentScope(const ComApartmentScope&) = delete;
  ComApartmentScope& operator=(const ComApartmentScope&) = delete;

 private:
  HRESULT result_;
};

// Creates a UIA client owned by the caller's RAII scope so worker threads
// release their COM references on exit.
ComPtr<IUIAutomation> CreateAutomation() {
  ComPtr<IUIAutomation> created;
  const HRESULT hr = ::CoCreateInstance(
      CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER, IID_IUIAutomation,
      reinterpret_cast<void**>(created.GetAddressOf()));
  if (FAILED(hr) || created == nullptr) {
    return nullptr;
  }
  return created;
}

std::optional<double> AsFiniteDouble(const flutter::EncodableValue& value) {
  if (const auto* number = std::get_if<int32_t>(&value)) {
    return static_cast<double>(*number);
  }
  if (const auto* number = std::get_if<int64_t>(&value)) {
    return static_cast<double>(*number);
  }
  if (const auto* number = std::get_if<double>(&value)) {
    if (std::isfinite(*number)) {
      return *number;
    }
  }
  return std::nullopt;
}

std::optional<LONG> ToScreenPixel(const flutter::EncodableValue& value) {
  const auto number = AsFiniteDouble(value);
  const double kMinLong = static_cast<double>((std::numeric_limits<LONG>::min)());
  const double kMaxLong = static_cast<double>((std::numeric_limits<LONG>::max)());
  if (!number.has_value() || *number < kMinLong || *number > kMaxLong) {
    return std::nullopt;
  }
  return static_cast<LONG>(std::lround(*number));
}

int64_t RectWidth(const RECT& rect) {
  return static_cast<int64_t>(rect.right) - static_cast<int64_t>(rect.left);
}

int64_t RectHeight(const RECT& rect) {
  return static_cast<int64_t>(rect.bottom) - static_cast<int64_t>(rect.top);
}

int64_t RectArea(const RECT& rect) {
  const int64_t width = RectWidth(rect);
  const int64_t height = RectHeight(rect);
  if (width <= 0 || height <= 0) {
    return 0;
  }
  return width * height;
}

bool IsValidElementRect(const RECT& rect) {
  return RectWidth(rect) > 0 && RectHeight(rect) > 0 &&
         RectWidth(rect) >= kMinElementSide &&
         RectHeight(rect) >= kMinElementSide;
}

bool IsNotLargerThanWindow(const RECT& rect, const RECT& top_rect) {
  return RectWidth(rect) <= RectWidth(top_rect) &&
         RectHeight(rect) <= RectHeight(top_rect) &&
         RectArea(rect) <= RectArea(top_rect);
}

bool RectContainsPoint(const RECT& rect, const POINT& point) {
  return point.x >= rect.left && point.x < rect.right &&
         point.y >= rect.top && point.y < rect.bottom;
}

RECT VisibleWindowBounds(HWND hwnd, const RECT& window_rect) {
  RECT frame = {};
  if (SUCCEEDED(::DwmGetWindowAttribute(
          hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &frame, sizeof(frame))) &&
      RectWidth(frame) > 0 && RectHeight(frame) > 0) {
    return frame;
  }
  return window_rect;
}

struct WindowHitTest {
  POINT point = {};
  HWND hwnd = nullptr;
  RECT rect = {};
};

// EnumWindows visits top-level windows in Z order, so the first external
// window containing the point is the topmost one.
BOOL CALLBACK FindTopWindowProc(HWND hwnd, LPARAM lparam) {
  auto* hit = reinterpret_cast<WindowHitTest*>(lparam);
  if (hit == nullptr || hwnd == nullptr) {
    return TRUE;
  }

  DWORD pid = 0;
  ::GetWindowThreadProcessId(hwnd, &pid);
  if (pid == ::GetCurrentProcessId()) {
    return TRUE;
  }
  if (!::IsWindowVisible(hwnd) || ::IsIconic(hwnd)) {
    return TRUE;
  }
  const LONG_PTR ex_style = ::GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
  if ((ex_style & WS_EX_TOOLWINDOW) != 0 ||
      (ex_style & WS_EX_TRANSPARENT) != 0) {
    return TRUE;
  }
  const LONG_PTR style = ::GetWindowLongPtrW(hwnd, GWL_STYLE);
  if ((style & WS_DISABLED) != 0) {
    return TRUE;
  }
  DWORD cloaked = 0;
  if (SUCCEEDED(::DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked,
                                        static_cast<DWORD>(sizeof(cloaked)))) &&
      cloaked != 0) {
    return TRUE;
  }

  RECT rect = {};
  if (!::GetWindowRect(hwnd, &rect) || !::PtInRect(&rect, hit->point)) {
    return TRUE;
  }

  hit->hwnd = hwnd;
  hit->rect = rect;
  return FALSE;
}


bool IsInteractiveControlType(CONTROLTYPEID type) {
  switch (type) {
    case UIA_ButtonControlTypeId:
    case UIA_CheckBoxControlTypeId:
    case UIA_ComboBoxControlTypeId:
    case UIA_EditControlTypeId:
    case UIA_HyperlinkControlTypeId:
    case UIA_ListItemControlTypeId:
    case UIA_MenuItemControlTypeId:
    case UIA_RadioButtonControlTypeId:
    case UIA_SliderControlTypeId:
    case UIA_SpinnerControlTypeId:
    case UIA_SplitButtonControlTypeId:
    case UIA_TabItemControlTypeId:
    case UIA_TreeItemControlTypeId:
    case UIA_DataItemControlTypeId:
    case UIA_HeaderItemControlTypeId:
      return true;
    default:
      return false;
  }
}

bool ContainsCaseInsensitive(const wchar_t* haystack, const wchar_t* needle) {
  if (haystack == nullptr || needle == nullptr) {
    return false;
  }
  const size_t needle_len = ::wcslen(needle);
  if (needle_len == 0) {
    return true;
  }
  for (size_t i = 0; haystack[i] != L'\0'; ++i) {
    size_t j = 0;
    while (j < needle_len && haystack[i + j] != L'\0' &&
           ::towlower(haystack[i + j]) == ::towlower(needle[j])) {
      ++j;
    }
    if (j == needle_len) {
      return true;
    }
  }
  return false;
}

bool IsInteractiveWindowClass(HWND hwnd) {
  wchar_t class_name[256] = {};
  if (::GetClassNameW(hwnd, class_name, 256) <= 0) {
    return false;
  }
  static const wchar_t* kInteractiveMarkers[] = {
      L"Button", L"Edit", L"ComboBox", L"ListBox", L"RichEdit",
      L"SysListView", L"SysTreeView", L"ToolbarWindow", L"msctls_trackbar",
      L"Scintilla"};
  for (const wchar_t* marker : kInteractiveMarkers) {
    if (ContainsCaseInsensitive(class_name, marker)) {
      return true;
    }
  }
  return false;
}

struct ElementCandidate {
  RECT rect = {};
  bool interactive = false;
};

bool ReadElementRectIfEligible(IUIAutomationElement* element,
                               const POINT& point,
                               const RECT& top_rect,
                               DWORD self_pid,
                               RECT& out_rect) {
  if (element == nullptr) {
    return false;
  }
  RECT rect = {};
  // Cheap bounding-box reject first so non-matching siblings cost one
  // property fetch instead of three cross-process COM round trips.
  if (FAILED(element->get_CurrentBoundingRectangle(&rect)) ||
      !IsValidElementRect(rect) || !RectContainsPoint(rect, point) ||
      !IsNotLargerThanWindow(rect, top_rect)) {
    return false;
  }
  BOOL offscreen = FALSE;
  if (FAILED(element->get_CurrentIsOffscreen(&offscreen)) || offscreen) {
    return false;
  }
  int pid = 0;
  if (SUCCEEDED(element->get_CurrentProcessId(&pid)) && pid != 0 &&
      static_cast<DWORD>(pid) == self_pid) {
    return false;
  }
  out_rect = rect;
  return true;
}

// Descends the HWND child chain without touching screen Z order. The overlay
// covers the whole desktop, so ChildWindowFromPointEx from the target window
// is immune to the overlay occluding the cursor position.
std::optional<ElementCandidate> FindNativeChildAt(HWND root_hwnd,
                                                  const POINT& point,
                                                  const RECT& top_rect) {
  const DWORD self_pid = ::GetCurrentProcessId();
  const int64_t window_area = (std::max)(int64_t{1}, RectArea(top_rect));
  std::optional<ElementCandidate> best_non_interactive;
  HWND parent = root_hwnd;
  POINT client_point = point;
  if (!::ScreenToClient(parent, &client_point)) {
    return std::nullopt;
  }
  for (int depth = 0; depth < kMaxNativeChildDepth; ++depth) {
    HWND child = ::ChildWindowFromPointEx(
        parent, client_point, CWP_SKIPINVISIBLE | CWP_SKIPDISABLED |
                                  CWP_SKIPTRANSPARENT);
    if (child == nullptr || child == parent) {
      break;
    }
    DWORD pid = 0;
    ::GetWindowThreadProcessId(child, &pid);
    if (pid == 0 || pid == self_pid) {
      break;
    }

    RECT rect = {};
    if (!::GetWindowRect(child, &rect) || !IsValidElementRect(rect) ||
        !RectContainsPoint(rect, point) ||
        !IsNotLargerThanWindow(rect, top_rect)) {
      break;
    }
    if (IsInteractiveWindowClass(child)) {
      return ElementCandidate{rect, true};
    }
    if (RectArea(rect) * 5 < window_area * 3) {
      best_non_interactive = ElementCandidate{rect, false};
    }

    parent = child;
    client_point.x = point.x - rect.left;
    client_point.y = point.y - rect.top;
    // Recompute relative to child's client origin rather than window rect.
    POINT origin = {0, 0};
    if (::ClientToScreen(child, &origin)) {
      client_point.x = point.x - origin.x;
      client_point.y = point.y - origin.y;
    }
  }
  return best_non_interactive;
}

// Searches the target window's UIA subtree (rooted at the window handle, not
// at screen coordinates) so the always-on-top capture overlay never occludes
// hit testing. Space pruning only descends into ancestors of the point, with a
// node budget so large UI trees stay fast.
std::optional<ElementCandidate> FindUiaElementAt(
    IUIAutomation* automation,
    HWND hwnd,
    const POINT& point,
    const RECT& top_rect) {
  ComPtr<IUIAutomationElement> root;
  if (FAILED(automation->ElementFromHandle(
          reinterpret_cast<UIA_HWND>(hwnd), root.GetAddressOf())) ||
      root == nullptr) {
    return std::nullopt;
  }

  ComPtr<IUIAutomationTreeWalker> walker;
  if (FAILED(automation->get_ControlViewWalker(walker.GetAddressOf())) ||
      walker == nullptr) {
    return std::nullopt;
  }

  struct StackItem {
    ComPtr<IUIAutomationElement> element;
    RECT rect = {};
    int depth;
  };
  const DWORD self_pid = ::GetCurrentProcessId();
  std::vector<StackItem> stack;
  RECT root_rect = {};
  BOOL root_offscreen = FALSE;
  if (FAILED(root->get_CurrentIsOffscreen(&root_offscreen)) || root_offscreen ||
      FAILED(root->get_CurrentBoundingRectangle(&root_rect)) ||
      RectWidth(root_rect) <= 0 || RectHeight(root_rect) <= 0) {
    return std::nullopt;
  }
  stack.push_back({std::move(root), root_rect, 0});

  std::optional<ElementCandidate> best;
  const int64_t window_area = (std::max)(int64_t{1}, RectArea(top_rect));
  int enumerated = 0;
  int scanned_siblings = 0;
  const auto consider_candidate = [&](const RECT& rect,
                                      CONTROLTYPEID control_type) {
    const bool interactive = IsInteractiveControlType(control_type);
    const bool candidate =
        interactive ||
        (control_type != UIA_WindowControlTypeId &&
         RectArea(rect) * 5 < window_area * 3);
    if (!candidate) {
      return;
    }
    const bool better =
        !best.has_value() ||
        (interactive && !best->interactive) ||
        (interactive == best->interactive &&
         RectArea(rect) < RectArea(best->rect));
    if (better) {
      best = ElementCandidate{rect, interactive};
    }
  };

  while (!stack.empty() && enumerated < kMaxEnumeratedNodes) {
    ++enumerated;
    StackItem item = std::move(stack.back());
    stack.pop_back();

    CONTROLTYPEID control_type = static_cast<CONTROLTYPEID>(0);
    if (FAILED(item.element->get_CurrentControlType(&control_type))) {
      control_type = static_cast<CONTROLTYPEID>(0);
    }
    consider_candidate(item.rect, control_type);

    if (item.depth >= kMaxTreeDepth || enumerated >= kMaxEnumeratedNodes) {
      continue;
    }
    ComPtr<IUIAutomationElement> child;
    if (FAILED(walker->GetFirstChildElement(item.element.Get(),
                                            child.GetAddressOf())) ||
        child == nullptr) {
      continue;
    }
    while (child != nullptr && enumerated < kMaxEnumeratedNodes) {
      // Each popped stack node consumes one budget unit; also cap sibling
      // iteration separately so huge sibling lists cannot stall the walk.
      if (++scanned_siblings > kMaxEnumeratedNodes * 4) break;
      RECT child_rect = {};
      // Only push siblings whose rect contains the cursor; skip all others.
      if (ReadElementRectIfEligible(child.Get(), point, top_rect, self_pid,
                                    child_rect)) {
        if (stack.size() < kMaxStackSize) {
          stack.push_back({child, child_rect, item.depth + 1});
        } else {
          // When full, still score the sibling itself without descending.
          CONTROLTYPEID sibling_type = static_cast<CONTROLTYPEID>(0);
          if (FAILED(child->get_CurrentControlType(&sibling_type))) {
            sibling_type = static_cast<CONTROLTYPEID>(0);
          }
          consider_candidate(child_rect, sibling_type);
        }
      }
      ComPtr<IUIAutomationElement> next;
      if (FAILED(walker->GetNextSiblingElement(child.Get(),
                                               next.GetAddressOf()))) {
        break;
      }
      child = std::move(next);
    }
  }
  return best;
}

std::optional<RECT> FindInnerElementRect(IUIAutomation* automation,
                                         HWND hwnd,
                                         const POINT& point,
                                         const RECT& top_rect) {
  const auto native_hit = FindNativeChildAt(hwnd, point, top_rect);
  std::optional<ElementCandidate> uia_hit;
  if (automation != nullptr) {
    uia_hit = FindUiaElementAt(automation, hwnd, point, top_rect);
  }
  if (native_hit.has_value() && native_hit->interactive) {
    if (uia_hit.has_value() && uia_hit->interactive &&
        RectArea(uia_hit->rect) < RectArea(native_hit->rect)) {
      return uia_hit->rect;
    }
    return native_hit->rect;
  }
  if (uia_hit.has_value() && uia_hit->interactive) {
    return uia_hit->rect;
  }
  if (native_hit.has_value()) {
    if (uia_hit.has_value() &&
        RectArea(uia_hit->rect) <= RectArea(native_hit->rect)) {
      return uia_hit->rect;
    }
    return native_hit->rect;
  }
  if (uia_hit.has_value()) {
    return uia_hit->rect;
  }
  return std::nullopt;
}

std::optional<RECT> ComputeRegionAt(const LONG px, const LONG py) {
  {
    WindowHitTest hit;
    hit.point.x = px;
    hit.point.y = py;
    ::EnumWindows(&FindTopWindowProc, reinterpret_cast<LPARAM>(&hit));
    if (hit.hwnd == nullptr) {
      return std::nullopt;
    }

    RECT rect = VisibleWindowBounds(hit.hwnd, hit.rect);
    ComPtr<IUIAutomation> automation = CreateAutomation();
    const auto inner = FindInnerElementRect(automation.Get(), hit.hwnd,
                                            hit.point, hit.rect);
    if (inner.has_value() && RectWidth(*inner) > 0 && RectHeight(*inner) > 0) {
      rect = *inner;
    }
    return rect;
  }
}

}  // namespace

void RegisterChannel(flutter::BinaryMessenger* messenger) {
  if (messenger == nullptr) {
    return;
  }
  // Intentionally stack-allocated: MethodChannel's destructor does not
  // unregister handlers; the BinaryMessenger owns the registered handler.
  flutter::MethodChannel<flutter::EncodableValue> channel(
      messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "regionAt") {
          result->NotImplemented();
          return;
        }
        const auto* list =
            call.arguments() != nullptr
                ? std::get_if<flutter::EncodableList>(call.arguments())
                : nullptr;
        if (list == nullptr || list->size() != 2) {
          result->Success(flutter::EncodableValue());
          return;
        }
        const auto x = ToScreenPixel(list->at(0));
        const auto y = ToScreenPixel(list->at(1));
        if (!x.has_value() || !y.has_value()) {
          result->Success(flutter::EncodableValue());
          return;
        }
        int active = g_active_queries.load(std::memory_order_relaxed);
        while (active < kMaxConcurrentQueries) {
          if (g_active_queries.compare_exchange_weak(
                  active, active + 1, std::memory_order_relaxed)) {
            break;
          }
        }
        if (active >= kMaxConcurrentQueries) {
          result->Error("UIA_BUSY", "uia query slots busy");
          return;
        }
        QuerySlotRelease slot_guard;
        const LONG px = *x;
        const LONG py = *y;
        auto shared_result = std::shared_ptr<
            flutter::MethodResult<flutter::EncodableValue>>(
            std::move(result));
        try {
          std::thread worker([px, py, shared_result]() {
            QuerySlotRelease release;
            if (shared_result == nullptr) {
              return;
            }
            try {
              const ComApartmentScope com_scope;
              const auto rect = ComputeRegionAt(px, py);
              if (!rect.has_value()) {
                shared_result->Success(flutter::EncodableValue());
                return;
              }
              flutter::EncodableList bounds;
              bounds.push_back(flutter::EncodableValue(
                  static_cast<double>(rect->left)));
              bounds.push_back(flutter::EncodableValue(
                  static_cast<double>(rect->top)));
              bounds.push_back(flutter::EncodableValue(
                  static_cast<double>(rect->right)));
              bounds.push_back(flutter::EncodableValue(
                  static_cast<double>(rect->bottom)));
              shared_result->Success(
                  flutter::EncodableValue(std::move(bounds)));
            } catch (...) {
              shared_result->Success(flutter::EncodableValue());
            }
          });
          worker.detach();
          slot_guard.release_to_thread();
        } catch (...) {
          // slot_guard releases the slot on scope exit; shared_result owns
          // the response handle if the thread never started.
          if (shared_result != nullptr) {
            shared_result->Error("UIA_THREAD_FAILED",
                                 "failed to start uia worker thread");
          }
        }
      });
}

}  // namespace screenshot_uia
