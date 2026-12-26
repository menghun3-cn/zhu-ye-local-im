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
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>
#include <unordered_map>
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

// ---------------------------------------------------------------------------
// Layered candidate engine:
// - candidatesAt runs synchronously on the platform thread using Win32 only.
// - refineAt dispatches to resident MTA worker threads (2 started eagerly,
//   growing immediately up to 4 healthy workers when all are busy) that reuse
//   one IUIAutomation instance and one IUIAutomationCacheRequest per thread.
//   A pool-level watchdog guarantees every request gets a Success reply within
//   ~550 ms even when a target process hangs forever. Workers stuck on hung
//   providers past the grace period are retired (and exit once their blocking
//   call returns), with healthy replacements spawned up to a hard lifetime cap.
// ---------------------------------------------------------------------------

constexpr int kMinCandidateSide = 4;
constexpr int kMaxNativeCandidateDepth = 16;
constexpr int kMaxNativeSiblingsPerLevel = 96;
constexpr int kMaxNativeTotalScannedPerQuery = 512;
constexpr int64_t kZombieRetireAfterMs = 1500;
constexpr size_t kMaxLifetimeWorkerThreads = 16;
constexpr int kMaxUiaChainDepth = 24;
constexpr size_t kMaxChildrenPerLevel = 600;
constexpr size_t kMaxTotalChildrenPerQuery = 12000;
constexpr int64_t kTaskRunDeadlineMs = 500;
constexpr int64_t kQueueMaxWaitMs = 350;
constexpr int kWatchdogIntervalMs = 20;
constexpr int64_t kHungQuarantineMs = 60LL * 1000LL;
constexpr int64_t kRepeatedTimeoutQuarantineMs = 30LL * 1000LL;
constexpr int64_t kTimeoutStreakWindowMs = 30LL * 1000LL;
constexpr size_t kInitialWorkerCount = 2;
constexpr size_t kMaxWorkerCount = 4;

int64_t SteadyNowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

bool IsCandidateRectSize(const RECT& rect) {
  return RectWidth(rect) >= kMinCandidateSide &&
         RectHeight(rect) >= kMinCandidateSide;
}

int64_t AbsEdgeDiff(const RECT& a, const RECT& b) {
  return std::llabs(static_cast<int64_t>(a.left) - static_cast<int64_t>(b.left)) +
         std::llabs(static_cast<int64_t>(a.top) - static_cast<int64_t>(b.top)) +
         std::llabs(static_cast<int64_t>(a.right) -
                    static_cast<int64_t>(b.right)) +
         std::llabs(static_cast<int64_t>(a.bottom) -
                    static_cast<int64_t>(b.bottom));
}

bool RectNearlyEqual(const RECT& a, const RECT& b) {
  return AbsEdgeDiff(a, b) < 4;
}

bool ContainsPointSlop(const RECT& rect, const POINT& point, int slop) {
  return static_cast<int64_t>(point.x) >=
             static_cast<int64_t>(rect.left) - slop &&
         static_cast<int64_t>(point.x) <=
             static_cast<int64_t>(rect.right) + slop &&
         static_cast<int64_t>(point.y) >=
             static_cast<int64_t>(rect.top) - slop &&
         static_cast<int64_t>(point.y) <=
             static_cast<int64_t>(rect.bottom) + slop;
}

bool ContainsRectSlop(const RECT& outer, const RECT& inner, int slop) {
  return static_cast<int64_t>(outer.left) <=
             static_cast<int64_t>(inner.left) + slop &&
         static_cast<int64_t>(outer.top) <=
             static_cast<int64_t>(inner.top) + slop &&
         static_cast<int64_t>(outer.right) >=
             static_cast<int64_t>(inner.right) - slop &&
         static_cast<int64_t>(outer.bottom) >=
             static_cast<int64_t>(inner.bottom) - slop;
}

void AppendUniqueRect(std::vector<RECT>& rects, const RECT& rect) {
  if (!IsCandidateRectSize(rect)) {
    return;
  }
  for (const RECT& kept : rects) {
    if (RectNearlyEqual(kept, rect)) {
      return;
    }
  }
  rects.push_back(rect);
}

// Filters to rectangles containing (or within 1px of) the anchor, sorts by
// area ascending, then keeps a single nested chain from smallest to largest.
std::vector<RECT> BuildNestedCandidateChain(
    const std::vector<RECT>& source,
    const POINT& anchor) {
  std::vector<RECT> containing;
  for (const RECT& rect : source) {
    if (!IsCandidateRectSize(rect) || !ContainsPointSlop(rect, anchor, 1)) {
      continue;
    }
    AppendUniqueRect(containing, rect);
  }
  if (containing.empty()) {
    return containing;
  }
  std::stable_sort(containing.begin(), containing.end(),
                   [](const RECT& a, const RECT& b) {
                     return RectArea(a) < RectArea(b);
                   });
  std::vector<RECT> chain;
  chain.push_back(containing.front());
  for (size_t i = 1; i < containing.size(); ++i) {
    const RECT& next = containing[i];
    const RECT& last = chain.back();
    if (RectNearlyEqual(next, last)) {
      continue;
    }
    if (ContainsRectSlop(next, last, 1) && RectArea(next) > RectArea(last)) {
      chain.push_back(next);
    }
  }
  return chain;
}

// Merges the UIA chain (preferred) with native HWND chain rectangles that do
// not cross any UIA level, plus the top-level visible window frame.
std::vector<RECT> MergeLayeredCandidateChains(
    const std::vector<RECT>& uia_rects,
    const std::vector<RECT>& native_rects,
    const RECT& window_rect,
    const POINT& anchor) {
  const std::vector<RECT> uia_chain =
      BuildNestedCandidateChain(uia_rects, anchor);
  std::vector<RECT> native_source = native_rects;
  native_source.push_back(window_rect);
  if (uia_chain.empty()) {
    return BuildNestedCandidateChain(native_source, anchor);
  }

  const std::vector<RECT> native_chain =
      BuildNestedCandidateChain(native_source, anchor);
  std::vector<RECT> combined = uia_chain;
  for (const RECT& base : native_chain) {
    bool compatible = true;
    for (const RECT& ref : uia_chain) {
      if (!ContainsRectSlop(base, ref, 1) &&
          !ContainsRectSlop(ref, base, 1)) {
        compatible = false;
        break;
      }
    }
    if (compatible) {
      combined.push_back(base);
    }
  }
  return BuildNestedCandidateChain(combined, anchor);
}

flutter::EncodableValue RectToEncodable(const RECT& rect) {
  return flutter::EncodableValue(std::vector<double>{
      static_cast<double>(rect.left), static_cast<double>(rect.top),
      static_cast<double>(rect.right), static_cast<double>(rect.bottom)});
}

flutter::EncodableValue RectsToEncodable(const std::vector<RECT>& rects) {
  flutter::EncodableList list;
  list.reserve(rects.size());
  for (const RECT& rect : rects) {
    list.push_back(RectToEncodable(rect));
  }
  return flutter::EncodableValue(std::move(list));
}

flutter::EncodableValue BuildRefineReply(
    int64_t query_id,
    const std::vector<RECT>& rects,
    int64_t preferred_index = 0) {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("queryId")] =
      flutter::EncodableValue(static_cast<int64_t>(query_id));
  map[flutter::EncodableValue("candidates")] = RectsToEncodable(rects);
  map[flutter::EncodableValue("preferredIndex")] =
      flutter::EncodableValue(static_cast<int64_t>(preferred_index));
  return flutter::EncodableValue(std::move(map));
}

std::optional<int64_t> AsInt64(const flutter::EncodableValue& value) {
  if (const auto* v64 = std::get_if<int64_t>(&value)) {
    return *v64;
  }
  if (const auto* v32 = std::get_if<int32_t>(&value)) {
    return static_cast<int64_t>(*v32);
  }
  return std::nullopt;
}

// Returns true when child is a usable non-self child of parent at point.
bool InspectNativeChild(HWND parent,
                        HWND child,
                        const POINT& point,
                        DWORD self_pid,
                        const RECT& top_win_rect,
                        RECT& out_rect) {
  if (child == nullptr || child == parent || !::IsWindow(child) ||
      !::IsWindowVisible(child) || ::IsIconic(child)) {
    return false;
  }
  DWORD pid = 0;
  ::GetWindowThreadProcessId(child, &pid);
  if (pid == 0 || pid == self_pid) {
    return false;
  }
  RECT rect = {};
  if (!::GetWindowRect(child, &rect) || !IsCandidateRectSize(rect) ||
      !RectContainsPoint(rect, point) ||
      RectWidth(rect) > RectWidth(top_win_rect) + 32 ||
      RectHeight(rect) > RectHeight(top_win_rect) + 32) {
    return false;
  }
  out_rect = rect;
  return true;
}

// Finds the topmost non-self visible child HWND under |point|. Walks direct
// children in Z order with GetWindow (win32k local reads, never SendMessage)
// and does NOT filter WS_EX_TRANSPARENT so WinUI input-routing layers stay in
// the chain. Self-process child overlays are skipped so deeper native HWNDs
// underneath are still discovered.
HWND FindNativeChildAtPoint(HWND parent,
                            const POINT& point,
                            DWORD self_pid,
                            const RECT& top_win_rect,
                            int& budget_remaining,
                            RECT& out_rect) {
  HWND candidate = ::GetWindow(parent, GW_CHILD);
  for (int scanned = 0;
       candidate != nullptr && scanned < kMaxNativeSiblingsPerLevel &&
       budget_remaining > 0;
       ++scanned, --budget_remaining) {
    RECT rect = {};
    if (InspectNativeChild(parent, candidate, point, self_pid, top_win_rect,
                           rect)) {
      out_rect = rect;
      return candidate;
    }
    candidate = ::GetWindow(candidate, GW_HWNDNEXT);
  }
  return nullptr;
}

// Walks down the single HWND child chain under |point|. Pure Win32 calls only.
HWND CollectNativeChildChain(HWND top_hwnd,
                             const POINT& point,
                             std::vector<RECT>& out_rects) {
  HWND current = top_hwnd;
  HWND deepest = top_hwnd;
  RECT top_win_rect = {};
  ::GetWindowRect(top_hwnd, &top_win_rect);
  const DWORD self_pid = ::GetCurrentProcessId();
  int budget_remaining = kMaxNativeTotalScannedPerQuery;

  for (int depth = 0; depth < kMaxNativeCandidateDepth; ++depth) {
    if (!::IsWindow(current) || budget_remaining <= 0) {
      break;
    }
    RECT child_rect = {};
    HWND child = FindNativeChildAtPoint(current, point, self_pid, top_win_rect,
                                        budget_remaining, child_rect);
    if (child == nullptr || child == current) {
      break;
    }
    AppendUniqueRect(out_rects, child_rect);
    deepest = child;
    current = child;
  }
  return deepest;
}

DWORD WindowProcessIdSafe(HWND hwnd) {
  DWORD pid = 0;
  if (hwnd != nullptr) {
    ::GetWindowThreadProcessId(hwnd, &pid);
  }
  return pid;
}

class ReplyOnce {
 public:
  explicit ReplyOnce(
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
      : result_(std::move(result)) {}

  // CAS gate guarantees exactly one callback even when a timed-out worker
  // finishes after the pool watchdog has already answered the request.
  void Complete(const flutter::EncodableValue& value) {
    bool expected = false;
    if (!replied_.compare_exchange_strong(expected, true)) {
      return;
    }
    try {
      if (result_ != nullptr) {
        result_->Success(value);
      }
    } catch (...) {
      // Never let a reply failure unwind into worker loops.
    }
  }

  void CompleteEmpty(int64_t query_id) {
    Complete(BuildRefineReply(query_id, {}));
  }

  bool IsReplied() const {
    return replied_.load(std::memory_order_relaxed);
  }

 private:
  std::atomic<bool> replied_{false};
  std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> result_;
};

struct RefineTask {
  LONG px = 0;
  LONG py = 0;
  HWND top_hwnd = nullptr;
  int64_t query_id = 0;
  DWORD target_pid = 0;
  int64_t enqueued_ms = 0;
  int64_t started_ms = 0;
  std::shared_ptr<std::atomic<bool>> cancelled =
      std::make_shared<std::atomic<bool>>(false);
  std::shared_ptr<std::atomic<bool>> retired =
      std::make_shared<std::atomic<bool>>(false);
  size_t slot = 0;
  bool busy_counted = false;  // guarded by UiaWorkerPool::state_mutex_
  bool timed_out = false;     // guarded by UiaWorkerPool::state_mutex_
  std::shared_ptr<ReplyOnce> reply;
};

bool IsTaskCancelled(const RefineTask& task) {
  return task.cancelled == nullptr ||
         task.cancelled->load(std::memory_order_relaxed);
}

HWND ReadCachedNativeWindowHandle(IUIAutomationElement* element) {
  if (element == nullptr) {
    return nullptr;
  }
  UIA_HWND raw = nullptr;
  if (SUCCEEDED(element->get_CachedNativeWindowHandle(&raw)) &&
      raw != nullptr) {
    return reinterpret_cast<HWND>(raw);
  }
  return nullptr;
}

bool ReadCachedElementProps(IUIAutomationElement* element,
                            RECT& out_rect,
                            BOOL& out_offscreen,
                            int& out_pid) {
  if (element == nullptr) {
    return false;
  }
  out_rect = {};
  out_offscreen = FALSE;
  out_pid = 0;
  if (FAILED(element->get_CachedBoundingRectangle(&out_rect))) {
    return false;
  }
  if (FAILED(element->get_CachedIsOffscreen(&out_offscreen))) {
    return false;
  }
  if (FAILED(element->get_CachedProcessId(&out_pid))) {
    return false;
  }
  return true;
}

bool ReadCachedControlType(IUIAutomationElement* element,
                           CONTROLTYPEID& out_type) {
  if (element == nullptr) return false;
  return SUCCEEDED(element->get_CachedControlType(&out_type)) != 0;
}

// Starts from target top HWND's UIA element and drills down from it via
// TreeScope_Children. Never calls ElementFromPoint, which would hit our
// always-on-top fullscreen overlay and trigger Flutter's UIA semantics tree.
//
// Each level fetches direct children in ONE FindAllBuildCache RPC and reads
// only local get_Cached* properties (zero per-child cross-process RPCs).
// At each level we prefer the smallest interactive child (Button, Edit,
// Hyperlink, TabItem, etc.) over non-interactive panes/text so a button's inner
// Text label is never chosen as the branch that skips the button. Within a
// chosen control we keep descending into nested interactive children (such as
// a checkbox inside a list item) and stop at non-interactive text/decorative
// leaves, while |out_preferred| tracks the smallest interactive control along
// this single ancestor-descendant path (Snipaste: whole button, not its label).
// Only nodes on this single chosen path are appended to |out_rects|, so the
// resulting rectangles always form a strict containment chain.
void DescendFromRootChain(
    IUIAutomation* automation,
    IUIAutomationCacheRequest* cache_request,
    IUIAutomationCondition* true_condition,
    HWND top_hwnd,
    const POINT& point,
    DWORD self_pid,
    const RECT& top_rect,
    const std::shared_ptr<std::atomic<bool>>& cancelled_flag,
    std::vector<RECT>& out_rects,
    std::optional<RECT>& out_preferred) {
  if (automation == nullptr || cache_request == nullptr ||
      true_condition == nullptr || top_hwnd == nullptr) {
    return;
  }
  const auto is_cancelled = [&cancelled_flag]() {
    return cancelled_flag != nullptr &&
           cancelled_flag->load(std::memory_order_relaxed);
  };

  ComPtr<IUIAutomationElement> root;
  HRESULT hr = automation->ElementFromHandleBuildCache(
      reinterpret_cast<UIA_HWND>(top_hwnd), cache_request,
      root.GetAddressOf());
  if (FAILED(hr) || root == nullptr) {
    root.Reset();
    hr = automation->ElementFromHandle(reinterpret_cast<UIA_HWND>(top_hwnd),
                                       root.GetAddressOf());
    if (FAILED(hr) || root == nullptr) {
      return;
    }
  }
  if (is_cancelled()) {
    return;
  }

  ComPtr<IUIAutomationElement> cur = root;
  RECT cur_rect = {};
  bool have_cur_rect = false;
  RECT cached_root_rect = {};
  BOOL cached_root_offscreen = FALSE;
  if (SUCCEEDED(root->get_CachedBoundingRectangle(&cached_root_rect)) &&
      SUCCEEDED(root->get_CachedIsOffscreen(&cached_root_offscreen)) &&
      !cached_root_offscreen && IsCandidateRectSize(cached_root_rect) &&
      RectContainsPoint(cached_root_rect, point)) {
    cur_rect = cached_root_rect;
    have_cur_rect = true;
    AppendUniqueRect(out_rects, cur_rect);
  }

  const auto start_ms = SteadyNowMs();
  size_t total_children = 0;
  int same_rect_levels = 0;

  for (int depth = 0; depth < kMaxUiaChainDepth; ++depth) {
    if (is_cancelled()) {
      return;
    }
    if (SteadyNowMs() - start_ms > 300 ||
        total_children >= kMaxTotalChildrenPerQuery) {
      break;
    }

    ComPtr<IUIAutomationElementArray> array;
    hr = cur->FindAllBuildCache(TreeScope_Children, true_condition,
                                cache_request, array.GetAddressOf());
    if (FAILED(hr) || array == nullptr) {
      break;
    }
    int length = 0;
    if (FAILED(array->get_Length(&length)) || length <= 0) {
      break;
    }
    const size_t count =
        (std::min)(static_cast<size_t>(length), kMaxChildrenPerLevel);
    total_children += count;

    ComPtr<IUIAutomationElement> best_interactive_child;
    RECT best_interactive_rect = {};
    int64_t best_interactive_area = 0;

    ComPtr<IUIAutomationElement> best_any_child;
    RECT best_any_rect = {};
    int64_t best_any_area = 0;

    for (size_t i = 0; i < count; ++i) {
      if ((i & 31) == 31 && is_cancelled()) {
        return;
      }
      ComPtr<IUIAutomationElement> child;
      if (FAILED(
              array->GetElement(static_cast<int>(i), child.GetAddressOf())) ||
          child == nullptr) {
        continue;
      }
      RECT rect = {};
      BOOL offscreen = FALSE;
      int pid = 0;
      if (!ReadCachedElementProps(child.Get(), rect, offscreen, pid)) {
        continue;
      }
      if (offscreen || pid <= 0 || pid == static_cast<int>(self_pid) ||
          !IsCandidateRectSize(rect) || !RectContainsPoint(rect, point)) {
        continue;
      }
      if (RectWidth(rect) > RectWidth(top_rect) + 32 ||
          RectHeight(rect) > RectHeight(top_rect) + 32) {
        continue;
      }
      const int64_t area = RectArea(rect);
      CONTROLTYPEID control_type = static_cast<CONTROLTYPEID>(0);
      const bool interactive =
          ReadCachedControlType(child.Get(), control_type) &&
          IsInteractiveControlType(control_type);
      if (interactive &&
          (best_interactive_child == nullptr ||
           area < best_interactive_area)) {
        best_interactive_child = child;
        best_interactive_rect = rect;
        best_interactive_area = area;
      }
      if (best_any_child == nullptr || area < best_any_area) {
        best_any_child = child;
        best_any_rect = rect;
        best_any_area = area;
      }
    }

    const bool step_interactive = best_interactive_child != nullptr;
    // Once an interactive control is already on our chosen path, stop drilling
    // through non-interactive leaf content (button text labels, glyph runs,
    // decorative inner panes) so the preferred control itself remains the
    // smallest candidate (index 0) for default highlight and wheel stepping.
    if (!step_interactive && out_preferred.has_value()) {
      break;
    }
    ComPtr<IUIAutomationElement> next_child =
        step_interactive ? best_interactive_child : best_any_child;
    const RECT next_rect =
        step_interactive ? best_interactive_rect : best_any_rect;
    if (next_child == nullptr) {
      break;
    }

    if (step_interactive &&
        (!out_preferred.has_value() ||
         RectArea(next_rect) < RectArea(*out_preferred))) {
      out_preferred = next_rect;
    }

    if (have_cur_rect && RectNearlyEqual(next_rect, cur_rect)) {
      ++same_rect_levels;
      // Wrapper containers often share the exact rect of their parent;
      // allow drilling through a bounded number of identical wrappers.
      if (same_rect_levels >= 8) {
        break;
      }
    } else {
      same_rect_levels = 0;
      AppendUniqueRect(out_rects, next_rect);
    }
    cur = next_child;
    cur_rect = next_rect;
    have_cur_rect = true;
  }
}

int64_t FindPreferredIndex(const std::vector<RECT>& chain,
                           const std::optional<RECT>& preferred) {
  if (!preferred.has_value()) {
    return 0;
  }
  for (size_t i = 0; i < chain.size(); ++i) {
    if (RectNearlyEqual(chain[i], *preferred)) {
      return static_cast<int64_t>(i);
    }
  }
  return 0;
}

flutter::EncodableMap BuildEmptyCandidatesMap() {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("hwnd")] = flutter::EncodableValue(int64_t{0});
  map[flutter::EncodableValue("pid")] = flutter::EncodableValue(int32_t{0});
  map[flutter::EncodableValue("windowRect")] = flutter::EncodableValue();
  map[flutter::EncodableValue("candidates")] =
      flutter::EncodableValue(flutter::EncodableList{});
  return map;
}

struct WindowQuarantine {
  int64_t until_ms = 0;
  int timeouts = 0;
  int64_t last_timeout_ms = 0;
};

class UiaWorkerPool {
 public:
  static UiaWorkerPool& Instance() {
    // Intentionally leaked heap singleton so detached worker and watchdog
    // threads never observe destroyed mutexes/queues during static teardown.
    static UiaWorkerPool* pool = new UiaWorkerPool();
    return *pool;
  }

  void SubmitRefine(std::shared_ptr<RefineTask> task) {
    if (task == nullptr || task->reply == nullptr) {
      return;
    }
    if (task->top_hwnd == nullptr || !::IsWindow(task->top_hwnd) ||
        task->target_pid == 0 ||
        task->target_pid == ::GetCurrentProcessId() ||
        IsQuarantinedWindow(task->top_hwnd)) {
      task->reply->CompleteEmpty(task->query_id);
      return;
    }
    task->enqueued_ms = SteadyNowMs();

    std::vector<std::pair<std::shared_ptr<ReplyOnce>, int64_t>>
        cancelled_replies;
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      ReapRetiredTasksLocked(SteadyNowMs());
      // Latest-only single-slot pending queue: immediately answer any older
      // queued task with empty candidates so its Future never dangles and
      // mouse moves never accumulate stale work.
      for (auto it = queue_.begin(); it != queue_.end();) {
        const std::shared_ptr<RefineTask>& queued = *it;
        if (queued != nullptr && queued->cancelled != nullptr) {
          queued->cancelled->store(true, std::memory_order_relaxed);
        }
        if (queued != nullptr && queued->reply != nullptr) {
          cancelled_replies.push_back({queued->reply, queued->query_id});
        }
        it = queue_.erase(it);
      }
      // Running tasks for the same target HWND are cooperatively cancelled;
      // running tasks for other windows keep their worker so another free
      // worker can pick up this new window immediately.
      for (const std::shared_ptr<RefineTask>& active : active_tasks_) {
        if (active != nullptr && active->top_hwnd == task->top_hwnd &&
            active->cancelled != nullptr) {
          active->cancelled->store(true, std::memory_order_relaxed);
        }
      }
      queue_.push_back(task);
      // Fill all free live worker slots immediately (no 20ms watchdog delay)
      // so pending work starts on a healthy thread right away.
      while (LiveWorkerCapacityLocked() < kMaxWorkerCount) {
        if (!StartWorkerInFreeSlotLocked()) {
          break;
        }
      }
      state_cv_.notify_all();
    }

    for (const auto& entry : cancelled_replies) {
      entry.first->CompleteEmpty(entry.second);
    }
  }

 private:
  UiaWorkerPool() {
    std::lock_guard<std::mutex> lock(state_mutex_);
    for (size_t i = 0; i < kInitialWorkerCount; ++i) {
      StartWorkerInFreeSlotLocked();
    }
    try {
      std::thread watchdog([this]() { WatchdogMain(); });
      watchdog.detach();
    } catch (...) {
      // Workers still complete tasks directly if watchdog spawn fails.
    }
  }

  ~UiaWorkerPool() = default;

  size_t LiveWorkerCapacityLocked() const {
    size_t count = 0;
    for (bool occupied : slot_alive_) {
      if (occupied) ++count;
    }
    return count;
  }

  // Must be called with state_mutex_ held. Marks workers whose blocking UIA
  // call has outlived the grace period as retired and immediately releases
  // both their busy_workers_ count and their live slot so a replacement
  // healthy worker can take over. A retired thread exits instead of taking
  // new work if its blocked COM call ever returns.
  void ReapRetiredTasksLocked(int64_t now) {
    bool retired_any = false;
    for (const auto& task : active_tasks_) {
      if (task == nullptr || task->retired == nullptr ||
          task->retired->load(std::memory_order_relaxed)) {
        continue;
      }
      const int64_t elapsed = now - task->started_ms;
      const bool hung = task->top_hwnd != nullptr &&
                        ::IsWindow(task->top_hwnd) &&
                        ::IsHungAppWindow(task->top_hwnd) != FALSE;
      if (elapsed >= kZombieRetireAfterMs ||
          (hung && elapsed >= kTaskRunDeadlineMs * 2)) {
        task->retired->store(true, std::memory_order_relaxed);
        if (task->cancelled != nullptr) {
          task->cancelled->store(true, std::memory_order_relaxed);
        }
        if (task->busy_counted) {
          task->busy_counted = false;
          if (busy_workers_ > 0) {
            --busy_workers_;
          }
        }
        if (task->slot < slot_alive_.size() &&
            task->slot < kMaxWorkerCount) {
          slot_alive_[task->slot] = false;
        }
        retired_any = true;
      }
    }
    if (retired_any) {
      state_cv_.notify_all();
    }
  }

  bool StartWorkerInFreeSlotLocked() {
    if (total_threads_started_ >= kMaxLifetimeWorkerThreads) {
      return false;
    }
    size_t slot = 0;
    bool found = false;
    for (size_t i = 0; i < kMaxWorkerCount; ++i) {
      if (!slot_alive_[i]) {
        slot = i;
        found = true;
        break;
      }
    }
    if (!found) {
      return false;
    }
    slot_alive_[slot] = true;
    ++total_threads_started_;
    try {
      std::thread worker([this, slot]() { WorkerMain(slot); });
      worker.detach();
      return true;
    } catch (...) {
      slot_alive_[slot] = false;
      --total_threads_started_;
      return false;
    }
  }

  // Per-HWND quarantine (never whole-PID, which would punish every UWP frame
  // or browser window sharing ApplicationFrameHost / browser PID). A single
  // slow task on a responsive window only cancels that task; the window is
  // quarantined for 30s only after 2 timeouts within 30s (or 60s immediately
  // when Windows already reports IsHungAppWindow).
  bool IsQuarantinedLocked(HWND hwnd, int64_t now) {
    if (hwnd == nullptr) {
      return false;
    }
    const uint64_t key = static_cast<uint64_t>(
        reinterpret_cast<uintptr_t>(hwnd));
    auto it = quarantine_windows_.find(key);
    if (it == quarantine_windows_.end()) {
      return false;
    }
    if (it->second.until_ms <= now) {
      quarantine_windows_.erase(it);
      return false;
    }
    return true;
  }

  bool IsQuarantinedWindow(HWND hwnd) {
    if (hwnd == nullptr) {
      return false;
    }
    std::lock_guard<std::mutex> lock(state_mutex_);
    return IsQuarantinedLocked(hwnd, SteadyNowMs());
  }

  void RecordTimeoutLocked(HWND hwnd, int64_t now) {
    if (hwnd == nullptr || !::IsWindow(hwnd)) {
      return;
    }
    const uint64_t key =
        static_cast<uint64_t>(reinterpret_cast<uintptr_t>(hwnd));
    auto& entry = quarantine_windows_[key];
    if (::IsHungAppWindow(hwnd)) {
      entry.until_ms = now + kHungQuarantineMs;
      entry.timeouts = 0;
      entry.last_timeout_ms = now;
      return;
    }
    entry.timeouts =
        (now - entry.last_timeout_ms <= kTimeoutStreakWindowMs)
            ? entry.timeouts + 1
            : 1;
    entry.last_timeout_ms = now;
    if (entry.timeouts >= 2) {
      entry.until_ms = now + kRepeatedTimeoutQuarantineMs;
      entry.timeouts = 0;
    }
  }

  void WatchdogMain() {
    while (true) {
      std::vector<std::pair<std::shared_ptr<ReplyOnce>, int64_t>> batch;
      {
        std::lock_guard<std::mutex> lock(state_mutex_);
        const int64_t now = SteadyNowMs();

        // 1. Time out running tasks at 500ms and quarantine only repeatedly
        //    stuck or hung HWNDs. Late completions are ignored by CAS.
        for (const std::shared_ptr<RefineTask>& task : active_tasks_) {
          if (task == nullptr || task->reply == nullptr ||
              task->reply->IsReplied()) {
            continue;
          }
          const int64_t elapsed = now - task->started_ms;
          if (task->retired != nullptr &&
              task->retired->load(std::memory_order_relaxed)) {
            // Already counted as retired capacity-wise; answer its Dart
            // future once via CAS so callers never wait.
            batch.push_back({task->reply, task->query_id});
            continue;
          }
          if (elapsed >= kTaskRunDeadlineMs && !task->reply->IsReplied()) {
            if (task->cancelled != nullptr) {
              task->cancelled->store(true, std::memory_order_relaxed);
            }
            if (!task->timed_out) {
              task->timed_out = true;
              if (task->target_pid != 0 &&
                  task->target_pid != ::GetCurrentProcessId()) {
                RecordTimeoutLocked(task->top_hwnd, now);
              }
            }
            batch.push_back({task->reply, task->query_id});
          }
        }

        // 2. Expire queued tasks stuck waiting (should only happen if every
        //    worker was hung while this task was queued).
        for (auto it = queue_.begin(); it != queue_.end();) {
          const std::shared_ptr<RefineTask>& task = *it;
          const bool quarantined =
              task != nullptr &&
              IsQuarantinedLocked(task->top_hwnd, now);
          if (task == nullptr || task->reply == nullptr ||
              task->reply->IsReplied() || IsTaskCancelled(*task) ||
              quarantined || now - task->enqueued_ms >= kQueueMaxWaitMs) {
            if (task != nullptr && task->reply != nullptr) {
              batch.push_back({task->reply, task->query_id});
            }
            it = queue_.erase(it);
          } else {
            ++it;
          }
        }

        // 3. Reap zombie workers (and free their slots), and spawn
        //    replacements immediately whenever queued work is waiting on
        //    fewer live workers than our healthy target.
        ReapRetiredTasksLocked(now);
        if (!queue_.empty()) {
          while (LiveWorkerCapacityLocked() < kMaxWorkerCount) {
            if (!StartWorkerInFreeSlotLocked()) {
              break;
            }
          }
        }
      }
      for (const auto& entry : batch) {
        if (entry.first != nullptr) {
          entry.first->CompleteEmpty(entry.second);
        }
      }
      std::this_thread::sleep_for(
          std::chrono::milliseconds(kWatchdogIntervalMs));
    }
  }

  std::shared_ptr<RefineTask> TakeNextTask(size_t slot) {
    std::vector<std::pair<std::shared_ptr<ReplyOnce>, int64_t>> skipped;
    std::shared_ptr<RefineTask> picked;
    {
      std::unique_lock<std::mutex> lock(state_mutex_);
      const auto flush_skipped = [&]() {
        if (skipped.empty()) {
          return;
        }
        lock.unlock();
        for (const auto& entry : skipped) {
          if (entry.first != nullptr) {
            entry.first->CompleteEmpty(entry.second);
          }
        }
        skipped.clear();
        lock.lock();
      };
      while (true) {
        // Exit immediately if our slot was retired/reassigned while we were
        // blocked so a retired thread can never steal work from a replacement.
        if (slot >= slot_alive_.size() || !slot_alive_[slot]) {
          break;
        }
        state_cv_.wait(lock, [this, slot]() {
          return !queue_.empty() || slot >= slot_alive_.size() ||
                 !slot_alive_[slot];
        });
        if (slot >= slot_alive_.size() || !slot_alive_[slot]) {
          break;
        }
        std::shared_ptr<RefineTask> task = std::move(queue_.front());
        queue_.pop_front();
        if (task == nullptr || task->reply == nullptr) {
          continue;
        }
        bool skip = false;
        if (task->reply->IsReplied() || IsTaskCancelled(*task)) {
          skip = true;
        } else if (IsQuarantinedLocked(task->top_hwnd, SteadyNowMs())) {
          if (task->cancelled != nullptr) {
            task->cancelled->store(true, std::memory_order_relaxed);
          }
          skip = true;
        } else if (SteadyNowMs() - task->enqueued_ms >= kQueueMaxWaitMs) {
          skip = true;
        }
        if (skip) {
          // CRITICAL: tasks popped from queue_ are invisible to the watchdog;
          // every skipped task MUST be completed here outside the lock BEFORE
          // looping back into state_cv_.wait (otherwise an idle cursor could
          // leave the popped Future hanging forever). After re-locking, loop
          // again so slot_alive_ is re-checked before taking another task.
          skipped.push_back({task->reply, task->query_id});
          flush_skipped();
          continue;
        }
        task->started_ms = SteadyNowMs();
        task->slot = slot;
        task->busy_counted = true;
        active_tasks_.push_back(task);
        ++busy_workers_;
        picked = std::move(task);
        break;
      }
    }
    for (const auto& entry : skipped) {
      if (entry.first != nullptr) {
        entry.first->CompleteEmpty(entry.second);
      }
    }
    return picked;
  }

  void FinishTask(const std::shared_ptr<RefineTask>& finished, size_t slot) {
    (void)slot;
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (finished != nullptr && finished->busy_counted) {
      finished->busy_counted = false;
      if (busy_workers_ > 0) {
        --busy_workers_;
      }
    }
    for (auto it = active_tasks_.begin(); it != active_tasks_.end(); ++it) {
      if (*it == finished) {
        active_tasks_.erase(it);
        break;
      }
    }
    state_cv_.notify_all();
  }

  void WorkerMain(size_t slot) {
    // Each spawned thread gets its own private retirement flag shared only
    // with its slot_alive_ slot binding: a replacement thread reusing slot N
    // after an older thread retired gets a fresh generation value.
    // To keep that exact, look up slot_alive_ for picking work, and use a
    // per-task retired flag for retiring a stuck thread.
    const HRESULT co_hr = ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(co_hr)) {
      std::lock_guard<std::mutex> lock(state_mutex_);
      if (slot < slot_alive_.size()) {
        slot_alive_[slot] = false;
      }
      state_cv_.notify_all();
      return;
    }

    ComPtr<IUIAutomation> automation = CreateAutomation();
    ComPtr<IUIAutomationCacheRequest> cache_request;
    ComPtr<IUIAutomationCondition> true_condition;
    if (automation != nullptr) {
      if (SUCCEEDED(automation->CreateCacheRequest(
              cache_request.GetAddressOf())) &&
          cache_request != nullptr) {
        cache_request->AddProperty(UIA_BoundingRectanglePropertyId);
        cache_request->AddProperty(UIA_ControlTypePropertyId);
        cache_request->AddProperty(UIA_IsOffscreenPropertyId);
        cache_request->AddProperty(UIA_ProcessIdPropertyId);
        cache_request->AddProperty(UIA_IsEnabledPropertyId);
        cache_request->AddProperty(UIA_NativeWindowHandlePropertyId);
        cache_request->put_TreeScope(TreeScope_Element);
        cache_request->put_AutomationElementMode(AutomationElementMode_Full);
      } else {
        cache_request.Reset();
      }
      automation->CreateTrueCondition(true_condition.GetAddressOf());
    }

    const DWORD self_pid = ::GetCurrentProcessId();
    bool exit_thread = false;

    while (!exit_thread) {
      std::shared_ptr<RefineTask> task = TakeNextTask(slot);
      if (task == nullptr) {
        // Our slot was retired while idle: exit without touching the slot.
        exit_thread = true;
        break;
      }

      std::vector<RECT> result_rects;
      std::optional<RECT> preferred_rect;
      int64_t preferred_index = 0;
      bool cancelled = IsTaskCancelled(*task);
      try {
        if (!cancelled && ::IsWindow(task->top_hwnd)) {
          POINT point = {task->px, task->py};
          RECT top_win_rect = {};
          if (::GetWindowRect(task->top_hwnd, &top_win_rect)) {
            const RECT top_visible =
                VisibleWindowBounds(task->top_hwnd, top_win_rect);
            std::vector<RECT> native_rects;
            CollectNativeChildChain(task->top_hwnd, point, native_rects);

            std::vector<RECT> uia_rects;
            if (!IsTaskCancelled(*task) && cache_request != nullptr &&
                true_condition != nullptr) {
              DescendFromRootChain(
                  automation.Get(), cache_request.Get(),
                  true_condition.Get(), task->top_hwnd, point, self_pid,
                  top_visible, task->cancelled, uia_rects, preferred_rect);
            }

            if (IsTaskCancelled(*task)) {
              cancelled = true;
            } else {
              result_rects = MergeLayeredCandidateChains(
                  uia_rects, native_rects, top_visible, point);
              preferred_index =
                  FindPreferredIndex(result_rects, preferred_rect);
            }
          } else {
            cancelled = true;
          }
        } else {
          cancelled = true;
        }
      } catch (...) {
        result_rects.clear();
      }

      const bool retired =
          task->retired != nullptr &&
          task->retired->load(std::memory_order_relaxed);
      if (cancelled || retired) {
        task->reply->CompleteEmpty(task->query_id);
      } else {
        task->reply->Complete(
            BuildRefineReply(task->query_id, result_rects, preferred_index));
      }
      FinishTask(task, slot);
      if (retired) {
        exit_thread = true;
      }
    }

    ::CoUninitialize();
  }

  std::mutex state_mutex_;
  std::condition_variable state_cv_;
  std::deque<std::shared_ptr<RefineTask>> queue_;
  std::vector<std::shared_ptr<RefineTask>> active_tasks_;
  std::unordered_map<uint64_t, WindowQuarantine> quarantine_windows_;
  size_t busy_workers_ = 0;
  std::vector<bool> slot_alive_ = std::vector<bool>(kMaxWorkerCount, false);
  size_t total_threads_started_ = 0;
};

flutter::EncodableValue HandleCandidatesAtSync(
    const flutter::EncodableValue* arguments) {
  const auto* list =
      arguments != nullptr ? std::get_if<flutter::EncodableList>(arguments)
                           : nullptr;
  if (list == nullptr || list->size() != 2) {
    return flutter::EncodableValue(BuildEmptyCandidatesMap());
  }
  const auto x = ToScreenPixel(list->at(0));
  const auto y = ToScreenPixel(list->at(1));
  if (!x.has_value() || !y.has_value()) {
    return flutter::EncodableValue(BuildEmptyCandidatesMap());
  }

  POINT point = {*x, *y};
  WindowHitTest hit;
  hit.point = point;
  ::EnumWindows(&FindTopWindowProc, reinterpret_cast<LPARAM>(&hit));
  if (hit.hwnd == nullptr || !::IsWindow(hit.hwnd)) {
    return flutter::EncodableValue(BuildEmptyCandidatesMap());
  }

  const DWORD self_pid = ::GetCurrentProcessId();
  DWORD pid = 0;
  ::GetWindowThreadProcessId(hit.hwnd, &pid);
  if (pid == 0 || pid == self_pid) {
    return flutter::EncodableValue(BuildEmptyCandidatesMap());
  }

  const RECT window_rect = VisibleWindowBounds(hit.hwnd, hit.rect);
  std::vector<RECT> raw_chain;
  CollectNativeChildChain(hit.hwnd, point, raw_chain);
  raw_chain.push_back(window_rect);
  std::vector<RECT> candidates =
      BuildNestedCandidateChain(raw_chain, point);
  if (candidates.empty() && IsCandidateRectSize(window_rect)) {
    // Fallback so a valid external top-level window always has a candidate
    // (e.g. cursor sitting inside the invisible DWM shadow margin).
    candidates.push_back(window_rect);
  }

  flutter::EncodableMap map = BuildEmptyCandidatesMap();
  map[flutter::EncodableValue("hwnd")] = flutter::EncodableValue(
      static_cast<int64_t>(reinterpret_cast<uintptr_t>(hit.hwnd)));
  map[flutter::EncodableValue("pid")] =
      flutter::EncodableValue(static_cast<int32_t>(pid));
  map[flutter::EncodableValue("windowRect")] = RectToEncodable(window_rect);
  map[flutter::EncodableValue("candidates")] = RectsToEncodable(candidates);
  return flutter::EncodableValue(std::move(map));
}

void HandleRefineAt(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> shared_result(
      std::move(result));
  std::shared_ptr<ReplyOnce> reply =
      std::make_shared<ReplyOnce>(std::move(shared_result));

  const auto* list =
      arguments != nullptr ? std::get_if<flutter::EncodableList>(arguments)
                           : nullptr;
  if (list == nullptr || list->size() < 4) {
    reply->CompleteEmpty(0);
    return;
  }

  int64_t query_id = 0;
  if (const auto q = AsInt64(list->at(3)); q.has_value()) {
    query_id = *q;
  }
  const auto x = ToScreenPixel(list->at(0));
  const auto y = ToScreenPixel(list->at(1));
  const auto hwnd_value = AsInt64(list->at(2));
  if (!x.has_value() || !y.has_value() || !hwnd_value.has_value() ||
      *hwnd_value <= 0) {
    reply->CompleteEmpty(query_id);
    return;
  }
  HWND top_hwnd =
      reinterpret_cast<HWND>(static_cast<uintptr_t>(*hwnd_value));
  if (!::IsWindow(top_hwnd)) {
    reply->CompleteEmpty(query_id);
    return;
  }

  auto task = std::make_shared<RefineTask>();
  task->px = *x;
  task->py = *y;
  task->top_hwnd = top_hwnd;
  task->query_id = query_id;
  task->target_pid = WindowProcessIdSafe(top_hwnd);
  task->reply = std::move(reply);

  try {
    UiaWorkerPool::Instance().SubmitRefine(task);
  } catch (...) {
    task->reply->CompleteEmpty(query_id);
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
        if (call.method_name() == "candidatesAt") {
          try {
            result->Success(HandleCandidatesAtSync(call.arguments()));
          } catch (...) {
            result->Success(
                flutter::EncodableValue(BuildEmptyCandidatesMap()));
          }
          return;
        }
        if (call.method_name() == "refineAt") {
          HandleRefineAt(call.arguments(), std::move(result));
          return;
        }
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
