import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import 'native/win_desktop.dart';

/// 遮罩子引擎的常驻激活通道：收到 `activate` 时重置选区并显示遮罩。
class OverlayChannel {
  OverlayChannel({required this.onActivate}) {
    unawaited(_register());
  }

  final FutureOr<void> Function(Map<String, String> keys) onActivate;
  WindowController? _controller;

  Future<void> _register() async {
    try {
      final controller = await WindowController.fromCurrentEngine();
      await controller.setWindowMethodHandler((call) async {
        if (call.method == 'activate') {
          final args = call.arguments;
          final keys = <String, String>{
            if (args is Map)
              for (final entry in args.entries)
                if (entry.key is String && entry.value is String)
                  entry.key as String: entry.value as String,
          };
          await onActivate(keys);
          return true;
        }
        if (call.method == 'ping') return 'pong';
        return null;
      });
      _controller = controller;
    } on Object {
      // 测试环境或非桌面多窗口环境下无原生 handler。
    }
  }

  void dispose() {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      unawaited(controller.setWindowMethodHandler(null));
    }
  }
}

/// The four kinds of window the screenshot feature opens besides the main
/// one, carried in `WindowConfiguration.arguments` as a small JSON object.
///
/// The arguments are the *only* thing a new engine is told: each window
/// reads its kind, the library and pins directories, and — for the editor
/// and the pin — which record it is about. Everything else each window
/// needs it reads from those directories itself, which is also what lets a
/// pin window survive being opened by the restore pass and by a fresh
/// capture identically.
enum ScreenshotWindowKind { capture, history, editor, pin }

/// What a screenshot window was asked to be.
final class ScreenshotWindowArgs {
  const ScreenshotWindowArgs({
    required this.kind,
    this.libraryPath,
    this.pinPath,
    this.entryId,
    this.pinId,
    this.pinKind,
    this.overlayKeys,
  });

  /// Which window to run.
  final ScreenshotWindowKind kind;

  /// The screenshot history directory, or null when there is nowhere to
  /// write — the feature still runs, it just forgets on exit.
  final String? libraryPath;

  /// The pins directory.
  final String? pinPath;

  /// The history entry the editor is marking up.
  final String? entryId;

  /// The pin the pin window or editor is about.
  final String? pinId;

  /// Whether [entryId] refers to a history entry (`history`) or, unused
  /// today, something else — kept explicit so a future source does not
  /// overload [entryId].
  final String? pinKind;

  /// The capture overlay's key bindings — action name to accelerator — for
  /// [ScreenshotWindowKind.capture] only. Carried in the arguments because
  /// the overlay runs in its own engine with no link back to the profile;
  /// every other kind ignores it.
  final Map<String, String>? overlayKeys;

  /// The arguments for the main window, which carries no payload.
  static const main = ScreenshotWindowArgs(kind: ScreenshotWindowKind.capture);

  Map<String, Object?> toJson() => {
    't': switch (kind) {
      ScreenshotWindowKind.capture => 'capture',
      ScreenshotWindowKind.history => 'history',
      ScreenshotWindowKind.editor => 'editor',
      ScreenshotWindowKind.pin => 'pin',
    },
    if (libraryPath != null) 'lib': libraryPath,
    if (pinPath != null) 'pins': pinPath,
    if (entryId != null) 'id': entryId,
    if (pinId != null) 'pin': pinId,
    if (pinKind != null) 'pk': pinKind,
    if (overlayKeys != null) 'keys': overlayKeys,
  };

  String encode() => jsonEncode(toJson());

  /// Reads the arguments of the engine this isolate is running in.
  ///
  /// The main window's arguments are the empty string — the runner created
  /// it before any `WindowConfiguration` existed — which decodes as "no
  /// screenshot window", i.e. the ordinary application.
  static Future<ScreenshotWindowArgs?> current() async {
    // `desktop_multi_window` starts the Dart isolate before it registers the
    // native `mixin.one/desktop_multi_window` handler. Retry briefly on
    // MissingPluginException so a cold engine never dies before `runApp` and
    // leaves an invisible zombie HWND behind.
    for (var attempt = 0; attempt < 50; attempt++) {
      try {
        final controller = await WindowController.fromCurrentEngine();
        return decode(controller.arguments);
      } on MissingPluginException {
        // Native handler not registered yet; retry below.
      } on PlatformException catch (error) {
        if (error.code != 'notImplemented' && error.code != '-1') rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // Ultimate failure: close only this engine's HWND (never PostQuitMessage)
    // and rethrow so `main()` can bail out without calling runApp.
    await closeScreenshotChildWindow();
    throw StateError('screenshot window definition unavailable');
  }

  // 枚举结果也包含主窗口和其他类型的窗口，统一按启动时的规则识别。
  static ScreenshotWindowArgs? decode(String raw) {
    if (raw.isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      return fromJson(json.cast<String, Object?>());
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static ScreenshotWindowArgs? fromJson(Map<String, Object?> json) {
    final type = json['t'];
    final kind = switch (type) {
      'capture' => ScreenshotWindowKind.capture,
      'history' => ScreenshotWindowKind.history,
      'editor' => ScreenshotWindowKind.editor,
      'pin' => ScreenshotWindowKind.pin,
      _ => null,
    };
    if (kind == null) return null;
    return ScreenshotWindowArgs(
      kind: kind,
      libraryPath: json['lib'] as String?,
      pinPath: json['pins'] as String?,
      entryId: json['id'] as String?,
      pinId: json['pin'] as String?,
      pinKind: json['pk'] as String?,
      overlayKeys: _stringMap(json['keys']),
    );
  }

  static Map<String, String>? _stringMap(Object? value) {
    if (value is! Map) return null;
    final map = <String, String>{};
    for (final entry in value.entries) {
      if (entry.key is String && entry.value is String) {
        map[entry.key as String] = entry.value as String;
      }
    }
    return map;
  }
}

/// 确认 [controller] 对应的子引擎仍在运行。
///
/// 子引擎的 C++ 插件在 `WindowController.create` 返回时就已经就绪，但
/// Dart 侧 `setWindowMethodHandler` 要等引擎加载并执行到 widget 入口后才
/// 完成注册。在这段冷启动窗口期发 `ping` 会收到 `CHANNEL_UNREGISTERED`，
/// 若立刻判死并重建，会叠出两个全屏遮罩或两个相同钉图。
///
/// 因此：本进程刚创建的窗口在 [channelReadyGraceWindow] 内遇到
/// `CHANNEL_UNREGISTERED` 时按短间隔重试等待 Dart handler 就绪；早于该
/// 窗口期就存在的 `getAll` 残留条目（已关闭窗口的 `windowId` 可能还留在
/// 插件列表里）收到 `CHANNEL_UNREGISTERED` 立即判死，不拖慢新建。
@visibleForTesting
Duration screenshotWindowChannelRetryDelay = const Duration(milliseconds: 80);

const Duration _channelReadyGraceWindow = Duration(seconds: 6);
const int _channelReadyMaxAttempts = 25;
final Map<String, DateTime> _recentlyCreatedWindows = {};

/// 测试辅助：清空刚创建窗口记录与进行中的打开请求。
@visibleForTesting
void resetScreenshotWindowRegistry() {
  _recentlyCreatedWindows.clear();
  _openingWindows.clear();
}

/// 当前引擎内钉图窗口是否已完成首帧渲染并 `show()`。
///
/// 子引擎探活 handler 只由 `main()` 在启动时注册一次（早于 `PinWindow` 挂载），
/// 通过读取这个标志让 `pinShown` 在首帧渲染和 `show()` 完成前如实返回 false。
bool isPinWindowShownReadyInCurrentEngine = false;

Future<bool> isScreenshotWindowAlive(WindowController controller) async {
  final createdAt = _recentlyCreatedWindows[controller.windowId];
  final inGracePeriod =
      createdAt != null &&
      DateTime.now().difference(createdAt) < _channelReadyGraceWindow;
  final maxAttempts = inGracePeriod ? _channelReadyMaxAttempts : 1;
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    try {
      final pong = await controller
          .invokeMethod<String>('ping')
          .timeout(const Duration(milliseconds: 500));
      return pong == 'pong';
    } on WindowChannelException catch (error) {
      if (error.code != 'CHANNEL_UNREGISTERED') return true;
      if (attempt + 1 >= maxAttempts) return false;
      if (screenshotWindowChannelRetryDelay > Duration.zero) {
        await Future<void>.delayed(screenshotWindowChannelRetryDelay);
      }
    } on TimeoutException {
      // 探活超时说明目标 isolate 卡住或通道已无响应；判为不可用并清理创建记录，
      // 避免复用死窗口导致用户点击「截图」「编辑」毫无反应。
      _recentlyCreatedWindows.remove(controller.windowId);
      return false;
    } on Object {
      _recentlyCreatedWindows.remove(controller.windowId);
      return false;
    }
  }
  _recentlyCreatedWindows.remove(controller.windowId);
  return false;
}

/// 在当前子窗口引擎注册窗口探活与激活应答（每个引擎只注册一次）。
///
FutureOr<void> Function()? _pinWindowRefreshCallback;

/// 注册当前引擎钉图图片刷新回调（由 `PinWindow` 挂载时设置、`dispose` 清空）。
/// 不重新注册窗口 method handler，避免覆盖 `main()` 注册的 `pinShown` 查询。
void setPinWindowImageRefreshCallback(FutureOr<void> Function()? callback) {
  _pinWindowRefreshCallback = callback;
}

/// 收到 `activate` 时先执行 [onActivate]（例如历史窗口重新读取索引），
/// 再 `show` 并 `focus`——`desktop_multi_window` 原生的 `window_show` 只是
/// `ShowWindow(SW_SHOW)`，对已可见但压在后台的窗口既不提升 Z 序也不聚焦。
/// 收到 `historyChanged` 时依次执行 [onHistoryChanged] 与已注册的
/// `_pinWindowRefreshCallback` 静默刷新内容，不 `show`、不抢焦点：
/// 供「完成不弹历史窗」刷新已打开的历史缩略图，以及编辑钉图保存后
/// 原地刷新对应钉图画面。
void registerScreenshotWindowPing({
  FutureOr<void> Function()? onActivate,
  FutureOr<void> Function()? onHistoryChanged,
  bool Function()? pinShownReady,
}) {
  unawaited(() async {
    try {
      final controller = await WindowController.fromCurrentEngine();
      await controller.setWindowMethodHandler((call) async {
        if (call.method == 'ping') return 'pong';
        if (call.method == 'historyChanged') {
          await onHistoryChanged?.call();
          await _pinWindowRefreshCallback?.call();
          return true;
        }
        // 跨引擎同步查询：钉图首帧已渲染并 show 完成后才返回 true。
        // 遮罩据此决定何时撤掉原图定格层，避免猜测时序导致空屏或重影。
        if (call.method == 'pinShown') return pinShownReady?.call() ?? true;
        if (call.method == 'activate') {
          await onActivate?.call();
          await _pinWindowRefreshCallback?.call();
          try {
            await controller.show();
            await windowManager.ensureInitialized();
            await windowManager.focus();
          } on Object {
            // 窗口已关闭时通道不可用，不能因聚焦失败让调用方误判为窗口死亡。
          }
          return true;
        }
        return null;
      });
    } on Object {
      // 未使用 desktop_multi_window 的环境（如非 Windows）不需要探活。
    }
  }());
}

/// 轮询等待新建钉图子引擎回报「首帧已渲染并显示完成」。
///
/// - 返回 `true` 表示钉图已在目标位置显示，调用方可以直接隐藏遮罩，不要再次
///   `controller.show()`（避免重复激活/抢焦点/位置跳动）。
/// - 若目标引擎返回 `null`（旧 handler 未实现该方法，或测试中未模拟具体返回值），
///   说明跨引擎 handler 已在线应答，视为就绪返回 `true`。
/// - `CHANNEL_UNREGISTERED` 是冷启动 Dart handler 尚未注册的正常信号，短间隔重试。
/// - 超时或引擎已死时返回 `false`，调用方负责兜底显示。
Future<bool> waitForPinWindowShown(
  WindowController controller, {
  Duration timeout = const Duration(seconds: 5),
  bool Function()? isCancelled,
  bool Function(String windowId)? isWindowRegistered,
}) async {
  final deadline = DateTime.now().add(timeout);
  var lastRegistryCheck = DateTime.fromMillisecondsSinceEpoch(0);
  var knownRegistered = true;
  while (true) {
    if (isCancelled?.call() ?? false) return false;
    try {
      final ready = await controller
          .invokeMethod<bool>('pinShown')
          .timeout(const Duration(milliseconds: 500));
      if (ready == true || ready == null) return true;
    } on WindowChannelException catch (error) {
      if (error.code != 'CHANNEL_UNREGISTERED') return false;
    } on TimeoutException {
      // 单次查询超时后继续按总 deadline 重试，让调用方统一兜底显示。
    } on Object {
      return false;
    }
    if (isCancelled?.call() ?? false) return false;
    if (!DateTime.now().isBefore(deadline)) return false;
    if (isWindowRegistered != null &&
        DateTime.now().difference(lastRegistryCheck) >=
            const Duration(milliseconds: 400)) {
      lastRegistryCheck = DateTime.now();
      knownRegistered = isWindowRegistered(controller.windowId);
      if (!knownRegistered) return false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

final Map<String, Future<WindowController>> _openingWindows = {};

String _windowKey(
  ScreenshotWindowKind kind, {
  String? entryId,
  String? pinId,
}) => '${kind.name}|${entryId ?? ''}|${pinId ?? ''}';

/// 通知已打开的同类型子窗口执行静默刷新（不 show、不 focus、不弹窗）。
///
/// 截图完成按需求不弹出历史窗口，因此这里只给已存活的历史子引擎发
/// `historyChanged` 消息刷新列表；若历史窗口没打开，`getAll()` 中不存在，
/// 不会产生任何新窗口或抢焦点。
Future<void> notifyOpenScreenshotWindows(
  ScreenshotWindowKind kind, {
  String method = 'historyChanged',
}) async {
  try {
    for (final controller in await WindowController.getAll()) {
      final args = ScreenshotWindowArgs.decode(controller.arguments);
      if (args?.kind != kind) continue;
      if (!await isScreenshotWindowAlive(controller)) continue;
      try {
        await controller.invokeMethod<bool>(method);
      } on Object {
        // 单个窗口刷新失败不影响截图完成事务。
      }
    }
  } on Object {
    // 非 Windows 或插件不可用时静默跳过。
  }
}

/// Opens a screenshot window of [kind], or focuses a live one already open.
///
/// 同一逻辑窗口的并发打开请求共享同一个 in-flight `Future`，直到探活、
/// 激活或新建完成才释放，避免冷启动窗口期或恢复钉图与手动钉图并发时
/// 重复创建多个窗口。
Future<WindowController> openScreenshotWindow(
  ScreenshotWindowKind kind, {
  String? libraryPath,
  String? pinPath,
  String? entryId,
  String? pinId,
  Map<String, String>? overlayKeys,
  Future<bool> Function(WindowController controller)? isAlive,
  bool exactTarget = false,
}) {
  final key = exactTarget
      ? '${_windowKey(kind, entryId: entryId, pinId: pinId)}|$pinPath|$libraryPath'
      : _windowKey(kind, entryId: entryId, pinId: pinId);
  final pending = _openingWindows[key];
  if (pending != null) {
    return pending.then((controller) async {
      if (kind == ScreenshotWindowKind.capture &&
          overlayKeys != null &&
          overlayKeys.isNotEmpty) {
        try {
          await controller
              .invokeMethod<bool>('activate', overlayKeys)
              .timeout(const Duration(milliseconds: 800));
        } on Object {
          // 首个调用方已负责显示；补发键位失败不阻塞本次返回。
        }
      }
      return controller;
    });
  }
  final future = _openScreenshotWindowUncached(
    kind,
    libraryPath: libraryPath,
    pinPath: pinPath,
    entryId: entryId,
    pinId: pinId,
    overlayKeys: overlayKeys,
    isAlive: isAlive,
    exactTarget: exactTarget,
  );
  _openingWindows[key] = future;
  return future.whenComplete(() {
    if (identical(_openingWindows[key], future)) {
      _openingWindows.remove(key);
    }
  });
}

Future<WindowController> _openScreenshotWindowUncached(
  ScreenshotWindowKind kind, {
  String? libraryPath,
  String? pinPath,
  String? entryId,
  String? pinId,
  Map<String, String>? overlayKeys,
  Future<bool> Function(WindowController controller)? isAlive,
  bool exactTarget = false,
}) async {
  final alive = isAlive ?? isScreenshotWindowAlive;
  final wanted = ScreenshotWindowArgs(
    kind: kind,
    libraryPath: libraryPath,
    pinPath: pinPath,
    entryId: entryId,
    pinId: pinId,
    overlayKeys: overlayKeys,
  );
  for (final controller in await WindowController.getAll()) {
    final args = ScreenshotWindowArgs.decode(controller.arguments);
    final matches = exactTarget
        ? args?.kind == kind &&
              args?.entryId == entryId &&
              args?.pinId == pinId &&
              args?.pinPath == pinPath &&
              args?.libraryPath == libraryPath
        : args?.kind == kind &&
              args?.entryId == entryId &&
              args?.pinId == pinId;
    if (matches) {
      if (!await alive(controller)) continue;
      try {
        final activated = kind == ScreenshotWindowKind.capture
            ? await controller
                  .invokeMethod<bool>('activate', overlayKeys ?? {})
                  .timeout(const Duration(milliseconds: 800))
            : await controller
                  .invokeMethod<bool>('activate', const <String, String>{})
                  .timeout(const Duration(milliseconds: 800));
        if (activated == true) {
          // activate 处理器（_showAgain / registerScreenshotWindowPing）已在
          // 清空状态并重载后自行 show + focus；这里绝不重复 show，避免把
          // 上一次未清干净的旧选框/旧画布提前亮出来造成闪烁。
          return controller;
        }
      } on Object {
        // activate 超时或通道异常时退回原生 show 兜底。
      }
      await controller.show();
      return controller;
    }
  }
  // 新窗口在初始化尺寸、透明度和置顶状态后自行显示。
  final created = await WindowController.create(
    WindowConfiguration(arguments: wanted.encode()),
  );
  _recentlyCreatedWindows[created.windowId] = DateTime.now();
  return created;
}
