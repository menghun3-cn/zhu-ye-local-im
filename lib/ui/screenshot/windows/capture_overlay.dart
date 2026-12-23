import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:window_manager/window_manager.dart';

import '../../../core/core.dart';
import '../capture_key_names.dart';
import '../native/win_desktop.dart';
import '../overlay_annotation.dart';
import '../screenshot_window.dart';
import '../toolbar_placement.dart';
import 'pin_window.dart' show kPinBorderColor;

/// What the capture overlay decided to do with a finished screenshot.
enum CaptureOutcome { copied, pinned, cancelled, failed, pinFailed }

/// The pipeline every capture mode shares: put the pixels on the clipboard
/// first, then file them into history and optionally pin them.
///
/// 先写剪贴板，成功后再落历史库与钉图：若剪贴板被占用或写入失败，返回
/// [CaptureOutcome.failed]，不留下历史或钉图副作用，供调用方保留选框重试。
/// 若剪贴板已写入而钉图落盘或开窗失败，返回 [CaptureOutcome.pinFailed]。
/// 双击 / Enter /「完成」均只完成截图（剪贴板 + 历史），不弹历史窗口；
/// 历史窗口由设置页「截图历史」或托盘菜单显式打开。
///
/// 标注已在调用前按原图像素合成进 [png]，因此历史 PNG、剪贴板和钉图三处像素一致。
Future<CaptureOutcome> finishCapture({
  required ScreenshotWindowArgs args,
  required Uint8List? png,
  required int width,
  required int height,
  required bool pin,
  required Offset origin,
  FutureOr<bool> Function(Uint8List png)? copyToClipboardFn,
  void Function(WindowController controller)? onPinWindowCreated,
}) async {
  if (png == null) return CaptureOutcome.failed;

  try {
    final copyFn = copyToClipboardFn ?? copyToClipboardAsync;
    final copiedOk = await copyFn(png);
    if (!copiedOk) {
      stderr.writeln('截图写入剪贴板失败：copyToClipboard 返回 false');
      return CaptureOutcome.failed;
    }
  } on Object catch (error, stackTrace) {
    stderr.writeln('截图写入剪贴板异常：$error\n$stackTrace');
    return CaptureOutcome.failed;
  }

  final libraryPath = args.libraryPath;
  if (libraryPath != null) {
    try {
      await ScreenshotLibrary(libraryPath)
          .add(png: png, width: width, height: height);
    } on Object catch (error, stackTrace) {
      stderr.writeln('截图写入历史失败：$error\n$stackTrace');
    }
  }

  if (pin && args.pinPath != null) {
    try {
      final store = PinStore(args.pinPath!);
      final record = await store.add(
        png: png,
        x: origin.dx.roundToDouble(),
        y: origin.dy.roundToDouble(),
        width: width.toDouble(),
        height: height.toDouble(),
      );
      final pinWindow = await openScreenshotWindow(
        ScreenshotWindowKind.pin,
        libraryPath: libraryPath,
        pinPath: args.pinPath,
        pinId: record.id,
      );
      onPinWindowCreated?.call(pinWindow);
    } on Object catch (error, stackTrace) {
      stderr.writeln('钉图保存失败：$error\n$stackTrace');
      // 剪贴板已写入且历史 PNG 已保留，单独标识钉图阶段失败。
      return CaptureOutcome.pinFailed;
    }
  }
  return pin ? CaptureOutcome.pinned : CaptureOutcome.copied;
}

/// Snipaste 风格的截图遮罩：默认自动识别鼠标下的组件或窗口，拖动可自由框选；
/// 锁定选框后工具栏跟随显示在选框下方（下方空间不足放上方），支持框内直接标注，
/// 双击选框或按 Enter 直接完成，Ctrl+Enter 或「钉图」按钮原位钉图。
class CaptureOverlay extends StatefulWidget {
  const CaptureOverlay({
    super.key,
    required this.args,
    this.windowAt,
    this.regionAt,
    this.captureWindowPixels,
    this.captureScreenPixels,
    this.beforePixels,
    this.copyToClipboardFn,
    this.doubleClickTimeout,
    this.setCaptureExclusion = setWindowCaptureExclusion,
    this.pinReadyTimeout = const Duration(seconds: 5),
    this.devicePixelRatio,
    this.virtualScreenRect,
    this.cursorPosition,
  });

  final ScreenshotWindowArgs args;
  final ForeignWindow? Function(Offset point)? windowAt;

  /// 自动识别鼠标位置（物理屏幕像素）下的组件或窗口边界；测试可注入。
  final Future<Rect?> Function(Offset point)? regionAt;
  final Uint8List? Function(int hwnd)? captureWindowPixels;
  final Uint8List? Function(Rect rect)? captureScreenPixels;
  final Future<void> Function(int hwnd)? beforePixels;

  /// 测试可注入同步或异步剪贴板写入；默认走 worker isolate 打包的异步实现。
  final FutureOr<bool> Function(Uint8List png)? copyToClipboardFn;

  /// 双击最大间隔；默认读取系统 `GetDoubleClickTime()`（通常 500ms）。
  final Duration? doubleClickTimeout;

  /// 测试可注入：开启/关闭窗口的 `WDA_EXCLUDEFROMCAPTURE` 截屏排除。
  final bool Function(int hwnd, bool excluded)? setCaptureExclusion;

  /// 等待钉图窗口回报已显示的最长时长，超时后遮罩自行隐藏兜底。
  final Duration pinReadyTimeout;
  final double? devicePixelRatio;
  final Rect? virtualScreenRect;

  /// 返回当前光标所在物理屏幕坐标；测试可注入固定坐标避免依赖宿主鼠标位置。
  final Offset Function()? cursorPosition;

  @override
  State<CaptureOverlay> createState() => _CaptureOverlayState();
}

enum _Mode { region, window, full }

class _CaptureOverlayState extends State<CaptureOverlay>
    with WindowListener, WidgetsBindingObserver {
  static const double _dragSlopLogical = 6;
  static const double _doubleTapSlopLogical = 16;
  static const double _selectionBorderSlopLogical = 3;
  static const double _toolbarMargin = 8;
  static const Size _fallbackToolbarSize = Size(560, 44);
  static const Size _fallbackCompactToolbarSize = Size(320, 44);

  final GlobalKey _toolbarKey = GlobalKey();
  final FocusNode _rootFocusNode = FocusNode(
    debugLabel: 'capture-overlay-root',
  );
  Size? _measuredToolbarSize;

  static const List<Color> _palette = [
    Color(0xFFE53935),
    Color(0xFFFFC107),
    Color(0xFF2B7FFF),
    Color(0xFF07C160),
    Color(0xFFFFFFFF),
  ];

  _Mode _mode = _Mode.region;
  Rect? _selection;
  ForeignWindow? _targetWindow;
  bool _selectionLocked = false;
  bool _windowSelected = false;
  Offset? _pressLocal;
  bool _pressMoved = false;
  bool _pressInsideSelection = false;
  bool _pressPrimary = false;
  bool _pressOnLockedSelection = false;
  bool _pressWasOutside = false;
  Rect? _pressOriginSelection;
  Duration? _lastTapTime;
  Offset? _lastTapPosition;
  Timer? _textPromptTimer;
  int _textPromptSeq = 0;
  Offset? _pendingTextRelativePoint;

  OverlayAnnotationTool? _activeTool;
  Color _annotationColor = _palette[0];
  List<OverlayAnnotation> _annotations = [];
  OverlayAnnotation? _draftAnnotation;
  Offset? _lastHoverLocal;
  Offset? _lastResolvedHoverLocal;
  Rect? _lastResolvedRegion;
  int _hoverQuerySeq = 0;
  DateTime _lastHoverQueryAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _hoverQueryScheduled = false;
  Timer? _hoverThrottleTimer;
  Timer? _hoverRegionTimeoutTimer;
  Completer<void>? _hoverRegionTimeoutCompleter;

  double _dpr = 1;
  Rect _screen = Rect.zero;
  bool _capturing = false;
  bool _awaitingPinReady = false;
  bool _pressStartedNonTextAnnotation = false;
  int _captureRunSeq = 0;
  bool _ready = false;
  bool _pendingActivation = false;
  int? _selfHwnd;
  String? _errorMessage;
  Timer? _errorMessageTimer;
  bool _textInputDialogOpen = false;
  bool _textInputRoutePending = false;
  bool _overlayVisible = false;
  ui.Image? _frozenPreviewImage;
  Rect? _frozenPreviewPhysicalRect;
  bool _nativeInterceptEnabled = false;
  String? _lastNativeOverlaySignature;
  Future<void> _nativeInterceptChain = Future<void>.value();

  static const MethodChannel _nativeKeyChannel = MethodChannel(
    'local_transfer/screenshot_overlay_key',
  );

  late Map<CaptureAction, String> _bindings = _resolveBindings();
  late Map<String, CaptureAction> _keyActions = _invert(_bindings);
  OverlayChannel? _overlayChannel;

  static Map<String, CaptureAction> _invert(
    Map<CaptureAction, String> bindings,
  ) => {for (final entry in bindings.entries) entry.value: entry.key};

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
    _nativeKeyChannel.setMethodCallHandler(_onNativeOverlayKeyCall);
    _screen = widget.virtualScreenRect ?? Rect.zero;
    _overlayChannel = OverlayChannel(
      onActivate: (keys) async {
        if (!mounted) return;
        if (_capturing && !_awaitingPinReady) return;
        if (!_ready) {
          _pendingActivation = true;
          return;
        }
        await _showAgain(keys);
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _enter());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rootFocusNode.dispose();
    windowManager.removeListener(this);
    _nativeKeyChannel.setMethodCallHandler(null);
    // 只有确实开启过原生拦截才补发关闭，且不创建超时 Timer，避免销毁后遗留假时钟定时器。
    final wasEnabled = _nativeInterceptEnabled;
    _nativeInterceptEnabled = false;
    _lastNativeOverlaySignature = null;
    final previous = _nativeInterceptChain;
    _nativeInterceptChain = () async {
      await previous.catchError((Object _) {});
      if (!wasEnabled) return;
      try {
        await _nativeKeyChannel.invokeMethod<bool>('setOverlayState', {
          'root': null,
          'keys': const <String>[],
          'enabled': false,
        });
      } on Object {
        // 引擎销毁中通道不可用属正常情况。
      }
    }();
    _cancelHoverQuery();
    _errorMessageTimer?.cancel();
    _cancelPendingTextPrompt();
    _overlayChannel?.dispose();
    _frozenPreviewImage?.dispose();
    _frozenPreviewImage = null;
    super.dispose();
  }

  Future<void> _enter() async {
    await windowManager.ensureInitialized();
    if (!mounted) return;
    try {
      await windowManager.setPreventClose(true);
    } on Object catch (error, stackTrace) {
      stderr.writeln('设置禁止关闭常驻遮罩失败：$error\n$stackTrace');
    }
    if (!mounted) return;
    await windowManager.waitUntilReadyToShow();
    if (!mounted) return;
    await windowManager.setAsFrameless();
    _dpr = _resolveDevicePixelRatio();
    _screen = widget.virtualScreenRect ?? virtualScreen();
    _selfHwnd = await _tryGetWindowId();
    if (_selfHwnd != null) {
      disableWindowTransitions(_selfHwnd!);
      await configureNativeNonResizableWindow(_selfHwnd!);
      if (!mounted) return;
    }
    // 常驻遮罩默认开启截屏排除（WDA_EXCLUDEFROMCAPTURE），抓图时屏幕抓图
    // 接口直接跳过遮罩，无需先 hide 遮罩再 show，消除选框消失再出现的闪烁。
    _setOverlayCaptureExcluded(true);
    await windowManager.setPosition(
      Offset(_screen.left / _dpr, _screen.top / _dpr),
    );
    await windowManager.setSize(
      Size(_screen.width / _dpr, _screen.height / _dpr),
    );
    await windowManager.setAlwaysOnTop(true);
    await windowManager.setSkipTaskbar(true);
    await windowManager.setHasShadow(false);
    await windowManager.setBackgroundColor(Colors.transparent);
    if (!mounted) return;
    _ready = true;
    if (_pendingActivation) {
      _pendingActivation = false;
      unawaited(_showAgain());
      return;
    }
    await windowManager.show();
    await windowManager.focus();
    if (!mounted) return;
    _overlayVisible = true;
    _syncNativeOverlayState(ready: true);
    setState(() {});
    _scheduleInitialAutoRegion();
  }

  Map<CaptureAction, String> _resolveBindings() {
    return _resolveMap(widget.args.overlayKeys);
  }

  Map<CaptureAction, String> _resolveMap(Map<String, String>? wire) {
    return {
      for (final action in CaptureAction.values)
        action: switch (wire?[action.wireName]) {
          final raw? when isAllowedOverlayHotkey(raw) =>
            normalizeCaptureHotkey(raw) ?? defaultCaptureKey(action),
          _ => defaultCaptureKey(action),
        },
    };
  }

  Future<void> _showAgain([Map<String, String>? keys]) async {
    if (!_ready) return;
    if (_capturing && !_awaitingPinReady) return;
    if (_awaitingPinReady) {
      _captureRunSeq++;
      _awaitingPinReady = false;
      _capturing = false;
      _setOverlayCaptureExcluded(false);
    }
    _closeTextDialogIfOpen();
    final merged = {...widget.args.overlayKeys ?? {}, ...?keys};
    _dpr = _resolveDevicePixelRatio();
    final nextScreen = widget.virtualScreenRect ?? virtualScreen();
    _screen = nextScreen;
    _clearErrorMessage();
    // 必须在任何 await 之前清空上一次选区/标注/定格预览，避免 show() 先把
    // 带旧选框或旧标注的最后一帧亮出来造成闪烁。
    setState(() {
      if (keys != null) {
        _bindings = _resolveMap(merged);
        _keyActions = _invert(_bindings);
      }
      _resetInteractionState();
      _mode = _Mode.region;
      _selection = null;
      _targetWindow = null;
      _windowSelected = false;
      _selectionLocked = false;
      _awaitingPinReady = false;
      _capturing = false;
      _awaitingPinReady = false;
      _clearFrozenPreview();
    });
    _overlayVisible = false;
    _syncNativeOverlayState(ready: false);
    await windowManager.setPosition(
      Offset(_screen.left / _dpr, _screen.top / _dpr),
    );
    if (!mounted) return;
    await windowManager.setSize(
      Size(_screen.width / _dpr, _screen.height / _dpr),
    );
    if (!mounted) return;
    await windowManager.setAlwaysOnTop(true);
    if (!mounted) return;
    await windowManager.show();
    if (!mounted) return;
    await windowManager.focus();
    if (!mounted) return;
    _setOverlayCaptureExcluded(true);
    _overlayVisible = true;
    setState(() {});
    _rootFocusNode.requestFocus();
    _syncNativeOverlayState(ready: true);
    _scheduleInitialAutoRegion();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final nextDpr = _resolveDevicePixelRatio();
    if (nextDpr != _dpr) {
      setState(() => _dpr = nextDpr);
    }
  }

  void _closeTextDialogIfOpen() {
    _cancelPendingTextPrompt();
    if (!_textInputDialogOpen) return;
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    if (navigator != null && navigator.canPop()) {
      navigator.pop();
    } else {
      _textInputRoutePending = false;
      _setTextInputDialogOpen(false);
    }
  }

  double _resolveDevicePixelRatio() {
    final ratio =
        widget.devicePixelRatio ??
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
    return ratio.isFinite && ratio > 0 ? ratio : 1;
  }

  void _showErrorMessage(String message) {
    if (!mounted) return;
    _errorMessageTimer?.cancel();
    setState(() => _errorMessage = message);
    _errorMessageTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _errorMessage = null);
    });
  }

  void _clearErrorMessage() {
    _errorMessageTimer?.cancel();
    _errorMessageTimer = null;
    _errorMessage = null;
  }

  @override
  void onWindowClose() {
    _cancel();
  }

  void _scheduleInitialAutoRegion() {
    if (_mode == _Mode.full) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectionLocked || _pressLocal != null || _capturing) {
        return;
      }
      final physical = (widget.cursorPosition ?? cursorPosition)();
      if (!_screen.contains(physical)) return;
      final local = Offset(
        (physical.dx - _screen.left) / _dpr,
        (physical.dy - _screen.top) / _dpr,
      );
      unawaited(_queryAutoRegion(local));
    });
  }

  void _scheduleToolbarMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _toolbarKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final size = box.size;
      if (_measuredToolbarSize != size && size.width > 0 && size.height > 0) {
        setState(() => _measuredToolbarSize = size);
      }
    });
  }

  void _resetInteractionState() {
    _cancelHoverQuery();
    _pressLocal = null;
    _pressMoved = false;
    _pressInsideSelection = false;
    _pressPrimary = false;
    _pressOnLockedSelection = false;
    _pressWasOutside = false;
    _pressOriginSelection = null;
    _lastTapTime = null;
    _lastTapPosition = null;
    _cancelPendingTextPrompt();
    _pressStartedNonTextAnnotation = false;
    _activeTool = null;
    _annotations = const [];
    _draftAnnotation = null;
    _targetWindow = null;
    _clearErrorMessage();
    _hoverQuerySeq++;
    _hoverQueryScheduled = false;
  }

  void _cancelHoverQuery() {
    _hoverThrottleTimer?.cancel();
    _hoverThrottleTimer = null;
    _hoverRegionTimeoutTimer?.cancel();
    _hoverRegionTimeoutTimer = null;
    if (_hoverRegionTimeoutCompleter != null &&
        !_hoverRegionTimeoutCompleter!.isCompleted) {
      _hoverRegionTimeoutCompleter!.complete();
    }
    _hoverRegionTimeoutCompleter = null;
    _hoverQueryScheduled = false;
    _hoverQuerySeq++;
    _lastResolvedHoverLocal = null;
    _lastResolvedRegion = null;
  }

  /// 文字工具单击延迟一个双击间隔再弹输入框：若用户在窗口内再次点击选框，
  /// 双击完成会取消本定时器，避免模态框抢在第二次点击前弹出吞掉完成手势。
  void _scheduleTextAnnotationPrompt(Offset relativePoint) {
    _textPromptTimer?.cancel();
    final seq = ++_textPromptSeq;
    _pendingTextRelativePoint = relativePoint;
    _textPromptTimer = Timer(_doubleClickWindow, () {
      if (!mounted || _capturing || seq != _textPromptSeq) return;
      final point = _pendingTextRelativePoint;
      _pendingTextRelativePoint = null;
      _textPromptTimer = null;
      if (point != null) unawaited(_promptTextAnnotation(point));
    });
  }

  void _cancelPendingTextPrompt() {
    _textPromptTimer?.cancel();
    _textPromptTimer = null;
    _textPromptSeq++;
    _pendingTextRelativePoint = null;
  }

  Duration get _doubleClickWindow =>
      widget.doubleClickTimeout ??
      Duration(milliseconds: systemDoubleClickTimeMs());

  Offset _toPhysical(Offset local) =>
      Offset(_screen.left + local.dx * _dpr, _screen.top + local.dy * _dpr);

  Rect _toScreenRect(Offset a, Offset b) {
    return Rect.fromPoints(_toPhysical(a), _toPhysical(b));
  }

  bool _containsWithBorderSlop(Rect selection, Offset local) {
    final slop = _selectionBorderSlopLogical * _dpr;
    return selection.inflate(slop).contains(_toPhysical(local));
  }

  Offset _toAnnotationPoint(Offset local) {
    final selection = _selection ?? _screen;
    return _toPhysical(local) - selection.topLeft;
  }

  bool get _canCapture => _captureRect != null || _mode == _Mode.full;

  /// 锁定后的普通框选内部可按住拖动平移，用四向十字箭头提示可移动；
  /// 未锁定候选框（内部拖拽是重画）、激活标注工具或非框选模式保持十字准星。
  MouseCursor get _selectionCursor =>
      _mode == _Mode.region && _selectionLocked && _activeTool == null
      ? SystemMouseCursors.move
      : SystemMouseCursors.precise;

  Rect? get _captureRect {
    if (_mode == _Mode.full) return _screen;
    final selection = _selection;
    if (_mode == _Mode.window && selection == null) return null;
    if (selection == null) return null;
    return selection.intersect(_screen);
  }

  Future<void> _queryAutoRegion(Offset local) async {
    if (_mode == _Mode.full || _selectionLocked || _pressLocal != null) return;
    if (_mode == _Mode.window && _windowSelected) return;
    // 仍在已识别的同一选框内部（离边界留 4 逻辑像素余量）时沿用当前候选，
    // 避免光标微动反复触发跨进程 UIA 查询与超时计时器。
    final lastResolved = _lastResolvedHoverLocal;
    final cached = _lastResolvedRegion;
    if (lastResolved != null &&
        cached != null &&
        _selectionLocked == false &&
        (local - lastResolved).distance < 6 &&
        _toLocal(cached).deflate(4).contains(local)) {
      return;
    }
    _lastHoverLocal = local;
    if (_hoverQueryScheduled) return;
    final now = DateTime.now();
    if (now.difference(_lastHoverQueryAt) < const Duration(milliseconds: 32)) {
      _hoverQueryScheduled = true;
      _hoverThrottleTimer?.cancel();
      _hoverThrottleTimer = Timer(const Duration(milliseconds: 32), () {
        _hoverThrottleTimer = null;
        _hoverQueryScheduled = false;
        final pending = _lastHoverLocal;
        if (pending != null && mounted && !_capturing) {
          unawaited(_queryAutoRegion(pending));
        }
      });
      return;
    }
    _lastHoverQueryAt = now;
    final seq = ++_hoverQuerySeq;
    final physical = _toPhysical(local);
    Rect? result;
    ForeignWindow? hoveredWindow;
    if (_mode == _Mode.window) {
      try {
        hoveredWindow = widget.windowAt != null
            ? widget.windowAt!(physical)
            : windowAtPoint(physical);
      } on Object catch (error, stackTrace) {
        stderr.writeln('窗口模式悬停查询异常：$error\n$stackTrace');
        hoveredWindow = null;
      }
      result = hoveredWindow?.bounds;
    } else {
      final pendingRegion = Future<Rect?>.sync(
        () => widget.regionAt != null
            ? widget.regionAt!(physical)
            : regionAtPoint(physical),
      );
      var regionFailed = false;
      final safeRegion = pendingRegion.then<Rect?>(
        (value) => value,
        onError: (Object _) {
          regionFailed = true;
          return null;
        },
      );
      final timeoutCompleter = Completer<void>();
      var timedOut = false;
      _hoverRegionTimeoutCompleter = timeoutCompleter;
      _hoverRegionTimeoutTimer?.cancel();
      _hoverRegionTimeoutTimer = Timer(const Duration(milliseconds: 160), () {
        timedOut = true;
        if (!timeoutCompleter.isCompleted) timeoutCompleter.complete();
      });
      try {
        result = await Future.any<Rect?>([
          safeRegion,
          timeoutCompleter.future.then((_) => null),
        ]);
      } finally {
        if (identical(_hoverRegionTimeoutCompleter, timeoutCompleter)) {
          _hoverRegionTimeoutTimer?.cancel();
          _hoverRegionTimeoutTimer = null;
          _hoverRegionTimeoutCompleter = null;
        }
      }
      if (timedOut) {
        if (seq != _hoverQuerySeq) return;
        // UIA 跨进程遍历大型应用时可能超过 160ms：先把高亮回退到底层窗口
        // 边界避免闪烁消失，并在迟到结果返回且鼠标未移开、未锁定时补更新。
        result ??= _windowBoundsAt(physical);
        final lateSeq = seq;
        final queryLocal = local;
        unawaited(
          safeRegion.then((lateRegion) {
            if (!mounted) return;
            if (regionFailed || lateRegion == null) return;
            if (lateSeq != _hoverQuerySeq ||
                _selectionLocked ||
                _pressLocal != null ||
                _mode == _Mode.full) {
              return;
            }
            final lastLocal = _lastHoverLocal;
            if (lastLocal != null && (lastLocal - queryLocal).distance > 16) {
              return;
            }
            _applyAutoRegionResult(lateRegion);
          }),
        );
      } else if (regionFailed) {
        if (!mounted || seq != _hoverQuerySeq) return;
        // UIA_BUSY / 通道异常只是本次探测不可靠，不是「此处没有组件」：
        // 已有候选高亮时保持不动，避免闪烁或把正确候选顶掉。
        if (_selection != null) return;
        result = _windowBoundsAt(physical);
      }
    }
    if (!mounted ||
        seq != _hoverQuerySeq ||
        _selectionLocked ||
        _pressLocal != null) {
      return;
    }
    final next = _normalizeAutoRegion(result);
    _lastResolvedHoverLocal = local;
    _lastResolvedRegion = next;
    final nextTarget = _mode == _Mode.window ? hoveredWindow : null;
    if (next != _selection || nextTarget != _targetWindow) {
      setState(() {
        _selection = next;
        _targetWindow = nextTarget;
      });
    }
  }

  Rect? _windowBoundsAt(Offset physical) {
    try {
      final window = widget.windowAt != null
          ? widget.windowAt!(physical)
          : windowAtPoint(physical);
      return window?.bounds;
    } on Object catch (error, stackTrace) {
      stderr.writeln('兜底窗口边界查询异常：$error\n$stackTrace');
      return null;
    }
  }

  Rect? _normalizeAutoRegion(Rect? region) {
    if (region == null || region.width < 4 || region.height < 4) return null;
    final clipped = region.intersect(_screen);
    return clipped.isEmpty ? null : clipped;
  }

  void _applyAutoRegionResult(Rect? region) {
    final next = _normalizeAutoRegion(region);
    if (next != _selection) setState(() => _selection = next);
  }

  void _lockSelection(Rect selection) {
    _cancelHoverQuery();
    setState(() {
      _selection = selection;
      _targetWindow = null;
      _selectionLocked = true;
      _activeTool = null;
      _annotations = const [];
      _draftAnnotation = null;
    });
    _syncNativeOverlayState(
      ready:
          _overlayVisible && !_textInputDialogOpen && !_textInputRoutePending,
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_capturing || _awaitingPinReady) return;
    final primary = (event.buttons & kPrimaryButton) != 0;
    if (_mode == _Mode.full) {
      if (primary && _activeTool != null) {
        _pressLocal = event.localPosition;
        _pressPrimary = true;
        _pressStartedNonTextAnnotation =
            _activeTool != OverlayAnnotationTool.text;
        if (_activeTool != OverlayAnnotationTool.text) {
          _beginAnnotation(event.localPosition);
        }
      }
      return;
    }

    if (_mode == _Mode.window) {
      if (!primary) return;
      _pressLocal = event.localPosition;
      _pressMoved = false;
      _pressPrimary = true;
      _pressWasOutside = false;
      // 已选中窗口且激活了标注工具：在选框内直接起草标注，不重选窗口、不清空已有标注。
      if (_windowSelected &&
          _selectionLocked &&
          _activeTool != null &&
          _selection != null &&
          _containsWithBorderSlop(_selection!, event.localPosition)) {
        _pressOnLockedSelection = true;
        _pressStartedNonTextAnnotation =
            _activeTool != OverlayAnnotationTool.text;
        _beginAnnotation(event.localPosition);
        return;
      }
      // 已选中窗口内部普通点击：保持原目标窗口句柄，不因子组件 HWND 改变抓图目标。
      if (_windowSelected &&
          _selection != null &&
          _containsWithBorderSlop(_selection!, event.localPosition)) {
        _pressOnLockedSelection = true;
        return;
      }
      final physical = _toPhysical(event.localPosition);
      final target = widget.windowAt != null
          ? widget.windowAt!(physical)
          : windowAtPoint(physical);
      if (target != null) {
        _pressOnLockedSelection = true;
        setState(() {
          _selection = target.bounds;
          _targetWindow = target;
          _selectionLocked = true;
          _windowSelected = true;
          _activeTool = null;
          _annotations = const [];
          _draftAnnotation = null;
        });
        _syncNativeOverlayState(
          ready:
              _overlayVisible &&
              !_textInputDialogOpen &&
              !_textInputRoutePending,
        );
      } else {
        _pressOnLockedSelection = false;
        _lastTapTime = null;
        _lastTapPosition = null;
      }
      return;
    }

    _pressLocal = event.localPosition;
    _pressMoved = false;
    _pressPrimary = (event.buttons & kPrimaryButton) != 0;
    _pressStartedNonTextAnnotation = false;
    final selection = _selection;
    final inside =
        selection != null &&
        _containsWithBorderSlop(selection, event.localPosition);
    _pressInsideSelection = inside;
    _pressOnLockedSelection = inside && _selectionLocked;
    _pressWasOutside = !(inside && _selectionLocked);
    _pressOriginSelection = _pressWasOutside ? null : selection;

    if (!_pressPrimary) {
      _lastTapTime = null;
      _lastTapPosition = null;
      return;
    }

    // 已激活标注工具且按在锁定的选框内部：先起草稿，抬起时按手势实际位移
    // 决定是否保留标注；文字工具延迟调度弹框，双击优先取消弹框并完成截图。
    if (_pressOnLockedSelection && _activeTool != null) {
      _pressStartedNonTextAnnotation =
          _activeTool != OverlayAnnotationTool.text;
      _beginAnnotation(event.localPosition);
      return;
    }

    if (!inside) {
      _lastTapTime = null;
      _lastTapPosition = null;
    }
    // 只有「已锁定」的选框内部拖动才平移选框；未锁定的自动识别候选框仅作预览，
    // 用户在其内部按下拖动应立即画新框，单击抬起才锁定候选框。
    final canMoveSelection = inside && _selectionLocked;
    _pressWasOutside = !canMoveSelection;
    _pressOriginSelection = canMoveSelection ? selection : null;
    if (canMoveSelection) return;

    if (inside) {
      // 在未锁定候选框内按下但尚未拖动：保留候选预览供单击锁定或双击完成。
      _activeTool = null;
      return;
    }

    // 从选框外按下：先清掉旧标注并进入候选重选状态；拖动画新框，原地松开
    // 则识别并锁定新位置的组件边界。
    final wasLocked = _selectionLocked;
    setState(() {
      _selectionLocked = false;
      _windowSelected = false;
      _targetWindow = null;
      _activeTool = null;
      _annotations = const [];
      _draftAnnotation = null;
    });
    if (wasLocked) {
      _syncNativeOverlayState(
        ready:
            _overlayVisible && !_textInputDialogOpen && !_textInputRoutePending,
      );
    }
  }

  void _beginAnnotation(Offset local) {
    final tool = _activeTool;
    if (tool == null) return;
    if (tool == OverlayAnnotationTool.text) {
      // 锁定选框内的文字落点延迟到 _onPointerUp 统一调度，保证双击优先完成。
      return;
    }
    setState(() {
      _draftAnnotation = OverlayAnnotation(
        tool: tool,
        color: _annotationColor,
        points: [_toAnnotationPoint(local)],
      );
    });
  }

  void _onPointerMove(PointerEvent event) {
    if (_capturing || _awaitingPinReady) return;
    if (_mode == _Mode.full) {
      if (_pressLocal != null && _draftAnnotation != null) {
        setState(() {
          _draftAnnotation = _draftAnnotation!.updatedWith(
            _toAnnotationPoint(event.localPosition),
          );
        });
      }
      return;
    }
    if (_mode == _Mode.window) {
      if (_pressLocal != null) {
        if (_draftAnnotation != null &&
            _activeTool != OverlayAnnotationTool.text) {
          setState(() {
            _draftAnnotation = _draftAnnotation!.updatedWith(
              _toAnnotationPoint(event.localPosition),
            );
          });
          return;
        }
        if (!_pressMoved &&
            event is PointerMoveEvent &&
            (event.localPosition - _pressLocal!).distance > _dragSlopLogical) {
          _pressMoved = true;
        }
        return;
      }
      if (_windowSelected) return;
      unawaited(_queryAutoRegion(event.localPosition));
      return;
    }

    if (_pressLocal != null) {
      if (_draftAnnotation != null &&
          _activeTool != OverlayAnnotationTool.text) {
        setState(() {
          _draftAnnotation = _draftAnnotation!.updatedWith(
            _toAnnotationPoint(event.localPosition),
          );
        });
        return;
      }
      if (!_pressPrimary) return;
      if (!_pressMoved &&
          (event.localPosition - _pressLocal!).distance > _dragSlopLogical) {
        _pressMoved = true;
        _hoverQuerySeq++;
        _annotations = const [];
        _draftAnnotation = null;
        _activeTool = null;
      }
      if (_pressMoved) {
        if (_pressWasOutside) {
          setState(() {
            _targetWindow = null;
            _selection = _toScreenRect(_pressLocal!, event.localPosition);
          });
        } else {
          final originRect = _pressOriginSelection;
          if (originRect != null) {
            final delta =
                _toPhysical(event.localPosition) - _toPhysical(_pressLocal!);
            final maxDx = _screen.right - originRect.width;
            final minDx = _screen.left;
            final targetLeft = maxDx >= minDx
                ? (originRect.left + delta.dx).clamp(minDx, maxDx)
                : minDx;
            final maxDy = _screen.bottom - originRect.height;
            final minDy = _screen.top;
            final targetTop = maxDy >= minDy
                ? (originRect.top + delta.dy).clamp(minDy, maxDy)
                : minDy;
            final moved = originRect.shift(
              Offset(targetLeft - originRect.left, targetTop - originRect.top),
            );
            setState(() {
              _targetWindow = null;
              _selection = moved;
            });
          }
        }
      }
      return;
    }

    if (event is PointerHoverEvent) {
      unawaited(_queryAutoRegion(event.localPosition));
    }
  }

  bool _isMeaningfulDraft(
    OverlayAnnotation draft,
    Offset localPress,
    Offset localRelease,
  ) {
    final slopLogical = _dragSlopLogical;
    if (draft.tool == OverlayAnnotationTool.brush) {
      var minX = double.infinity;
      var minY = double.infinity;
      var maxX = double.negativeInfinity;
      var maxY = double.negativeInfinity;
      var length = 0.0;
      Offset? prev;
      for (final p in draft.points) {
        final lp = p / _dpr;
        if (lp.dx < minX) minX = lp.dx;
        if (lp.dy < minY) minY = lp.dy;
        if (lp.dx > maxX) maxX = lp.dx;
        if (lp.dy > maxY) maxY = lp.dy;
        if (prev != null) length += (lp - prev).distance;
        prev = lp;
      }
      // 小圈/折线即使首尾重合，只要轨迹包围盒或累计长度超过阈值就保留。
      return length > slopLogical * 1.5 ||
          (maxX - minX) > slopLogical ||
          (maxY - minY) > slopLogical;
    }
    return (localRelease - localPress).distance > slopLogical;
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_mode == _Mode.full) {
      final press = _pressLocal;
      _pressLocal = null;
      _pressPrimary = false;
      _pressStartedNonTextAnnotation = false;
      if (_activeTool == OverlayAnnotationTool.text && press != null) {
        if ((event.localPosition - press).distance <= _dragSlopLogical) {
          unawaited(_promptTextAnnotation(_toAnnotationPoint(press)));
        }
        return;
      }
      final pressLogical = press ?? event.localPosition;
      if (_draftAnnotation != null) {
        final draft = _draftAnnotation!.updatedWith(
          _toAnnotationPoint(event.localPosition),
        );
        _draftAnnotation = null;
        if (_isMeaningfulDraft(draft, pressLogical, event.localPosition)) {
          setState(() {
            _annotations = [..._annotations, draft];
          });
        } else if (mounted) {
          setState(() {});
        }
      }
      return;
    }
    if (_mode == _Mode.window) {
      if (!_pressPrimary || _pressLocal == null) return;
      final wasMoved =
          _pressMoved ||
          (event.localPosition - _pressLocal!).distance > _dragSlopLogical;
      final onLocked = _pressOnLockedSelection;
      final nonTextStroke = _pressStartedNonTextAnnotation;
      final pressDownLocal = _pressLocal!;
      _pressLocal = null;
      _pressMoved = false;
      _pressPrimary = false;
      _pressOnLockedSelection = false;
      _pressStartedNonTextAnnotation = false;
      if (_draftAnnotation != null) {
        final draft = _draftAnnotation!.updatedWith(
          _toAnnotationPoint(event.localPosition),
        );
        _draftAnnotation = null;
        final keep =
            nonTextStroke &&
            _isMeaningfulDraft(draft, pressDownLocal, event.localPosition);
        if (keep) {
          _lastTapTime = null;
          _lastTapPosition = null;
          setState(() {
            _annotations = [..._annotations, draft];
          });
          return;
        }
        setState(() {});
      }
      if (wasMoved || !onLocked || _captureRect == null) {
        _lastTapTime = null;
        _lastTapPosition = null;
        return;
      }
      final lastTime = _lastTapTime;
      final lastPosition = _lastTapPosition;
      final elapsed = lastTime == null ? null : event.timeStamp - lastTime;
      final isDoubleTap =
          elapsed != null &&
          lastPosition != null &&
          elapsed >= Duration.zero &&
          elapsed <= _doubleClickWindow &&
          (event.localPosition - lastPosition).distance <=
              _doubleTapSlopLogical;
      if (isDoubleTap) {
        _cancelPendingTextPrompt();
        _lastTapTime = null;
        _lastTapPosition = null;
        unawaited(_captureGuarded(pin: false));
        return;
      }
      _lastTapTime = event.timeStamp;
      _lastTapPosition = event.localPosition;
      if (_activeTool == OverlayAnnotationTool.text) {
        _scheduleTextAnnotationPrompt(_toAnnotationPoint(event.localPosition));
      }
      return;
    }
    if (_mode != _Mode.region || _pressLocal == null) return;
    final pressDownLocal = _pressLocal!;
    final wasMoved = _pressMoved;
    final inside = _pressInsideSelection;
    final onLocked = _pressOnLockedSelection;
    final wasOutside = _pressWasOutside;
    final primary = _pressPrimary;
    final nonTextStroke = _pressStartedNonTextAnnotation;

    _pressLocal = null;
    _pressMoved = false;
    _pressInsideSelection = false;
    _pressOnLockedSelection = false;
    _pressWasOutside = false;
    _pressOriginSelection = null;
    _pressPrimary = false;
    _pressStartedNonTextAnnotation = false;
    if (!primary) return;

    if (_draftAnnotation != null) {
      final draft = _draftAnnotation!.updatedWith(
        _toAnnotationPoint(event.localPosition),
      );
      _draftAnnotation = null;
      final keep =
          nonTextStroke &&
          _isMeaningfulDraft(draft, pressDownLocal, event.localPosition);
      if (keep) {
        _lastTapTime = null;
        _lastTapPosition = null;
        setState(() {
          _annotations = [..._annotations, draft];
        });
        return;
      }
    }

    if (wasMoved) {
      _lastTapTime = null;
      _lastTapPosition = null;
      final selection = _selection;
      if (selection == null || selection.width < 3 || selection.height < 3) {
        _setSelectionLockedFalse(() {
          _selection = null;
          _targetWindow = null;
        });
        return;
      }
      _lockSelection(selection);
      return;
    }

    if (!inside) {
      _lastTapTime = null;
      _lastTapPosition = null;
      if (wasOutside) {
        unawaited(_selectRegionAtRelease(event.localPosition));
      } else {
        _setSelectionLockedFalse(() {
          _selection = null;
          _targetWindow = null;
        });
      }
      return;
    }

    final lastTime = _lastTapTime;
    final lastPosition = _lastTapPosition;
    final elapsed = lastTime == null ? null : event.timeStamp - lastTime;
    final isDoubleTap =
        elapsed != null &&
        lastPosition != null &&
        elapsed >= Duration.zero &&
        elapsed <= _doubleClickWindow &&
        (event.localPosition - lastPosition).distance <= _doubleTapSlopLogical;
    if (isDoubleTap) {
      _lastTapTime = null;
      _lastTapPosition = null;
      _cancelPendingTextPrompt();
      unawaited(_captureGuarded(pin: false));
      return;
    }

    _lastTapTime = event.timeStamp;
    _lastTapPosition = event.localPosition;
    if (inside && onLocked && _activeTool == OverlayAnnotationTool.text) {
      _scheduleTextAnnotationPrompt(_toAnnotationPoint(event.localPosition));
      return;
    }
    if (inside && !onLocked) {
      final selection = _selection;
      if (selection != null) _lockSelection(selection);
    }
  }

  Future<void> _selectRegionAtRelease(Offset local) async {
    final seq = ++_hoverQuerySeq;
    final physical = _toPhysical(local);
    Rect? found;
    try {
      found = widget.regionAt != null
          ? await widget.regionAt!(physical)
          : await regionAtPoint(physical);
    } on Object catch (error, stackTrace) {
      stderr.writeln('松手组件识别异常，回退窗口边界：$error\n$stackTrace');
      found = _windowBoundsAt(physical);
    }
    if (!mounted || seq != _hoverQuerySeq || _pressLocal != null) return;
    if (found != null && found.width >= 4 && found.height >= 4) {
      final clipped = found.intersect(_screen);
      if (!clipped.isEmpty) {
        _targetWindow = null;
        _lockSelection(clipped);
        return;
      }
    }
    _setSelectionLockedFalse(() {
      _selection = null;
      _targetWindow = null;
    });
  }

  void _setSelectionLockedFalse(VoidCallback mutate) {
    final wasLocked = _selectionLocked;
    setState(() {
      mutate();
      _selectionLocked = false;
    });
    if (wasLocked) {
      _syncNativeOverlayState(
        ready:
            _overlayVisible && !_textInputDialogOpen && !_textInputRoutePending,
      );
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pressLocal = null;
    _pressMoved = false;
    _pressInsideSelection = false;
    _pressPrimary = false;
    _pressOnLockedSelection = false;
    _pressWasOutside = false;
    _pressOriginSelection = null;
    _draftAnnotation = null;
    _cancelPendingTextPrompt();
    if (mounted) {
      setState(() => _targetWindow = null);
    }
  }

  void _undoAnnotation() {
    if (_annotations.isEmpty) return;
    setState(
      () => _annotations = _annotations.sublist(0, _annotations.length - 1),
    );
  }

  Future<void> _promptTextAnnotation(Offset relativePoint) async {
    if (_textInputDialogOpen) return;
    _setTextInputDialogOpen(true);
    // 必须等原生 setOverlayState(false) 在主线程真正生效后再 showDialog：
    // 对话框是遮罩 HWND 内的 Flutter 路由而非独立窗口，若原生仍在拦截，
    // 用户输入 q/w/e 或回车会被原生吞掉、又被 Dart 因文本框聚焦丢弃。
    await _nativeInterceptChain;
    if (!mounted || !_textInputDialogOpen) return;
    try {
      final text = await showDialog<String>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => const _TextAnnotationDialog(),
      );
      if (!mounted || text == null || text.trim().isEmpty) return;
      setState(() {
        _annotations = [
          ..._annotations,
          OverlayAnnotation(
            tool: OverlayAnnotationTool.text,
            color: _annotationColor,
            points: [relativePoint],
            text: text,
          ),
        ];
      });
    } finally {
      if (mounted) {
        // 先置路由退出中标志再关对话框标志：两者间不允许出现一次多余的
        // enabled=true 同步把原生拦截在弹窗关闭动画期间提前打开。
        _textInputRoutePending = true;
      }
      _setTextInputDialogOpen(false);
      if (mounted) {
        // 关闭动画期间路由仍在焦点树里，等下一帧确保焦点回到遮罩根节点
        // 再恢复原生快捷键拦截，避免弹窗尚未完全退出时快捷键已生效。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _textInputRoutePending = false;
          if (!mounted) return;
          if (!_textInputDialogOpen) {
            _rootFocusNode.requestFocus();
          }
          _syncNativeOverlayState(
            ready:
                _overlayVisible &&
                !_textInputDialogOpen &&
                !_textInputRoutePending,
          );
        });
      }
    }
  }

  void _setTextInputDialogOpen(bool open) {
    if (_textInputDialogOpen == open) return;
    _textInputDialogOpen = open;
    _syncNativeOverlayState(
      ready: _overlayVisible && !open && !_textInputRoutePending,
    );
  }

  bool _isTextInputFocused() {
    if (_textInputDialogOpen || _textInputRoutePending) return true;
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText ||
        context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  Set<String> _activeNativeBindingKeys() {
    if (_awaitingPinReady && _overlayVisible) {
      return {_bindings[CaptureAction.cancel] ?? 'escape', 'escape'};
    }
    if (!_ready ||
        !_overlayVisible ||
        _textInputDialogOpen ||
        _textInputRoutePending ||
        _capturing) {
      return const {};
    }
    return {
      ..._keyActions.keys.where((k) => !isReservedCaptureOverlayKey(k)),
      if (_selectionLocked) ...const {'a', 'r', 'o', 'b', 't', 'ctrl+z'},
    };
  }

  /// 串行化原生过滤状态更新，并按目标状态签名去重：
  /// 相同状态直接复用已在执行的链，因此 `await _nativeInterceptChain`
  /// 即可保证原生已处于目标开关状态；不同状态严格按序生效，不会被晚到的旧 Future 覆盖。
  void _syncNativeOverlayState({required bool ready}) {
    final hwnd = _selfHwnd;
    final enabled =
        ready &&
        _overlayVisible &&
        hwnd != null &&
        hwnd > 0 &&
        !_textInputDialogOpen &&
        !_textInputRoutePending &&
        (!_capturing || _awaitingPinReady);
    final keys = enabled
        ? (_activeNativeBindingKeys().toList()..sort())
        : <String>[];
    final signature = '$enabled|$hwnd|${keys.join(',')}';
    if (signature == _lastNativeOverlaySignature) return;
    _lastNativeOverlaySignature = signature;
    final previous = _nativeInterceptChain;
    _nativeInterceptChain = () async {
      await previous.catchError((Object _) {});
      try {
        // 原子单次调用：避免键位与开关分开发送出现半开状态。
        final applied = await _nativeKeyChannel.invokeMethod<bool>(
          'setOverlayState',
          {'root': hwnd, 'keys': keys, 'enabled': enabled},
        );
        // 原生在窗口无效/通道不可用时返回 false，据实记录本地拦截状态。
        _nativeInterceptEnabled = enabled && (applied ?? false);
      } on Object {
        // 非 Windows、测试未挂载通道或引擎销毁中：退回 Flutter 键盘事件流。
        _nativeInterceptEnabled = false;
        if (_lastNativeOverlaySignature == signature) {
          _lastNativeOverlaySignature = null;
        }
      }
    }();
  }

  Future<bool> _onNativeOverlayKeyCall(MethodCall call) async {
    if (call.method != 'keyDown') return false;
    final args = call.arguments;
    final rawKey = args is Map ? args['key'] as String? : null;
    if (rawKey == null) return false;
    final key = normalizeCaptureHotkey(rawKey);
    if (key == null || !_isAcceleratorActive(key)) return false;
    _handleAccelerator(key);
    return true;
  }

  bool _isAcceleratorActive(String accelerator) {
    if (_awaitingPinReady && !_isTextInputFocused()) {
      return accelerator == 'escape' ||
          accelerator == (_bindings[CaptureAction.cancel] ?? 'escape');
    }
    if (!_ready || _capturing || _isTextInputFocused()) return false;
    if (accelerator == 'ctrl+z') return _selectionLocked;
    if (_keyActions.containsKey(accelerator)) return true;
    if (!_selectionLocked) return false;
    return const {'a', 'r', 'o', 'b', 't'}.contains(accelerator);
  }

  void _handleAccelerator(String accelerator) {
    if (_awaitingPinReady) {
      if (_isAcceleratorActive(accelerator)) _cancel();
      return;
    }
    if (accelerator == 'ctrl+z') {
      if (_selectionLocked && !_capturing) _undoAnnotation();
      return;
    }
    final action = _keyActions[accelerator];
    if (action != null) {
      _runAction(action);
      return;
    }
    if (!_selectionLocked || _capturing) return;
    final tool = switch (accelerator) {
      'a' => OverlayAnnotationTool.arrow,
      'r' => OverlayAnnotationTool.rect,
      'b' => OverlayAnnotationTool.brush,
      't' => OverlayAnnotationTool.text,
      'o' => OverlayAnnotationTool.ellipse,
      _ => null,
    };
    if (tool != null) {
      _cancelPendingTextPrompt();
      setState(() {
        _activeTool = _activeTool == tool ? null : tool;
      });
    }
  }

  void _setMode(_Mode mode) {
    final nextScreen = widget.virtualScreenRect ?? _screen;
    setState(() {
      _resetInteractionState();
      _mode = mode;
      _screen = nextScreen;
      _dpr = _resolveDevicePixelRatio();
      _selection = mode == _Mode.full ? _screen : null;
      _targetWindow = null;
      _selectionLocked = mode == _Mode.full;
      _windowSelected = false;
    });
    _syncNativeOverlayState(
      ready:
          _overlayVisible && !_textInputDialogOpen && !_textInputRoutePending,
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_isTextInputFocused()) return KeyEventResult.ignored;
    if (_awaitingPinReady && event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }
    final accelerator = _acceleratorOf(event);
    if (accelerator != null && _isAcceleratorActive(accelerator)) {
      _handleAccelerator(accelerator);
      return KeyEventResult.handled;
    }
    // 未绑定为动作的 Enter/Space 绝不透传给工具栏按钮默认 ActivateIntent，
    // 防止把「完成」改走后焦点按钮劫持回车/空格误触发钉图或模式切换。
    if (accelerator == 'enter' || accelerator == 'space') {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String? _acceleratorOf(KeyEvent event) {
    final key = captureKeyName(event.logicalKey);
    if (key == null) return null;
    final keyboard = HardwareKeyboard.instance;
    return [
      if (keyboard.isControlPressed) 'ctrl',
      if (keyboard.isShiftPressed) 'shift',
      if (keyboard.isAltPressed) 'alt',
      if (keyboard.isMetaPressed) 'win',
      key,
    ].join('+');
  }

  void _runAction(CaptureAction action) {
    switch (action) {
      case CaptureAction.region:
        _setMode(_Mode.region);
      case CaptureAction.window:
        _setMode(_Mode.window);
      case CaptureAction.full:
        _setMode(_Mode.full);
      case CaptureAction.copy:
        unawaited(_captureGuarded(pin: false));
      case CaptureAction.pin:
        unawaited(_captureGuarded(pin: true));
      case CaptureAction.cancel:
        _cancel();
    }
  }

  Future<void> _captureGuarded({required bool pin}) async {
    if (_capturing || _captureRect == null) return;
    final run = ++_captureRunSeq;
    _errorMessageTimer?.cancel();
    setState(() {
      _capturing = true;
      _errorMessage = null;
    });
    _syncNativeOverlayState(ready: false);
    var outcome = CaptureOutcome.failed;
    String? failureMessage;
    WindowController? pinController;
    try {
      final result = await _capture(
        pin: pin,
        onPinWindowCreated: (controller) => pinController = controller,
      );
      outcome = result.outcome;
      failureMessage = result.failureMessage;
    } on Object catch (error, stackTrace) {
      stderr.writeln('截图处理失败：$error\n$stackTrace');
    }
    if (!mounted) return;
    if (outcome == CaptureOutcome.copied || outcome == CaptureOutcome.pinned) {
      // 已打开的历史窗口静默刷新列表（未打开时不创建任何窗口、不抢焦点）。
      unawaited(notifyOpenScreenshotWindows(ScreenshotWindowKind.history));
      // 钉图在子引擎里完成首帧渲染并 show() 之前，遮罩保持可见，
      // 在原选框位置铺定格原图 + 蓝框，做到画面连续不空屏；等钉图确认
      // 显示（或超时兜底）后再隐藏遮罩。
      if (pin && outcome == CaptureOutcome.pinned) {
        setState(() {
          _awaitingPinReady = true;
        });
        _rootFocusNode.requestFocus();
        _syncNativeOverlayState(ready: true);
        await _waitForPinWindowShown(pinController, run);
        if (!mounted || run != _captureRunSeq) return;
        _awaitingPinReady = false;
      }
      _setOverlayCaptureExcluded(false);
      try {
        await windowManager.hide();
      } on Object catch (error, stackTrace) {
        stderr.writeln('完成后隐藏遮罩异常：$error\n$stackTrace');
      }
      if (!mounted || run != _captureRunSeq) return;
      _resetAfterHide();
      return;
    }
    // 非 WDA 回退路径抓图前已隐藏遮罩（WDA 路径遮罩全程可见）；失败统一确保遮罩可见以便原地重试。
    // 恢复显示完成前保持 _capturing = true，防止重试的 hide 与这里的 show 交错。
    try {
      _setOverlayCaptureExcluded(true);
      await windowManager.show(inactive: false);
      await windowManager.setAlwaysOnTop(true);
      await windowManager.focus();
      _overlayVisible = true;
    } on Object catch (error, stackTrace) {
      stderr.writeln('失败后恢复显示遮罩异常：$error\n$stackTrace');
    }
    if (!mounted || run != _captureRunSeq) return;
    setState(() {
      _capturing = false;
      _clearFrozenPreview();
    });
    _syncNativeOverlayState(
      ready:
          _overlayVisible && !_textInputDialogOpen && !_textInputRoutePending,
    );
    _showErrorMessage(failureMessage ?? '截图失败，选框已保留，请重试');
  }

  List<OverlayAnnotation> _annotationsForOrigin(Offset origin) {
    final selection = _selection ?? _screen;
    final delta = selection.topLeft - origin;
    if (delta == Offset.zero) return List<OverlayAnnotation>.of(_annotations);
    return [
      for (final item in _annotations)
        OverlayAnnotation(
          tool: item.tool,
          color: item.color,
          points: [for (final p in item.points) p + delta],
          text: item.text,
          strokeWidth: item.strokeWidth,
        ),
    ];
  }

  Future<({CaptureOutcome outcome, String? failureMessage})> _capture({
    required bool pin,
    void Function(WindowController controller)? onPinWindowCreated,
  }) async {
    final rect = _captureRect;
    if (rect == null || rect.isEmpty) {
      return (outcome: CaptureOutcome.failed, failureMessage: '抓图区域无效，请重新框选');
    }
    // 窗口模式优先使用已选中的目标窗口句柄；仅兼容旧的仅设 _selection 路径时兜底重查。
    // 绝不因窗口几何中心后来被弹窗覆盖而改抓另一个窗口。
    var targetWindow = _mode == _Mode.window ? _targetWindow : null;
    if (targetWindow == null && _mode == _Mode.window && _selection != null) {
      try {
        targetWindow = widget.windowAt != null
            ? widget.windowAt!(_selection!.center)
            : windowAtPoint(_selection!.center);
      } on Object catch (error, stackTrace) {
        stderr.writeln('窗口目标兜底查询异常：$error\n$stackTrace');
        targetWindow = null;
      }
    }
    final isWindowCapture = targetWindow != null;
    Rect? liveWindowBounds;
    if (targetWindow != null && Platform.isWindows) {
      try {
        final live = physicalWindowRect(targetWindow.hwnd);
        if (live != null && live.width >= 1 && live.height >= 1) {
          liveWindowBounds = live;
        }
      } on Object catch (error, stackTrace) {
        stderr.writeln('读取目标窗口最新外框失败，沿用选中快照：$error\n$stackTrace');
      }
    }
    final captureRectBounds = isWindowCapture
        ? (liveWindowBounds ?? targetWindow.bounds)
        : null;
    final captureBounds = captureRectBounds ?? rect;
    final origin = captureBounds.topLeft;
    final annotations = _annotationsForOrigin(origin);
    final hwnd = await _tryGetWindowId();
    // 优先用 WDA_EXCLUDEFROMCAPTURE 让截屏 API 忽略遮罩：遮罩窗口本身全程可见，
    // 用户眼前的选框画面连一帧都不消失。
    final excluded = _setOverlayCaptureExcluded(true, hwnd: hwnd);
    if (!excluded) {
      // 老系统回退：抓图瞬间隐藏遮罩并刷桌面合成；抓完立刻铺定格图过渡。
      _overlayVisible = false;
      _syncNativeOverlayState(ready: false);
      await windowManager.hide();
      if (widget.beforePixels != null) {
        await widget.beforePixels!(hwnd ?? 0);
      } else if (hwnd != null) {
        hideWindowImmediately(hwnd);
        disableWindowTransitions(hwnd);
        flushDesktopComposition();
        flushDesktopComposition();
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
    } else if (hwnd != null) {
      if (widget.beforePixels != null) await widget.beforePixels!(hwnd);
      disableWindowTransitions(hwnd);
    }
    Uint8List? png;
    var width = 0;
    var height = 0;
    if (isWindowCapture) {
      png = await _captureWindowPixelsSafely(targetWindow.hwnd, captureBounds);
      if (png != null) {
        final size = _pngSize(png);
        width = size.width;
        height = size.height;
      }
    } else {
      try {
        png = widget.captureScreenPixels != null
            ? widget.captureScreenPixels!(captureBounds)
            : await captureRectAsync(captureBounds);
      } on Object catch (error, stackTrace) {
        stderr.writeln('屏幕区域抓图失败：$error\n$stackTrace');
        png = null;
      }
      width = captureBounds.width.round();
      height = captureBounds.height.round();
    }
    if (png != null) {
      final decodedSize = _pngSize(png);
      if (decodedSize.width > 0 && decodedSize.height > 0) {
        width = decodedSize.width;
        height = decodedSize.height;
      }
    }
    if (png != null && annotations.isNotEmpty) {
      final composited = await renderAnnotatedPng(png, annotations);
      if (composited != null) png = composited;
    }
    // 钉图时抓完像素后立刻在原位置显示定格原图 + 蓝色识别框，等钉图窗口
    // 回报已显示后再撤掉；普通「完成」直接隐藏遮罩，无需解码全尺寸预览图。
    if (pin && png != null && mounted) {
      final previewImage = await _decodePreviewImage(png);
      if (previewImage != null && mounted) {
        _clearFrozenPreview(disposeImage: false);
        setState(() {
          _frozenPreviewImage = previewImage;
          _frozenPreviewPhysicalRect = captureBounds;
        });
        if (!excluded) {
          // 非 WDA 回退路径抓图前隐藏了遮罩：定格帧解码后必须以 SW_SHOWNOACTIVATE
          // 立即无焦点抢占地上屏，盖住钉图子引擎冷启动期，否则用户裸看空桌面数秒。
          _overlayVisible = true;
          try {
            if (hwnd != null) showWindowNoActivate(hwnd);
            await windowManager.show(inactive: true);
            await windowManager.setAlwaysOnTop(true);
          } on Object catch (error) {
            stderr.writeln('回退路径恢复定格遮罩显示异常：$error');
          }
        }
        if (!mounted) {
          return (outcome: CaptureOutcome.cancelled, failureMessage: null);
        }
        // 让出一帧渲染机会，确保定格原图真正上屏后再进入剪贴板编码与写库，
        // 避免用户先看到旧界面卡顿、随后才跳变。带超时兜底兼容锁帧测试。
        await Future.any<void>([
          WidgetsBinding.instance.endOfFrame,
          Future<void>.delayed(const Duration(milliseconds: 100)),
        ]);
      }
    }
    final outcome = await finishCapture(
      args: widget.args,
      png: png,
      width: width,
      height: height,
      pin: pin,
      origin: origin,
      copyToClipboardFn: widget.copyToClipboardFn,
      onPinWindowCreated: onPinWindowCreated,
    );
    final failureMessage = switch (outcome) {
      CaptureOutcome.failed =>
        png == null ? '抓图失败，选框已保留，请重试' : '剪贴板被占用，写入失败，请重试',
      CaptureOutcome.pinFailed => '钉图保存失败：截图已复制到剪贴板并写入历史，可在历史窗口查看',
      _ => null,
    };
    return (outcome: outcome, failureMessage: failureMessage);
  }

  Future<Uint8List?> _captureWindowPixelsSafely(
    int hwnd,
    Rect fallbackBounds,
  ) async {
    try {
      if (widget.captureWindowPixels != null) {
        return widget.captureWindowPixels!(hwnd);
      }
      return await captureWindowSafe(hwnd, fallbackBounds: fallbackBounds);
    } on Object catch (error, stackTrace) {
      stderr.writeln('窗口抓图失败（hwnd=$hwnd）：$error\n$stackTrace');
      return null;
    }
  }

  void _resetAfterHide() {
    if (!mounted) return;
    _captureRunSeq++;
    _overlayVisible = false;
    setState(() {
      _resetInteractionState();
      _mode = _Mode.region;
      _selection = null;
      _targetWindow = null;
      _selectionLocked = false;
      _windowSelected = false;
      _capturing = false;
      _awaitingPinReady = false;
      _errorMessage = null;
      _clearFrozenPreview();
    });
    _syncNativeOverlayState(ready: false);
  }

  void _clearFrozenPreview({bool disposeImage = true}) {
    final old = _frozenPreviewImage;
    _frozenPreviewImage = null;
    _frozenPreviewPhysicalRect = null;
    if (disposeImage) old?.dispose();
  }

  Future<ui.Image?> _decodePreviewImage(Uint8List png) async {
    try {
      final codec = await ui.instantiateImageCodec(png);
      try {
        final frame = await codec.getNextFrame();
        return frame.image;
      } finally {
        codec.dispose();
      }
    } on Object {
      return null;
    }
  }

  bool _setOverlayCaptureExcluded(bool excluded, {int? hwnd}) {
    final targetHwnd = hwnd ?? _selfHwnd;
    if (targetHwnd == null || targetHwnd <= 0) return false;
    bool ok;
    try {
      final fn = widget.setCaptureExclusion;
      ok = fn != null ? fn(targetHwnd, excluded) : false;
    } on Object {
      ok = false;
    }
    return ok;
  }

  Future<void> _waitForPinWindowShown(
    WindowController? controller,
    int run,
  ) async {
    if (controller == null) return;
    final confirmed = await waitForPinWindowShown(
      controller,
      timeout: widget.pinReadyTimeout,
      isCancelled: () =>
          !mounted || run != _captureRunSeq || !_awaitingPinReady,
    );
    if (!confirmed && mounted && run == _captureRunSeq && _awaitingPinReady) {
      // 兜底：子引擎异常迟迟未回报时，显式调一次原生 show，绝不让钉图丢失。
      // 仅限本次运行未被取消（Esc / 重新呼出）时执行。
      try {
        await controller.show();
      } on Object {
        // 窗口可能已关闭。
      }
    }
  }

  ({int width, int height}) _pngSize(Uint8List png) {
    if (png.length < 24) return (width: 0, height: 0);
    int be32(int at) =>
        (png[at] << 24) |
        (png[at + 1] << 16) |
        (png[at + 2] << 8) |
        png[at + 3];
    return (width: be32(16), height: be32(20));
  }

  void _cancel() {
    if (_capturing && !_awaitingPinReady) return;
    _captureRunSeq++;
    _awaitingPinReady = false;
    _closeTextDialogIfOpen();
    _overlayVisible = false;
    _setOverlayCaptureExcluded(false);
    _syncNativeOverlayState(ready: false);
    unawaited(windowManager.hide());
    _resetAfterHide();
  }

  Future<int?> _tryGetWindowId() async {
    try {
      return await windowManager.getId();
    } on Object catch (error, stackTrace) {
      stderr.writeln('获取遮罩窗口句柄失败：$error\n$stackTrace');
      return null;
    }
  }

  Rect _toLocal(Rect physical) => Rect.fromLTRB(
    (physical.left - _screen.left) / _dpr,
    (physical.top - _screen.top) / _dpr,
    (physical.right - _screen.left) / _dpr,
    (physical.bottom - _screen.top) / _dpr,
  );

  @override
  Widget build(BuildContext context) {
    final frozenImage = _frozenPreviewImage;
    final frozenPhysical = _frozenPreviewPhysicalRect;
    if (_capturing && frozenImage != null && frozenPhysical != null) {
      return _buildFrozenPreview(frozenImage, frozenPhysical);
    }
    _scheduleToolbarMeasure();
    final localSelection = _selection == null ? null : _toLocal(_selection!);
    final toolbarSize = _selectionLocked
        ? (_measuredToolbarSize ?? _fallbackToolbarSize)
        : (_measuredToolbarSize ?? _fallbackCompactToolbarSize);
    final viewportSize = Size(_screen.width / _dpr, _screen.height / _dpr);
    final Offset toolbarOffset;
    if (_selectionLocked) {
      final placement = placeSelectionToolbar(
        selection: localSelection!,
        toolbarSize: toolbarSize,
        viewportSize: viewportSize,
        margin: _toolbarMargin,
      );
      toolbarOffset = placement.topLeft;
    } else {
      toolbarOffset = Offset(
        ((viewportSize.width - toolbarSize.width) / 2)
            .clamp(0.0, viewportSize.width)
            .toDouble(),
        _toolbarMargin,
      );
    }

    return Scaffold(
      key: const Key('capture-overlay-root'),
      backgroundColor: Colors.transparent,
      body: Focus(
        focusNode: _rootFocusNode,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: Stack(
          children: [
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.precise,
                opaque: false,
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onPointerDown,
                  onPointerHover: _onPointerMove,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerUp,
                  onPointerCancel: _onPointerCancel,
                  child: CustomPaint(
                    painter: _OverlayPainter(selection: localSelection),
                  ),
                ),
              ),
            ),
            if (localSelection != null)
              Positioned(
                left: localSelection.left,
                top: localSelection.top,
                width: localSelection.width,
                height: localSelection.height,
                child: MouseRegion(
                  key: const Key('selection-cursor-region'),
                  cursor: _selectionCursor,
                  opaque: false,
                  hitTestBehavior: HitTestBehavior.translucent,
                  child: const SizedBox.expand(),
                ),
              ),
            if (localSelection != null &&
                (_annotations.isNotEmpty || _draftAnnotation != null))
              Positioned(
                left: localSelection.left,
                top: localSelection.top,
                width: localSelection.width,
                height: localSelection.height,
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: OverlayAnnotationPainter(
                      annotations: _annotations,
                      pixelRatio: _dpr,
                      draft: _draftAnnotation,
                    ),
                  ),
                ),
              ),
            if (localSelection != null)
              Positioned(
                left: localSelection.left + 6,
                top: localSelection.top + 6,
                child: IgnorePointer(
                  child: _SizeBadge(
                    key: const Key('selection-size-badge'),
                    text:
                        '${_selection!.width.round()} × ${_selection!.height.round()}',
                  ),
                ),
              ),
            Positioned(
              left: toolbarOffset.dx,
              top: toolbarOffset.dy,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {},
                child: Focus(
                  descendantsAreFocusable: false,
                  child: _SelectionToolbar(
                    key: _toolbarKey,
                    compact: !_selectionLocked,
                    mode: _mode,
                    bindings: _bindings,
                    canCapture: _canCapture,
                    activeTool: _activeTool,
                    color: _annotationColor,
                    hasAnnotations: _annotations.isNotEmpty,
                    onMode: _setMode,
                    onTool: (tool) {
                      _cancelPendingTextPrompt();
                      setState(() {
                        _activeTool = _activeTool == tool ? null : tool;
                      });
                    },
                    onColor: (c) => setState(() => _annotationColor = c),
                    onUndo: _undoAnnotation,
                    onCopy: () => unawaited(_captureGuarded(pin: false)),
                    onPin: () => unawaited(_captureGuarded(pin: true)),
                    onCancel: _cancel,
                  ),
                ),
              ),
            ),
            if (_errorMessage != null)
              Positioned(
                top: 24,
                left: 0,
                right: 0,
                child: Center(
                  child: IgnorePointer(
                    child: Material(
                      color: Colors.transparent,
                      child: Container(
                        key: const Key('capture-overlay-error'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xF21E2530),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFFE53935),
                            width: 1.5,
                          ),
                        ),
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 抓图完成到钉图窗口显示之间的过渡帧：
  ///
  /// 选框外继续保持与截图选框一致的 42% 暗色蒙层（不撤掉背景，避免切换瞬间
  /// 全屏亮度跳变造成「闪一下/消失一下」）；选框位置按 PNG 原始物理像素尺寸
  /// 1:1 铺上刚抓到的原图（含标注、不经重采样），并画上与 `PinWindow` 完全
  /// 相同的识别边框（外 1px 深色 + 内 2px 蓝色，按逻辑宽度 1/dpr、2/dpr）。
  /// 钉图子引擎首帧渲染并 `show()` 后才收起遮罩：撤掉遮罩时选框内图像与蓝框
  /// 在像素位置、尺寸、颜色上完全不变，只是周围暗色蒙层自然消失。
  Widget _buildFrozenPreview(ui.Image image, Rect physicalRect) {
    final local = _toLocal(physicalRect);
    final safeDpr = _dpr.isFinite && _dpr > 0 ? _dpr : 1.0;
    final exactWidth = image.width / safeDpr;
    final exactHeight = image.height / safeDpr;
    return Scaffold(
      key: const Key('capture-overlay-root'),
      backgroundColor: Colors.transparent,
      body: Focus(
        focusNode: _rootFocusNode,
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: Stack(
          children: [
            // 选框外暗色蒙层保持可见（与截图选框浓度一致），选框内用刚抓到的
            // 干净原图填满，避免选框周围亮度突变造成「闪一下/消失一下」。
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(painter: _DimOutsidePainter(hole: local)),
              ),
            ),
            // 蓝框与图片位置严格落在截图选框的物理坐标上（与 PinWindow 使用
            // 同一 captureBounds 外框完全重合），尺寸用原图像素 ÷ DPR 消除
            // 取整漂移，但不偏移选框左上角。
            Positioned(
              key: const Key('overlay-frozen-preview'),
              left: local.left,
              top: local.top,
              width: exactWidth,
              height: exactHeight,
              child: IgnorePointer(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RawImage(
                      image: image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.none,
                    ),
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _PinTransitionBorderPainter(dpr: safeDpr),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 选框外 42% 暗色蒙层（与 `_OverlayPainter` 压暗浓度一致），选框内部完全留空。
class _DimOutsidePainter extends CustomPainter {
  const _DimOutsidePainter({required this.hole});

  final Rect hole;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Paint()..color = Colors.black.withValues(alpha: 0.42);
    final full = Offset.zero & size;
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(full)
      ..addRect(hole);
    canvas.drawPath(path, dim);
  }

  @override
  bool shouldRepaint(_DimOutsidePainter oldDelegate) =>
      oldDelegate.hole != hole;
}

/// 与钉图窗口 `_PinBorderPainter` 完全一致的物理像素识别边框：
/// 外 1px 深色（#10233F）+ 紧邻内 2px 蓝色（#2B7FFF），不铺任何底色蒙层。
class _PinTransitionBorderPainter extends CustomPainter {
  const _PinTransitionBorderPainter({required this.dpr});

  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final safeDpr = dpr.isFinite && dpr > 0 ? dpr : 1.0;
    final outer = (1 / safeDpr).clamp(0.5 / safeDpr, w / 2);
    final inner = (2 / safeDpr).clamp(0.0, w / 2 - outer);
    final outerPaint = Paint()
      ..color = const Color(0xFF10233F)
      ..style = PaintingStyle.fill;
    final innerPaint = Paint()
      ..color = kPinBorderColor
      ..style = PaintingStyle.fill;
    void frame(double inset, double thickness, Paint paint) {
      if (thickness <= 0) return;
      canvas
        ..drawRect(Rect.fromLTWH(0, inset, w, thickness), paint)
        ..drawRect(Rect.fromLTWH(0, h - inset - thickness, w, thickness), paint)
        ..drawRect(Rect.fromLTWH(inset, inset, thickness, h - inset * 2), paint)
        ..drawRect(
          Rect.fromLTWH(w - inset - thickness, inset, thickness, h - inset * 2),
          paint,
        );
    }

    frame(0, outer, outerPaint);
    frame(outer, inner, innerPaint);
  }

  @override
  bool shouldRepaint(_PinTransitionBorderPainter oldDelegate) =>
      oldDelegate.dpr != dpr;
}

/// 文字标注输入对话框：自持 [TextEditingController] 的生命周期，
/// 保证对话框路由退出动画完全结束后才销毁控制器。
class _TextAnnotationDialog extends StatefulWidget {
  const _TextAnnotationDialog();

  @override
  State<_TextAnnotationDialog> createState() => _TextAnnotationDialogState();
}

class _TextAnnotationDialogState extends State<_TextAnnotationDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('输入标注文字'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        onSubmitted: (value) => Navigator.pop(context, value),
        decoration: const InputDecoration(hintText: '输入文字后回车'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('确定'),
        ),
      ],
    );
  }
}

class _SizeBadge extends StatelessWidget {
  const _SizeBadge({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xCC10233F),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '$text · 双击完成',
        style: const TextStyle(color: Colors.white, fontSize: 12),
      ),
    );
  }
}

class _SelectionToolbar extends StatelessWidget {
  const _SelectionToolbar({
    super.key,
    required this.compact,
    required this.mode,
    required this.bindings,
    required this.canCapture,
    required this.activeTool,
    required this.color,
    required this.hasAnnotations,
    required this.onMode,
    required this.onTool,
    required this.onColor,
    required this.onUndo,
    required this.onCopy,
    required this.onPin,
    required this.onCancel,
  });

  final bool compact;
  final _Mode mode;
  final Map<CaptureAction, String> bindings;
  final bool canCapture;
  final OverlayAnnotationTool? activeTool;
  final Color color;
  final bool hasAnnotations;
  final ValueChanged<_Mode> onMode;
  final ValueChanged<OverlayAnnotationTool> onTool;
  final ValueChanged<Color> onColor;
  final VoidCallback onUndo;
  final VoidCallback onCopy;
  final VoidCallback onPin;
  final VoidCallback onCancel;

  String? _hint(CaptureAction action) {
    final accelerator = bindings[action];
    return accelerator == null ? null : captureHotkeyLabel(accelerator);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const Key('selection-toolbar'),
      color: const Color(0xF21E2530),
      elevation: 6,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (compact) ...[
              _toolbarTextButton(
                '框选 ${_hint(CaptureAction.region) ?? 'Q'}',
                onTap: () => onMode(_Mode.region),
              ),
              _toolbarTextButton(
                '窗口 ${_hint(CaptureAction.window) ?? 'W'}',
                onTap: () => onMode(_Mode.window),
              ),
              _toolbarTextButton(
                '全屏 ${_hint(CaptureAction.full) ?? 'E'}',
                onTap: () => onMode(_Mode.full),
              ),
            ] else ...[
              _toolIcon(OverlayAnnotationTool.arrow, Icons.arrow_outward, '箭头'),
              _toolIcon(OverlayAnnotationTool.rect, Icons.crop_square, '矩形'),
              _toolIcon(
                OverlayAnnotationTool.ellipse,
                Icons.circle_outlined,
                '椭圆',
              ),
              _toolIcon(
                OverlayAnnotationTool.brush,
                Icons.brush_outlined,
                '画笔',
              ),
              _toolIcon(OverlayAnnotationTool.text, Icons.text_fields, '文字'),
              const SizedBox(width: 4),
              for (final c in const [
                Color(0xFFE53935),
                Color(0xFFFFC107),
                Color(0xFF2B7FFF),
                Color(0xFF07C160),
                Color(0xFFFFFFFF),
              ])
                GestureDetector(
                  onTap: () => onColor(c),
                  child: Container(
                    width: 14,
                    height: 14,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color == c
                            ? const Color(0xFF4DA3FF)
                            : Colors.white38,
                        width: color == c ? 2 : 1,
                      ),
                    ),
                  ),
                ),
              _actionIcon(
                key: const Key('toolbar-undo'),
                icon: Icons.undo,
                tooltip: '撤销 (Ctrl+Z)',
                onPressed: hasAnnotations ? onUndo : null,
              ),
              _actionIcon(
                key: const Key('toolbar-mode-region'),
                icon: Icons.crop,
                tooltip: '框选模式',
                onPressed: () => onMode(_Mode.region),
              ),
            ],
            const SizedBox(
              width: 16,
              height: 24,
              child: VerticalDivider(color: Colors.white24, width: 16),
            ),
            FilledButton(
              key: const Key('toolbar-finish'),
              onPressed: canCapture ? onCopy : null,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF07C160),
                disabledBackgroundColor: Colors.white24,
                disabledForegroundColor: Colors.white38,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('完成', style: TextStyle(fontSize: 12)),
            ),
            const SizedBox(width: 4),
            TextButton.icon(
              key: const Key('toolbar-pin'),
              onPressed: canCapture ? onPin : null,
              style: _textButtonStyle(),
              icon: const Icon(Icons.push_pin_outlined, size: 15),
              label: const Text('钉图', style: TextStyle(fontSize: 12)),
            ),
            _actionIcon(
              icon: Icons.close,
              tooltip: '取消 ${_hint(CaptureAction.cancel) ?? ''}',
              onPressed: onCancel,
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolIcon(OverlayAnnotationTool tool, IconData icon, String tooltip) {
    final selected = activeTool == tool;
    return IconButton(
      key: Key('tool-${tool.name}'),
      onPressed: () => onTool(tool),
      tooltip: tooltip,
      icon: Icon(icon, size: 18),
      style: IconButton.styleFrom(
        foregroundColor: selected ? Colors.white : Colors.white70,
        backgroundColor: selected
            ? const Color(0xFF2B7FFF)
            : Colors.transparent,
        minimumSize: const Size(32, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  Widget _actionIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    Key? key,
  }) {
    return IconButton(
      key: key,
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 18),
      style: IconButton.styleFrom(
        foregroundColor: Colors.white70,
        disabledForegroundColor: Colors.white24,
        minimumSize: const Size(30, 30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  ButtonStyle _textButtonStyle() => TextButton.styleFrom(
    foregroundColor: Colors.white,
    disabledForegroundColor: Colors.white38,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    minimumSize: const Size(0, 32),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  Widget _toolbarTextButton(String label, {required VoidCallback onTap}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: TextButton(
          onPressed: onTap,
          style: _textButtonStyle(),
          child: Text(label, style: const TextStyle(fontSize: 12)),
        ),
      );
}

/// 遮罩背景与选框高亮。未锁定的自动识别候选框用浅色底轻微压暗外部并高亮候选区域，
/// 锁定后压暗选框外部，选框内部保持原始亮度。
class _OverlayPainter extends CustomPainter {
  const _OverlayPainter({required this.selection});

  final Rect? selection;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = Paint()..color = Colors.black.withValues(alpha: 0.42);
    final highlight = Paint()
      ..color = const Color(0xFF07C160)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    final rect = selection;
    if (rect == null) {
      canvas.drawRect(Offset.zero & size, dim);
      return;
    }
    final local = rect;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, local.top.clamp(0, size.height)),
      dim,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        0,
        local.bottom.clamp(0, size.height),
        size.width,
        size.height - local.bottom.clamp(0, size.height),
      ),
      dim,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        0,
        local.top.clamp(0, size.height),
        local.left.clamp(0, size.width),
        local.height,
      ),
      dim,
    );
    canvas.drawRect(
      Rect.fromLTWH(
        local.right.clamp(0, size.width),
        local.top.clamp(0, size.height),
        size.width - local.right.clamp(0, size.width),
        local.height,
      ),
      dim,
    );
    canvas.drawRect(rect, highlight);

    final handlePaint = Paint()..color = Colors.white;
    for (final corner in [
      rect.topLeft,
      rect.topRight,
      rect.bottomLeft,
      rect.bottomRight,
    ]) {
      canvas.drawRect(
        Rect.fromCenter(center: corner, width: 6, height: 6),
        handlePaint,
      );
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter old) => old.selection != selection;
}
