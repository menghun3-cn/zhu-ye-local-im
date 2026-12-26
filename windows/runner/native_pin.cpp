#include "native_pin.h"

#include <windows.h>
#include <commdlg.h>
#include <dwmapi.h>
#include <gdiplus.h>
#include <flutter/method_call.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <string>
#include <unordered_set>
#include <vector>

#pragma comment(lib, "gdiplus.lib")

namespace native_pin {

namespace {

constexpr char kChannelName[] = "local_transfer/native_pin";
constexpr wchar_t kWindowClassName[] = L"LocalTransferNativePinWindow";
constexpr wchar_t kPinTitlePrefix[] = L"\u9489\u56fe ";
constexpr wchar_t kSaveDialogTitle[] = L"\u53e6\u5b58\u4e3a\u9489\u56fe";
constexpr wchar_t kPngFilter[] = L"PNG (*.png)\0*.png\0\0";

constexpr UINT kMenuClose = 1001;
constexpr UINT kMenuCopy = 1002;
constexpr UINT kMenuSave = 1003;
constexpr UINT kMenuTopmost = 1004;
constexpr UINT kMenuClickThrough = 1005;
constexpr UINT kMenuEdit = 1006;
constexpr UINT kCopyRetryTimerId = 4201;
constexpr UINT kCopyRetryIntervalMs = 20;
constexpr int kMaxCopyRetries = 8;
constexpr UINT kPinCloseReadyMessage = WM_APP + 0x3D2;
// Keep the source RGBA budget at 128 MiB even though decoding, colour
// conversion and the GDI DIB temporarily hold multiple copies. The limit
// covers 8K (7680x4320) and common multi-monitor arrangements.
constexpr uint64_t kMaxPixels = 33554432ULL;
constexpr uint64_t kMaxDimension = 32768ULL;

constexpr uint8_t kOuterBorderBgra[4] = {0x3F, 0x23, 0x10, 0xFF};
constexpr uint8_t kInnerBorderBgra[4] = {0xFF, 0x7F, 0x2B, 0xFF};

bool IsSupportedPixelSize(uint64_t width, uint64_t height) {
  return width > 0 && height > 0 && width <= kMaxDimension &&
         height <= kMaxDimension && width * height <= kMaxPixels;
}

struct PinWindowState {
  HWND hwnd = nullptr;
  std::string key;
  std::string pin_id;
  std::string pin_path;
  std::string library_path;
  int image_width = 0;
  int image_height = 0;
  int content_width = 0;
  int content_height = 0;
  bool always_on_top = true;
  bool click_through = false;
  bool persist_state = true;
  bool close_notified = false;
  bool hovered = false;
  bool close_hovered = false;
  bool tracking_mouse = false;
  bool dragging = false;
  POINT drag_cursor_start{};
  RECT drag_window_start{};
  HDC mem_dc = nullptr;
  HBITMAP dib = nullptr;
  HGDIOBJ old_bitmap = nullptr;
  uint8_t* pixels = nullptr;
  uint64_t dib_size = 0;
  std::vector<uint8_t> base_pixels;
  int copy_retries_left = 0;
  std::vector<uint8_t> pending_dib;

  ~PinWindowState() { ReleaseBitmap(); }

  void ReleaseBitmap() {
    if (mem_dc != nullptr) {
      if (old_bitmap != nullptr) {
        ::SelectObject(mem_dc, old_bitmap);
        old_bitmap = nullptr;
      }
      ::DeleteDC(mem_dc);
      mem_dc = nullptr;
    }
    if (dib != nullptr) {
      ::DeleteObject(dib);
      dib = nullptr;
    }
    pixels = nullptr;
    dib_size = 0;
  }
};

std::map<std::string, std::unique_ptr<PinWindowState>> g_pins;
std::map<HWND, PinWindowState*> g_by_hwnd;
std::unordered_set<std::string> g_closed_keys;
std::deque<std::string> g_closed_key_order;
std::deque<std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>>
    g_close_all_waiters;
struct ChannelEntry {
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;
};
// Keyed by the plugin registrar, whose destruction callback removes the entry
// before FlutterEngine frees the BinaryMessenger wrapper stored by the channel.
std::map<FlutterDesktopPluginRegistrarRef, ChannelEntry> g_channels;
flutter::MethodChannel<flutter::EncodableValue>* g_host_channel = nullptr;
bool g_shutting_down = false;
bool g_class_registered = false;
ULONG_PTR g_gdiplus_token = 0;

void OnEngineDestroyed(FlutterDesktopPluginRegistrarRef registrar) {
  const auto it = g_channels.find(registrar);
  if (it == g_channels.end()) return;
  if (g_host_channel == it->second.channel.get()) {
    g_host_channel = nullptr;
  }
  g_channels.erase(it);
}

void CompleteCloseAllIfEmpty() {
  if (!g_pins.empty() || g_shutting_down) return;
  while (!g_close_all_waiters.empty()) {
    auto waiter = std::move(g_close_all_waiters.front());
    g_close_all_waiters.pop_front();
    waiter->Success(flutter::EncodableValue(true));
  }
}

void PutMapValue(flutter::EncodableMap& map, const char* key,
                 const std::string& value) {
  map[flutter::EncodableValue(key)] = flutter::EncodableValue(value);
}

void PutMapValue(flutter::EncodableMap& map, const char* key, int64_t value) {
  map[flutter::EncodableValue(key)] = flutter::EncodableValue(value);
}

void PutMapValue(flutter::EncodableMap& map, const char* key, bool value) {
  map[flutter::EncodableValue(key)] = flutter::EncodableValue(value);
}

const std::string* FindString(const flutter::EncodableMap& map,
                              const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return nullptr;
  return std::get_if<std::string>(&it->second);
}

bool FindBool(const flutter::EncodableMap& map, const char* key,
              bool fallback) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  const bool* value = std::get_if<bool>(&it->second);
  return value != nullptr ? *value : fallback;
}

double FindDouble(const flutter::EncodableMap& map, const char* key,
                  double fallback) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const double* value = std::get_if<double>(&it->second)) return *value;
  if (const int64_t* value = std::get_if<int64_t>(&it->second)) {
    return static_cast<double>(*value);
  }
  if (const int32_t* value = std::get_if<int32_t>(&it->second)) {
    return static_cast<double>(*value);
  }
  return fallback;
}

int64_t FindInt64(const flutter::EncodableMap& map, const char* key,
                  int64_t fallback) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const int64_t* value = std::get_if<int64_t>(&it->second)) return *value;
  if (const int32_t* value = std::get_if<int32_t>(&it->second)) {
    return static_cast<int64_t>(*value);
  }
  return fallback;
}

bool IsSafePinId(const std::string& id) {
  if (id.empty() || id.size() > 128) return false;
  const char first = id[0];
  if (!((first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z') ||
        (first >= '0' && first <= '9'))) {
    return false;
  }
  for (const char c : id) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '_' || c == '-';
    if (!ok) return false;
  }
  std::string upper = id;
  for (char& c : upper) {
    if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
  }
  static const char* const kReserved[] = {
      "CON",  "PRN",  "AUX",  "NUL",  "COM1", "COM2", "COM3",
      "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1",
      "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8",
      "LPT9"};
  for (const char* name : kReserved) {
    if (upper == name) return false;
  }
  return true;
}

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return std::wstring();
  const int length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
      static_cast<int>(value.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(length), L'\0');
  const int written = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
      static_cast<int>(value.size()), out.data(), length);
  if (written <= 0) return std::wstring();
  return out;
}

std::string WideToUtf8(const std::wstring& value) {
  if (value.empty()) return std::string();
  const int length = ::WideCharToMultiByte(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0,
      nullptr, nullptr);
  if (length <= 0) return std::string();
  std::string out(static_cast<size_t>(length), '\0');
  const int written = ::WideCharToMultiByte(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), out.data(),
      length, nullptr, nullptr);
  if (written <= 0) return std::string();
  return out;
}

bool EnsureGdiplus() {
  if (g_gdiplus_token != 0) return true;
  Gdiplus::GdiplusStartupInput input;
  ULONG_PTR token = 0;
  if (Gdiplus::GdiplusStartup(&token, &input, nullptr) != Gdiplus::Ok) {
    return false;
  }
  g_gdiplus_token = token;
  return true;
}

void RememberClosedKey(const std::string& key) {
  if (key.empty() || !g_closed_keys.insert(key).second) return;
  g_closed_key_order.push_back(key);
  while (g_closed_key_order.size() > 4096) {
    g_closed_keys.erase(g_closed_key_order.front());
    g_closed_key_order.pop_front();
  }
}

void EmitToEngines(const std::string& method,
                   const flutter::EncodableMap& args) {
  if (g_shutting_down) return;
  if (g_host_channel) {
    g_host_channel->InvokeMethod(
        method, std::make_unique<flutter::EncodableValue>(args));
  }
}

RECT CloseButtonRect(const PinWindowState& state) {
  const int margin = 6;
  const int size = 28;
  const int right = std::max(0, std::min(state.content_width,
                                        state.content_width - margin));
  const int left = std::max(0, right - size);
  const int bottom = std::min(state.content_height, margin + size);
  RECT rc{left, std::min(margin, bottom), right, bottom};
  return rc;
}

bool PointInRect(int x, int y, const RECT& rc) {
  return rc.right > rc.left && rc.bottom > rc.top && x >= rc.left &&
         x < rc.right && y >= rc.top && y < rc.bottom;
}

void DrawCloseButtonOnDc(HDC dc, const PinWindowState& state) {
  if (!state.hovered || state.click_through || dc == nullptr) return;
  const RECT rc = CloseButtonRect(state);
  if (rc.right - rc.left < 6 || rc.bottom - rc.top < 6) return;
  HBRUSH brush = ::CreateSolidBrush(
      state.close_hovered ? RGB(0xC4, 0x2B, 0x1C) : RGB(0x30, 0x30, 0x30));
  if (brush != nullptr) {
    ::FillRect(dc, &rc, brush);
    ::DeleteObject(brush);
  }
  HPEN pen = ::CreatePen(PS_SOLID, 2, RGB(0xFF, 0xFF, 0xFF));
  if (pen != nullptr) {
    HGDIOBJ old_pen = ::SelectObject(dc, pen);
    HGDIOBJ saved_brush = ::SelectObject(dc, ::GetStockObject(NULL_BRUSH));
    const int pad = std::max<int>(
        4, std::min<int>(rc.right - rc.left, rc.bottom - rc.top) / 3);
    ::MoveToEx(dc, rc.left + pad, rc.top + pad, nullptr);
    ::LineTo(dc, rc.right - pad, rc.bottom - pad);
    ::MoveToEx(dc, rc.right - pad, rc.top + pad, nullptr);
    ::LineTo(dc, rc.left + pad, rc.bottom - pad);
    ::SelectObject(dc, old_pen);
    ::SelectObject(dc, saved_brush);
    ::DeleteObject(pen);
  }
}

void ApplyBorderPixels(uint8_t* pixels, int width, int height) {
  for (int y = 0; y < height; ++y) {
    uint8_t* row = pixels + static_cast<uint64_t>(y) *
                                static_cast<uint64_t>(width) * 4ULL;
    for (int x = 0; x < width; ++x) {
      const bool outer = x == 0 || y == 0 || x == width - 1 || y == height - 1;
      const bool inner =
          !outer && (x < 3 || y < 3 || x >= width - 3 || y >= height - 3);
      if (!outer && !inner) continue;
      const uint8_t* color = outer ? kOuterBorderBgra : kInnerBorderBgra;
      uint8_t* px = row + static_cast<uint64_t>(x) * 4ULL;
      px[0] = color[0];
      px[1] = color[1];
      px[2] = color[2];
      px[3] = 0xFF;
    }
  }
}

bool EnsureWindowBitmap(PinWindowState& state, int width, int height) {
  if (width <= 0 || height <= 0 ||
      !IsSupportedPixelSize(static_cast<uint64_t>(width),
                            static_cast<uint64_t>(height))) {
    return false;
  }
  const uint64_t size =
      static_cast<uint64_t>(width) * static_cast<uint64_t>(height) * 4ULL;
  if (state.mem_dc != nullptr && state.dib != nullptr &&
      state.dib_size == size && state.content_width == width &&
      state.content_height == height) {
    return true;
  }
  HDC screen = ::GetDC(nullptr);
  if (screen == nullptr) return false;
  HDC mem_dc = ::CreateCompatibleDC(screen);
  ::ReleaseDC(nullptr, screen);
  if (mem_dc == nullptr) return false;
  BITMAPINFO bmi{};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = width;
  bmi.bmiHeader.biHeight = -height;
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP dib =
      ::CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (dib == nullptr || bits == nullptr) {
    if (dib != nullptr) ::DeleteObject(dib);
    ::DeleteDC(mem_dc);
    return false;
  }
  HGDIOBJ old_bitmap = ::SelectObject(mem_dc, dib);
  state.ReleaseBitmap();
  state.mem_dc = mem_dc;
  state.dib = dib;
  state.old_bitmap = old_bitmap;
  state.pixels = static_cast<uint8_t*>(bits);
  state.dib_size = size;
  state.content_width = width;
  state.content_height = height;
  return true;
}

void RenderFromBase(PinWindowState& state) {
  if (state.mem_dc == nullptr || state.pixels == nullptr ||
      state.base_pixels.size() != state.dib_size || state.dib_size == 0) {
    return;
  }
  std::memcpy(state.pixels, state.base_pixels.data(), state.base_pixels.size());
  ApplyBorderPixels(state.pixels, state.image_width, state.image_height);
  DrawCloseButtonOnDc(state.mem_dc, state);
  if (state.hwnd != nullptr && ::IsWindow(state.hwnd)) {
    ::InvalidateRect(state.hwnd, nullptr, FALSE);
  }
}

void PaintPin(PinWindowState& state, HDC target_dc) {
  if (state.mem_dc == nullptr || state.dib == nullptr) return;
  ::BitBlt(target_dc, 0, 0, state.content_width, state.content_height,
           state.mem_dc, 0, 0, SRCCOPY);
}

void BuildBottomUpDib(const PinWindowState& state,
                      std::vector<uint8_t>& out_dib) {
  const uint64_t pixel_bytes = static_cast<uint64_t>(state.image_width) *
                               static_cast<uint64_t>(state.image_height) * 4ULL;
  out_dib.assign(static_cast<size_t>(40 + pixel_bytes), 0);
  auto write_u16 = [&](size_t offset, uint16_t value) {
    out_dib[offset] = static_cast<uint8_t>(value & 0xFF);
    out_dib[offset + 1] = static_cast<uint8_t>((value >> 8) & 0xFF);
  };
  auto write_u32 = [&](size_t offset, uint32_t value) {
    out_dib[offset] = static_cast<uint8_t>(value & 0xFF);
    out_dib[offset + 1] = static_cast<uint8_t>((value >> 8) & 0xFF);
    out_dib[offset + 2] = static_cast<uint8_t>((value >> 16) & 0xFF);
    out_dib[offset + 3] = static_cast<uint8_t>((value >> 24) & 0xFF);
  };
  write_u32(0, 40);
  write_u32(4, static_cast<uint32_t>(state.image_width));
  write_u32(8, static_cast<uint32_t>(state.image_height));
  write_u16(12, 1);
  write_u16(14, 32);
  write_u32(16, 0);
  write_u32(20, static_cast<uint32_t>(pixel_bytes));
  if (state.base_pixels.size() != pixel_bytes) return;
  const int row_bytes = state.image_width * 4;
  for (int y = 0; y < state.image_height; ++y) {
    const uint8_t* src =
        state.base_pixels.data() + static_cast<uint64_t>(y) * row_bytes;
    uint8_t* dst = out_dib.data() + 40 +
                   static_cast<uint64_t>(state.image_height - 1 - y) *
                       row_bytes;
    std::memcpy(dst, src, static_cast<size_t>(row_bytes));
  }
}

bool TrySetDibClipboard(PinWindowState& state, bool allow_more_retries) {
  if (state.hwnd == nullptr || !::IsWindow(state.hwnd)) return false;
  if (!::OpenClipboard(state.hwnd)) {
    if (allow_more_retries && state.copy_retries_left > 0) {
      --state.copy_retries_left;
      ::SetTimer(state.hwnd, kCopyRetryTimerId, kCopyRetryIntervalMs, nullptr);
    }
    return false;
  }
  bool ok = false;
  if (::EmptyClipboard()) {
    const SIZE_T size = state.pending_dib.size();
    HGLOBAL handle = ::GlobalAlloc(GMEM_MOVEABLE, size);
    if (handle != nullptr) {
      void* locked = ::GlobalLock(handle);
      if (locked != nullptr) {
        std::memcpy(locked, state.pending_dib.data(), size);
        ::GlobalUnlock(handle);
        if (::SetClipboardData(CF_DIB, handle) != nullptr) ok = true;
      }
      if (!ok) ::GlobalFree(handle);
    }
  }
  ::CloseClipboard();
  if (ok) {
    ::KillTimer(state.hwnd, kCopyRetryTimerId);
    state.copy_retries_left = 0;
    state.pending_dib.clear();
    state.pending_dib.shrink_to_fit();
  } else if (allow_more_retries && state.copy_retries_left > 0) {
    --state.copy_retries_left;
    ::SetTimer(state.hwnd, kCopyRetryTimerId, kCopyRetryIntervalMs, nullptr);
  }
  return ok;
}

void CopyPinToClipboard(PinWindowState& state) {
  if (state.hwnd != nullptr && ::IsWindow(state.hwnd)) {
    ::KillTimer(state.hwnd, kCopyRetryTimerId);
  }
  state.copy_retries_left = kMaxCopyRetries;
  BuildBottomUpDib(state, state.pending_dib);
  TrySetDibClipboard(state, true);
}

bool ConvertGdiplusImageToBgra(Gdiplus::Image* image, int& out_w, int& out_h,
                               std::vector<uint8_t>& out_bgra) {
  if (image == nullptr || image->GetLastStatus() != Gdiplus::Ok) return false;
  const UINT width = image->GetWidth();
  const UINT height = image->GetHeight();
  if (width == 0 || height == 0 ||
      !IsSupportedPixelSize(static_cast<uint64_t>(width),
                            static_cast<uint64_t>(height))) {
    return false;
  }
  Gdiplus::Bitmap bmp(width, height, PixelFormat32bppPARGB);
  if (bmp.GetLastStatus() != Gdiplus::Ok) return false;
  {
    Gdiplus::Graphics graphics(&bmp);
    graphics.SetCompositingMode(Gdiplus::CompositingModeSourceCopy);
    if (graphics.DrawImage(image, 0, 0, static_cast<INT>(width),
                           static_cast<INT>(height)) != Gdiplus::Ok) {
      return false;
    }
  }
  Gdiplus::Rect lock_rect(0, 0, static_cast<INT>(width),
                          static_cast<INT>(height));
  Gdiplus::BitmapData data{};
  if (bmp.LockBits(&lock_rect, Gdiplus::ImageLockModeRead,
                   PixelFormat32bppPARGB, &data) != Gdiplus::Ok) {
    return false;
  }
  out_bgra.resize(static_cast<size_t>(width) * height * 4ULL);
  for (UINT y = 0; y < height; ++y) {
    const uint8_t* src = static_cast<const uint8_t*>(data.Scan0) +
                         static_cast<INT64>(y) * data.Stride;
    uint8_t* dst = out_bgra.data() + static_cast<uint64_t>(y) * width * 4ULL;
    for (UINT x = 0; x < width; ++x) {
      dst[x * 4] = src[x * 4];
      dst[x * 4 + 1] = src[x * 4 + 1];
      dst[x * 4 + 2] = src[x * 4 + 2];
      dst[x * 4 + 3] = 0xFF;
    }
  }
  bmp.UnlockBits(&data);
  out_w = static_cast<int>(width);
  out_h = static_cast<int>(height);
  return true;
}

bool LoadPngBytesToBgra(const std::vector<uint8_t>& png, int& out_w, int& out_h,
                        std::vector<uint8_t>& out_bgra) {
  if (png.empty() || !EnsureGdiplus()) return false;
  HGLOBAL storage = ::GlobalAlloc(GMEM_MOVEABLE, png.size());
  if (storage == nullptr) return false;
  void* dst = ::GlobalLock(storage);
  if (dst == nullptr) {
    ::GlobalFree(storage);
    return false;
  }
  std::memcpy(dst, png.data(), png.size());
  ::GlobalUnlock(storage);
  IStream* stream = nullptr;
  if (::CreateStreamOnHGlobal(storage, TRUE, &stream) != S_OK ||
      stream == nullptr) {
    ::GlobalFree(storage);
    return false;
  }
  Gdiplus::Bitmap* bmp = Gdiplus::Bitmap::FromStream(stream, FALSE);
  bool ok = false;
  if (bmp != nullptr) {
    ok = ConvertGdiplusImageToBgra(bmp, out_w, out_h, out_bgra);
    delete bmp;
  }
  stream->Release();
  return ok;
}

bool ReadSmallFile(const std::wstring& path, std::vector<uint8_t>& out) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER size{};
  bool ok = ::GetFileSizeEx(file, &size) != FALSE && size.QuadPart > 0 &&
            static_cast<uint64_t>(size.QuadPart) <= 64ULL * 1024ULL * 1024ULL;
  if (ok) {
    out.resize(static_cast<size_t>(size.QuadPart));
    DWORD read = 0;
    ok = ::ReadFile(file, out.data(), static_cast<DWORD>(out.size()), &read,
                    nullptr) != FALSE &&
          read == out.size();
  }
  ::CloseHandle(file);
  return ok;
}

std::wstring PinPngFilePath(const PinWindowState& state) {
  if (state.pin_path.empty() || !IsSafePinId(state.pin_id)) {
    return std::wstring();
  }
  std::wstring dir = Utf8ToWide(state.pin_path);
  if (dir.empty()) return std::wstring();
  if (dir.back() != L'\\' && dir.back() != L'/') dir += L'\\';
  return dir + Utf8ToWide(state.pin_id + ".png");
}

bool ReloadFromDisk(PinWindowState& state, bool resize_window) {
  const std::wstring file = PinPngFilePath(state);
  if (file.empty()) return false;
  std::vector<uint8_t> bytes;
  if (!ReadSmallFile(file, bytes)) return false;
  int w = 0;
  int h = 0;
  std::vector<uint8_t> bgra;
  if (!LoadPngBytesToBgra(bytes, w, h, bgra)) return false;
  const bool size_changed =
      w != state.image_width || h != state.image_height;
  if (size_changed) {
    if (!EnsureWindowBitmap(state, w, h)) return false;
    state.image_width = w;
    state.image_height = h;
  }
  if (state.base_pixels == bgra) return false;
  state.base_pixels = std::move(bgra);
  RenderFromBase(state);
  if (resize_window && size_changed && state.hwnd != nullptr) {
    ::SetWindowPos(state.hwnd, nullptr, 0, 0, w, h,
                   SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
  }
  return true;
}

CLSID PngEncoderClsid() {
  CLSID clsid{};
  UINT num = 0;
  UINT size = 0;
  if (Gdiplus::GetImageEncodersSize(&num, &size) != Gdiplus::Ok || size == 0) {
    return clsid;
  }
  std::vector<uint8_t> buffer(size);
  auto* info = reinterpret_cast<Gdiplus::ImageCodecInfo*>(buffer.data());
  if (Gdiplus::GetImageEncoders(num, size, info) != Gdiplus::Ok) return clsid;
  for (UINT i = 0; i < num; ++i) {
    if (info[i].FormatID == Gdiplus::ImageFormatPNG) return info[i].Clsid;
  }
  return clsid;
}

bool SaveBgraPng(const std::vector<uint8_t>& bgra, int width, int height,
                 const std::wstring& path) {
  if (bgra.size() != static_cast<uint64_t>(width) * height * 4ULL ||
      !EnsureGdiplus()) return false;
  const CLSID png_clsid = PngEncoderClsid();
  Gdiplus::Bitmap bmp(width, height, width * 4, PixelFormat32bppRGB,
                      const_cast<BYTE*>(bgra.data()));
  const Gdiplus::Status status = bmp.Save(path.c_str(), &png_clsid, nullptr);
  return status == Gdiplus::Ok;
}

void SavePinAsDialog(PinWindowState& state) {
  std::wstring default_name =
      L"pin-" + (state.pin_id.empty() ? std::wstring(L"shot")
                                      : Utf8ToWide(state.pin_id)) +
      L".png";
  wchar_t file_buffer[MAX_PATH] = {};
  wcsncpy_s(file_buffer, default_name.c_str(), _TRUNCATE);
  OPENFILENAMEW ofn{};
  ofn.lStructSize = sizeof(ofn);
  ofn.hwndOwner = state.hwnd;
  ofn.lpstrFilter = kPngFilter;
  ofn.lpstrFile = file_buffer;
  ofn.nMaxFile = MAX_PATH;
  ofn.lpstrTitle = kSaveDialogTitle;
  ofn.lpstrDefExt = L"png";
  ofn.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY |
              OFN_NOCHANGEDIR;
  if (!::GetSaveFileNameW(&ofn)) return;
  std::wstring target = file_buffer;
  const std::wstring ext = L".png";
  if (target.size() < ext.size() ||
      ::_wcsicmp(target.c_str() + target.size() - ext.size(), ext.c_str()) !=
          0) {
    target += ext;
  }
  SaveBgraPng(state.base_pixels, state.image_width, state.image_height, target);
}

void UpdateWindowTitle(PinWindowState& state) {
  if (state.hwnd == nullptr || !::IsWindow(state.hwnd)) return;
  std::wstring title = kPinTitlePrefix;
  if (!state.pin_id.empty()) title += Utf8ToWide(state.pin_id);
  ::SetWindowTextW(state.hwnd, title.c_str());
}

void EmitPinClosed(const PinWindowState& state) {
  if (g_shutting_down) return;
  flutter::EncodableMap map;
  PutMapValue(map, "key", state.key);
  PutMapValue(map, "pinId", state.pin_id);
  PutMapValue(map, "pinPath", state.pin_path);
  EmitToEngines("pinClosed", map);
}

void ClosePinWindow(HWND hwnd, PinWindowState& state) {
  if (state.close_notified) return;
  state.close_notified = true;
  RememberClosedKey(state.key);
  ::ShowWindow(hwnd, SW_HIDE);
  EmitPinClosed(state);
  // The host removes the persisted record before acknowledging the close.
  // Destroy immediately when no host channel exists so no orphan stays hidden.
  if (g_host_channel == nullptr || g_shutting_down) {
    ::DestroyWindow(hwnd);
  }
}

void EmitStateChanged(const PinWindowState& state) {
  if (g_shutting_down || !state.persist_state || state.close_notified ||
      state.pin_id.empty()) {
    return;
  }
  RECT rc{};
  ::GetWindowRect(state.hwnd, &rc);
  flutter::EncodableMap map;
  PutMapValue(map, "key", state.key);
  PutMapValue(map, "pinId", state.pin_id);
  PutMapValue(map, "pinPath", state.pin_path);
  PutMapValue(map, "x", static_cast<int64_t>(rc.left));
  PutMapValue(map, "y", static_cast<int64_t>(rc.top));
  PutMapValue(map, "width", static_cast<int64_t>(state.image_width));
  PutMapValue(map, "height", static_cast<int64_t>(state.image_height));
  PutMapValue(map, "alwaysOnTop", state.always_on_top);
  EmitToEngines("pinStateChanged", map);
}

void ToggleTopmost(PinWindowState& state) {
  state.always_on_top = !state.always_on_top;
  ::SetWindowPos(state.hwnd,
                 state.always_on_top ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0,
                 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  EmitStateChanged(state);
}

void ToggleClickThrough(PinWindowState& state) {
  state.click_through = !state.click_through;
  if (state.click_through) {
    state.hovered = false;
    state.close_hovered = false;
    state.dragging = false;
    if (::GetCapture() == state.hwnd) ::ReleaseCapture();
    RenderFromBase(state);
  }
  LONG_PTR ex_style = ::GetWindowLongPtrW(state.hwnd, GWL_EXSTYLE);
  if (state.click_through) {
    ex_style |= WS_EX_TRANSPARENT;
  } else {
    ex_style &= ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT);
  }
  ::SetWindowLongPtrW(state.hwnd, GWL_EXSTYLE, ex_style);
  ::SetWindowPos(state.hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
  ::InvalidateRect(state.hwnd, nullptr, FALSE);
}

void EmitEditRequested(const PinWindowState& state) {
  if (g_shutting_down || state.pin_id.empty() || state.pin_path.empty()) return;
  flutter::EncodableMap map;
  PutMapValue(map, "key", state.key);
  PutMapValue(map, "pinId", state.pin_id);
  PutMapValue(map, "pinPath", state.pin_path);
  PutMapValue(map, "libraryPath", state.library_path);
  EmitToEngines("openPinEditor", map);
}

void ShowPinContextMenu(HWND hwnd, PinWindowState& state, int screen_x,
                        int screen_y) {
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) return;
  const wchar_t label_close[] = L"\u5173\u95ed";
  const wchar_t label_copy[] = L"\u590d\u5236";
  const wchar_t label_save[] = L"\u53e6\u5b58\u4e3a";
  const wchar_t label_topmost[] = L"\u7f6e\u9876\u5207\u6362";
  const wchar_t label_through[] = L"\u9f20\u6807\u7a7f\u900f";
  const wchar_t label_edit[] = L"\u6807\u6ce8";
  ::AppendMenuW(menu, MF_STRING, kMenuClose, label_close);
  ::AppendMenuW(menu, MF_STRING, kMenuCopy, label_copy);
  ::AppendMenuW(menu, MF_STRING, kMenuSave, label_save);
  ::AppendMenuW(menu, MF_STRING, kMenuTopmost, label_topmost);
  ::AppendMenuW(menu, MF_STRING, kMenuClickThrough, label_through);
  ::AppendMenuW(menu, MF_STRING, kMenuEdit, label_edit);
  if (state.always_on_top) {
    ::CheckMenuItem(menu, kMenuTopmost, MF_BYCOMMAND | MF_CHECKED);
  }
  if (state.click_through) {
    ::CheckMenuItem(menu, kMenuClickThrough, MF_BYCOMMAND | MF_CHECKED);
  }
  const UINT command = ::TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, screen_x, screen_y,
      0, hwnd, nullptr);
  ::DestroyMenu(menu);
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  if (!::IsWindow(hwnd)) return;
  switch (command) {
    case kMenuClose:
      ClosePinWindow(hwnd, state);
      break;
    case kMenuCopy:
      CopyPinToClipboard(state);
      break;
    case kMenuSave:
      SavePinAsDialog(state);
      break;
    case kMenuTopmost:
      ToggleTopmost(state);
      break;
    case kMenuClickThrough:
      ToggleClickThrough(state);
      break;
    case kMenuEdit:
      EmitEditRequested(state);
      break;
    default:
      break;
  }
}

LRESULT CALLBACK PinWndProc(HWND hwnd, UINT message, WPARAM wparam,
                            LPARAM lparam) noexcept {
  const auto found = g_by_hwnd.find(hwnd);
  PinWindowState* state =
      found != g_by_hwnd.end() ? found->second : nullptr;
  switch (message) {
    case WM_NCCREATE: {
      auto* create_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
      auto* self =
          static_cast<PinWindowState*>(create_struct->lpCreateParams);
      self->hwnd = hwnd;
      g_by_hwnd[hwnd] = self;
      return TRUE;
    }
    case WM_NCHITTEST:
      if (state != nullptr && state->click_through) return HTTRANSPARENT;
      return HTCLIENT;
    case WM_NCCALCSIZE:
      if (wparam != FALSE) return 0;
      break;
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC dc = ::BeginPaint(hwnd, &ps);
      if (state != nullptr) {
        PaintPin(*state, dc);
      } else {
        ::FillRect(dc, &ps.rcPaint,
                   static_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH)));
      }
      ::EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_SETCURSOR:
      ::SetCursor(::LoadCursor(nullptr, IDC_SIZEALL));
      return TRUE;
    case WM_MOUSEACTIVATE:
      return MA_ACTIVATE;
    case WM_SETFOCUS:
      if (state != nullptr && state->persist_state && !state->pin_id.empty()) {
        ReloadFromDisk(*state, false);
      }
      break;
    case WM_MOUSEMOVE: {
      if (state == nullptr) break;
      if (!state->tracking_mouse) {
        TRACKMOUSEEVENT tme{};
        tme.cbSize = sizeof(tme);
        tme.dwFlags = TME_LEAVE;
        tme.hwndTrack = hwnd;
        if (::TrackMouseEvent(&tme)) state->tracking_mouse = true;
      }
      if (state->dragging) {
        POINT cursor{};
        ::GetCursorPos(&cursor);
        const int dx = cursor.x - state->drag_cursor_start.x;
        const int dy = cursor.y - state->drag_cursor_start.y;
        ::SetWindowPos(hwnd, nullptr, state->drag_window_start.left + dx,
                       state->drag_window_start.top + dy, 0, 0,
                       SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
      }
      const int x = static_cast<int>(static_cast<short>(LOWORD(lparam)));
      const int y = static_cast<int>(static_cast<short>(HIWORD(lparam)));
      const bool next_close_hover =
          PointInRect(x, y, CloseButtonRect(*state));
      if (!state->hovered || next_close_hover != state->close_hovered) {
        state->hovered = true;
        state->close_hovered = next_close_hover;
        RenderFromBase(*state);
      }
      return 0;
    }
    case WM_MOUSELEAVE: {
      if (state != nullptr) {
        state->tracking_mouse = false;
        if (state->hovered) {
          state->hovered = false;
          state->close_hovered = false;
          RenderFromBase(*state);
        }
      }
      return 0;
    }
    case WM_LBUTTONDOWN: {
      if (state == nullptr) break;
      const int x = static_cast<int>(static_cast<short>(LOWORD(lparam)));
      const int y = static_cast<int>(static_cast<short>(HIWORD(lparam)));
      if (state->hovered && PointInRect(x, y, CloseButtonRect(*state))) {
        ClosePinWindow(hwnd, *state);
        return 0;
      }
      state->dragging = true;
      ::GetCursorPos(&state->drag_cursor_start);
      ::GetWindowRect(hwnd, &state->drag_window_start);
      ::SetCapture(hwnd);
      return 0;
    }
    case WM_LBUTTONUP:
      if (state != nullptr && state->dragging) {
        state->dragging = false;
        if (::GetCapture() == hwnd) ::ReleaseCapture();
        EmitStateChanged(*state);
      }
      return 0;
    case WM_CAPTURECHANGED:
      if (state != nullptr && state->dragging) {
        state->dragging = false;
        EmitStateChanged(*state);
      }
      return 0;
    case WM_CANCELMODE:
      if (state != nullptr && state->dragging) {
        state->dragging = false;
        if (::GetCapture() == hwnd) ::ReleaseCapture();
        EmitStateChanged(*state);
      }
      return 0;
    case WM_LBUTTONDBLCLK:
      if (state != nullptr) {
        if (state->dragging) {
          state->dragging = false;
          if (::GetCapture() == hwnd) ::ReleaseCapture();
        }
        EmitEditRequested(*state);
      }
      return 0;
    case WM_RBUTTONUP: {
      if (state != nullptr) {
        POINT pt{static_cast<LONG>(static_cast<short>(LOWORD(lparam))),
                 static_cast<LONG>(static_cast<short>(HIWORD(lparam)))};
        ::ClientToScreen(hwnd, &pt);
        ShowPinContextMenu(hwnd, *state, pt.x, pt.y);
      }
      return 0;
    }
    case WM_KEYDOWN:
      if (wparam == VK_ESCAPE && state != nullptr) {
        ClosePinWindow(hwnd, *state);
        return 0;
      }
      break;
    case WM_SYSKEYDOWN:
      if (wparam == VK_F4 && state != nullptr) {
        ClosePinWindow(hwnd, *state);
        return 0;
      }
      break;
    case WM_TIMER:
      if (wparam == kCopyRetryTimerId && state != nullptr) {
        ::KillTimer(hwnd, kCopyRetryTimerId);
        TrySetDibClipboard(*state, state->copy_retries_left > 0);
        return 0;
      }
      break;
    case kPinCloseReadyMessage:
      ::DestroyWindow(hwnd);
      return 0;
    case WM_DPICHANGED:
      return 0;
    case WM_CLOSE:
      if (state != nullptr) {
        ClosePinWindow(hwnd, *state);
      } else {
        ::DestroyWindow(hwnd);
      }
      return 0;
    case WM_DESTROY:
      if (state != nullptr) {
        if (!state->close_notified) {
          RememberClosedKey(state->key);
          EmitPinClosed(*state);
        }
        if (state->hwnd == hwnd) state->hwnd = nullptr;
        g_by_hwnd.erase(hwnd);
        const auto own = g_pins.find(state->key);
        if (own != g_pins.end() && own->second.get() == state) {
          g_pins.erase(own);
        }
        CompleteCloseAllIfEmpty();
      }
      return 0;
    default:
      break;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

bool EnsureWindowClass() {
  if (g_class_registered) return true;
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(WNDCLASSEXW);
  wc.style = CS_DBLCLKS;
  wc.lpfnWndProc = &PinWndProc;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.hCursor = ::LoadCursor(nullptr, IDC_SIZEALL);
  wc.hbrBackground = nullptr;
  wc.lpszClassName = kWindowClassName;
  const ATOM atom = ::RegisterClassExW(&wc);
  if (atom == 0 && ::GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    return false;
  }
  g_class_registered = true;
  return true;
}

PinWindowState* FindByKey(const std::string& key) {
  const auto it = g_pins.find(key);
  return it == g_pins.end() ? nullptr : it->second.get();
}

void CloseAllWindows(bool persist_state) {
  std::vector<HWND> windows;
  windows.reserve(g_pins.size());
  for (auto& entry : g_pins) {
    if (entry.second->hwnd != nullptr &&
        ::IsWindow(entry.second->hwnd)) {
      windows.push_back(entry.second->hwnd);
    }
  }
  for (HWND hwnd : windows) {
    const auto found = g_by_hwnd.find(hwnd);
    if (found == g_by_hwnd.end()) continue;
    PinWindowState& state = *found->second;
    if (!persist_state) {
      state.persist_state = false;
      state.close_notified = true;
      ::DestroyWindow(hwnd);
      continue;
    }
    ClosePinWindow(hwnd, state);
  }
}

bool WriteClipboardFromBgra(const std::vector<uint8_t>& bgra, int width,
                            int height) {
  const uint64_t pixel_bytes =
      static_cast<uint64_t>(width) * static_cast<uint64_t>(height) * 4ULL;
  if (bgra.size() != pixel_bytes) return false;
  std::vector<uint8_t> dib(static_cast<size_t>(40 + pixel_bytes), 0);
  auto write_u16 = [&](size_t offset, uint16_t value) {
    dib[offset] = static_cast<uint8_t>(value & 0xFF);
    dib[offset + 1] = static_cast<uint8_t>((value >> 8) & 0xFF);
  };
  auto write_u32 = [&](size_t offset, uint32_t value) {
    dib[offset] = static_cast<uint8_t>(value & 0xFF);
    dib[offset + 1] = static_cast<uint8_t>((value >> 8) & 0xFF);
    dib[offset + 2] = static_cast<uint8_t>((value >> 16) & 0xFF);
    dib[offset + 3] = static_cast<uint8_t>((value >> 24) & 0xFF);
  };
  write_u32(0, 40);
  write_u32(4, static_cast<uint32_t>(width));
  write_u32(8, static_cast<uint32_t>(height));
  write_u16(12, 1);
  write_u16(14, 32);
  write_u32(16, 0);
  write_u32(20, static_cast<uint32_t>(pixel_bytes));
  const int row_bytes = width * 4;
  for (int y = 0; y < height; ++y) {
    const uint8_t* src = bgra.data() + static_cast<uint64_t>(y) * row_bytes;
    uint8_t* dst = dib.data() + 40 +
                   static_cast<uint64_t>(height - 1 - y) * row_bytes;
    std::memcpy(dst, src, static_cast<size_t>(row_bytes));
  }
  for (int attempt = 0; attempt < 4; ++attempt) {
    if (::OpenClipboard(nullptr)) {
      bool ok = false;
      if (::EmptyClipboard()) {
        HGLOBAL handle = ::GlobalAlloc(GMEM_MOVEABLE, dib.size());
        if (handle != nullptr) {
          void* locked = ::GlobalLock(handle);
          if (locked != nullptr) {
            std::memcpy(locked, dib.data(), dib.size());
            ::GlobalUnlock(handle);
            if (::SetClipboardData(CF_DIB, handle) != nullptr) ok = true;
          }
          if (!ok) ::GlobalFree(handle);
        }
      }
      ::CloseClipboard();
      return ok;
    }
    if (attempt < 3) ::Sleep(15);
  }
  return false;
}

void ConvertRgbaToBaseBgra(const std::vector<uint8_t>& rgba, int width,
                           int height, std::vector<uint8_t>& out_bgra) {
  const size_t count = static_cast<size_t>(width) * height * 4ULL;
  out_bgra.resize(count);
  const uint8_t* src = rgba.data();
  uint8_t* dst = out_bgra.data();
  for (size_t i = 0; i < count; i += 4) {
    dst[i] = src[i + 2];
    dst[i + 1] = src[i + 1];
    dst[i + 2] = src[i];
    dst[i + 3] = 0xFF;
  }
}

flutter::EncodableValue CreateOrUpdatePin(const flutter::EncodableMap& args) {
  const std::string* key_ptr = FindString(args, "key");
  const std::string* pin_id_ptr = FindString(args, "pinId");
  if (key_ptr == nullptr || key_ptr->empty()) {
    return flutter::EncodableValue(false);
  }
  const std::string key = *key_ptr;
  const bool persist_state = FindBool(args, "persistState", true);
  if (persist_state && g_closed_keys.count(key) > 0) {
    return flutter::EncodableValue(false);
  }

  const auto pixels_it = args.find(flutter::EncodableValue("pixels"));
  const std::vector<uint8_t>* rgba_bytes =
      pixels_it != args.end()
          ? std::get_if<std::vector<uint8_t>>(&pixels_it->second)
          : nullptr;
  const auto png_it = args.find(flutter::EncodableValue("pngBytes"));
  const std::vector<uint8_t>* png_bytes =
      png_it != args.end()
          ? std::get_if<std::vector<uint8_t>>(&png_it->second)
          : nullptr;

  int64_t width = FindInt64(args, "width", 0);
  int64_t height = FindInt64(args, "height", 0);
  std::vector<uint8_t> bgra_pixels;
  bool has_valid_pixels = false;
  if (rgba_bytes != nullptr) {
    if (width <= 0 || height <= 0 ||
        !IsSupportedPixelSize(static_cast<uint64_t>(width),
                              static_cast<uint64_t>(height))) {
      return flutter::EncodableValue(false);
    }
    const uint64_t expected = static_cast<uint64_t>(width) *
                              static_cast<uint64_t>(height) * 4ULL;
    if (rgba_bytes->size() != expected) return flutter::EncodableValue(false);
    ConvertRgbaToBaseBgra(*rgba_bytes, static_cast<int>(width),
                          static_cast<int>(height), bgra_pixels);
    has_valid_pixels = true;
  } else if (png_bytes != nullptr && !png_bytes->empty()) {
    int pw = 0;
    int ph = 0;
    if (!LoadPngBytesToBgra(*png_bytes, pw, ph, bgra_pixels)) {
      return flutter::EncodableValue(false);
    }
    width = pw;
    height = ph;
    has_valid_pixels = true;
  } else {
    const std::string* pp = FindString(args, "pinPath");
    if (pin_id_ptr != nullptr && IsSafePinId(*pin_id_ptr) && pp != nullptr &&
        !pp->empty()) {
      PinWindowState temp;
      temp.pin_id = *pin_id_ptr;
      temp.pin_path = *pp;
      const std::wstring file = PinPngFilePath(temp);
      std::vector<uint8_t> raw;
      int pw = 0;
      int ph = 0;
      if (file.empty() || !ReadSmallFile(file, raw) ||
          !LoadPngBytesToBgra(raw, pw, ph, bgra_pixels)) {
        return flutter::EncodableValue(false);
      }
      width = pw;
      height = ph;
      has_valid_pixels = true;
    }
  }
  if (!has_valid_pixels || width <= 0 || height <= 0) {
    return flutter::EncodableValue(false);
  }
  const double x = FindDouble(args, "x", 0);
  const double y = FindDouble(args, "y", 0);
  if (!std::isfinite(x) || !std::isfinite(y) || std::abs(x) > 1000000 ||
      std::abs(y) > 1000000) {
    return flutter::EncodableValue(false);
  }
  const int px = static_cast<int>(std::lround(x));
  const int py = static_cast<int>(std::lround(y));
  const int iw = static_cast<int>(width);
  const int ih = static_cast<int>(height);

  auto it = g_pins.find(key);
  PinWindowState* state = nullptr;
  bool created = false;
  if (it != g_pins.end() && it->second->hwnd != nullptr &&
      ::IsWindow(it->second->hwnd)) {
    state = it->second.get();
  } else {
    if (!EnsureWindowClass()) return flutter::EncodableValue(false);
    auto owned = std::make_unique<PinWindowState>();
    owned->key = key;
    state = owned.get();
    g_pins[key] = std::move(owned);
    created = true;
  }

  if (pin_id_ptr != nullptr && IsSafePinId(*pin_id_ptr)) {
    state->pin_id = *pin_id_ptr;
  }
  if (const auto* p = FindString(args, "pinPath")) state->pin_path = *p;
  if (const auto* l = FindString(args, "libraryPath")) {
    state->library_path = *l;
  }
  state->persist_state = persist_state;
  state->always_on_top = FindBool(args, "alwaysOnTop", state->always_on_top);
  UpdateWindowTitle(*state);

  bool copied = true;
  if (FindBool(args, "copyToClipboard", true)) {
    copied = WriteClipboardFromBgra(bgra_pixels, iw, ih);
    if (!copied) {
      // A failed create must not leave a windowless entry in g_pins: closeAll
      // waits for g_pins to become empty and would otherwise wait forever.
      if (created) g_pins.erase(key);
      flutter::EncodableMap fail_map;
      PutMapValue(fail_map, "copied", false);
      PutMapValue(fail_map, "hwnd", static_cast<int64_t>(0));
      return flutter::EncodableValue(std::move(fail_map));
    }
  }

  if (!created) {
    if (!EnsureWindowBitmap(*state, iw, ih)) {
      return flutter::EncodableValue(false);
    }
    state->image_width = iw;
    state->image_height = ih;
    state->base_pixels = std::move(bgra_pixels);
    state->hovered = false;
    state->close_hovered = false;
    RenderFromBase(*state);
    UpdateWindowTitle(*state);
    LONG_PTR ex_style = ::GetWindowLongPtrW(state->hwnd, GWL_EXSTYLE);
    if (state->always_on_top) {
      ex_style |= WS_EX_TOPMOST;
    } else {
      ex_style &= ~static_cast<LONG_PTR>(WS_EX_TOPMOST);
    }
    ::SetWindowLongPtrW(state->hwnd, GWL_EXSTYLE, ex_style);
    ::SetWindowPos(state->hwnd,
                   state->always_on_top ? HWND_TOPMOST : HWND_NOTOPMOST, px, py,
                   state->content_width, state->content_height,
                   SWP_SHOWWINDOW | SWP_FRAMECHANGED);
    ::SetForegroundWindow(state->hwnd);
    ::UpdateWindow(state->hwnd);
    flutter::EncodableMap ok_map;
    PutMapValue(ok_map, "copied", copied);
    PutMapValue(
        ok_map, "hwnd",
        static_cast<int64_t>(reinterpret_cast<LONG_PTR>(state->hwnd)));
    return flutter::EncodableValue(std::move(ok_map));
  }

  DWORD ex_style = WS_EX_TOOLWINDOW;
  if (state->always_on_top) ex_style |= WS_EX_TOPMOST;
  HWND hwnd = ::CreateWindowExW(ex_style, kWindowClassName, L"", WS_POPUP, 0, 0,
                                0, 0, nullptr, nullptr,
                                ::GetModuleHandleW(nullptr), state);
  if (hwnd == nullptr) {
    g_pins.erase(key);
    return flutter::EncodableValue(false);
  }
  state->hwnd = hwnd;
  if (!EnsureWindowBitmap(*state, iw, ih)) {
    ::DestroyWindow(hwnd);
    return flutter::EncodableValue(false);
  }
  state->image_width = iw;
  state->image_height = ih;
  state->base_pixels = std::move(bgra_pixels);
  RenderFromBase(*state);
  UpdateWindowTitle(*state);
  ::SetWindowPos(hwnd,
                 state->always_on_top ? HWND_TOPMOST : HWND_NOTOPMOST, px, py,
                 state->content_width, state->content_height,
                 SWP_FRAMECHANGED | SWP_SHOWWINDOW);
  ::SetForegroundWindow(hwnd);
  ::UpdateWindow(hwnd);
  flutter::EncodableMap ok_map;
  PutMapValue(ok_map, "copied", copied);
  PutMapValue(ok_map, "hwnd",
              static_cast<int64_t>(reinterpret_cast<LONG_PTR>(hwnd)));
  return flutter::EncodableValue(std::move(ok_map));
}

flutter::EncodableValue CaptureBgra(const flutter::EncodableMap& args) {
  const int64_t hwnd_value = FindInt64(args, "hwnd", 0);
  HWND target = reinterpret_cast<HWND>(static_cast<LONG_PTR>(hwnd_value));
  RECT rc{};
  bool use_print_window = false;
  if (hwnd_value != 0) {
    if (!::IsWindow(target)) return flutter::EncodableValue();
    if (!::GetWindowRect(target, &rc)) return flutter::EncodableValue();
    RECT visible{};
    if (::DwmGetWindowAttribute(target, DWMWA_EXTENDED_FRAME_BOUNDS, &visible,
                                sizeof(visible)) == S_OK &&
        visible.right > visible.left && visible.bottom > visible.top) {
      rc = visible;
    }
    use_print_window = true;
  } else {
    const int64_t x = FindInt64(args, "left", 0);
    const int64_t y = FindInt64(args, "top", 0);
    const int64_t w = FindInt64(args, "width", 0);
    const int64_t h = FindInt64(args, "height", 0);
    if (w <= 0 || h <= 0 || std::abs(x) > 1000000 || std::abs(y) > 1000000) {
      return flutter::EncodableValue();
    }
    rc.left = static_cast<LONG>(x);
    rc.top = static_cast<LONG>(y);
    rc.right = static_cast<LONG>(x + w);
    rc.bottom = static_cast<LONG>(y + h);
  }
  const int width = rc.right - rc.left;
  const int height = rc.bottom - rc.top;
  if (width <= 0 || height <= 0 ||
      !IsSupportedPixelSize(static_cast<uint64_t>(width),
                            static_cast<uint64_t>(height))) {
    return flutter::EncodableValue();
  }
  HDC screen = ::GetDC(nullptr);
  if (screen == nullptr) return flutter::EncodableValue();
  HDC mem_dc = ::CreateCompatibleDC(screen);
  if (mem_dc == nullptr) {
    ::ReleaseDC(nullptr, screen);
    return flutter::EncodableValue();
  }
  HBITMAP dib_bitmap = ::CreateCompatibleBitmap(screen, width, height);
  if (dib_bitmap == nullptr) {
    ::DeleteDC(mem_dc);
    ::ReleaseDC(nullptr, screen);
    return flutter::EncodableValue();
  }
  HGDIOBJ old = ::SelectObject(mem_dc, dib_bitmap);
  bool copied = false;
  if (use_print_window) {
    copied =
        ::PrintWindow(target, mem_dc, 2 /* PW_RENDERFULLCONTENT */) != FALSE;
  }
  if (!copied) {
    copied = ::BitBlt(mem_dc, 0, 0, width, height, screen, rc.left, rc.top,
                      SRCCOPY) != FALSE;
  }
  std::vector<uint8_t> pixels;
  if (copied) {
    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = width;
    bmi.bmiHeader.biHeight = -height;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;
    pixels.resize(static_cast<size_t>(width) * height * 4ULL);
    const int lines = ::GetDIBits(mem_dc, dib_bitmap, 0, height, pixels.data(),
                                  &bmi, DIB_RGB_COLORS);
    if (lines != height) {
      pixels.clear();
    } else {
      for (size_t i = 0; i < pixels.size(); i += 4) {
        const uint8_t b = pixels[i];
        pixels[i] = pixels[i + 2];
        pixels[i + 2] = b;
        pixels[i + 3] = 0xFF;
      }
    }
  }
  ::SelectObject(mem_dc, old);
  ::DeleteObject(dib_bitmap);
  ::DeleteDC(mem_dc);
  ::ReleaseDC(nullptr, screen);
  if (pixels.empty()) return flutter::EncodableValue();
  flutter::EncodableMap out;
  PutMapValue(out, "width", static_cast<int64_t>(width));
  PutMapValue(out, "height", static_cast<int64_t>(height));
  PutMapValue(out, "left", static_cast<int64_t>(rc.left));
  PutMapValue(out, "top", static_cast<int64_t>(rc.top));
  out[flutter::EncodableValue("pixels")] =
      flutter::EncodableValue(std::move(pixels));
  return flutter::EncodableValue(std::move(out));
}

}  // namespace

void RegisterChannel(flutter::BinaryMessenger* messenger,
                     FlutterDesktopPluginRegistrarRef registrar) {
  if (messenger == nullptr || registrar == nullptr) return;
  if (g_channels.find(registrar) != g_channels.end()) return;
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        try {
          const auto* args =
              call.arguments() != nullptr
                  ? std::get_if<flutter::EncodableMap>(call.arguments())
                  : nullptr;
          if (call.method_name() == "show") {
            if (args == nullptr) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            result->Success(CreateOrUpdatePin(*args));
            return;
          }
          if (call.method_name() == "captureBgra") {
            if (args == nullptr) {
              result->Success(flutter::EncodableValue());
              return;
            }
            auto reply = CaptureBgra(*args);
            result->Success(std::move(reply));
            return;
          }
          if (call.method_name() == "registerHost") {
            flutter::EncodableMap ack;
            PutMapValue(ack, "ok", true);
            result->Success(flutter::EncodableValue(std::move(ack)));
            return;
          }
          if (call.method_name() == "bindRecord") {
            if (args == nullptr) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            const std::string* key = FindString(*args, "key");
            const std::string* pin_id = FindString(*args, "pinId");
            PinWindowState* state =
                key != nullptr ? FindByKey(*key) : nullptr;
            if (state == nullptr || state->hwnd == nullptr ||
                !::IsWindow(state->hwnd) || pin_id == nullptr ||
                !IsSafePinId(*pin_id)) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            state->pin_id = *pin_id;
            state->persist_state =
                FindBool(*args, "persistState", state->persist_state);
            if (const auto* p = FindString(*args, "pinPath")) {
              state->pin_path = *p;
            }
            UpdateWindowTitle(*state);
            result->Success(flutter::EncodableValue(true));
            return;
          }
          if (call.method_name() == "closePin") {
            const std::string* key =
                args != nullptr ? FindString(*args, "key") : nullptr;
            PinWindowState* state =
                key != nullptr ? FindByKey(*key) : nullptr;
            if (state != nullptr && state->hwnd != nullptr &&
                ::IsWindow(state->hwnd)) {
              state->persist_state = false;
              state->close_notified = true;
              ::DestroyWindow(state->hwnd);
            }
            result->Success(flutter::EncodableValue(true));
            return;
          }
          if (call.method_name() == "pinClosedAck") {
            const std::string* key =
                args != nullptr ? FindString(*args, "key") : nullptr;
            PinWindowState* state =
                key != nullptr ? FindByKey(*key) : nullptr;
            if (state != nullptr && state->hwnd != nullptr &&
                ::IsWindow(state->hwnd) && state->close_notified) {
              ::PostMessageW(state->hwnd, kPinCloseReadyMessage, 0, 0);
            }
            result->Success(flutter::EncodableValue(true));
            return;
          }
          if (call.method_name() == "notifyHostPinFailed") {
            if (args != nullptr) {
              const std::string* key = FindString(*args, "key");
              PinWindowState* pin_state =
                  key != nullptr ? FindByKey(*key) : nullptr;
              if (pin_state != nullptr && pin_state->hwnd != nullptr &&
                  ::IsWindow(pin_state->hwnd)) {
                pin_state->persist_state = false;
                pin_state->close_notified = true;
                ::DestroyWindow(pin_state->hwnd);
              }
            }
            result->Success(flutter::EncodableValue(true));
            return;
          }
          if (call.method_name() == "closeAll") {
            // The method is the restore-side barrier, not the tray's
            // user-visible "close all". Destroy without close events so the
            // records stay on disk for restorePins to reopen.
            CloseAllWindows(false);
            // Do not let startup/restore reuse the same pin records while a
            // previous close transaction is still waiting for its Dart ack.
            // Completing from WM_DESTROY guarantees that every old window has
            // been removed from g_pins before this MethodChannel call returns.
            if (g_pins.empty()) {
              result->Success(flutter::EncodableValue(true));
            } else {
              g_close_all_waiters.push_back(std::move(result));
            }
            return;
          }
          if (call.method_name() == "isPinAlive") {
            const std::string* key =
                args != nullptr ? FindString(*args, "key") : nullptr;
            PinWindowState* state =
                key != nullptr ? FindByKey(*key) : nullptr;
            // ClosePinWindow hides synchronously but waits for Dart to remove
            // the record before acknowledging destruction. A closing window
            // must already be reported dead so a concurrent asynchronous save
            // cannot resurrect its persisted record while acknowledgement is
            // still in flight.
            const bool alive =
                state != nullptr && state->hwnd != nullptr &&
                ::IsWindow(state->hwnd) != FALSE && !state->close_notified;
            flutter::EncodableMap map;
            PutMapValue(map, "alive", alive);
            if (alive) {
              PutMapValue(map, "pinId", state->pin_id);
              RECT rc{};
              ::GetWindowRect(state->hwnd, &rc);
              PutMapValue(map, "x", static_cast<int64_t>(rc.left));
              PutMapValue(map, "y", static_cast<int64_t>(rc.top));
              PutMapValue(map, "width",
                          static_cast<int64_t>(state->image_width));
              PutMapValue(map, "height",
                          static_cast<int64_t>(state->image_height));
              PutMapValue(map, "alwaysOnTop", state->always_on_top);
            }
            result->Success(flutter::EncodableValue(std::move(map)));
            return;
          }
          if (call.method_name() == "hasLivePin") {
            const std::string* pin_id =
                args != nullptr ? FindString(*args, "pinId") : nullptr;
            const std::string* excluding_key =
                args != nullptr ? FindString(*args, "excludingKey") : nullptr;
            bool found = false;
            if (pin_id != nullptr) {
              for (const auto& entry : g_pins) {
                const PinWindowState& state = *entry.second;
                if (excluding_key != nullptr &&
                    state.key == *excluding_key) {
                  continue;
                }
                if (state.pin_id == *pin_id && state.hwnd != nullptr &&
                    ::IsWindow(state.hwnd) && !state.close_notified) {
                  found = true;
                  break;
                }
              }
            }
            result->Success(flutter::EncodableValue(found));
            return;
          }
          if (call.method_name() == "refreshPins") {
            const std::string* pin_id =
                args != nullptr ? FindString(*args, "pinId") : nullptr;
            std::vector<PinWindowState*> targets;
            for (auto& entry : g_pins) {
              if (pin_id != nullptr && !pin_id->empty() &&
                  entry.second->pin_id != *pin_id) {
                continue;
              }
              targets.push_back(entry.second.get());
            }
            int updated = 0;
            for (PinWindowState* target : targets) {
              if (target->hwnd != nullptr && ::IsWindow(target->hwnd)) {
                if (ReloadFromDisk(*target, true)) ++updated;
              }
            }
            result->Success(flutter::EncodableValue(updated));
            return;
          }
          result->NotImplemented();
        } catch (...) {
          result->Error("native_pin_error", "native pin call failed");
        }
      });
  FlutterDesktopPluginRegistrarSetDestructionHandler(registrar,
                                                     &OnEngineDestroyed);
  g_channels.emplace(registrar, ChannelEntry{std::move(channel)});
}

void RegisterHostChannel(flutter::BinaryMessenger* messenger,
                         FlutterDesktopPluginRegistrarRef registrar) {
  if (messenger == nullptr || registrar == nullptr) return;
  // The tray app may destroy and recreate its primary engine while child
  // engines keep the process alive. A fresh host registration reopens the
  // close/state event path; otherwise Shutdown's sticky flag would suppress
  // every event for the lifetime of the process.
  g_shutting_down = false;
  RegisterChannel(messenger, registrar);
  const auto it = g_channels.find(registrar);
  if (it != g_channels.end()) {
    g_host_channel = it->second.channel.get();
  }
}

void Shutdown() {
  g_shutting_down = true;
  g_close_all_waiters.clear();
  CloseAllWindows(false);
  g_host_channel = nullptr;
  g_channels.clear();
  if (g_gdiplus_token != 0) {
    Gdiplus::GdiplusShutdown(g_gdiplus_token);
    g_gdiplus_token = 0;
  }
}

}  // namespace native_pin
