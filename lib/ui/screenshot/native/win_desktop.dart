import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:win32/win32.dart';

import 'region_candidates.dart';

export 'region_candidates.dart'
    show
        RegionCandidateSet,
        mergeCandidateStacks,
        mergeNestedCandidateChain,
        parseCandidatesReply,
        parseRefineReply,
        remapPreferredIndex;

const MethodChannel _screenshotUiaChannel = MethodChannel(
  'local_transfer/screenshot_uia',
);

const MethodChannel _overlayKeyChannel = MethodChannel(
  'local_transfer/screenshot_overlay_key',
);

typedef _SetInlineTextModeNative = Int32 Function(
  Int32 enabled,
  Int64 rootHwnd,
);
typedef _SetInlineTextModeDart = int Function(int enabled, int rootHwnd);

final _SetInlineTextModeDart? _setInlineTextModeNativeFn = () {
  if (!Platform.isWindows) return null;
  try {
    return DynamicLibrary.process()
        .lookupFunction<_SetInlineTextModeNative, _SetInlineTextModeDart>(
          'LocalTransferSetInlineTextMode',
        );
  } on Object {
    // 非 Windows 测试进程或旧宿主未导出该符号时返回 null，回退通道同步。
    return null;
  }
}();

typedef _IsInlineImeComposingNative = Int32 Function(Int64 rootHwnd);
typedef _IsInlineImeComposingDart = int Function(int rootHwnd);

final _IsInlineImeComposingDart? _isInlineImeComposingNativeFn = () {
  if (!Platform.isWindows) return null;
  try {
    return DynamicLibrary.process()
        .lookupFunction<_IsInlineImeComposingNative, _IsInlineImeComposingDart>(
          'LocalTransferIsInlineImeComposing',
        );
  } on Object {
    return null;
  }
}();

/// 同步开关遮罩窗口的原生「内联文字直通模式」（纳秒级直接写原生原子标志，
/// 不走异步 MethodChannel 队列）。
///
/// 返回 true 表示原生已同步生效：开启期间普通字符/方向键/Esc 与 IME 组合键
/// 直接放行给 Flutter/输入法；非组合态物理 Enter 由原生在 `WM_KEYDOWN` 时刻按
/// `GetKeyState` 快照经 `keyDown` 精确派发 `enter`/`shift+enter`/`ctrl+enter`
/// 并消费 `WM_KEYDOWN`（防止快松修饰键误判与 `WM_CHAR` 重复换行），因此可以
/// 立即把键盘焦点交给内联输入框而不用担心首字母/拼音首键被吞。
/// 返回 false 表示 FFI 不可用或拒绝句柄（如测试环境或非 Windows），调用方回退通道同步。
bool setNativeInlineTextMode(bool enabled, {int rootHwnd = 0}) {
  if (enabled && rootHwnd <= 0) return false;
  final fn = _setInlineTextModeNativeFn;
  if (fn == null) return false;
  try {
    return fn(enabled ? 1 : 0, enabled ? rootHwnd : 0) == 1;
  } on Object {
    return false;
  }
}

/// 查询原生 IMM 是否存在非空拼音组合串（`ImmGetCompositionStringW`）。
/// 用于内联输入框里 Flutter `TextEditingValue.composing` 尚未同步更新时，
/// 防止把输入法用来确认候选/取消组合的 `Enter`/`Esc` 当成文字提交或退出。
/// 非 Windows 或 FFI 未导出时返回 false。
bool isNativeInlineImeComposing() {
  final fn = _isInlineImeComposingNativeFn;
  if (fn == null) return false;
  try {
    // root_hwnd<=0 时原生内部退回当前进程前台/焦点窗口组合串查询；生产由
    // CaptureOverlay 传入 _selfHwnd，见 isInlineImeComposingForWindow。
    return fn(0) != 0;
  } on Object {
    return false;
  }
}

/// 带遮罩根句柄的 IMM 组合串查询（生产内联使用，句柄未就绪时退回 [isNativeInlineImeComposing]）。
bool isInlineImeComposingForWindow(int rootHwnd) {
  final fn = _isInlineImeComposingNativeFn;
  if (fn == null) return false;
  try {
    return fn(rootHwnd > 0 ? rootHwnd : 0) != 0;
  } on Object {
    return false;
  }
}

/// 通过原生样式（去掉 `WS_THICKFRAME`/`WS_MAXIMIZEBOX`/`WS_MINIMIZEBOX`）
/// 把窗口配置为不可调整大小（标题栏与四周由 `windowManager.setAsFrameless()`
/// 负责隐藏）。
///
/// 不调用 `windowManager.setResizable(false)`：`window_manager` 0.5.2 在
/// `is_resizable_ == false` 时对顶层 `WM_NCHITTEST` 返回 `HTNOWHERE`。
/// 原生调用不可用、超时（例如测试未挂载通道）时返回 false，绝不阻塞初始化。
Future<bool> configureNativeNonResizableWindow(int hwnd) async {
  if (!Platform.isWindows) return false;
  try {
    final ok = await _overlayKeyChannel
        .invokeMethod<bool>('configureNonResizableWindow', <String, Object?>{
          'hwnd': hwnd,
        })
        .timeout(const Duration(milliseconds: 500));
    return ok ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  } on TimeoutException {
    return false;
  }
}

/// 设置窗口是否从屏幕截图（GDI `BitBlt` 等）中排除。
///
/// `WDA_EXCLUDEFROMCAPTURE`（Windows 10 2004+）让遮罩在屏幕上保持可见的同时，
/// 截屏接口抓不到遮罩本身，因此抓图不再需要先 `hide()` 再 `show()` 遮罩，
/// 消除选框先消失再出现的闪烁。老系统不支持时返回 false，调用方回退隐藏抓图。
bool setWindowCaptureExclusion(int hwnd, bool excluded) {
  if (!Platform.isWindows) return false;
  if (hwnd <= 0) return false;
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return false;
  try {
    return SetWindowDisplayAffinity(
      handle,
      excluded ? WDA_EXCLUDEFROMCAPTURE : WDA_NONE,
    ).value;
  } on WindowsException {
    return false;
  }
}

/// The Win32 facts the screenshot feature needs and no plugin offers.
///
/// Everything here is Windows-only by construction: the whole feature is, so
/// the callers live behind the same platform check the rest of the desktop
/// code uses. Coordinates are **physical pixels** throughout — Win32 speaks
/// physical pixels, and the Dart side converts to and from Flutter's logical
/// ones exactly once, at the window boundary.
///
/// The pieces, and why each is here rather than in a package:
///
/// * [virtualScreen] — `GetSystemMetrics`, which reports the union of every
///   monitor, including the ones left of or above the primary.
/// * [topLevelWindows] / [windowAtPoint] — `EnumWindows` Z-order and the
///   visibility/cloak checks that turn a raw handle list into "windows a
///   person could mean", skipping this overlay's own HWND.
/// * [captureRect] / [captureWindow] — GDI `BitBlt` and `PrintWindow`, the
///   two calls that turn screen or window pixels into a bitmap.
///   `PrintWindow` is what makes window-mode capture work on an *occluded*
///   window, which copying the window's screen rect cannot do.
/// * [copyToClipboard] — `CF_DIB`, the clipboard format every Windows app
///   that pastes images actually reads; Flutter's `Clipboard` carries text
///   only.
/// * [setClickThrough] — `WS_EX_TRANSPARENT`, the one style a pinned image
///   needs that `window_manager` does not expose.

/// Whether this process is running on Windows, where all of this applies.
bool get isWindowsDesktop => Platform.isWindows;

/// The handler the window-enumeration trampoline delegates to.
///
/// `Pointer.fromFunction` only accepts a *static* Dart function — a closure
/// capturing state cannot cross into native code — so the two enumerations
/// below share one top-level trampoline and differ only in the handler they
/// install for the duration of the call. Single-threaded by construction:
/// the UI thread is the only caller and `EnumWindows` is synchronous.
bool Function(HWND hwnd)? _enumHandler;

int _enumWindowsProc(Pointer hwnd, int lparam) {
  final handler = _enumHandler;
  if (handler == null) return TRUE;
  try {
    return handler(HWND(hwnd)) ? TRUE : FALSE;
  } on Object {
    // 绝不让 Dart 异常穿出 EnumWindows 原生回调帧（例如窗口销毁途中
    // DwmGetWindowAttribute 抛 WindowsException）。
    return TRUE;
  }
}

/// Runs [handler] over every top-level window via `EnumWindows`.
void _enumWindows(bool Function(HWND hwnd) handler) {
  _enumHandler = handler;
  try {
    EnumWindows(
      Pointer.fromFunction<WNDENUMPROC>(_enumWindowsProc, TRUE),
      LPARAM(0),
    );
  } finally {
    _enumHandler = null;
  }
}

/// The union of all monitors, in physical pixels; the origin can be
/// negative when a monitor sits left of or above the primary.
Rect virtualScreen() {
  return Rect.fromLTWH(
    GetSystemMetrics(SM_XVIRTUALSCREEN).toDouble(),
    GetSystemMetrics(SM_YVIRTUALSCREEN).toDouble(),
    GetSystemMetrics(SM_CXVIRTUALSCREEN).toDouble(),
    GetSystemMetrics(SM_CYVIRTUALSCREEN).toDouble(),
  );
}

/// The cursor's position in physical pixels.
Offset cursorPosition() {
  final point = calloc<POINT>();
  try {
    if (!GetCursorPos(point).value) return Offset.zero;
    return Offset(point.ref.x.toDouble(), point.ref.y.toDouble());
  } finally {
    calloc.free(point);
  }
}

/// A top-level window another application owns.
final class ForeignWindow {
  const ForeignWindow({
    required this.hwnd,
    required this.title,
    required this.bounds,
    required this.processId,
  });

  /// The window handle, as an int because Dart has no HWND type.
  final int hwnd;

  /// 始终为空字符串：热路径禁止跨进程 GetWindowText 防止目标挂起阻塞 UI。
  final String title;

  /// The window's frame bounds in physical pixels.
  final Rect bounds;

  /// The process that owns it, so our own windows can be excluded.
  final int processId;
}

/// Every visible top-level window on the desktop that is not ours.
///
/// The filters are the difference between "windows" and "noise": invisible
/// windows, cloaked UWP hosts, tool windows, click-through transparent
/// windows, disabled windows, and this process's own windows — the overlay
/// itself must never be a capture candidate, or it would screenshot itself.
List<ForeignWindow> topLevelWindows() {
  final self = GetCurrentProcessId();
  final found = <ForeignWindow>[];
  final procId = calloc<Uint32>();
  try {
    _enumWindows((handle) {
      if (!IsWindowVisible(handle)) return true;
      if (_isCloaked(handle)) return true;
      if (_isExcludedByStyle(handle)) return true;
      if (IsIconic(handle)) return true;
      GetWindowThreadProcessId(handle, procId);
      if (procId.value == self) return true;
      final candidate = _describe(handle, procId.value);
      if (candidate != null) found.add(candidate);
      return true;
    });
  } finally {
    calloc.free(procId);
  }
  return found;
}

/// Z-order 在 [point] 下的最上层窗口。
///
/// 全屏遮罩本身是置顶窗口，若直接用 `WindowFromPoint` 只会命中遮罩自己，再按
/// 同进程排除后又返回 null。这里改按 `EnumWindows` 的 Z 序遍历候选窗口，跳过
/// 本进程的窗口。
ForeignWindow? windowAtPoint(Offset point) {
  if (!point.isFinite) return null;
  final self = GetCurrentProcessId();
  final procId = calloc<Uint32>();
  ForeignWindow? hit;
  try {
    _enumWindows((handle) {
      if (!IsWindowVisible(handle)) return true;
      if (_isCloaked(handle)) return true;
      if (_isExcludedByStyle(handle)) return true;
      if (IsIconic(handle)) return true;
      GetWindowThreadProcessId(handle, procId);
      if (procId.value == self) return true;
      final rect = calloc<RECT>();
      try {
        final bounds = _windowBounds(handle, rect);
        if (bounds != null && bounds.contains(point)) {
          hit = ForeignWindow(
            hwnd: handle.address,
            title: '',
            bounds: bounds,
            processId: procId.value,
          );
          return false; // 找到 Z-order 最上层命中窗口即停止枚举，不读任何标题
        }
      } finally {
        calloc.free(rect);
      }
      return true;
    });
  } finally {
    calloc.free(procId);
  }
  return hit;
}

/// 鼠标位置 [point]（物理像素）下最适合截取的组件或窗口矩形。
///
/// 优先通过原生 UI Automation 找最内层的可见组件边界（例如按钮、输入框、
/// 面板）；该应用不支持组件级识别时由原生层回退为所在窗口边界。
///
/// 返回与异常约定：
/// * UIA 正常返回有效矩形时返回该矩形；
/// * UIA 正常返回 `null` 或返回非法尺寸时（确实没找到组件，或命中区域没有
///   可用窗口），回退到 Dart 层的 Z-order 窗口边界（`windowAtPoint`）；
/// * 通道抛出 `PlatformException`（例如并发槽已满时的 `UIA_BUSY`、线程创建
///   失败的 `UIA_THREAD_FAILED` 或通道错误）时会**向上原样抛出异常**，
///   绝不吞掉异常回退窗口边界。这样调用方（遮罩 `_queryAutoRegion`）能区分
///   「确认无组件」与「忙/失败」，避免用过期的窗口兜底覆盖更精确的在途结果。
///
/// 本函数不内部创建超时 Timer，超时时长与计时器生命周期由调用方（遮罩
/// State）统一管理并在隐藏/销毁时立即取消。
Future<Rect?> regionAtPoint(Offset point) async {
  final result = await _screenshotUiaChannel.invokeMethod<List<dynamic>>(
    'regionAt',
    [point.dx, point.dy],
  );
  if (result != null && result.length == 4) {
    final values = <double>[];
    var allNumeric = true;
    for (final item in result) {
      if (item is! num) {
        allNumeric = false;
        break;
      }
      values.add(item.toDouble());
    }
    if (allNumeric) {
      final rect = Rect.fromLTRB(values[0], values[1], values[2], values[3]);
      if (rect.isFinite && rect.width >= 4 && rect.height >= 4) return rect;
    }
  }
  return windowAtPoint(point)?.bounds;
}

/// 同步 Win32 快路径获取 [point]（物理像素）处从小到大的嵌套候选边界链。
///
/// 原生端在 UI 线程用 Win32 沿 HWND 子链解析，毫秒级返回，不做跨进程 UIA；
/// 返回的 `rects` 第 0 个是包含 [point] 的最小候选，最后一个通常是顶层窗口
/// 可视外框。通道不可用或抛 `PlatformException` / `MissingPluginException`
/// 时才回退到 `windowAtPoint` 单窗口边界，绝不走全量慢枚举作为常态路径。
Future<RegionCandidateSet> regionCandidatesAtPoint(Offset point) async {
  if (!Platform.isWindows) {
    return RegionCandidateSet(rects: const [], queryPoint: point);
  }
  try {
    final reply = await _screenshotUiaChannel.invokeMethod<Object?>(
      'candidatesAt',
      [point.dx, point.dy],
    );
    if (reply != null) {
      final parsed = parseCandidatesReply(reply, point);
      var chain = mergeNestedCandidateChain(parsed.rects, point);
      final wb = parsed.windowBounds;
      if (chain.isEmpty && wb != null && wb.contains(point)) {
        chain = mergeNestedCandidateChain([wb], point);
      }
      if (chain.isNotEmpty || parsed.windowHwnd != 0) {
        return RegionCandidateSet(
          rects: List<Rect>.unmodifiable(chain),
          queryPoint: point,
          windowHwnd: parsed.windowHwnd,
          windowBounds: parsed.windowBounds,
          preferredIndex: remapPreferredIndex(
            parsed.rects,
            chain,
            parsed.preferredIndex,
          ),
        );
      }
    }
  } on PlatformException {
    // 通道不可用（旧原生层未实现 candidatesAt 等）时回退窗口边界。
  } on MissingPluginException {
    // 测试或未注册原生插件环境回退窗口边界。
  }

  try {
    final window = windowAtPoint(point);
    if (window != null) {
      final chain = mergeNestedCandidateChain([window.bounds], point);
      return RegionCandidateSet(
        rects: List<Rect>.unmodifiable(chain),
        queryPoint: point,
        windowHwnd: window.hwnd,
        windowBounds: window.bounds,
      );
    }
  } on Object {
    // 枚举窗口也失败时安静返回空候选。
  }
  return RegionCandidateSet(rects: const [], queryPoint: point);
}

/// 常驻 UIA Worker 精化 [point]（物理像素）处的候选边界链。
///
/// 原生端始终以 `Success` 返回 `'queryId'` 与 `'candidates'`；这里仅做本地
/// 规范化，任何异常（超时熔断由原生转空列表、通道异常等）都返回空 `rects`，
/// 绝不向外抛出，保证 hover 链路安静降级。[queryId] 由调用方递增传入。
Future<RegionCandidateSet> refineRegionCandidates(
  Offset point,
  int topHwnd,
  int queryId,
) async {
  if (!Platform.isWindows) {
    return RegionCandidateSet(
      rects: const [],
      queryPoint: point,
      windowHwnd: topHwnd,
    );
  }
  try {
    final reply = await _screenshotUiaChannel.invokeMethod<Object?>(
      'refineAt',
      [point.dx, point.dy, topHwnd, queryId],
    );
    final parsed = parseRefineReply(reply, point);
    final chain = mergeNestedCandidateChain(parsed.rects, point);
    return RegionCandidateSet(
      rects: List<Rect>.unmodifiable(chain),
      queryPoint: point,
      windowHwnd: topHwnd,
      preferredIndex: remapPreferredIndex(
        parsed.rects,
        chain,
        parsed.preferredIndex,
      ),
    );
  } on Object {
    return RegionCandidateSet(
      rects: const [],
      queryPoint: point,
      windowHwnd: topHwnd,
    );
  }
}

/// 禁用窗口的 DWM 过渡动画，避免遮罩淡入/淡出污染屏幕像素。
void disableWindowTransitions(int hwnd) {
  final value = calloc<Uint32>()..value = 1;
  try {
    try {
      DwmSetWindowAttribute(
        _hwnd(hwnd),
        DWMWA_TRANSITIONS_FORCEDISABLED,
        value.cast(),
        sizeOf<DWORD>(),
      );
    } on WindowsException {
      // 老版本 DWM 不支持该属性时退化为隐藏后等待合成。
    }
  } finally {
    calloc.free(value);
  }
}

/// 等待桌面合成器完成当前帧，确保隐藏遮罩不再残留在像素里。
void flushDesktopComposition() {
  try {
    DwmFlush();
  } on WindowsException {
    // DWM 暂不可用时由调用方的短暂延时兜底。
  }
}

/// 同步隐藏当前窗口，避免 `window_manager.hide()` 的异步通道与动画延迟。
void hideWindowImmediately(int hwnd) {
  ShowWindow(_hwnd(hwnd), SW_HIDE);
}

/// 读取 [handle] 的可视外框构造 [ForeignWindow]（无有效外框返回 null）。
/// 标题恒为空字符串：热路径禁止跨进程 GetWindowText，防止目标进程挂起阻塞截图 UI。
ForeignWindow? _describe(HWND handle, int processId) {
  final rect = calloc<RECT>();
  try {
    final bounds = _windowBounds(handle, rect);
    if (bounds == null) return null;
    return ForeignWindow(
      hwnd: handle.address,
      // 不在主线程热路径同步读取跨进程窗口标题：GetWindowText/WM_GETTEXT 遇到
      // 挂起进程会阻塞 UI 线程，而截图识别/抓图从不使用标题。
      title: '',
      bounds: bounds,
      processId: processId,
    );
  } finally {
    calloc.free(rect);
  }
}

/// Whether [hwnd] is cloaked — the state UWP apps and some suspended
/// windows sit in, where they are "visible" but draw nothing.
bool _isCloaked(HWND hwnd) {
  final value = calloc<DWORD>();
  try {
    DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, value.cast(), sizeOf<DWORD>());
    return value.value != 0;
  } on WindowsException {
    // 窗口销毁或 DWM 查询瞬时失败时按非 cloaked 处理。
    return false;
  } finally {
    calloc.free(value);
  }
}

/// Whether [hwnd]'s styles exclude it from capture: tool windows, transparent
/// (click-through) surfaces and disabled windows, matching the native UIA
/// channel's `FindTopWindowProc` filters.
bool _isExcludedByStyle(HWND hwnd) {
  final exStyle = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
  if (!exStyle.error.isError) {
    if ((exStyle.value & WS_EX_TOOLWINDOW) != 0 ||
        (exStyle.value & WS_EX_TRANSPARENT) != 0) {
      return true;
    }
  }
  final style = GetWindowLongPtr(hwnd, GWL_STYLE);
  if (!style.error.isError && (style.value & WS_DISABLED) != 0) {
    return true;
  }
  return false;
}

/// The pixels of [rect] — a physical-pixel screen rectangle — as PNG bytes.
///
/// `BitBlt` from the screen DC is the oldest capture there is and still the
/// right one for a region: it returns exactly what is composited on screen,
/// at whatever DPI the monitor runs.
Uint8List? captureRect(Rect rect) {
  final width = rect.width.round();
  final height = rect.height.round();
  if (width <= 0 || height <= 0) return null;
  final screen = GetDC(null);
  if (screen.address == 0) return null;
  try {
    final memory = CreateCompatibleDC(screen);
    if (memory.address == 0) return null;
    try {
      final bitmap = CreateCompatibleBitmap(screen, width, height);
      if (bitmap.address == 0) return null;
      final old = SelectObject(memory, HGDIOBJ(bitmap));
      if (old.address == 0) {
        DeleteObject(HGDIOBJ(bitmap));
        return null;
      }
      try {
        final copied = BitBlt(
          memory,
          0,
          0,
          width,
          height,
          screen,
          rect.left.round(),
          rect.top.round(),
          SRCCOPY,
        );
        if (!copied.value) return null;
        return _bitmapToPng(memory, bitmap, width, height);
      } finally {
        SelectObject(memory, old);
        DeleteObject(HGDIOBJ(bitmap));
      }
    } finally {
      DeleteDC(memory);
    }
  } finally {
    ReleaseDC(null, screen);
  }
}

Uint8List? _captureRectEntry(Rect rect) => captureRect(rect);

/// 在 worker isolate 执行屏幕区域抓图与 PNG 编码，避免大图编码阻塞遮罩过渡帧。
Future<Uint8List?> captureRectAsync(Rect rect) async {
  if (rect.width < 1 || rect.height < 1) return null;
  try {
    return await Isolate.run(() => _captureRectEntry(rect));
  } on Object {
    return captureRect(rect);
  }
}

/// The pixels of the window [hwnd], as PNG bytes.
///
/// `PrintWindow` asks the window to paint itself into our bitmap rather than
/// copying what is on screen — which is what makes an *occluded* window
/// capturable, and why window mode does not just take the window's screen
/// rect. `PW_RENDERFULLCONTENT` (2) is the flag modern apps need to include
/// their DirectComposition content; without it `PrintWindow` returns black
/// for everything drawn that way, which on Windows 10+ is most apps.
///
/// 注意：`PrintWindow` 是同步跨进程调用，窗口未响应时可能阻塞当前 isolate。
/// 在 UI isolate 中请改用 [captureWindowSafe]。
Uint8List? captureWindow(int hwnd) {
  const renderFullContent = 2; // PW_RENDERFULLCONTENT
  final rect = calloc<RECT>();
  try {
    final handle = _hwnd(hwnd);
    if (!IsWindow(handle)) return null;
    final bounds = _windowBounds(handle, rect);
    if (bounds == null) return null;
    if (IsHungAppWindow(handle)) {
      return captureRect(bounds);
    }
    final width = rect.ref.right - rect.ref.left;
    final height = rect.ref.bottom - rect.ref.top;
    if (width <= 0 || height <= 0) return null;
    final screen = GetDC(null);
    if (screen.address == 0) return null;
    try {
      final memory = CreateCompatibleDC(screen);
      if (memory.address == 0) return null;
      try {
        final bitmap = CreateCompatibleBitmap(screen, width, height);
        if (bitmap.address == 0) return null;
        final old = SelectObject(memory, HGDIOBJ(bitmap));
        if (old.address == 0) {
          DeleteObject(HGDIOBJ(bitmap));
          return null;
        }
        try {
          final painted = PrintWindow(
            handle,
            memory,
            PRINT_WINDOW_FLAGS(renderFullContent),
          );
          if (painted) {
            final png = _bitmapToPng(memory, bitmap, width, height);
            if (png != null) return png;
          }
        } finally {
          SelectObject(memory, old);
          DeleteObject(HGDIOBJ(bitmap));
        }
      } finally {
        DeleteDC(memory);
      }
    } finally {
      ReleaseDC(null, screen);
    }
    // `PrintWindow` 失败或返回空图像时，回退抓取屏幕上该窗口所在区域。
    return captureRect(bounds);
  } finally {
    calloc.free(rect);
  }
}

Rect? _windowBounds(HWND handle, Pointer<RECT> rect) {
  // DWMWA_EXTENDED_FRAME_BOUNDS excludes the invisible DWM shadow border so
  // window-mode bounds match native UIA window bounds.
  try {
    DwmGetWindowAttribute(
      handle,
      DWMWA_EXTENDED_FRAME_BOUNDS,
      rect.cast(),
      sizeOf<RECT>(),
    );
    final dwmWidth = rect.ref.right - rect.ref.left;
    final dwmHeight = rect.ref.bottom - rect.ref.top;
    if (dwmWidth > 0 && dwmHeight > 0) {
      return Rect.fromLTWH(
        rect.ref.left.toDouble(),
        rect.ref.top.toDouble(),
        dwmWidth.toDouble(),
        dwmHeight.toDouble(),
      );
    }
  } on WindowsException {
    // Fall back to GetWindowRect below.
  }
  if (!GetWindowRect(handle, rect).value) return null;
  final width = rect.ref.right - rect.ref.left;
  final height = rect.ref.bottom - rect.ref.top;
  if (width <= 0 || height <= 0) return null;
  return Rect.fromLTWH(
    rect.ref.left.toDouble(),
    rect.ref.top.toDouble(),
    width.toDouble(),
    height.toDouble(),
  );
}

/// 安全地抓取窗口 [hwnd]，保证 UI isolate 不被无响应窗口卡死。
///
/// `PrintWindow` 会同步向目标窗口发送绘制消息：若目标进程消息泵卡死，
/// 在 UI isolate 直接调用 `PrintWindow`（甚至 `Future.timeout` 包裹同步
/// 调用）都无法解除阻塞。因此这里：
///
/// 1. 在主 isolate 先用微秒级的 `IsWindow` / `IsHungAppWindow` 快速预检；
///    窗口已销毁或已被系统标记为挂起时直接跳过 `PrintWindow`。
/// 2. 否则通过 [Isolate.run] 在独立 worker isolate 执行 [captureWindow]
///    （内部只做 Win32 FFI 与纯 Dart `image` PNG 编码，不依赖 `windowManager`
///    或 `dart:ui` 平台通道，可在任意 isolate 运行）。
/// 3. 若 worker 超过 [timeout] 未返回或返回 `null`，主 isolate 立即回退
///    `captureRect` 抓取 [fallbackBounds]（未传入时读取窗口当前屏幕矩形）。
///    注意 `Isolate.run` 超时不取消底层 worker：极少数卡死场景下该 worker
///    isolate 会残留至 `PrintWindow` 自行返回，但不会阻塞 UI。
Future<Uint8List?> captureWindowSafe(
  int hwnd, {
  Rect? fallbackBounds,
  Duration timeout = const Duration(milliseconds: 500),
}) async {
  final handle = _hwnd(hwnd);
  Rect? resolveFallbackBounds() {
    if (fallbackBounds != null && !fallbackBounds.isEmpty) {
      return fallbackBounds;
    }
    if (!IsWindow(handle)) return null;
    final rect = calloc<RECT>();
    try {
      return _windowBounds(handle, rect);
    } finally {
      calloc.free(rect);
    }
  }

  Uint8List? fallback() {
    final bounds = resolveFallbackBounds();
    if (bounds == null || bounds.width <= 0 || bounds.height <= 0) return null;
    return captureRect(bounds);
  }

  if (!IsWindow(handle) || IsHungAppWindow(handle)) {
    return fallback();
  }

  try {
    final png = await Isolate.run<Uint8List?>(() => captureWindow(hwnd))
        .timeout(timeout, onTimeout: () => null);
    return png ?? fallback();
  } on Object {
    return fallback();
  }
}

/// Reads a 32-bit top-down DIB out of [bitmap] and encodes it as PNG.
Uint8List? _bitmapToPng(HDC memory, HBITMAP bitmap, int width, int height) {
  // A negative height asks for a top-down DIB, which is the row order every
  // decoder expects; bottom-up would need a flip per row.
  final header = calloc<BITMAPINFOHEADER>();
  header.ref.biSize = sizeOf<BITMAPINFOHEADER>();
  header.ref.biWidth = width;
  header.ref.biHeight = -height;
  header.ref.biPlanes = 1;
  header.ref.biBitCount = 32;
  header.ref.biCompression = BI_RGB;
  final pixels = calloc<Uint8>(width * height * 4);
  try {
    // BITMAPINFO is BITMAPINFOHEADER followed by a colour table GetDIBits
    // will not consult for a 32-bit image; the header's own allocation is
    // large enough to point at as one.
    final lines = GetDIBits(
      memory,
      bitmap,
      0,
      height,
      pixels,
      header.cast<BITMAPINFO>(),
      DIB_RGB_COLORS,
    );
    if (lines == 0) return null;
    // GDI hands back BGRA and leaves alpha undefined — usually zero, which
    // would make every pixel transparent. Build the RGRA buffer by hand so
    // both corrections happen in one pass.
    final bgra = pixels.asTypedList(width * height * 4);
    final rgba = Uint8List(width * height * 4);
    for (var i = 0; i < width * height; i++) {
      final src = i * 4;
      final dst = i * 4;
      rgba[dst] = bgra[src + 2];
      rgba[dst + 1] = bgra[src + 1];
      rgba[dst + 2] = bgra[src];
      rgba[dst + 3] = 0xFF;
    }
    final image = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    return Uint8List.fromList(img.encodePng(image));
  } finally {
    calloc.free(pixels);
    calloc.free(header);
  }
}

/// Builds a bottom-up 32-bit `CF_DIB` byte buffer from PNG bytes.
///
/// Pure Dart and free of Win32 handles so it can run inside [Isolate.run]
/// without blocking the UI isolate. Uses bulk row copies instead of per-pixel
/// `getPixel` calls.
@visibleForTesting
Uint8List? encodeDibForClipboard(List<int> png) {
  final decoded = img.decodePng(Uint8List.fromList(png));
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    return null;
  }
  final width = decoded.width;
  final height = decoded.height;
  final source = decoded.numChannels == 4 && decoded.format == img.Format.uint8
      ? decoded
      : decoded.convert(numChannels: 4, format: img.Format.uint8, alpha: 255);
  final rgba = source.toUint8List();
  final rowBytes = width * 4;
  final rowSize = (rowBytes + 3) & ~3;
  final pixelBytes = rowSize * height;
  final dib = Uint8List(40 + pixelBytes);
  final view = ByteData.sublistView(dib);
  view.setUint32(0, 40, Endian.little); // biSize
  view.setInt32(4, width, Endian.little);
  view.setInt32(8, height, Endian.little); // positive: bottom-up
  view.setUint16(12, 1, Endian.little); // biPlanes
  view.setUint16(14, 32, Endian.little); // biBitCount
  view.setUint32(16, 0, Endian.little); // BI_RGB
  view.setUint32(20, pixelBytes, Endian.little); // biSizeImage

  // DIB rows are bottom-up BGRA with alpha forced opaque.
  for (var y = 0; y < height; y++) {
    var src = y * rowBytes;
    var dst = 40 + (height - 1 - y) * rowSize;
    final rowEnd = dst + rowBytes;
    while (dst < rowEnd) {
      dib[dst] = rgba[src + 2];
      dib[dst + 1] = rgba[src + 1];
      dib[dst + 2] = rgba[src];
      dib[dst + 3] = 0xFF;
      src += 4;
      dst += 4;
    }
  }
  return dib;
}

Uint8List? _encodeDibEntry(Uint8List png) => encodeDibForClipboard(png);

/// Writes the image in [png] to the clipboard asynchronously.
///
/// PNG decoding and `CF_DIB` packing run in a worker isolate via [Isolate.run]
/// so a multi-megapixel screenshot never stalls the overlay's frozen preview
/// frame on the UI isolate. Only `OpenClipboard`/`SetClipboardData` run on the
/// calling thread.
Future<bool> copyToClipboardAsync(Uint8List png) async {
  try {
    final dib = await Isolate.run(() => _encodeDibEntry(png));
    if (dib == null) return false;
    return _writeDibToClipboard(dib);
  } on Object {
    return false;
  }
}

/// Synchronous clipboard write kept for non-overlay callers (history/pin
/// menus, where no full-screen frozen preview frame is being presented).
bool copyToClipboard(Uint8List png) {
  final dib = encodeDibForClipboard(png);
  if (dib == null) return false;
  return _writeDibToClipboard(dib);
}

bool _writeDibToClipboard(Uint8List view) {
  final length = view.lengthInBytes;
  final dib = calloc<Uint8>(length);
  try {
    dib.asTypedList(length).setAll(0, view);
    var clipboardOpened = false;
    // 其他进程瞬时占用剪贴板（如监听剪贴板的工具）很常见，最多重试 4 次。
    for (var attempt = 0; attempt < 4; attempt++) {
      if (OpenClipboard(null).value) {
        clipboardOpened = true;
        break;
      }
      if (attempt < 3) Sleep(25);
    }
    if (!clipboardOpened) return false;
    try {
      if (!EmptyClipboard().value) return false;
      final allocated = GlobalAlloc(GMEM_MOVEABLE, length);
      if (!allocated.value.isValid) return false;
      final locked = GlobalLock(allocated.value);
      if (locked.value.address == 0) {
        GlobalFree(allocated.value);
        return false;
      }
      try {
        locked.value.cast<Uint8>().asTypedList(length).setAll(0, view);
      } finally {
        GlobalUnlock(allocated.value);
      }
      final placed = SetClipboardData(CF_DIB, HANDLE(allocated.value));
      if (!placed.value.isValid) {
        GlobalFree(allocated.value);
        return false;
      }
      return true;
    } finally {
      CloseClipboard();
    }
  } finally {
    calloc.free(dib);
  }
}

/// Closes a screenshot child window by posting `WM_CLOSE` on the Win32
/// thread's message queue after clearing `preventClose`.
///
/// Never call `windowManager.destroy()` from a child window: `window_manager`
/// implements it as `PostQuitMessage(0)`, which quits the shared Win32 main
/// thread loop and terminates the whole app. `WM_CLOSE` goes through
/// `DefWindowProc` → `DestroyWindow` → `FlutterWindow::OnDestroy`, cleanly
/// tearing down only this child engine and removing its `getAll` entry.
/// (`windowManager.close()` posts `WM_SYSCOMMAND/SC_CLOSE` and is used as the
/// fallback when `PostMessage` fails, e.g. fake handles in widget tests.)
Future<void> closeScreenshotChildWindow() async {
  try {
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(false);
  } on Object {
    // Channel teardown already in progress; still post WM_CLOSE below.
  }
  if (!Platform.isWindows) {
    try {
      await windowManager.close();
    } on Object {
      // Already closed.
    }
    return;
  }
  try {
    final id = await windowManager.getId();
    if (id <= 0) return;
    final handle = _hwnd(id);
    final root = GetAncestor(handle, GA_ROOT);
    final target = root.address != 0 ? root : handle;
    final posted = PostMessage(target, WM_CLOSE, WPARAM(0), LPARAM(0));
    if (posted.value) return;
  } on Object {
    // Fall through to windowManager.close() below.
  }
  try {
    await windowManager.close();
  } on Object {
    // Already closed.
  }
}

typedef _EnumMonitorsNative = Int32 Function(
  Pointer hMonitor,
  Pointer hdc,
  Pointer rect,
  IntPtr lParam,
);
typedef _EnumMonitorsDart = int Function(
  Pointer hMonitor,
  Pointer hdc,
  Pointer rect,
  int lParam,
);

final _enumDisplayMonitorsPtr = DynamicLibrary.open(
  'user32.dll',
).lookupFunction<_EnumMonitorsNative, _EnumMonitorsDart>('EnumDisplayMonitors');

/// 读取当前系统所有显示器的物理边界与有效 DPR（按 `EnumDisplayMonitors` 枚举），
/// 供旧版无 `v:2` 标记的钉图记录按各自所在显示器缩放一次性迁移。
List<({Rect physicalBounds, double dpr})> monitorDpiScales() {
  if (!Platform.isWindows) return const [];
  final monitors = <({Rect physicalBounds, double dpr})>[];
  // Pointer.fromFunction requires a static/top-level trampoline; collect into
  // this top-level list for the duration of the synchronous call.
  _monitorScaleSink = monitors;
  try {
    _enumDisplayMonitorsPtr(
      Pointer.fromFunction<_EnumMonitorsNative>(_enumMonitorsProc, 1),
      nullptr,
      nullptr,
      0,
    );
  } finally {
    _monitorScaleSink = null;
  }
  return monitors;
}

List<({Rect physicalBounds, double dpr})>? _monitorScaleSink;

int _enumMonitorsProc(Pointer hMonitor, Pointer hdc, Pointer rect, int lParam) {
  final sink = _monitorScaleSink;
  if (sink == null) return 0;
  final info = calloc<MONITORINFO>();
  final dpiX = calloc<Uint32>();
  final dpiY = calloc<Uint32>();
  try {
    // 异常绝不能穿过 Dart FFI 回调边界抛回原生 EnumDisplayMonitors。
    info.ref.cbSize = sizeOf<MONITORINFO>();
    if (!GetMonitorInfo(HMONITOR(hMonitor), info)) return 1;
    var dpr = 1.0;
    try {
      GetDpiForMonitor(HMONITOR(hMonitor), MDT_EFFECTIVE_DPI, dpiX, dpiY);
      if (dpiX.value > 0) dpr = dpiX.value / 96.0;
    } on Object {
      // 旧系统无 shcore.dll 导出或受限上下文：保持 1.0。
    }
    final bounds = Rect.fromLTRB(
      info.ref.rcMonitor.left.toDouble(),
      info.ref.rcMonitor.top.toDouble(),
      info.ref.rcMonitor.right.toDouble(),
      info.ref.rcMonitor.bottom.toDouble(),
    );
    sink.add((physicalBounds: bounds, dpr: dpr));
    return 1;
  } on Object {
    return 1;
  } finally {
    calloc.free(info);
    calloc.free(dpiX);
    calloc.free(dpiY);
  }
}

/// 旧版未标记 `v:2` 的钉图记录保存的是逻辑像素坐标与尺寸。按记录左上角
/// `(logicalX, logicalY)` 找到所在显示器（`EnumDisplayMonitors` 逻辑边界），
/// 返回该显示器自身的 DPR，解决多显示器不同缩放（混合 DPI）下统一乘主屏
/// DPR 导致的尺寸与位置错误。不在任何显示器内时回退到逻辑中心最近的显示器。
double? legacyPinDprAt(double logicalX, double logicalY) {
  if (!logicalX.isFinite || !logicalY.isFinite) return null;
  final monitors = monitorDpiScales();
  double? bestDpr;
  var bestDistance = double.infinity;
  for (final monitor in monitors) {
    final dpr = monitor.dpr;
    if (!dpr.isFinite || dpr <= 0) continue;
    final b = monitor.physicalBounds;
    final logicalLeft = b.left / dpr;
    final logicalTop = b.top / dpr;
    final logicalRight = b.right / dpr;
    final logicalBottom = b.bottom / dpr;
    if (logicalX >= logicalLeft &&
        logicalX < logicalRight &&
        logicalY >= logicalTop &&
        logicalY < logicalBottom) {
      return dpr;
    }
    final centerX = (logicalLeft + logicalRight) / 2;
    final centerY = (logicalTop + logicalBottom) / 2;
    final dx = centerX - logicalX;
    final dy = centerY - logicalY;
    final distance = dx * dx + dy * dy;
    if (distance < bestDistance) {
      bestDistance = distance;
      bestDpr = dpr;
    }
  }
  return bestDpr;
}

/// 仅在当前 Windows 会话存在多台不同 DPR 的显示器（混合 DPI）时返回
/// [legacyPinDprAt] 解析器；单显示器或所有显示器 DPR 相同时返回 `null`，
/// 让 [PinStore.pins] 直接使用调用方传入的窗口当前 `devicePixelRatio`。
double? Function(double x, double y)? legacyPinDprResolver() {
  if (!Platform.isWindows) return null;
  List<({Rect physicalBounds, double dpr})> scales;
  try {
    scales = monitorDpiScales();
  } on Object {
    return null;
  }
  if (scales.isEmpty) return null;
  final firstDpr = scales.first.dpr;
  final hasMixedDpi = scales.any((m) => (m.dpr - firstDpr).abs() > 0.001);
  return hasMixedDpi ? legacyPinDprAt : null;
}

/// An int window handle as the [HWND] the win32 bindings expect.
HWND _hwnd(int hwnd) => HWND(Pointer.fromAddress(hwnd));

/// 读取窗口在屏幕上的物理像素外框（`GetWindowRect`），窗口已销毁时返回 null。
Rect? physicalWindowRect(int hwnd) {
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return null;
  final rect = calloc<RECT>();
  try {
    if (!GetWindowRect(handle, rect).value) return null;
    return Rect.fromLTWH(
      rect.ref.left.toDouble(),
      rect.ref.top.toDouble(),
      (rect.ref.right - rect.ref.left).toDouble(),
      (rect.ref.bottom - rect.ref.top).toDouble(),
    );
  } finally {
    calloc.free(rect);
  }
}

/// 读取窗口在屏幕上的物理像素可视外框（`DWMWA_EXTENDED_FRAME_BOUNDS`，
/// 不含 Win10/11 窗口四周约 7px 的隐形 DWM 阴影），与 [captureWindow] 的
/// `PrintWindow` 位图范围完全一致；DWM 查询失败时回退 [physicalWindowRect]。
Rect? physicalVisibleWindowRect(int hwnd) {
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return null;
  final rect = calloc<RECT>();
  try {
    DwmGetWindowAttribute(
      handle,
      DWMWA_EXTENDED_FRAME_BOUNDS,
      rect.cast(),
      sizeOf<RECT>(),
    );
    final width = rect.ref.right - rect.ref.left;
    final height = rect.ref.bottom - rect.ref.top;
    if (width > 0 && height > 0) {
      return Rect.fromLTWH(
        rect.ref.left.toDouble(),
        rect.ref.top.toDouble(),
        width.toDouble(),
        height.toDouble(),
      );
    }
  } on WindowsException {
    // 回退到 GetWindowRect。
  } finally {
    calloc.free(rect);
  }
  return physicalWindowRect(hwnd);
}

/// 窗口当前所在显示器的物理像素与逻辑像素比例（DPI / 96）。
double? windowDpiScale(int hwnd) {
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return null;
  return GetDpiForWindow(handle) / 96.0;
}

/// 用 Win32 原生物理像素一次设置窗口位置、外框尺寸与置顶状态。
///
/// `window_manager` 的 `setBounds` 内部调用 `SetWindowPos(hwnd, HWND_TOP, ...)`
/// 且不传 `SWP_NOZORDER`，会把窗口移出 `WS_EX_TOPMOST` 组导致置顶丢失；
/// 且按调用时的 `devicePixelRatio` 换算，跨 DPI 显示器移动后会被
/// `WM_DPICHANGED` 的默认建议矩形二次缩放。这里直接传物理像素并按需要
/// 指定 `HWND_TOPMOST` 或 `HWND_NOTOPMOST`，在窗口显示后及 DPI 变化后
/// 调用即可把边框尺寸严格锁定为原始物理像素（含边框外框）。
void setPhysicalWindowRect(
  int hwnd, {
  required double left,
  required double top,
  required double width,
  required double height,
  required bool alwaysOnTop,
  bool show = true,
  bool activate = true,
}) {
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return;
  // SWP_NOSENDCHANGING 之外的默认标志：show=false 时只改位置/尺寸/Z 序，
  // 不携带 SWP_SHOWWINDOW，窗口在隐藏状态下也能先完成物理外框校准。
  var flags = 0x0000;
  if (show) flags |= 0x0040; // SWP_SHOWWINDOW
  if (!activate) flags |= 0x0010; // SWP_NOACTIVATE
  SetWindowPos(
    handle,
    HWND(Pointer.fromAddress(alwaysOnTop ? -1 : -2)),
    left.round(),
    top.round(),
    width.round(),
    height.round(),
    SET_WINDOW_POS_FLAGS(flags),
  );
}

/// 显示窗口但不激活（`SW_SHOWNOACTIVATE`），用于非 WDA 回退路径定格帧无焦点抢占上屏。
void showWindowNoActivate(int hwnd) {
  if (!Platform.isWindows || hwnd <= 0) return;
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return;
  ShowWindow(handle, SHOW_WINDOW_CMD(4)); // SW_SHOWNOACTIVATE
}

/// 系统双击最大间隔（毫秒）；非 Windows 或读取失败时回退 500ms（Win32 默认）。
int systemDoubleClickTimeMs() {
  if (!Platform.isWindows) return 500;
  try {
    final ms = GetDoubleClickTime();
    return ms > 0 ? ms : 500;
  } on Object {
    return 500;
  }
}

/// 设置窗口鼠标穿透（`WS_EX_TRANSPARENT | WS_EX_LAYERED`）。
///
/// 进入穿透时置位扩展样式并强制刷新框架，退出穿透时清除并恢复 255 不透明度。
void setClickThrough(int hwnd, bool enabled) {
  final handle = _hwnd(hwnd);
  if (!IsWindow(handle)) return;
  final current = GetWindowLongPtr(handle, GWL_EXSTYLE);
  if (current.error.isError) return;
  var style = current.value;
  if (enabled) {
    style |= WS_EX_TRANSPARENT | WS_EX_LAYERED;
  } else {
    style &= ~(WS_EX_TRANSPARENT | WS_EX_LAYERED);
  }
  if (SetWindowLongPtr(handle, GWL_EXSTYLE, style).error.isError) return;
  // Re-assert the frame after an exstyle change, or the new hit-test region
  // does not take effect until something else moves the window.
  const swpNoMove = 0x0002;
  const swpNoSize = 0x0001;
  const swpNoZOrder = 0x0004;
  const swpFrameChanged = 0x0020;
  final rect = calloc<RECT>();
  try {
    if (!GetWindowRect(handle, rect).value) return;
    SetWindowPos(
      handle,
      null,
      rect.ref.left,
      rect.ref.top,
      rect.ref.right - rect.ref.left,
      rect.ref.bottom - rect.ref.top,
      SET_WINDOW_POS_FLAGS(
        swpNoMove | swpNoSize | swpNoZOrder | swpFrameChanged,
      ),
    );
    if (!enabled) {
      // Leaving click-through may strand a layered alpha; restore full
      // opacity so the window cannot go invisible.
      SetLayeredWindowAttributes(
        handle,
        COLORREF(0),
        255,
        LAYERED_WINDOW_ATTRIBUTES_FLAGS(0x02), // LWA_ALPHA
      );
    }
  } finally {
    calloc.free(rect);
  }
}
