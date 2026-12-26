#include "host_shell.h"

#include <objbase.h>
#include <shellapi.h>
#include <string.h>

#include <string>

#include "resource.h"
#include "win32_window.h"

// Nothing in this file is written in the characters the user sees, and nothing
// in it is non-ASCII. A non-ASCII byte here is warning C4819 -- the file cannot
// be read in code page 936 -- which this project's runner build promotes to a
// hard error, because the machine that builds it has that code page. So the
// few strings that reach the user are spelled as \uXXXX escapes; each one is
// annotated with what it says.

const char kHostChannelName[] = "cn.hnasct.local_transfer/host";

namespace {

// Keeps the process unique per signed-in session. The "Local\" namespace is
// deliberate: a second user, or a second remote session, running the
// application is a different and entirely legitimate instance.
constexpr const wchar_t kSingleInstanceMutex[] =
    L"Local\\cn.hnasct.local_transfer.instance";

// The per-user autostart entry. The value name is what Windows shows for the
// startup app, so it carries the product name rather than the executable's
// internal one. LocalTransfer is the name earlier builds wrote: it is read so
// those entries still count, and migrated so they stop showing the old name.
constexpr const wchar_t kRunKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr const wchar_t kRunValue[] =
    L"\u7af9\u53f6\u5c40\u57df\u7f51\u4f20\u8f93";
constexpr const wchar_t kLegacyRunValue[] = L"LocalTransfer";

// Where the window's last-known state lives between runs. One key under the
// product's own hive rather than the Run key's: the Run key is Windows' and
// holds what it shows the user, while this is ours and holds what the window
// was. The value is a REG_DWORD, 1 for maximized.
constexpr const wchar_t kWindowStateKey[] =
    L"Software\\cn.hnasct.local_transfer";
constexpr const wchar_t kMaximizedValue[] = L"WindowMaximized";

constexpr const wchar_t kShowExistingMessageName[] =
    L"cn.hnasct.local_transfer.show-existing-instance";

constexpr UINT kTrayIconId = 1;

// Notification-area callbacks arrive as a window message of our own rather than
// as a mouse message, so the only requirement is that it is unique within this
// process.
constexpr UINT kTrayCallbackMessage = WM_APP + 1;

// Notification-area menu commands.
constexpr UINT kCommandShowWindow = 1;
constexpr UINT kCommandScreenshotHistory = 3;
constexpr UINT kCommandExit = 2;
constexpr UINT kCommandCloseAllPins = 4;

// "zhuye LAN transfer" -- the notification-area tooltip.
constexpr const wchar_t kTrayTip[] =
    L"\u7af9\u53f6\u5c40\u57df\u7f51\u4f20\u8f93";
// "show main window"
constexpr const wchar_t kShowWindowText[] =
    L"\u663e\u793a\u4e3b\u7a97\u53e3";
// "exit"
constexpr const wchar_t kExitText[] = L"\u9000\u51fa";
// "screenshot history"
constexpr const wchar_t kScreenshotHistoryText[] =
    L"\u622a\u56fe\u5386\u53f2";
// "close all pins"
constexpr const wchar_t kCloseAllPinsText[] =
    L"\u5173\u95ed\u6240\u6709\u9489\u56fe";
// Pin window title prefix ("pin " in Chinese), set by PinWindow._title.
constexpr const wchar_t kPinTitlePrefix[] = L"\u9489\u56fe ";

// How long to keep looking for the already-running instance's window before
// giving up on raising it. Long enough to cover a second launch that lands
// during the first one's startup, where the window does not exist yet, and
// short enough that the duplicate process still leaves immediately.
constexpr int kRaiseAttempts = 20;
constexpr DWORD kRaiseIntervalMs = 100;

BOOL CALLBACK ClosePinWindowProc(HWND window, LPARAM) {
  DWORD owner = 0;
  ::GetWindowThreadProcessId(window, &owner);
  if (owner != ::GetCurrentProcessId() || !::IsWindowVisible(window)) {
    return TRUE;
  }
  wchar_t title[64] = {};
  const int length =
      ::GetWindowTextW(
          window, title,
          static_cast<int>(sizeof(title) / sizeof(title[0])));
  if (length >= 3 && title[0] == kPinTitlePrefix[0] &&
      title[1] == kPinTitlePrefix[1] && title[2] == kPinTitlePrefix[2]) {
    // WM_CLOSE removes only that pin's record (never screenshot history):
    // native pin windows emit pinClosed to Dart, Flutter PinWindow runs
    // PinWindow._close.
    ::PostMessageW(window, WM_CLOSE, 0, 0);
  }
  return TRUE;
}

std::wstring CurrentExecutablePath() {
  std::wstring buffer(MAX_PATH, L'\0');
  for (;;) {
    const DWORD length = ::GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (length == 0) {
      return std::wstring();
    }
    // A truncated result fills the buffer exactly and is not terminated.
    if (length < buffer.size() - 1) {
      buffer.resize(length);
      return buffer;
    }
    buffer.resize(buffer.size() * 2);
  }
}

// Compares an autostart entry against the running executable. The entry is
// written quoted, because it is launched as a command line and the path
// routinely contains spaces; paths themselves are case-insensitive.
bool PointsAtThisExecutable(const std::wstring& entry) {
  std::wstring trimmed = entry;
  if (trimmed.size() >= 2 && trimmed.front() == L'"' && trimmed.back() == L'"') {
    trimmed = trimmed.substr(1, trimmed.size() - 2);
  }
  const std::wstring self = CurrentExecutablePath();
  if (self.empty() || trimmed.size() != self.size()) {
    return false;
  }
  return ::_wcsicmp(trimmed.c_str(), self.c_str()) == 0;
}

// The stored autostart entry under |name|, or an empty string when there is
// none or it is not a string. An entry pointing somewhere else is returned as
// it is, for PointsAtThisExecutable to reject.
std::wstring ReadAutostartEntry(const wchar_t* name) {
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_QUERY_VALUE, &key) !=
      ERROR_SUCCESS) {
    return std::wstring();
  }

  std::wstring entry;
  DWORD type = 0;
  DWORD size = 0;
  if (::RegQueryValueExW(key, name, nullptr, &type, nullptr, &size) ==
          ERROR_SUCCESS &&
      type == REG_SZ && size >= sizeof(wchar_t)) {
    entry.resize(size / sizeof(wchar_t));
    if (::RegQueryValueExW(key, name, nullptr, &type,
                           reinterpret_cast<BYTE*>(&entry[0]),
                           &size) != ERROR_SUCCESS) {
      entry.clear();
    } else {
      // |size| counts the terminator.
      entry.resize(::wcslen(entry.c_str()));
    }
  }
  ::RegCloseKey(key);
  return entry;
}

// Writes the autostart entry under |name|, pointed at this executable. The
// command is quoted because the entry is launched as a command line and the
// path routinely contains spaces.
bool WriteAutostartEntry(const wchar_t* name) {
  const std::wstring path = CurrentExecutablePath();
  if (path.empty()) {
    return false;
  }

  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kRunKey, 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return false;
  }

  const std::wstring command = L"\"" + path + L"\"";
  const bool written =
      ::RegSetValueExW(key, name, 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(command.c_str()),
                       static_cast<DWORD>((command.size() + 1) *
                                          sizeof(wchar_t))) == ERROR_SUCCESS;
  ::RegCloseKey(key);
  return written;
}

void DeleteAutostartEntry(const wchar_t* name) {
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_SET_VALUE, &key) !=
      ERROR_SUCCESS) {
    return;
  }
  ::RegDeleteValueW(key, name);
  ::RegCloseKey(key);
}

// The remembered maximized state, or false when there is none -- which is
// also the answer for a value a newer build wrote in a shape this one does
// not read. False is the safe default: a window that opens too small is a
// window the user can drag, and one that opens maximized against their
// memory of it is a window they have to fix every time.
bool ReadMaximizedState() {
  DWORD value = 0;
  DWORD size = sizeof(value);
  const LSTATUS result = ::RegGetValueW(
      HKEY_CURRENT_USER, kWindowStateKey, kMaximizedValue, RRF_RT_REG_DWORD,
      nullptr, &value, &size);
  return result == ERROR_SUCCESS && value != 0;
}

void WriteMaximizedState(bool maximized) {
  HKEY key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kWindowStateKey, 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
                        nullptr) != ERROR_SUCCESS) {
    return;
  }
  const DWORD value = maximized ? 1 : 0;
  ::RegSetValueExW(key, kMaximizedValue, 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&value), sizeof(value));
  ::RegCloseKey(key);
}

// Moves an entry written under the old product-unaware name onto the current
// one. Only an entry that still points at this executable is moved: one that
// points elsewhere belongs to another install and is left alone.
void MigrateAutostartEntry() {
  const std::wstring legacy = ReadAutostartEntry(kLegacyRunValue);
  if (legacy.empty() || !PointsAtThisExecutable(legacy)) {
    return;
  }
  if (PointsAtThisExecutable(ReadAutostartEntry(kRunValue))) {
    DeleteAutostartEntry(kLegacyRunValue);
    return;
  }
  if (WriteAutostartEntry(kRunValue)) {
    DeleteAutostartEntry(kLegacyRunValue);
  }
}

// A small red circle, drawn at the size Windows asks for taskbar overlays.
//
// The taskbar icon is not an asset: a second .ico would have to be carried by
// every packaging path, while this shape is one GDI call and cannot go missing
// from a build. The colour is WeChat's red, and the one-pixel margin keeps the
// overlay from touching the icon edge behind it.
HICON CreateUnreadIcon() {
  int size = ::GetSystemMetrics(SM_CXSMICON);
  if (size < 8) {
    size = 16;
  }

  BITMAPV5HEADER header{};
  header.bV5Size = sizeof(header);
  header.bV5Width = size;
  header.bV5Height = -size;
  header.bV5Planes = 1;
  header.bV5BitCount = 32;
  header.bV5Compression = BI_BITFIELDS;
  header.bV5RedMask = 0x00FF0000;
  header.bV5GreenMask = 0x0000FF00;
  header.bV5BlueMask = 0x000000FF;
  header.bV5AlphaMask = 0xFF000000;

  void* pixels = nullptr;
  HDC screen = ::GetDC(nullptr);
  HBITMAP colour = ::CreateDIBSection(
      screen, reinterpret_cast<BITMAPINFO*>(&header), DIB_RGB_COLORS, &pixels,
      nullptr, 0);
  if (screen != nullptr) {
    ::ReleaseDC(nullptr, screen);
  }
  if (colour == nullptr || pixels == nullptr) {
    if (colour != nullptr) {
      ::DeleteObject(colour);
    }
    return nullptr;
  }
  ::memset(pixels, 0, static_cast<size_t>(size) * size * 4);

  HDC memory = ::CreateCompatibleDC(nullptr);
  HBRUSH brush = ::CreateSolidBrush(RGB(250, 81, 81));
  if (memory != nullptr && brush != nullptr) {
    HGDIOBJ old_bitmap = ::SelectObject(memory, colour);
    HGDIOBJ old_brush = ::SelectObject(memory, brush);
    HGDIOBJ old_pen = ::SelectObject(memory, ::GetStockObject(NULL_PEN));
    ::Ellipse(memory, 1, 1, size - 1, size - 1);
    ::GdiFlush();
    ::SelectObject(memory, old_pen);
    ::SelectObject(memory, old_brush);
    ::SelectObject(memory, old_bitmap);
  }
  if (brush != nullptr) {
    ::DeleteObject(brush);
  }
  if (memory != nullptr) {
    ::DeleteDC(memory);
  }

  // GDI writes colour but leaves the alpha channel alone. The untouched circle
  // stays transparent; every pixel the brush touched becomes fully opaque.
  auto* bytes = static_cast<unsigned char*>(pixels);
  for (int pixel = 0; pixel < size * size; ++pixel) {
    unsigned char* rgba = bytes + pixel * 4;
    if (rgba[0] != 0 || rgba[1] != 0 || rgba[2] != 0) {
      rgba[3] = 255;
    }
  }

  HBITMAP mask = ::CreateBitmap(size, size, 1, 1, nullptr);
  ICONINFO info{};
  info.fIcon = TRUE;
  info.hbmMask = mask;
  info.hbmColor = colour;
  HICON icon = mask == nullptr ? nullptr : ::CreateIconIndirect(&info);
  if (mask != nullptr) {
    ::DeleteObject(mask);
  }
  ::DeleteObject(colour);
  return icon;
}

}  // namespace

HostShell::HostShell() {
  // The notification area wants a small icon, and it wants one at the size the
  // current DPI calls for rather than whatever sizes the .ico happens to hold.
  const int width = ::GetSystemMetrics(SM_CXSMICON);
  const int height = ::GetSystemMetrics(SM_CYSMICON);
  tray_icon_ = static_cast<HICON>(
      ::LoadImageW(::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                   IMAGE_ICON, width, height, LR_DEFAULTCOLOR));
  if (tray_icon_ == nullptr) {
    // An icon-less entry in the notification area is still better than an
    // application the user cannot get back to.
    tray_icon_ = ::LoadIconW(nullptr, IDI_APPLICATION);
  }
}

HostShell::~HostShell() {
  Detach();
  if (tray_icon_ != nullptr) {
    ::DestroyIcon(tray_icon_);
    tray_icon_ = nullptr;
  }
  if (unread_icon_ != nullptr) {
    ::DestroyIcon(unread_icon_);
    unread_icon_ = nullptr;
  }
}

// static
UINT HostShell::ShowExistingMessage() {
  static const UINT message =
      ::RegisterWindowMessageW(kShowExistingMessageName);
  return message;
}

// static
UINT HostShell::TaskbarCreatedMessage() {
  // Broadcast by the shell when it starts, which is also when every
  // notification-area icon that was there before it was restarted is gone.
  static const UINT message = ::RegisterWindowMessageW(L"TaskbarCreated");
  return message;
}

// static
bool HostShell::AcquireSingleInstance() {
  // Held for the lifetime of the process and deliberately never released or
  // closed: the name has to stay taken for exactly as long as this instance
  // runs, and Windows drops it when the process ends either way.
  static HANDLE instance_mutex =
      ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
  if (instance_mutex == nullptr) {
    // Cannot tell whether we are the first. Opening a second window is worse
    // than opening one that might be redundant, so carry on.
    return true;
  }
  if (::GetLastError() != ERROR_ALREADY_EXISTS) {
    return true;
  }

  for (int attempt = 0; attempt < kRaiseAttempts; ++attempt) {
    HWND existing = ::FindWindowW(kWin32WindowClassName, nullptr);
    if (existing != nullptr) {
      // Handing over the right to take the foreground is what makes this work:
      // without it the window is raised but stays behind whatever the user
      // clicked from, which reads as the second launch having done nothing.
      DWORD owner = 0;
      ::GetWindowThreadProcessId(existing, &owner);
      if (owner != 0) {
        ::AllowSetForegroundWindow(owner);
      }
      ::PostMessageW(existing, ShowExistingMessage(), 0, 0);
      return false;
    }
    ::Sleep(kRaiseIntervalMs);
  }
  return false;
}

void HostShell::Attach(HWND window) {
  window_ = window;
  // Read before anything can write: the first WM_SIZE of a maximized restore
  // would otherwise record the state it is restoring as a change.
  maximized_ = ReadMaximizedState();
  // The startup entry's display name changed with the product name; move an
  // entry an older build wrote before Windows reads it as this app.
  MigrateAutostartEntry();
  // The tray icon is the one door back to this window once it is hidden, and
  // "hidden" can happen for the very first time at startup. Showing the icon
  // now, while the window is still visible, is what gives a user something to
  // exit or restore from immediately; waiting for the first WM_CLOSE would
  // leave the taskbar as the only way back until the window happens to be
  // closed.
  AddTrayIcon();
  EnsureTaskbar();
  ApplyTaskbarOverlay();
}

void HostShell::Detach() {
  if (taskbar_ != nullptr && window_ != nullptr) {
    taskbar_->SetOverlayIcon(window_, nullptr, L"");
  }
  ReleaseTaskbar();
  RemoveTrayIcon();
  window_ = nullptr;
}

void HostShell::set_close_to_tray(bool value) {
  close_to_tray_ = value;
}

void HostShell::set_unread(bool value) {
  unread_ = value;
  ApplyTaskbarOverlay();
}

bool HostShell::maximized() const {
  return maximized_;
}

void HostShell::set_maximized(bool value) {
  if (maximized_ == value) {
    return;
  }
  maximized_ = value;
  WriteMaximizedState(value);
}

bool HostShell::autostart_enabled() const {
  return PointsAtThisExecutable(ReadAutostartEntry(kRunValue)) ||
         PointsAtThisExecutable(ReadAutostartEntry(kLegacyRunValue));
}

void HostShell::set_autostart(bool enabled) {
  if (!enabled) {
    DeleteAutostartEntry(kRunValue);
    DeleteAutostartEntry(kLegacyRunValue);
    return;
  }

  // Rewritten on every enable, so an entry left behind by an earlier install
  // or an older location is replaced rather than shadowed.
  if (WriteAutostartEntry(kRunValue)) {
    DeleteAutostartEntry(kLegacyRunValue);
  }
}

void HostShell::AddTrayIcon() {
  if (tray_icon_added_ || window_ == nullptr) {
    return;
  }

  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = tray_icon_;
  ::lstrcpynW(data.szTip, kTrayTip, ARRAYSIZE(data.szTip));

  if (::Shell_NotifyIconW(NIM_ADD, &data) != FALSE) {
    tray_icon_added_ = true;
  }
}

void HostShell::RemoveTrayIcon() {
  if (!tray_icon_added_ || window_ == nullptr) {
    // Nothing to take down, or nowhere to take it down from.
    tray_icon_added_ = false;
    return;
  }

  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &data);
  tray_icon_added_ = false;
}

void HostShell::EnsureTaskbar() {
  if (taskbar_ != nullptr) {
    return;
  }
  const HRESULT initialized =
      ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (SUCCEEDED(initialized)) {
    com_initialized_ = true;
  } else if (initialized != RPC_E_CHANGED_MODE) {
    return;
  }

  ITaskbarList3* taskbar = nullptr;
  const HRESULT created = ::CoCreateInstance(
      CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&taskbar));
  if (SUCCEEDED(created) && taskbar != nullptr) {
    if (SUCCEEDED(taskbar->HrInit())) {
      taskbar_ = taskbar;
      return;
    }
    taskbar->Release();
  }
  if (com_initialized_) {
    ::CoUninitialize();
    com_initialized_ = false;
  }
}

void HostShell::ReleaseTaskbar() {
  if (taskbar_ != nullptr) {
    taskbar_->Release();
    taskbar_ = nullptr;
  }
  if (com_initialized_) {
    ::CoUninitialize();
    com_initialized_ = false;
  }
}

void HostShell::ApplyTaskbarOverlay() {
  if (window_ == nullptr) {
    return;
  }
  EnsureTaskbar();
  if (taskbar_ == nullptr) {
    return;
  }
  if (unread_ && unread_icon_ == nullptr) {
    unread_icon_ = CreateUnreadIcon();
  }
  taskbar_->SetOverlayIcon(
      window_, unread_ ? unread_icon_ : nullptr,
      unread_ ? L"New messages" : L"");
}

void HostShell::Activate() {
  if (window_ == nullptr) {
    return;
  }

  ::ShowWindow(window_, ::IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  if (::SetForegroundWindow(window_) == FALSE) {
    // Windows routinely refuses this to a process the user did not just click
    // on. Flashing the taskbar button is the supported way of still saying
    // "this is over here".
    FLASHWINFO flash{};
    flash.cbSize = sizeof(flash);
    flash.hwnd = window_;
    flash.dwFlags = FLASHW_ALL;
    flash.uCount = 3;
    ::FlashWindowEx(&flash);
  }
}

void HostShell::ShowTrayMenu() {
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  ::AppendMenuW(menu, MF_STRING, kCommandShowWindow, kShowWindowText);
  if (screenshot_enabled_) {
    ::AppendMenuW(menu, MF_STRING, kCommandScreenshotHistory,
                  kScreenshotHistoryText);
  }
  // Always reachable even when pins have click-through enabled or the global
  // screenshot switch was turned off while pins are still on screen: the host
  // enumerates our own pin windows directly and posts WM_CLOSE.
  ::AppendMenuW(menu, MF_STRING, kCommandCloseAllPins, kCloseAllPinsText);
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kCommandExit, kExitText);

  POINT cursor{};
  ::GetCursorPos(&cursor);
  // Without this the menu stays up when the user clicks somewhere else, which
  // is the single most common bug in a hand-rolled notification-area menu.
  ::SetForegroundWindow(window_);
  const UINT command =
      ::TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                       cursor.x, cursor.y, 0, window_, nullptr);
  ::DestroyMenu(menu);
  ::PostMessageW(window_, WM_NULL, 0, 0);

  switch (command) {
    case kCommandShowWindow:
      Activate();
      break;
    case kCommandScreenshotHistory:
      if (screenshot_history_handler_) {
        screenshot_history_handler_();
      }
      break;
    case kCommandCloseAllPins:
      ::EnumWindows(&ClosePinWindowProc, 0);
      break;
    case kCommandExit:
      QuitFromTray();
      break;
    default:
      break;
  }
}

void HostShell::set_screenshot_history_handler(
    std::function<void()> handler) {
  screenshot_history_handler_ = std::move(handler);
}

void HostShell::set_screenshot_enabled(bool value) {
  screenshot_enabled_ = value;
}

void HostShell::HandleTrayMouse(LPARAM lparam) {
  switch (static_cast<UINT>(lparam)) {
    case WM_LBUTTONUP:
    case WM_LBUTTONDBLCLK:
      Activate();
      break;
    case WM_RBUTTONUP:
      ShowTrayMenu();
      break;
    default:
      break;
  }
}

void HostShell::QuitFromTray() {
  if (window_ == nullptr) {
    return;
  }
  // Sent as an ordinary close so the window is torn down the same way it would
  // be for a user who had chosen to quit rather than to minimise.
  close_to_tray_ = false;
  ::PostMessageW(window_, WM_CLOSE, 0, 0);
}

bool HostShell::HandleMessage(HWND window, UINT message, WPARAM wparam,
                              LPARAM lparam) {
  const UINT show_existing = ShowExistingMessage();
  if (show_existing != 0 && message == show_existing) {
    Activate();
    return true;
  }

  const UINT taskbar_created = TaskbarCreatedMessage();
  if (taskbar_created != 0 && message == taskbar_created) {
    // The shell restarted and took every notification-area icon with it. This
    // is the one moment they have to be put back.
    tray_icon_added_ = false;
    AddTrayIcon();
    ReleaseTaskbar();
    ApplyTaskbarOverlay();
    return true;
  }

  if (message == kTrayCallbackMessage) {
    HandleTrayMouse(lparam);
    return true;
  }

  switch (message) {
    case WM_QUERYENDSESSION:
      // Never hold up a log-off or a restart, and never come back from one by
      // restoring a window into a session that is going away.
      close_to_tray_ = false;
      return false;

    case WM_CLOSE:
      if (!close_to_tray_) {
        return false;
      }
      AddTrayIcon();
      if (!tray_icon_added_) {
        // Hiding the window without an icon would strand the application
        // somewhere the user has no way of reaching, so refuse to.
        return false;
      }
      ::ShowWindow(window, SW_HIDE);
      return true;

    default:
      return false;
  }
}
