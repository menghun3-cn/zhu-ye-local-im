import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/core.dart';
import 'native/win_desktop.dart';
import 'native/native_pin.dart';
import 'native/native_pin_host.dart';
import 'screenshot_window.dart';
import 'windows/capture_overlay.dart';
import 'windows/editor_window.dart';
import 'windows/history_window.dart';
import 'windows/pin_window.dart';

/// The service the main window is running, for surfaces that need it — the
/// "My" page's screenshot card, the settings sub-page's re-sync.
///
/// A global rather than a constructor argument because the service is created
/// deep inside the app's startup, after the widget tree's seams are already
/// built, and every consumer only ever wants "the one that exists".
ScreenshotService? screenshotService;

/// 一次快捷键同步的结果，区分「被更新的改键请求取代」与「系统拒绝」，
/// 避免用户在改键过程中已输入新可用键时，前一次慢请求迟到误弹冲突提示。
enum HotkeySyncStatus { accepted, rejected, superseded, invalid }

/// Everything the screenshot feature does that is not a window: keeping the
/// global hotkey in step with the profile, restoring pins on startup, and
/// opening the right window for the right reason.
///
/// One instance lives in the main window's engine. The other engines never
/// see it — a pin window restoring itself reads the pins file directly, and
/// the hotkey only ever fires in the process that registered it.
final class ScreenshotService {
  ScreenshotService._({required this.libraryPath, required this.pinPath}) {
    _activeInstance = this;
    NativePinHost.install();
    _channel.setMethodCallHandler((call) async {
      if (!identical(_activeInstance, this)) return;
      if (call.method == 'capture' && _registered != null) await openCapture();
    });
  }

  static const _channel = MethodChannel('local_transfer/screenshot_hotkey');
  static ScreenshotService? _activeInstance;

  /// 仅供测试推进进程级代次：使遗留未完成的 `check` 结果失效。
  /// 刻意不替换 `_setLock` 实例，避免旧锁上仍在执行的 `set` 与新锁上的
  /// `set` 并发写入原生通道。
  @visibleForTesting
  static void resetSetLockForTesting() {
    _syncSeq++;
  }

  /// Opens the service for this Device, or null when neither history nor pin
  /// storage is configured (the caller guards non-Windows hosts).
  static Future<ScreenshotService?> open({
    required String? libraryPath,
    required String? pinPath,
  }) async {
    if (libraryPath == null && pinPath == null) return null;
    return ScreenshotService._(libraryPath: libraryPath, pinPath: pinPath);
  }

  /// Where the history and pins live, as handed over by the platform seams.
  final String? libraryPath;
  final String? pinPath;

  /// The capture overlay's key bindings, as action name → accelerator.
  ///
  /// Pushed by the app on every profile sync rather than passed per call:
  /// [openCapture] is invoked by the global hotkey, which has no profile
  /// in hand, and the bindings only matter at the moment the overlay
  /// opens. Defaults to the profile defaults so a capture opened before
  /// the first sync still has sane keys.
  Map<String, String> captureKeys = {
    for (final action in CaptureAction.values)
      action.wireName: defaultCaptureKey(action),
  };

  String? _registered;
  bool _restored = false;
  bool _opening = false;
  bool _disposed = false;
  static int _syncSeq = 0;

  /// 进程级共享的 `set` 互斥锁：系统热键注册是单进程全局唯一资源，
  /// 多个 `ScreenshotService` 实例（例如重建服务时旧实例尚未完全退场）
  /// 各自串行仍会在原生通道上并发执行 `set`，导致旧实例晚到的写覆盖
  /// 新实例刚注册的键。共享同一把锁保证全局写严格串行。
  /// 使用 [AsyncMutex] 而非共享 Future 链，避免跨 Zone（如测试 FakeAsync）
  /// 任务被排到源 Future 所属 Zone 的微任务队列中造成死锁。
  static final AsyncMutex _setLock = AsyncMutex();
  final hotkeyUnavailable = ValueNotifier(false);

  /// 改键页面正在执行「落盘 → 正式 set → 失败回滚」闭环时为 true。
  ///
  /// 宿主（`LocalTransferApp`）据此在改键期间只同步托盘开关、不并发重复发
  /// `set` 也不弹自动失败 Toast（改键与回滚的注册及结果提示统一由页面负责），
  /// 并在该值恢复 false 时触发一次兜底 `_syncScreenshots` 对齐最终状态。
  final applyingHotkeyChange = ValueNotifier<bool>(false);

  bool get _isActive => !_disposed && identical(_activeInstance, this);
  bool get isDisposed => _disposed;

  /// 启动、启停和修改配置都走同一项系统注册。检查关闭状态下的候选键时，
  /// Windows 只试注册并立即释放。换键失败时旧键仍有效。
  Future<bool> syncHotkey({
    required bool enabled,
    required String accelerator,
    bool editing = false,
  }) async {
    final status = await syncHotkeyDetailed(
      enabled: enabled,
      accelerator: accelerator,
      editing: editing,
    );
    return status == HotkeySyncStatus.accepted;
  }

  /// 与 [syncHotkey] 相同，但返回细分状态供调用方区分过期请求与真实冲突。
  ///
  /// `set`（真正改变系统注册）在 [_setLock] 上严格串行执行，完成后总是按
  /// 执行顺序更新 `_registered` 与 `hotkeyUnavailable`：即使后续又排入了新的
  /// `set`，新 `set` 也会在链上接着覆盖，不会出现「原生已换成新键但 `_registered`
  /// 仍是旧键/null」的撕裂状态。`check`（只试注册立即释放、不动当前绑定）并行
  /// 执行，用 [_syncSeq] 取消过期的录入检查请求。
  Future<HotkeySyncStatus> syncHotkeyDetailed({
    required bool enabled,
    required String accelerator,
    bool editing = false,
  }) async {
    if (_disposed) return HotkeySyncStatus.invalid;
    final checkOnly = editing && !enabled;
    final binding = enabled || checkOnly ? _binding(accelerator) : null;
    if ((enabled || checkOnly) && binding == null) {
      return HotkeySyncStatus.invalid;
    }
    if (!checkOnly) {
      return _setLock.run(() async {
        if (!_isActive) {
          return HotkeySyncStatus.superseded;
        }
        var accepted = false;
        try {
          accepted = await _channel.invokeMethod<bool>('set', binding) ?? false;
        } on PlatformException catch (error) {
          debugPrint('截图快捷键注册失败：$error');
        } on MissingPluginException catch (error) {
          debugPrint('截图快捷键服务不可用：$error');
        } on Object catch (error) {
          debugPrint('截图快捷键同步异常：$error');
        }
        if (!_isActive) {
          return HotkeySyncStatus.superseded;
        }
        if (accepted) _registered = enabled ? accelerator : null;
        if (accepted || (!editing && enabled)) {
          hotkeyUnavailable.value = !accepted;
        }
        return accepted ? HotkeySyncStatus.accepted : HotkeySyncStatus.rejected;
      });
    }

    final seq = ++_syncSeq;
    var accepted = false;
    try {
      accepted = await _channel.invokeMethod<bool>('check', binding) ?? false;
    } on PlatformException catch (error) {
      debugPrint('截图快捷键注册失败：$error');
    } on MissingPluginException catch (error) {
      debugPrint('截图快捷键服务不可用：$error');
    } on Object catch (error) {
      debugPrint('截图快捷键试注册异常：$error');
    }
    if (!_isActive || seq != _syncSeq) return HotkeySyncStatus.superseded;
    return accepted ? HotkeySyncStatus.accepted : HotkeySyncStatus.rejected;
  }

  /// 非破坏性地试注册候选快捷键：只在系统里短暂注册并立即释放，
  /// 成功后不改变当前已生效的全局绑定，失败也不影响旧键继续使用。
  Future<HotkeySyncStatus> checkHotkeyAvailability({
    required bool enabled,
    required String accelerator,
  }) async {
    if (_disposed) return HotkeySyncStatus.invalid;
    final binding = _binding(accelerator);
    if (binding == null) return HotkeySyncStatus.invalid;
    final seq = ++_syncSeq;
    var accepted = false;
    try {
      accepted = await _channel.invokeMethod<bool>('check', binding) ?? false;
    } on PlatformException catch (error) {
      debugPrint('截图快捷键试注册失败：$error');
    } on MissingPluginException catch (error) {
      debugPrint('截图快捷键服务不可用：$error');
    } on Object catch (error) {
      debugPrint('截图快捷键试注册异常：$error');
    }
    if (!_isActive || seq != _syncSeq) return HotkeySyncStatus.superseded;
    return accepted ? HotkeySyncStatus.accepted : HotkeySyncStatus.rejected;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_syncSeq;
    hotkeyUnavailable.dispose();
    applyingHotkeyChange.dispose();
    // 只有当前仍占着全局通道的实例才注销 handler 与系统热键；旧实例
    // 晚到的 dispose 不能把新实例已注册好的快捷键一起撤掉。
    if (!identical(_activeInstance, this)) return;
    _activeInstance = null;
    _channel.setMethodCallHandler(null);
    NativePinHost.dispose();
    await _setLock.run(() async {
      try {
        await _channel.invokeMethod<bool>('set');
      } on PlatformException catch (error) {
        debugPrint('截图快捷键清理失败：$error');
      } on MissingPluginException catch (error) {
        debugPrint('截图快捷键服务不可用：$error');
      }
    });
  }

  /// Opens the capture overlay over the whole virtual screen.
  Future<void> openCapture() async {
    if (_opening) return;
    _opening = true;
    try {
      await openScreenshotWindow(
        ScreenshotWindowKind.capture,
        libraryPath: libraryPath,
        pinPath: pinPath,
        overlayKeys: captureKeys,
      );
    } finally {
      _opening = false;
    }
  }

  /// Opens the floating history window.
  Future<void> openHistory() async {
    await openScreenshotWindow(
      ScreenshotWindowKind.history,
      libraryPath: libraryPath,
      pinPath: pinPath,
    );
  }

  /// Re-opens a pin window for every record in the pins store — what startup
  /// does so pins survive a restart, what "restore" does after the user
  /// closed them all.
  Future<void> restorePins() async {
    if (_restored || pinPath == null) return;
    _restored = true;
    await NativePin.closeAll();
    NativePinHost.releaseClosedWindows();
    final store = PinStore(pinPath!);
    final dpr = WidgetsBinding.instance.platformDispatcher.views.isEmpty
        ? 1.0
        : WidgetsBinding
              .instance
              .platformDispatcher
              .views
              .first
              .devicePixelRatio;
    final pins = await store.pins(
      devicePixelRatio: dpr,
      legacyDprResolver: legacyPinDprResolver(),
    );
    // Slightly staggered so a dozen pins do not land exactly on top of each
    // other when their saved geometry is all zero.
    for (var i = 0; i < pins.length; i++) {
      final pin = pins[i];
      final x = pin.x != 0 || pin.y != 0 ? pin.x : 24.0 * (i % 8 + 1) * dpr;
      final y = pin.x != 0 || pin.y != 0 ? pin.y : 24.0 * (i % 8 + 1) * dpr;
      final restored = await NativePin.restoreFromDisk(
        key: 'restored-${pin.id}',
        pinId: pin.id,
        pinPath: pinPath!,
        x: x,
        y: y,
        width: pin.width,
        height: pin.height,
        alwaysOnTop: pin.alwaysOnTop,
      );
      if (restored) {
        await Future<void>.delayed(const Duration(milliseconds: 12));
        continue;
      }
      await openScreenshotWindow(
        ScreenshotWindowKind.pin,
        libraryPath: libraryPath,
        pinPath: pinPath,
        pinId: pin.id,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }
}

/// Windows RegisterHotKey 所需的修饰键掩码和虚拟键码。
List<int>? _binding(String accelerator) {
  if (!isScreenshotHotkey(accelerator)) return null;
  const flags = {'alt': 1, 'ctrl': 2, 'shift': 4, 'win': 8};
  var modifiers = 0;
  int? key;
  for (final part in accelerator.split('+')) {
    final flag = flags[part];
    if (flag != null) {
      modifiers |= flag;
    } else if (part.length == 1) {
      key = part.toUpperCase().codeUnitAt(0);
    } else {
      // VK_F1 到 VK_F24 连续，字母 F 按上面的单字符分支处理。
      key = 0x70 + int.parse(part.substring(1)) - 1;
    }
  }
  return key == null ? null : [modifiers, key];
}

/// Runs the widget a screenshot window's engine was created for.
///
/// Called from `main` *instead of* the ordinary application when
/// [ScreenshotWindowArgs.current] decodes a payload: the extra engines share
/// this `main` because `desktop_multi_window` launches the same executable,
/// and the arguments are the only thing telling them apart.
Widget screenshotWindowRoot(ScreenshotWindowArgs args) => switch (args.kind) {
  ScreenshotWindowKind.capture => CaptureOverlay(args: args),
  ScreenshotWindowKind.history => HistoryWindow(args: args),
  ScreenshotWindowKind.editor => AnnotationEditor(args: args),
  ScreenshotWindowKind.pin => PinWindow(args: args),
};
