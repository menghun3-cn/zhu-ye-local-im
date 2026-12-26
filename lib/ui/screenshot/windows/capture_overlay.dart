import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show kPrimaryButton, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:window_manager/window_manager.dart';

import '../../../core/core.dart';
import '../capture_key_names.dart';
import '../native/win_desktop.dart';
import '../native/native_pin.dart';
import '../native/native_pin_host.dart';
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
/// 非文字工具下双击选框 / 完成快捷键（默认 Enter）/「完成」按钮均只完成截图（剪贴板 + 历史），不弹历史窗口；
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

/// Snipaste 风格的截图遮罩：默认自动识别鼠标下的组件或窗口（Win32 快路径先高亮，
/// UIA 后台精化自动把未锁定选框收敛到按钮等交互控件整体），拖动可自由框选；
/// 锁定选框后工具栏跟随显示在选框下方（下方空间不足放上方），文字工具单击原位
/// 内联输入文字，非文字工具下双击选框或按完成快捷键（默认 Enter）完成截图，
/// 钉图快捷键（默认 Ctrl+Enter）或「钉图」按钮原位钉图。
class CaptureOverlay extends StatefulWidget {
  const CaptureOverlay({
    super.key,
    required this.args,
    this.windowAt,
    this.regionAt,
    this.candidatesAt,
    this.refineCandidates,
    this.captureWindowPixels,
    this.captureScreenPixels,
    this.beforePixels,
    this.copyToClipboardFn,
    this.doubleClickTimeout,
    this.setCaptureExclusion = setWindowCaptureExclusion,
    this.setInlineTextModeFn,
    this.isNativeImeComposingFn,
    this.devicePixelRatio,
    this.virtualScreenRect,
    this.cursorPosition,
  });

  final ScreenshotWindowArgs args;
  final ForeignWindow? Function(Offset point)? windowAt;

  /// 自动识别鼠标位置（物理屏幕像素）下的组件或窗口边界；测试可注入。
  /// 仅注入 [regionAt] 而未注入 [candidatesAt] 时走兼容的单矩形路径。
  final Future<Rect?> Function(Offset point)? regionAt;

  /// 同步 Win32 快路径候选链查询（物理像素，小→大嵌套排列）；生产默认走原生
  /// `candidatesAt`，测试可注入以覆盖层级切换交互。
  final Future<RegionCandidateSet> Function(Offset point)? candidatesAt;

  /// 异步 UIA 候选层级精化（参数为物理像素点与顶层窗口句柄）；返回结果扩充
  /// 候选层级栈，并在用户未锁定、未手动切层级、未按鼠标时把未锁定高亮收敛到
  /// 建议的精准交互控件边界。
  final Future<RegionCandidateSet> Function(Offset point, int topHwnd)?
  refineCandidates;
  final Uint8List? Function(int hwnd)? captureWindowPixels;
  final Uint8List? Function(Rect rect)? captureScreenPixels;
  final Future<void> Function(int hwnd)? beforePixels;

  /// 测试可注入同步或异步剪贴板写入；默认走 worker isolate 打包的异步实现。
  final FutureOr<bool> Function(Uint8List png)? copyToClipboardFn;

  /// 双击最大间隔；默认读取系统 `GetDoubleClickTime()`（通常 500ms）。
  final Duration? doubleClickTimeout;

  /// 测试可注入：开启/关闭窗口的 `WDA_EXCLUDEFROMCAPTURE` 截屏排除。
  final bool Function(int hwnd, bool excluded)? setCaptureExclusion;

  /// 测试可注入：同步开关原生内联文字直通模式（返回 true 表示已同步生效）。
  /// 生产未注入时调用 [setNativeInlineTextMode]（FFI 直写原生原子标志）。
  final bool Function(bool enabled, int rootHwnd)? setInlineTextModeFn;

  /// 测试可注入的原生 IMM 组合串查询；生产默认走 FFI [isNativeInlineImeComposing]。
  final bool Function()? isNativeImeComposingFn;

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
  static const double _inlineTextMinWidth = 120;
  static const double _inlineEditorInset = 4;
  static const Size _fallbackToolbarSize = Size(680, 44);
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
  final TextEditingController _textController = TextEditingController();
  final FocusNode _inlineTextFocusNode = FocusNode(
    debugLabel: 'inline-text-input',
    canRequestFocus: false,
  );
  int _textSessionSeq = 0;
  int? _editingTextIndex;
  Offset? _newTextRelativePhysical;
  Color _inlineTextColor = _palette[0];
  double _textFontSizePhysical = kDefaultTextFontSize;
  int? _selectedTextIndex;
  int? _textDragIndex;
  Offset? _textPressLocal;
  Offset? _textDragOriginPhysical;
  bool _textDragMoved = false;
  Duration? _lastTextTapTimestamp;
  int? _lastTextTapIndex;
  Offset? _lastTextTapPosition;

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

  // 候选层级栈（物理屏幕坐标，小→大严格嵌套链）。仅在新候选路径使用。
  List<Rect> _hoverCandidates = const <Rect>[];
  int _candidateIndex = 0;
  bool _hierarchyManuallyStepped = false;
  int _refineQuerySeq = 0; // 候选链 epoch：递增代表鼠标移到了新组件或重新选框
  int _latestRefineRequestId = 0; // 最新发出的精化请求 ID（原生同窗口 latest-wins）
  int? _lastQueryHwnd;
  Offset? _lastQueryPhysical;
  DateTime _lastRefineAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _refineScheduleTimer;
  bool _refineInFlightForCurrentPoint = false;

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
  bool _textInputActive = false;
  bool _textInputRoutePending = false;
  bool _inlineNativeSyncMode = false;
  Timer? _textRouteRestoreTimer;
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
    _textController.addListener(_onTextControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _enter());
  }

  void _onTextControllerChanged() {
    if (mounted && _textInputActive) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rootFocusNode.dispose();
    windowManager.removeListener(this);
    _nativeKeyChannel.setMethodCallHandler(null);
    _callInlineTextMode(false);
    _inlineNativeSyncMode = false;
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
    _textRouteRestoreTimer?.cancel();
    _textSessionSeq++;
    _textController.removeListener(_onTextControllerChanged);
    _textController.dispose();
    _inlineTextFocusNode.dispose();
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
    _dismissInlineTextImmediately();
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

  /// 遮罩隐藏或重置时立即收起内联输入框（不提交、不触发任何 Navigator 操作）。
  bool _callInlineTextMode(bool enabled) {
    try {
      final custom = widget.setInlineTextModeFn;
      if (custom != null) return custom(enabled, _selfHwnd ?? 0);
      return setNativeInlineTextMode(enabled, rootHwnd: _selfHwnd ?? 0);
    } on Object {
      return false;
    }
  }

  static void _applyFocusChangesNow() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      return;
    }
    FocusManager.instance.applyFocusChangesIfNeeded();
  }

  void _dismissInlineTextImmediately({bool unfocusNode = true}) {
    final hadInlineSession =
        _textInputActive || _textInputRoutePending || _inlineNativeSyncMode;
    _textSessionSeq++;
    _textRouteRestoreTimer?.cancel();
    _textRouteRestoreTimer = null;
    if (hadInlineSession || _inlineNativeSyncMode) {
      _callInlineTextMode(false);
    }
    _inlineNativeSyncMode = false;
    _textController.clear();
    if (unfocusNode && (_inlineTextFocusNode.hasFocus || hadInlineSession)) {
      _rootFocusNode.requestFocus();
      _applyFocusChangesNow();
    }
    _textInputActive = false;
    _inlineTextFocusNode.canRequestFocus = false;
    if (unfocusNode && _inlineTextFocusNode.hasFocus) {
      _inlineTextFocusNode.unfocus();
    }
    _textInputRoutePending = false;
    _editingTextIndex = null;
    _newTextRelativePhysical = null;
    _clearTextDragTracking();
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
    _hierarchyManuallyStepped = false;
    _pressLocal = null;
    _pressMoved = false;
    _pressInsideSelection = false;
    _pressPrimary = false;
    _pressOnLockedSelection = false;
    _pressWasOutside = false;
    _pressOriginSelection = null;
    _lastTapTime = null;
    _lastTapPosition = null;
    _dismissInlineTextImmediately();
    _selectedTextIndex = null;
    _lastTextTapIndex = null;
    _lastTextTapPosition = null;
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
    _invalidateCandidateRequests();
    _clearCandidateStack();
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

  bool get _useCandidatePipeline =>
      widget.candidatesAt != null || widget.regionAt == null;

  /// 取消在途悬停与精化请求，但保留已建立的候选栈（供锁定后滚轮/方向键继续切换层级）。
  void _invalidateCandidateRequests() {
    _refineQuerySeq++;
    _refineScheduleTimer?.cancel();
    _refineScheduleTimer = null;
    _inFlightHoverPhysical = null;
    _refineInFlightForCurrentPoint = false;
    _emptyRefineRetries = 0;
    _pendingRefinePoint = null;
  }

  void _clearCandidateStack() {
    _hoverCandidates = const <Rect>[];
    _candidateIndex = 0;
    _hierarchyManuallyStepped = false;
    _lastQueryHwnd = null;
    _lastQueryPhysical = null;
  }

  Offset? _inFlightHoverPhysical;
  int _emptyRefineRetries = 0;
  Offset? _pendingRefinePoint;

  /// 新候选路径：先走毫秒级 Win32 候选链首响应立即高亮最小候选，再异步发起
  /// UIA 精化扩充层级；未锁定且未手动切层级时精化会把高亮自动收敛到精准控件。
  Future<void> _queryAutoRegionCandidates(Offset local) async {
    if (_mode == _Mode.full || _selectionLocked || _pressLocal != null) return;
    if (_mode == _Mode.window && _windowSelected) return;

    final physical = _toPhysical(local);
    final lastPhysical = _lastQueryPhysical;
    final smallest = _hoverCandidates.isNotEmpty
        ? _hoverCandidates.first
        : null;
    final currentSelection = _selection;
    if (lastPhysical != null) {
      final moved = (physical - lastPhysical).distance;
      if (moved <= 6 * _dpr &&
          smallest != null &&
          smallest.deflate(3).contains(physical)) {
        return;
      }
      // 用户已通过滚轮/方向键手动切到某层级时，只要光标仍在当前选框内部
      // （含边缘 2px 容差）就保持当前层级供用户移动去点击锁定，只有移出
      // 当前选框才重新定位最小子组件。
      if (_hierarchyManuallyStepped) {
        if (currentSelection != null &&
            currentSelection.inflate(2).contains(physical)) {
          return;
        }
      } else if (_candidateIndex > 0 &&
          currentSelection != null &&
          currentSelection.inflate(2).contains(physical)) {
        return;
      }
    }

    final inFlight = _inFlightHoverPhysical;
    if (inFlight != null && (physical - inFlight).distance < 6) return;

    _lastHoverLocal = local;
    if (_hoverQueryScheduled) return;
    final now = DateTime.now();
    if (now.difference(_lastHoverQueryAt) < const Duration(milliseconds: 16)) {
      _hoverQueryScheduled = true;
      _hoverThrottleTimer?.cancel();
      _hoverThrottleTimer = Timer(const Duration(milliseconds: 16), () {
        _hoverThrottleTimer = null;
        _hoverQueryScheduled = false;
        final pending = _lastHoverLocal;
        if (pending != null && mounted && !_capturing) {
          unawaited(_queryAutoRegionCandidates(pending));
        }
      });
      return;
    }
    _lastHoverQueryAt = now;

    final seq = ++_hoverQuerySeq;
    _inFlightHoverPhysical = physical;
    // 防精化自我取消：仅在「移出当前选框 / 尚无选框」时作废精化 epoch。
    // 同一窗口内的小幅移动（哪怕超过 6px 触发了 Win32 快路径重查）保留在途
    // UIA 精化不被原生 latest-wins 顶掉；快路径返回后只记录最新悬停点，等
    // 在途精化完成后做一次尾随补查，复杂/慢应用不再永远拿不到精化结果。
    final currentSelForRefine = _selection;
    final leavesSelection =
        currentSelForRefine == null ||
        !currentSelForRefine.inflate(4).contains(physical);
    if (leavesSelection) {
      _refineQuerySeq++;
      _refineScheduleTimer?.cancel();
      _refineScheduleTimer = null;
      _emptyRefineRetries = 0;
      _pendingRefinePoint = null;
      _refineInFlightForCurrentPoint = false;
    } else {
      _pendingRefinePoint = physical;
    }
    final refineEpoch = _refineQuerySeq;

    RegionCandidateSet base;
    try {
      base = widget.candidatesAt != null
          ? await widget.candidatesAt!(physical)
          : await regionCandidatesAtPoint(physical);
    } on Object catch (error, stackTrace) {
      stderr.writeln('快路径候选识别异常：$error\n$stackTrace');
      base = RegionCandidateSet(rects: const [], queryPoint: physical);
    }
    if (_inFlightHoverPhysical == physical) _inFlightHoverPhysical = null;
    if (!mounted ||
        seq != _hoverQuerySeq ||
        _selectionLocked ||
        _pressLocal != null ||
        _mode == _Mode.full) {
      return;
    }

    _clearCandidateStack();
    final chain = mergeNestedCandidateChain(
      base.rects,
      physical,
    ).map(_normalizeAutoRegion).whereType<Rect>().toList(growable: false);
    final winBounds = _normalizeAutoRegion(base.windowBounds);
    final rawCandidates = mergeNestedCandidateChain(<Rect>[
      ...chain,
      ?winBounds,
    ], physical);
    final nestedCandidates = mergeNestedCandidateChain(
      rawCandidates
          .map(_normalizeAutoRegion)
          .whereType<Rect>()
          .toSet()
          .toList(),
      physical,
    );
    _lastQueryPhysical = physical;
    _lastQueryHwnd = base.windowHwnd > 0 ? base.windowHwnd : null;

    if (_mode == _Mode.window) {
      ForeignWindow? target;
      if (winBounds != null || nestedCandidates.isNotEmpty) {
        final bounds = winBounds ?? nestedCandidates.last;
        final hwnd = base.windowHwnd;
        if (widget.windowAt != null) {
          try {
            target = widget.windowAt!(physical);
          } on Object {
            target = null;
          }
        }
        target ??= hwnd > 0
            ? ForeignWindow(hwnd: hwnd, title: '', bounds: bounds, processId: 0)
            : null;
      }
      if (!mounted || seq != _hoverQuerySeq || _selectionLocked) return;
      final next =
          target?.bounds ??
          (nestedCandidates.isNotEmpty ? nestedCandidates.last : null);
      setState(() {
        _selection = next;
        _targetWindow = target;
      });
      return;
    }

    if (nestedCandidates.isNotEmpty) {
      _hoverCandidates = List<Rect>.unmodifiable(nestedCandidates);
      _candidateIndex = 0;
      setState(() => _selection = nestedCandidates.first);
    } else {
      setState(() => _selection = null);
    }
    if (!_refineInFlightForCurrentPoint) {
      _pendingRefinePoint = null;
      _scheduleRefine(
        point: physical,
        topHwnd: _lastQueryHwnd ?? 0,
        epoch: refineEpoch,
        minDelay: const Duration(milliseconds: 45),
      );
    } else {
      _pendingRefinePoint = physical;
    }
  }

  void _scheduleRefine({
    required Offset point,
    required int topHwnd,
    required int epoch,
    required Duration minDelay,
  }) {
    if (_pressLocal != null ||
        _mode != _Mode.region ||
        epoch != _refineQuerySeq) {
      return;
    }
    if (topHwnd <= 0 && widget.refineCandidates == null) return;
    _refineScheduleTimer?.cancel();
    final elapsed = DateTime.now().difference(_lastRefineAt);
    const minInterval = Duration(milliseconds: 70);
    final throttleDelay = elapsed >= minInterval
        ? Duration.zero
        : minInterval - elapsed;
    final delay = minDelay > throttleDelay ? minDelay : throttleDelay;
    _refineScheduleTimer = Timer(delay, () {
      _refineScheduleTimer = null;
      unawaited(_runRefine(point: point, topHwnd: topHwnd, epoch: epoch));
    });
  }

  Future<void> _runRefine({
    required Offset point,
    required int topHwnd,
    required int epoch,
  }) async {
    if (!mounted || _pressLocal != null || _mode != _Mode.region) {
      return;
    }
    if (epoch != _refineQuerySeq || _refineInFlightForCurrentPoint) return;
    // 同 epoch 尾随补查允许锚点比 _lastQueryPhysical 稍旧（在途期间又移动了
    // 一段距离但仍在同一选框内），只要尚未离开当前选框 24px 以上即可执行。
    final lastPhysical = _lastQueryPhysical;
    final sel = _selection;
    final nearLast =
        lastPhysical != null && (lastPhysical - point).distance <= 24;
    final insideCurrentSelection =
        sel != null && sel.inflate(8).contains(point);
    if (!nearLast && !insideCurrentSelection) return;

    final requestId = ++_latestRefineRequestId;
    _refineInFlightForCurrentPoint = true;
    _lastRefineAt = DateTime.now();
    RegionCandidateSet refined;
    try {
      refined = widget.refineCandidates != null
          ? await widget.refineCandidates!(point, topHwnd)
          : await refineRegionCandidates(point, topHwnd, requestId);
    } on Object {
      refined = RegionCandidateSet(rects: const [], queryPoint: point);
    } finally {
      if (epoch == _refineQuerySeq) _refineInFlightForCurrentPoint = false;
    }
    // 原生同窗口精化是 latest-wins：只接受本 epoch 最新一次请求的回复，
    // 被取消/顶掉的旧请求返回的空列表与迟到结果一律忽略，防止误清空或覆盖。
    if (!mounted ||
        epoch != _refineQuerySeq ||
        requestId != _latestRefineRequestId ||
        _mode != _Mode.region) {
      return;
    }
    if (refined.rects.isEmpty) {
      final stillHere = _lastQueryPhysical;
      if (!_selectionLocked &&
          _pressLocal == null &&
          _emptyRefineRetries < 1 &&
          stillHere != null &&
          (stillHere - point).distance <= 16) {
        _emptyRefineRetries++;
        _scheduleRefine(
          point: point,
          topHwnd: topHwnd,
          epoch: epoch,
          minDelay: const Duration(milliseconds: 260),
        );
      }
      _flushPendingRefine(epoch, topHwnd, point);
      return;
    }
    _emptyRefineRetries = 0;
    final currentSelection = _selection;
    // 同 epoch 微移期间在途精化完成时，若光标已明显离开该次请求的锚点
    // （>24 物理像素）且仍在移动/未锁定，丢弃旧锚点结果并对最新悬停点做
    // 一次尾随精化，既不把选框拽回旧按钮也不让慢 UIA 永远被自我取消。
    final stillHere = _lastQueryPhysical;
    final trailingPoint = _pendingRefinePoint;
    final movedAwayFromAnchor =
        stillHere != null && (stillHere - point).distance > 24;
    if (!_selectionLocked && movedAwayFromAnchor) {
      final nextPoint = trailingPoint ?? stillHere;
      final nextHwnd = _lastQueryHwnd ?? topHwnd;
      _pendingRefinePoint = null;
      if (nextHwnd > 0) {
        _scheduleRefine(
          point: nextPoint,
          topHwnd: nextHwnd,
          epoch: epoch,
          minDelay: const Duration(milliseconds: 45),
        );
      }
      return;
    }
    if (_selectionLocked &&
        (currentSelection == null ||
            !currentSelection.inflate(2).contains(point))) {
      _flushPendingRefine(epoch, topHwnd, point);
      return;
    }
    _mergeRefinedCandidates(
      point,
      refined.rects,
      preferredIndex: refined.preferredIndex,
    );
    _flushPendingRefine(epoch, topHwnd, point);
  }

  /// 当前在途精化结束后，若同 epoch 内光标又移动过（未触发新精化调度），
  /// 对最新悬停点补一次尾随精化，保证停止移动后拿到最新位置控件层级。
  void _flushPendingRefine(int epoch, int fallbackHwnd, Offset completedPoint) {
    _pendingRefinePoint = null;
    if (!mounted ||
        epoch != _refineQuerySeq ||
        _pressLocal != null ||
        _mode != _Mode.region ||
        _refineInFlightForCurrentPoint) {
      return;
    }
    // 与本次已完成请求的锚点 completedPoint 比较（_pendingRefinePoint 与
    // _lastQueryPhysical 在悬停回调里同点更新，互比恒为 0 会漏掉尾随补查）。
    final latest = _lastQueryPhysical;
    if (latest == null || (latest - completedPoint).distance <= 16) {
      return;
    }
    _scheduleRefine(
      point: latest,
      topHwnd: _lastQueryHwnd ?? fallbackHwnd,
      epoch: epoch,
      minDelay: const Duration(milliseconds: 45),
    );
  }

  void _mergeRefinedCandidates(
    Offset anchor,
    List<Rect> refinedRects, {
    int? preferredIndex,
  }) {
    final merged = mergeCandidateStacks(
      _hoverCandidates,
      refinedRects,
      anchor,
    ).map(_normalizeAutoRegion).whereType<Rect>().toSet().toList();
    final chain = mergeNestedCandidateChain(merged, anchor);
    if (chain.isEmpty) return;

    Rect? preferredRect;
    if (preferredIndex != null &&
        preferredIndex >= 0 &&
        preferredIndex < refinedRects.length) {
      preferredRect = _normalizeAutoRegion(refinedRects[preferredIndex]);
    }
    final target = _matchCandidateInChain(chain, preferredRect) ?? chain.first;

    final currentSelection = _selection;
    final canAutoConverge =
        !_selectionLocked &&
        !_hierarchyManuallyStepped &&
        _pressLocal == null &&
        _activeTool == null &&
        (currentSelection == null ||
            currentSelection.inflate(2).contains(anchor));

    Rect? nextSelection = currentSelection;
    var nextIndex = _candidateIndex.clamp(0, chain.length - 1);
    if (canAutoConverge) {
      nextSelection = target;
      nextIndex = _indexOfRectInChain(chain, target) ?? 0;
    } else if (currentSelection != null) {
      nextIndex = _closestIndexInChain(chain, currentSelection);
    }

    _hoverCandidates = List<Rect>.unmodifiable(chain);
    _candidateIndex = nextIndex;
    if (nextSelection != currentSelection) {
      setState(() => _selection = nextSelection);
    } else if (mounted) {
      setState(() {});
    }
    // _canStepCandidateHierarchy 变化时同步刷新原生 up/down 键表；
    // _syncNativeOverlayState 内部按签名去重，未变化时不会发通道调用。
    _syncNativeOverlayState(
      ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
    );
  }

  static Rect? _matchCandidateInChain(List<Rect> chain, Rect? target) {
    if (target == null) return null;
    for (final rect in chain) {
      if ((rect.left - target.left).abs() < 4 &&
          (rect.top - target.top).abs() < 4 &&
          (rect.right - target.right).abs() < 4 &&
          (rect.bottom - target.bottom).abs() < 4) {
        return rect;
      }
    }
    return null;
  }

  static int? _indexOfRectInChain(List<Rect> chain, Rect target) {
    for (var i = 0; i < chain.length; i++) {
      if (chain[i] == target) return i;
    }
    return null;
  }

  static int _closestIndexInChain(List<Rect> chain, Rect selection) {
    var bestIndex = 0;
    var bestDiff = double.infinity;
    for (var i = 0; i < chain.length; i++) {
      final r = chain[i];
      final diff =
          (r.left - selection.left).abs() +
          (r.top - selection.top).abs() +
          (r.right - selection.right).abs() +
          (r.bottom - selection.bottom).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  bool get _canStepCandidateHierarchy {
    if (_mode != _Mode.region ||
        _capturing ||
        _pressLocal != null ||
        _textInputActive ||
        _activeTool != null ||
        _windowSelected ||
        _hoverCandidates.length <= 1) {
      return false;
    }
    if (!_selectionLocked) return true;
    final current = _selection;
    return current != null && _hoverCandidates.contains(current);
  }

  /// 滚轮或 ↑/↓ 切换候选层级：[delta] > 0 往更大的父容器/整窗切，
  /// [delta] < 0 往更小的子组件切（到头循环）。
  bool _stepCandidateHierarchy(int delta) {
    if (!_canStepCandidateHierarchy) return false;
    final count = _hoverCandidates.length;
    final nextIndex = ((_candidateIndex + delta) % count + count) % count;
    _hierarchyManuallyStepped = true;
    setState(() {
      _candidateIndex = nextIndex;
      _selection = _hoverCandidates[nextIndex];
      _pressOriginSelection = null;
      _lastTapTime = null;
      _lastTapPosition = null;
    });
    _syncNativeOverlayState(
      ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
    );
    return true;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _stepCandidateHierarchy(event.scrollDelta.dy > 0 ? 1 : -1);
    }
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

  /// 当前完成动作（默认 Enter，可在设置改绑）的展示标签，供尺寸徽标提示使用。
  String get _inlineCopyKeyLabel =>
      captureHotkeyLabel(_bindings[CaptureAction.copy] ?? 'enter');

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
    if (_useCandidatePipeline) {
      return _queryAutoRegionCandidates(local);
    }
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
    _hierarchyManuallyStepped = true;
    // 候选路径下保留已识别的候选栈供锁定后滚轮/方向键切换层级，仅停掉新悬停查询。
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
    // 只取消尚未发出的旧精化定时器，保留针对当前悬停点的在途 UIA 精化资格：
    // 用户在快路径高亮后很快单击锁定（<100ms）时，精化结果回来只扩充候选栈
    // （_selectionLocked 下 _mergeRefinedCandidates 绝不挪动已锁定选框），
    // 保证锁定后滚轮/方向键仍能切到刚识别出的组件层级。
    _refineScheduleTimer?.cancel();
    _refineScheduleTimer = null;
    final refinePoint = _lastQueryPhysical;
    final refineEpoch = _refineQuerySeq;
    final refineHwnd = _lastQueryHwnd ?? 0;
    setState(() {
      _dismissInlineTextImmediately();
      _selectedTextIndex = null;
      _lastTextTapTimestamp = null;
      _lastTextTapIndex = null;
      _selection = selection;
      _targetWindow = null;
      _selectionLocked = true;
      _activeTool = null;
      _annotations = const [];
      _draftAnnotation = null;
    });
    _syncNativeOverlayState(
      ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
    );
    if (_mode == _Mode.region &&
        refinePoint != null &&
        selection.inflate(2).contains(refinePoint) &&
        !_refineInFlightForCurrentPoint) {
      _scheduleRefine(
        point: refinePoint,
        topHwnd: refineHwnd,
        epoch: refineEpoch,
        minDelay: const Duration(milliseconds: 10),
      );
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_capturing || _awaitingPinReady) return;
    if (_preHandleTextPointerDown(event)) return;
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
          _dismissInlineTextImmediately();
          _selectedTextIndex = null;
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
              _overlayVisible && !_textInputActive && !_textInputRoutePending,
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
    // 决定是否保留标注；文字工具在抬起时于点击处原位打开内联输入，不触发双击完成。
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
      if (_activeTool != OverlayAnnotationTool.text) _activeTool = null;
      return;
    }

    // 从选框外按下：先清掉旧标注并进入候选重选状态；拖动画新框，原地松开
    // 则识别并锁定新位置的组件边界。
    _hierarchyManuallyStepped = false;
    final wasLocked = _selectionLocked;
    setState(() {
      _dismissInlineTextImmediately();
      _selectedTextIndex = null;
      _selectionLocked = false;
      _windowSelected = false;
      _targetWindow = null;
      _activeTool = null;
      _annotations = const [];
      _draftAnnotation = null;
    });
    if (wasLocked) {
      _syncNativeOverlayState(
        ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
      );
    }
  }

  void _beginAnnotation(Offset local) {
    final tool = _activeTool;
    if (tool == null) return;
    if (_useCandidatePipeline) {
      _invalidateCandidateRequests();
      _clearCandidateStack();
    }
    if (tool == OverlayAnnotationTool.text) {
      // 文字落点在 _onPointerUp 原位开启内联输入，不在此处起笔。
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
    if (_preHandleTextPointerMove(event)) return;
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
        // 文字工具激活时，在锁定选框内按住拖动属于文字/框内手势，不清空已写好的标注。
        if (_activeTool == OverlayAnnotationTool.text &&
            _pressOnLockedSelection) {
          _pressMoved = true;
          _lastTapTime = null;
          _lastTapPosition = null;
          return;
        }
        _pressMoved = true;
        _hoverQuerySeq++;
        if (_useCandidatePipeline) {
          _invalidateCandidateRequests();
          _clearCandidateStack();
        }
        _annotations = const [];
        _draftAnnotation = null;
        _selectedTextIndex = null;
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
            if (moved != originRect && _useCandidatePipeline) {
              // 一旦选框偏离原候选矩形位置即清空候选层级，避免锁定后滚轮
              // 把已平移的选框瞬移回旧的未平移候选位置。
              _invalidateCandidateRequests();
              setState(_clearCandidateStack);
            }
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
    if (_preHandleTextPointerUp(event)) return;
    if (_mode == _Mode.full) {
      final press = _pressLocal;
      _pressLocal = null;
      _pressPrimary = false;
      _pressStartedNonTextAnnotation = false;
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
      if (isDoubleTap && _activeTool != OverlayAnnotationTool.text) {
        _lastTapTime = null;
        _lastTapPosition = null;
        unawaited(_captureGuarded(pin: false));
        return;
      }
      _lastTapTime = event.timeStamp;
      _lastTapPosition = event.localPosition;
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
    if (isDoubleTap && _activeTool != OverlayAnnotationTool.text) {
      _lastTapTime = null;
      _lastTapPosition = null;
      unawaited(_captureGuarded(pin: false));
      return;
    }

    _lastTapTime = event.timeStamp;
    _lastTapPosition = event.localPosition;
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
      if (_useCandidatePipeline) {
        final set = widget.candidatesAt != null
            ? await widget.candidatesAt!(physical)
            : await regionCandidatesAtPoint(physical);
        final chain = mergeNestedCandidateChain(set.rects, physical);
        found = chain.isNotEmpty ? chain.first : set.windowBounds;
      } else {
        found = widget.regionAt != null
            ? await widget.regionAt!(physical)
            : await regionAtPoint(physical);
      }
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
        ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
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
    _clearTextDragTracking();
    if (mounted) {
      setState(() => _targetWindow = null);
    }
  }

  void _undoAnnotation() {
    if (_textInputActive) {
      _finishInlineText(commit: false);
      return;
    }
    if (_annotations.isEmpty) return;
    _refineQuerySeq++;
    setState(() {
      _annotations = _annotations.sublist(0, _annotations.length - 1);
      _selectedTextIndex = null;
      _lastTextTapTimestamp = null;
      _lastTextTapIndex = null;
    });
  }

  void _clearTextDragTracking() {
    _textDragIndex = null;
    _textPressLocal = null;
    _textDragOriginPhysical = null;
    _textDragMoved = false;
  }

  bool _isValidTextIndex(int? index) =>
      index != null &&
      index >= 0 &&
      index < _annotations.length &&
      _annotations[index].tool == OverlayAnnotationTool.text;

  int? get _validSelectedTextIndex {
    final index = _selectedTextIndex;
    if (!_isValidTextIndex(index)) {
      if (_selectedTextIndex != null) _selectedTextIndex = null;
      return null;
    }
    return index;
  }

  bool _isInsideToolbar(Offset local) {
    final box = _toolbarKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final overlayBox = context.findRenderObject() as RenderBox?;
    if (overlayBox == null || !overlayBox.hasSize) return false;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    return (topLeft & box.size).inflate(2).contains(local);
  }

  double _textWrapWidthPhysical(OverlayAnnotation item) {
    final selection = _selection ?? _screen;
    return overlayTextWrapWidthPhysical(
      item,
      selectionWidthPhysical: selection.width,
    );
  }

  Rect _textAnnotationLocalRect(int index) {
    final item = _annotations[index];
    final localSelection = _toLocal(_selection ?? _screen);
    final topLeft = Offset(
      localSelection.left + item.points.first.dx / _dpr,
      localSelection.top + item.points.first.dy / _dpr,
    );
    final size = measureOverlayText(
      item,
      maxWidthPhysical: _textWrapWidthPhysical(item),
    );
    return topLeft & Size(size.width / _dpr, size.height / _dpr);
  }

  int? _hitTestTextAnnotation(Offset local) {
    if (!_containsWithBorderSlop(_selection ?? _screen, local)) return null;
    for (var i = _annotations.length - 1; i >= 0; i--) {
      if (_annotations[i].tool != OverlayAnnotationTool.text) continue;
      if (_textAnnotationLocalRect(i).inflate(3).contains(local)) return i;
    }
    return null;
  }

  /// 期望最终字形左上角（选框逻辑坐标系），内联输入框内层文字与之像素级对齐。
  Offset get _inlineGlyphAnchorLocal {
    final localSelection = _toLocal(_selection ?? _screen);
    if (_editingTextIndex != null && _isValidTextIndex(_editingTextIndex)) {
      final rel = _annotations[_editingTextIndex!].points.first;
      return Offset(
        localSelection.left + rel.dx / _dpr,
        localSelection.top + rel.dy / _dpr,
      );
    }
    final rel = _newTextRelativePhysical ?? Offset.zero;
    return Offset(
      localSelection.left + rel.dx / _dpr,
      localSelection.top + rel.dy / _dpr,
    );
  }

  Rect _inlineEditorLogicalRect() {
    if (!_textInputActive) {
      return Rect.fromLTWH(
        0,
        0,
        _inlineTextMinWidth,
        _textFontSizePhysical * kTextLineHeight,
      );
    }
    final glyphAnchor = _inlineGlyphAnchorLocal;
    final fontLogical = _textFontSizePhysical / _dpr;
    final viewportWidth = (_screen.width / _dpr)
        .clamp(1.0, double.infinity)
        .toDouble();
    final viewportHeight = (_screen.height / _dpr)
        .clamp(1.0, double.infinity)
        .toDouble();
    final selection = _selection ?? _screen;
    final wrapPhysical = overlayTextWrapWidthPhysical(
      OverlayAnnotation(
        tool: OverlayAnnotationTool.text,
        color: _inlineTextColor,
        points: [_newTextRelativePhysical ?? Offset.zero],
        text: _textController.text,
        fontSize: _textFontSizePhysical,
      ),
      selectionWidthPhysical: selection.width,
    );
    final wrapLogical = math.min(
      wrapPhysical / _dpr,
      math.max(16.0, viewportWidth - (glyphAnchor.dx - _inlineEditorInset) - 8),
    );
    final measured = measureOverlayText(
      OverlayAnnotation(
        tool: OverlayAnnotationTool.text,
        color: _inlineTextColor,
        points: const [Offset.zero],
        text: _textController.text,
        fontSize: _textFontSizePhysical,
      ),
      maxWidthPhysical: wrapPhysical,
    );
    final naturalWidth = measured.width / _dpr;
    final maxBoxWidth = math.max(16.0, wrapLogical + _inlineEditorInset * 2);
    final minBoxWidth = math.min(_inlineTextMinWidth, maxBoxWidth);
    final width = math
        .min(
          math.max(naturalWidth + _inlineEditorInset * 2 + 8, minBoxWidth),
          math.min(maxBoxWidth, viewportWidth),
        )
        .toDouble();
    final lineHeight = fontLogical * kTextLineHeight;
    // 直接用同一 maxWidth 下 TextPainter 的实际行高（已含软换行与显式换行），
    // 保证输入框高度与预览/导出 PNG 的行数严格一致。
    final contentHeight = math.max(measured.height / _dpr, lineHeight);
    final maxHeight = math.max(
      lineHeight,
      math.min(lineHeight * 20, viewportHeight - 8),
    );
    final height = (contentHeight + _inlineEditorInset * 2 + 2)
        .clamp(math.min(lineHeight, maxHeight), maxHeight)
        .toDouble();
    final left = (glyphAnchor.dx - _inlineEditorInset)
        .clamp(0.0, math.max(0.0, viewportWidth - width))
        .toDouble();
    final top = (glyphAnchor.dy - _inlineEditorInset)
        .clamp(0.0, math.max(0.0, viewportHeight - height))
        .toDouble();
    return Rect.fromLTWH(left, top, width, height);
  }

  KeyEventResult _onInlineTextKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // IME 组合串期间（含原生 IMM 已有组合串但 Flutter composing 尚未同步的
    // 时序差窗口）Enter/Esc 一律交还输入法上屏或取消组合。
    if (_isInlineComposingNow()) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _finishInlineText(commit: false);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (keyboard.isShiftPressed && !keyboard.isControlPressed) {
        // Shift+Enter 换行：手动插入换行并返回 handled，避免 Windows IME
        // 多行 action 分发不一致导致吞键或误提交。
        _insertInlineNewline();
        return KeyEventResult.handled;
      }
      if (keyboard.isAltPressed) return KeyEventResult.ignored;
      if (keyboard.isControlPressed) {
        _commitInlineAndPin();
      } else {
        _finishInlineText(commit: true);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _insertInlineNewline() {
    final value = _textController.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final nextText = value.text.replaceRange(
      selection.start,
      selection.end,
      '\n',
    );
    final nextOffset = selection.start + 1;
    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
      composing: TextRange.empty,
    );
  }

  void _focusInlineEditorNow() {
    if (!mounted || !_textInputActive) return;
    _inlineTextFocusNode.canRequestFocus = true;
    _inlineTextFocusNode.requestFocus();
    _applyFocusChangesNow();
  }

  void _openInlineText({
    required Offset relativePhysical,
    required int? existingIndex,
  }) {
    final initial = existingIndex != null ? _annotations[existingIndex] : null;
    final initialFontSize = initial != null
        ? effectiveTextFontSize(initial)
        : _textFontSizePhysical;
    // 先清理上一次内联会话（含同步关闭旧 FFI 内联标志），随后以最新序号开启新会话。
    _dismissInlineTextImmediately(unfocusNode: false);
    final seq = _textSessionSeq;

    // 原子切换第一步：同步直写原生 FFI 原子标志（纳秒级立即生效），确保后续
    // 硬件按键在 HandleBeforeTranslate 第一关就被放行给 IME/Flutter，绝不进
    // keyDown 转发与吞键分支。非 FFI 环境（测试未注入或符号缺失）返回 false，
    // 回退到「先异步关原生拦截、确认后再聚焦」的保守路径。
    final syncOk = _callInlineTextMode(true);
    _inlineNativeSyncMode = syncOk;

    setState(() {
      _textSessionSeq = seq;
      _textInputActive = true;
      _textInputRoutePending = !syncOk;
      _editingTextIndex = existingIndex;
      _newTextRelativePhysical = relativePhysical;
      _inlineTextColor = initial?.color ?? _annotationColor;
      if (initial == null) _annotationColor = _inlineTextColor;
      _textFontSizePhysical = initialFontSize;
      _selectedTextIndex = existingIndex;
      _textController.value = TextEditingValue(
        text: initial?.text ?? '',
        selection: TextSelection(
          baseOffset: 0,
          extentOffset: initial?.text.length ?? 0,
        ),
        composing: TextRange.empty,
      );
      _lastTapTime = null;
      _lastTapPosition = null;
      _lastTextTapTimestamp = null;
      _lastTextTapIndex = null;
    });
    _inlineTextFocusNode.canRequestFocus = true;

    // 异步通道同步 g_state.enabled=false 仅用于测试状态观测与双保险；
    // 原生 ClearOverlayStateLocked 不会清除 FFI 的 g_inline_text_mode。
    _syncNativeOverlayState(ready: false);

    if (syncOk) {
      // 常驻 Offstage 的输入框已挂载在焦点树中，立即同步聚焦并触发
      // TextInput.attach / setClient / show 入队，排在后续硬件按键之前处理，
      // 光标零帧延迟出现、拼音首键不丢。
      _focusInlineEditorNow();
      return;
    }

    unawaited(() async {
      await _nativeInterceptChain.catchError((Object _) {});
      if (!mounted || seq != _textSessionSeq || !_textInputActive) return;
      _focusInlineEditorNow();
    }());
  }

  /// 结束当前内联文字输入（幂等）。提交时更新原标注或新增文字标注，
  /// 并把焦点同步归还遮罩根节点；FFI 模式下同步关闭原生直通标志，无窗口期、
  /// 无帧回调等待；非 FFI 回退模式等通道链确认后再恢复原生拦截。
  void _finishInlineText({required bool commit}) {
    if (!_textInputActive) return;
    final seq = ++_textSessionSeq;
    final rawText = _textController.text;
    final editingIndex = _editingTextIndex;
    final relativePoint = _newTextRelativePhysical ?? Offset.zero;
    final color = _inlineTextColor;
    final fontSize = _textFontSizePhysical;
    final syncMode = _inlineNativeSyncMode;

    setState(() {
      _textInputActive = false;
      _textInputRoutePending = !syncMode;
      _editingTextIndex = null;
      _newTextRelativePhysical = null;
      _textController.clear();

      if (commit && rawText.trim().isNotEmpty) {
        if (editingIndex != null && _isValidTextIndex(editingIndex)) {
          final old = _annotations[editingIndex];
          final next = List<OverlayAnnotation>.of(_annotations);
          next[editingIndex] = old.copyWith(
            text: rawText,
            color: color,
            fontSize: fontSize,
          );
          _annotations = next;
          _selectedTextIndex = editingIndex;
        } else {
          _annotations = [
            ..._annotations,
            OverlayAnnotation(
              tool: OverlayAnnotationTool.text,
              color: color,
              points: [relativePoint],
              text: rawText,
              fontSize: fontSize,
            ),
          ];
          _selectedTextIndex = _annotations.length - 1;
        }
      } else if (commit &&
          editingIndex != null &&
          _isValidTextIndex(editingIndex) &&
          rawText.trim().isEmpty) {
        // 二次编辑删空再确认：移除这条文字标注（Snipaste 习惯）。
        final next = List<OverlayAnnotation>.of(_annotations)
          ..removeAt(editingIndex);
        _annotations = next;
        _selectedTextIndex = null;
      } else {
        _selectedTextIndex = _isValidTextIndex(_selectedTextIndex)
            ? _selectedTextIndex
            : null;
      }
    });

    _inlineNativeSyncMode = false;
    // 先把焦点同步切回根节点（触发输入法连接关闭），再关 FFI 直通并恢复原生拦截。
    // 绝不能 unfocus() 把焦点扔进外层裸 ModalScope 形成按键黑洞。
    _rootFocusNode.requestFocus();
    _applyFocusChangesNow();
    _inlineTextFocusNode.canRequestFocus = false;

    if (syncMode) {
      _callInlineTextMode(false);
      _syncNativeOverlayState(ready: _overlayVisible);
      if (_textInputRoutePending) {
        setState(() => _textInputRoutePending = false);
      }
      return;
    }

    // 回退模式：原生 g_state.enabled 必须等本次 setOverlayState(enabled:true)
    // 真正完成后才算恢复原生拦截。在通道回包之前保持 _textInputRoutePending=true
    // （仅放行字面 Esc），消除「Dart 提前放开快捷键、原生尚未恢复拦截」的窗口期。
    // 通道 Future 完成事件本身会驱动主线程 loop，不依赖静止桌面产生新帧；
    // 另加 400ms 超时兜底通道彻底失联场景，两者调同一个幂等出口。
    final restoreFuture = _syncNativeOverlayState(
      ready: _overlayVisible,
      ignoreRoutePending: true,
    );
    unawaited(_restoreNonFfiInlineRoute(seq, restoreFuture));
    _textRouteRestoreTimer?.cancel();
    _textRouteRestoreTimer = Timer(const Duration(milliseconds: 400), () {
      _completeInlineTextExit(seq);
    });
  }

  Future<void> _restoreNonFfiInlineRoute(
    int seq,
    Future<void> restoreFuture,
  ) async {
    try {
      await restoreFuture.timeout(const Duration(milliseconds: 400));
    } on Object {
      // 超时由同一幂等出口收尾。
    }
    _completeInlineTextExit(seq);
  }

  void _completeInlineTextExit(int seq) {
    if (!mounted || seq != _textSessionSeq || _textInputActive) return;
    _textRouteRestoreTimer?.cancel();
    _textRouteRestoreTimer = null;
    _rootFocusNode.requestFocus();
    _applyFocusChangesNow();
    if (_inlineTextFocusNode.hasFocus) {
      _inlineTextFocusNode.unfocus();
    }
    if (_textInputRoutePending) {
      setState(() => _textInputRoutePending = false);
    }
    _syncNativeOverlayState(ready: _overlayVisible);
  }

  void _restoreFocusAfterToolbarAction() {
    if (_textInputActive) {
      _inlineTextFocusNode.requestFocus();
    } else {
      _rootFocusNode.requestFocus();
    }
  }

  void _handleToolColorChange(Color color) {
    setState(() {
      _annotationColor = color;
      if (_textInputActive) {
        _inlineTextColor = color;
      } else {
        final selected = _validSelectedTextIndex;
        if (selected != null) {
          final next = List<OverlayAnnotation>.of(_annotations);
          next[selected] = next[selected].copyWith(color: color);
          _annotations = next;
        }
      }
    });
    _restoreFocusAfterToolbarAction();
  }

  static const List<double> _fontSizeSteps = [12, 14, 18, 24, 32, 40, 56];

  void _handleFontSizeDelta(int delta) {
    setState(() {
      final current = _textInputActive
          ? _textFontSizePhysical
          : (_validSelectedTextIndex != null
                ? effectiveTextFontSize(_annotations[_validSelectedTextIndex!])
                : _textFontSizePhysical);
      var index = 0;
      for (var i = 0; i < _fontSizeSteps.length; i++) {
        if ((_fontSizeSteps[i] - current).abs() <
            (_fontSizeSteps[index] - current).abs()) {
          index = i;
        }
      }
      final nextIndex = (index + delta).clamp(0, _fontSizeSteps.length - 1);
      final nextSize = _fontSizeSteps[nextIndex];
      _textFontSizePhysical = nextSize;
      if (!_textInputActive) {
        final selected = _validSelectedTextIndex;
        if (selected != null) {
          final next = List<OverlayAnnotation>.of(_annotations);
          next[selected] = next[selected].copyWith(fontSize: nextSize);
          _annotations = next;
        }
      }
    });
    _restoreFocusAfterToolbarAction();
  }

  void _deleteSelectedText() {
    if (_textInputActive && _editingTextIndex != null) {
      // 二次编辑中点工具栏删除：目标是正在编辑的那一条，先终止内联会话（不提交），
      // 绝不能只删列表后让后续 Enter 把 editingIndex 的旧文本写回相邻文字或复活。
      final targetIndex = _editingTextIndex!;
      _dismissInlineTextImmediately();
      if (!_isValidTextIndex(targetIndex)) {
        setState(() {});
        _syncNativeOverlayState(ready: _overlayVisible);
        return;
      }
      setState(() {
        final next = List<OverlayAnnotation>.of(_annotations)
          ..removeAt(targetIndex);
        _annotations = next;
        _selectedTextIndex = null;
        _lastTextTapTimestamp = null;
        _lastTextTapIndex = null;
      });
      _syncNativeOverlayState(ready: _overlayVisible);
      _restoreFocusAfterToolbarAction();
      return;
    }
    final selected = _validSelectedTextIndex;
    if (selected == null) return;
    setState(() {
      final next = List<OverlayAnnotation>.of(_annotations)..removeAt(selected);
      _annotations = next;
      _selectedTextIndex = null;
      _lastTextTapTimestamp = null;
      _lastTextTapIndex = null;
    });
    _restoreFocusAfterToolbarAction();
  }

  bool _preHandleTextPointerDown(PointerDownEvent event) {
    final primary = (event.buttons & kPrimaryButton) != 0;
    if (!primary) {
      if (_textInputActive) {
        // 非左键点击内联输入框外：只确认输入，不进入画布右键手势。
        final inlineRect = _inlineEditorLogicalRect();
        if (!inlineRect.contains(event.localPosition)) {
          _finishInlineText(commit: true);
        }
      }
      return true;
    }

    var committedInlineOnThisPress = false;
    if (_textInputActive) {
      final inlineRect = _inlineEditorLogicalRect();
      if (inlineRect.contains(event.localPosition)) {
        _clearTextDragTracking();
        return false; // 让内层 TextField 自己处理光标/选择。
      }
      final onToolbar = _isInsideToolbar(event.localPosition);
      _finishInlineText(commit: true);
      committedInlineOnThisPress = true;
      if (onToolbar) {
        // 工具栏按下只提交文字，由工具栏自身按钮回调执行动作。
        return true;
      }
    }

    if (_textInputActive) return true;

    final canGrabText =
        _activeTool == null || _activeTool == OverlayAnnotationTool.text;
    final hitIndex = canGrabText
        ? _hitTestTextAnnotation(event.localPosition)
        : null;
    if (hitIndex != null) {
      _pressLocal = null;
      _pressPrimary = false;
      _pressStartedNonTextAnnotation = false;
      setState(() {
        _selectedTextIndex = hitIndex;
        _textDragIndex = hitIndex;
        _textPressLocal = event.localPosition;
        _textDragOriginPhysical = _annotations[hitIndex].points.first;
        _textDragMoved = false;
      });
      return true;
    }

    _clearTextDragTracking();
    if (_selectedTextIndex != null) {
      setState(() => _selectedTextIndex = null);
    }
    // 刚提交完一段内联文字又在空白处按下：若按住拖动则交给正常框选/平移逻辑，
    // 若是单击抬起则由 _preHandleTextPointerUp 在 T 工具下开启下一段文字。
    if (committedInlineOnThisPress) {
      _lastTapTime = null;
      _lastTapPosition = null;
    }
    return false;
  }

  bool _preHandleTextPointerMove(PointerEvent event) {
    final dragIndex = _textDragIndex;
    if (dragIndex == null || _textPressLocal == null) return false;
    if (!_isValidTextIndex(dragIndex)) {
      _clearTextDragTracking();
      return false;
    }
    final movedEnough =
        _textDragMoved ||
        (event.localPosition - _textPressLocal!).distance > _dragSlopLogical;
    if (!movedEnough) return true;

    _textDragMoved = true;
    final delta =
        _toPhysical(event.localPosition) - _toPhysical(_textPressLocal!);
    final origin = _textDragOriginPhysical!;
    final textSize = _textAnnotationLocalRect(dragIndex).size * _dpr;
    final selection = _selection ?? _screen;
    // 允许拖到选框内的任意可见位置（文字外框仍尽量留在选框内）。
    final maxRelX = (selection.width - textSize.width).clamp(
      0.0,
      selection.width,
    );
    final maxRelY = (selection.height - textSize.height).clamp(
      0.0,
      selection.height,
    );
    final nextPoint = Offset(
      (origin.dx + delta.dx).clamp(0.0, maxRelX.toDouble()).toDouble(),
      (origin.dy + delta.dy).clamp(0.0, maxRelY.toDouble()).toDouble(),
    );
    setState(() {
      final next = List<OverlayAnnotation>.of(_annotations);
      next[dragIndex] = next[dragIndex].copyWith(points: [nextPoint]);
      _annotations = next;
    });
    return true;
  }

  bool _preHandleTextPointerUp(PointerUpEvent event) {
    final dragIndex = _textDragIndex;
    if (dragIndex != null) {
      final moved = _textDragMoved;
      _clearTextDragTracking();
      _pressLocal = null;
      _pressPrimary = false;
      _pressStartedNonTextAnnotation = false;
      if (moved) {
        _lastTapTime = null;
        _lastTapPosition = null;
        _lastTextTapTimestamp = null;
        _lastTextTapIndex = null;
        return true;
      }
      final lastTime = _lastTextTapTimestamp;
      final lastPos = _lastTextTapPosition;
      final elapsed = lastTime == null ? null : event.timeStamp - lastTime;
      final isDoubleTapText =
          elapsed != null &&
          lastPos != null &&
          elapsed >= Duration.zero &&
          elapsed <= _doubleClickWindow &&
          (event.localPosition - lastPos).distance <= _doubleTapSlopLogical &&
          _lastTextTapIndex == dragIndex;
      if (isDoubleTapText && _isValidTextIndex(dragIndex)) {
        _lastTextTapTimestamp = null;
        _lastTextTapIndex = null;
        _lastTextTapPosition = null;
        final item = _annotations[dragIndex];
        _openInlineText(
          relativePhysical: item.points.first,
          existingIndex: dragIndex,
        );
        return true;
      }
      _lastTextTapTimestamp = event.timeStamp;
      _lastTextTapIndex = dragIndex;
      _lastTextTapPosition = event.localPosition;
      _lastTapTime = null;
      _lastTapPosition = null;
      return true;
    }

    if (_textInputActive) {
      _clearTextDragTracking();
      return true;
    }

    // T 工具激活时：单击候选/选框空白立即原位输入；未拖动松手才触发，
    // 若按下后拖出了距离则交给下方正常框选/平移分支处理。
    if (_activeTool == OverlayAnnotationTool.text) {
      final selection = _selection;
      final pressLocal = _pressLocal ?? event.localPosition;
      final moved =
          _pressMoved ||
          (event.localPosition - pressLocal).distance > _dragSlopLogical;
      final canPlace =
          _mode == _Mode.full ||
          _selectionLocked ||
          (_mode == _Mode.region &&
              selection != null &&
              _containsWithBorderSlop(selection, event.localPosition) &&
              (_pressOnLockedSelection || _pressInsideSelection));
      if (!moved &&
          canPlace &&
          selection != null &&
          _containsWithBorderSlop(selection, event.localPosition)) {
        final wasUnlocked = !_selectionLocked && _mode == _Mode.region;
        final lockedRect = selection;
        _pressLocal = null;
        _pressMoved = false;
        _pressPrimary = false;
        _pressInsideSelection = false;
        _pressOnLockedSelection = false;
        _pressWasOutside = false;
        _pressOriginSelection = null;
        _pressStartedNonTextAnnotation = false;
        _lastTapTime = null;
        _lastTapPosition = null;
        _lastTextTapTimestamp = null;
        _lastTextTapIndex = null;
        if (wasUnlocked) {
          setState(() {
            _selection = lockedRect;
            _selectionLocked = true;
            _selectedTextIndex = null;
          });
          _cancelHoverQuery();
        }
        var dropPoint = _toAnnotationPoint(event.localPosition);
        if (_mode != _Mode.full) {
          final minX = math.min(8.0, lockedRect.width * 0.25);
          final minY = math.min(4.0, lockedRect.height * 0.25);
          final maxRelX = math.max(
            minX,
            (lockedRect.width - 24).clamp(0.0, lockedRect.width),
          );
          final maxRelY = math.max(
            minY,
            (lockedRect.height - 24).clamp(0.0, lockedRect.height),
          );
          dropPoint = Offset(
            dropPoint.dx.clamp(minX, maxRelX).toDouble(),
            dropPoint.dy.clamp(minY, maxRelY).toDouble(),
          );
        }
        _openInlineText(relativePhysical: dropPoint, existingIndex: null);
        return true;
      }
      // T 工具下不在此处触发「双击完成」，双击计时统一清空。
      _lastTapTime = null;
      _lastTapPosition = null;
    }
    return false;
  }

  bool _isTextInputFocused() {
    if (_textInputActive) return true;
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText ||
        context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  Set<String> _activeNativeBindingKeys({bool ignoreRoutePending = false}) {
    if (_awaitingPinReady && _overlayVisible) {
      return {_bindings[CaptureAction.cancel] ?? 'escape', 'escape'};
    }
    if (!_ready ||
        !_overlayVisible ||
        _textInputActive ||
        (!ignoreRoutePending && _textInputRoutePending) ||
        _capturing) {
      return const {};
    }
    return {
      ..._keyActions.keys.where((k) => !isReservedCaptureOverlayKey(k)),
      if (_selectionLocked) ...const {'a', 'r', 'o', 'b', 't', 'ctrl+z'},
      if (_canStepCandidateHierarchy) ...const {'up', 'down'},
    };
  }

  /// 串行化原生过滤状态更新，并按目标状态签名去重：
  /// 相同状态直接复用已在执行的链，因此 `await _nativeInterceptChain`
  /// 即可保证原生已处于目标开关状态；不同状态严格按序生效，不会被晚到的旧 Future 覆盖。
  Future<void> _syncNativeOverlayState({
    required bool ready,
    bool ignoreRoutePending = false,
  }) {
    final hwnd = _selfHwnd;
    final enabled =
        ready &&
        _overlayVisible &&
        hwnd != null &&
        hwnd > 0 &&
        !_textInputActive &&
        (ignoreRoutePending || !_textInputRoutePending) &&
        (!_capturing || _awaitingPinReady);
    final keys = enabled
        ? (_activeNativeBindingKeys(ignoreRoutePending: ignoreRoutePending)
              .toList()
            ..sort())
        : <String>[];
    final signature = '$enabled|$hwnd|${keys.join(',')}';
    if (signature == _lastNativeOverlaySignature) return _nativeInterceptChain;
    _lastNativeOverlaySignature = signature;
    final previous = _nativeInterceptChain;
    final next = () async {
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
    _nativeInterceptChain = next;
    return next;
  }

  Future<bool> _onNativeOverlayKeyCall(MethodCall call) async {
    if (call.method != 'keyDown') return false;
    final args = call.arguments;
    final rawKey = args is Map ? args['key'] as String? : null;
    if (rawKey == null) return false;
    final key = normalizeCaptureHotkey(rawKey);
    if (key == null) return false;
    if (_textInputActive) {
      // 原生 FFI 内联直通下，HandleBeforeTranslate 在确认无 IME 组合串后把物理
      // Enter 按当刻修饰键快照经 keyDown 发来，彻底免疫快松 Ctrl/Shift 误判。
      // 这里再做一次 Dart composing 双保险后走内联分支，绝不路由进遮罩快捷键。
      if (_isInlineComposingNow()) return false;
      if (key == 'enter') {
        _finishInlineText(commit: true);
        return true;
      }
      if (key == 'shift+enter') {
        _insertInlineNewline();
        return true;
      }
      if (key == 'ctrl+enter' || key == 'ctrl+shift+enter') {
        _commitInlineAndPin();
        return true;
      }
      return false;
    }
    if (!_isAcceleratorActive(key)) return false;
    if (_textInputRoutePending && key == 'escape') {
      _cancel();
      return true;
    }
    _handleAccelerator(key);
    return true;
  }

  bool _isInlineComposingNow() {
    final composing = _textController.value.composing;
    if (composing.isValid && !composing.isCollapsed) return true;
    final fn = widget.isNativeImeComposingFn;
    if (fn == null) return isInlineImeComposingForWindow(_selfHwnd ?? 0);
    try {
      return fn();
    } on Object {
      return false;
    }
  }

  void _commitInlineAndPin() {
    _finishInlineText(commit: true);
    unawaited(_captureGuarded(pin: true));
  }

  bool _isAcceleratorActive(String accelerator) {
    if (_awaitingPinReady && !_isTextInputFocused()) {
      return accelerator == 'escape' ||
          accelerator == (_bindings[CaptureAction.cancel] ?? 'escape');
    }
    if (!_ready || _capturing || _isTextInputFocused()) return false;
    if (_textInputRoutePending) {
      // 非 FFI 回退路径内联刚结束、原生拦截尚未恢复的短暂窗口内，仅放行字面
      // Esc（供连按两次 Esc 立即退出截图），绝不放行用户自定义改绑的取消键，
      // 避免窗口期按 q 等键误杀整张截图与全部标注。
      return accelerator == 'escape';
    }
    if (accelerator == 'ctrl+z') return _selectionLocked;
    if (_keyActions.containsKey(accelerator)) return true;
    if ((accelerator == 'up' || accelerator == 'down') &&
        _canStepCandidateHierarchy) {
      return true;
    }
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
    if (accelerator == 'up' || accelerator == 'down') {
      if (_stepCandidateHierarchy(accelerator == 'down' ? 1 : -1)) {
        _syncNativeOverlayState(
          ready:
              _overlayVisible && !_textInputActive && !_textInputRoutePending,
        );
        return;
      }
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
      if (_textInputActive) _finishInlineText(commit: true);
      setState(() {
        _activeTool = _activeTool == tool ? null : tool;
        if (_activeTool != OverlayAnnotationTool.text) {
          _selectedTextIndex = null;
        }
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
      ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_textInputActive) {
      // 内联输入框已显示、但焦点尚在微任务中转移（或意外留在根节点）时，
      // Esc/Enter 也必须由根层兜底走内联处理，绝不能丢弃或误触发全局快捷键。
      return _onInlineTextKeyEvent(node, event);
    }
    if (_isTextInputFocused()) return KeyEventResult.ignored;
    if (_textInputRoutePending) {
      final accelerator = _acceleratorOf(event);
      if (accelerator == 'escape') {
        _cancel();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.delete &&
        _validSelectedTextIndex != null &&
        !_keyActions.containsKey('delete')) {
      _deleteSelectedText();
      return KeyEventResult.handled;
    }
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
    final hadInlineText = _textInputActive;
    if (hadInlineText) {
      _finishInlineText(commit: true);
    }
    setState(() {
      _selectedTextIndex = null;
      _capturing = true;
      _errorMessage = null;
    });
    if (hadInlineText) {
      // 等一帧确保内联输入框与选中框均已从 widget 树撤下（兼容非 WDA 回退抓屏）。
      await Future.any<void>([
        WidgetsBinding.instance.endOfFrame,
        Future<void>.delayed(const Duration(milliseconds: 80)),
      ]);
      if (!mounted || run != _captureRunSeq) return;
    }
    _syncNativeOverlayState(ready: false);
    var outcome = CaptureOutcome.failed;
    String? failureMessage;
    try {
      final result = await _capture(pin: pin);
      outcome = result.outcome;
      failureMessage = result.failureMessage;
    } on Object catch (error, stackTrace) {
      stderr.writeln('截图处理失败：$error\n$stackTrace');
    }
    if (!mounted) return;
    if (outcome == CaptureOutcome.copied || outcome == CaptureOutcome.pinned) {
      // 已打开的历史窗口静默刷新列表（未打开时不创建任何窗口、不抢焦点）。
      unawaited(notifyOpenScreenshotWindows(ScreenshotWindowKind.history));
      // 原生钉图在同一轮通道调用内完成上屏；这里隐藏遮罩即可释放选区。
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
      ready: _overlayVisible && !_textInputActive && !_textInputRoutePending,
    );
    _showErrorMessage(failureMessage ?? '截图失败，选框已保留，请重试');
  }

  List<OverlayAnnotation> _annotationsForOrigin(Offset origin) {
    final selection = _selection ?? _screen;
    final delta = selection.topLeft - origin;
    if (delta == Offset.zero) return List<OverlayAnnotation>.of(_annotations);
    return [
      for (final item in _annotations)
        item.copyWith(points: [for (final p in item.points) p + delta]),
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
    final captureHwnd = await _tryGetWindowId();
    var excluded = false;
    var overlayPrepared = false;
    // 原生钉图快路径：抓 RGBA 裸像素 -> 内存合成标注 -> 直接创建原生钉图窗口，
    // 全程无 PNG 编解码、无剪贴板 PNG 解码、无子引擎冷启动、无先落盘后显示。
    // 仅 Windows 生产宿主支持；测试环境未注入原生通道时自然回退旧路径。
    if (pin &&
        Platform.isWindows &&
        widget.copyToClipboardFn == null &&
        widget.captureScreenPixels == null &&
        widget.captureWindowPixels == null &&
        widget.args.pinPath != null) {
      // WDA_EXCLUDEFROMCAPTURE 不可用时必须先隐藏遮罩并刷新桌面合成，
      // 否则原生抓图会把遮罩本身一起抓进钉图。准备步骤只执行一次，
      // 原生通道不可用回退旧路径时复用该状态，避免重复隐藏或重复回调。
      excluded = await _prepareOverlayForCapture(captureHwnd);
      overlayPrepared = true;
      final shown = await _captureNativePin(
        rect,
        targetWindow: _mode == _Mode.window ? _targetWindow : null,
      );
      if (shown != null) return shown;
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
        // PrintWindow 位图范围是 DWM 可视外框（不含隐形阴影边框）；这里必须
        // 用同一口径的 physicalVisibleWindowRect，否则 GetWindowRect 原点
        // 偏左上约 7px，会让窗口模式标注在合成时整体偏移。
        final live = physicalVisibleWindowRect(targetWindow.hwnd);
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
    final hwnd = captureHwnd;
    if (!overlayPrepared) {
      excluded = await _prepareOverlayForCapture(hwnd);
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

  /// 原生钉图快路径。返回 null 表示原生通道不可用，交由既有路径回退。
  Future<({CaptureOutcome outcome, String? failureMessage})?> _captureNativePin(
    Rect rect, {
    ForeignWindow? targetWindow,
  }) async {
    ({Uint8List rgba, int width, int height, int left, int top})? captured;
    if (targetWindow != null) {
      captured = await NativePin.captureBgra(hwnd: targetWindow.hwnd);
    } else {
      captured = await NativePin.captureBgra(
        left: rect.left,
        top: rect.top,
        width: rect.width,
        height: rect.height,
      );
    }
    if (captured == null) return null;
    final capturedSize = (width: captured.width, height: captured.height);
    final originPhysical = Offset(
      captured.left.toDouble(),
      captured.top.toDouble(),
    );
    final annotations = _annotationsForOrigin(originPhysical);
    final rgba = await paintAnnotationsIntoRawRgba(
      captured.rgba,
      captured.width,
      captured.height,
      annotations,
    );
    final key = 'native-${NativePinHost.allocatePinId()}';
    final pinId = NativePinHost.allocatePinId();
    final hwnd = await _showNativePinAsync(
      key: key,
      rgba: rgba,
      width: captured.width,
      height: captured.height,
      x: originPhysical.dx,
      y: originPhysical.dy,
      pinId: pinId,
      pinPath: widget.args.pinPath,
      libraryPath: widget.args.libraryPath,
    );
    if (hwnd == null) return null;
    if (hwnd <= 0) {
      return (
        outcome: CaptureOutcome.failed,
        failureMessage: '剪贴板被占用，写入失败，请重试',
      );
    }
    Uint8List? png;
    try {
      png = await encodeRgbaToPng(
        rgba,
        capturedSize.width,
        capturedSize.height,
      );
    } on Object catch (error, stackTrace) {
      stderr.writeln('原生钉图像素编码异常：$error\n$stackTrace');
    }
    if (png == null) {
      await NativePin.closePin(key);
      return (
        outcome: CaptureOutcome.pinFailed,
        failureMessage: '钉图编码失败：截图已复制到剪贴板，请重试',
      );
    }
    final pinPath = widget.args.pinPath;
    final persisted =
        pinPath == null ||
        await _persistNativePin(
          key: key,
          pinId: pinId,
          pinPath: pinPath,
          png: png,
          fallbackX: originPhysical.dx,
          fallbackY: originPhysical.dy,
          fallbackWidth: capturedSize.width.toDouble(),
          fallbackHeight: capturedSize.height.toDouble(),
        );
    final libraryPath = widget.args.libraryPath;
    if (libraryPath != null) {
      try {
        await ScreenshotLibrary(
          libraryPath,
        ).add(png: png, width: capturedSize.width, height: capturedSize.height);
      } on Object catch (error, stackTrace) {
        stderr.writeln('截图写入历史失败：$error\n$stackTrace');
      }
    }
    unawaited(notifyOpenScreenshotWindows(ScreenshotWindowKind.history));
    if (!persisted) {
      return (
        outcome: CaptureOutcome.pinFailed,
        failureMessage: '钉图保存失败：截图已复制到剪贴板并写入历史，可在历史窗口查看',
      );
    }
    return (outcome: CaptureOutcome.pinned, failureMessage: null);
  }

  Future<bool> _persistNativePin({
    required String key,
    required String pinId,
    required String pinPath,
    required Uint8List png,
    required double fallbackX,
    required double fallbackY,
    required double fallbackWidth,
    required double fallbackHeight,
  }) async {
    final store = PinStore(pinPath);
    try {
      final before = await NativePin.isPinAlive(key);
      if (before == null) {
        throw StateError('无法读取原生钉图初始状态');
      }
      if (before['alive'] != true) {
        await store.removeById(pinId);
        return true;
      }
      double number(String field, double fallback) {
        final value = before[field];
        return value is num && value.isFinite ? value.toDouble() : fallback;
      }

      final record = await store.add(
        png: png,
        x: number('x', fallbackX),
        y: number('y', fallbackY),
        width: number('width', fallbackWidth),
        height: number('height', fallbackHeight),
        id: pinId,
        alwaysOnTop: before['alwaysOnTop'] != false,
      );

      // 落盘期间窗口可能被拖动、切换置顶或关闭。落盘完成后取一次窗口
      // 的最终状态；已关闭则立即移除记录，覆盖“先删后写”的竞态。
      final after = await NativePin.isPinAlive(key);
      if (after == null) {
        throw StateError('无法读取原生钉图最终状态');
      }
      if (after['alive'] != true) {
        await store.removeById(pinId);
        return true;
      }
      double finalNumber(String field, double fallback) {
        final value = after[field];
        return value is num && value.isFinite ? value.toDouble() : fallback;
      }

      await store.update(
        record.copyWith(
          x: finalNumber('x', record.x),
          y: finalNumber('y', record.y),
          width: finalNumber('width', record.width),
          height: finalNumber('height', record.height),
          alwaysOnTop: after['alwaysOnTop'] != false,
          clickThrough: false,
        ),
      );
      return true;
    } on Object catch (error) {
      await NativePin.closePin(key);
      try {
        await store.removeById(pinId);
      } on Object catch (cleanupError) {
        debugPrint('原生钉图失败后的记录清理失败：$cleanupError');
      }
      debugPrint('原生钉图落盘失败，已回滚钉图：$error');
      return false;
    }
  }

  Future<int?> _showNativePinAsync({
    required String key,
    required Uint8List rgba,
    required int width,
    required int height,
    required double x,
    required double y,
    required String pinId,
    required String? pinPath,
    required String? libraryPath,
  }) async {
    final reply = await NativePin.show(
      key: key,
      rgba: rgba,
      width: width,
      height: height,
      x: x,
      y: y,
      pinId: pinId,
      pinPath: pinPath,
      libraryPath: libraryPath,
      copyToClipboard: true,
    );
    return reply == null ? null : (reply.copied ? reply.hwnd : 0);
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

  /// 让本次抓图不包含遮罩，并保持抓图期间遮罩不可交互。
  ///
  /// 返回 true 表示系统支持 WDA_EXCLUDEFROMCAPTURE，遮罩可继续显示；返回 false
  /// 表示已对老系统执行隐藏与桌面合成刷新。结束后由完成/失败路径统一恢复状态。
  Future<bool> _prepareOverlayForCapture(int? hwnd) async {
    final excluded = _setOverlayCaptureExcluded(true, hwnd: hwnd);
    if (!excluded) {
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
    return excluded;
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
    _dismissInlineTextImmediately();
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
                  onPointerSignal: _onPointerSignal,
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
                  child: ClipRect(
                    child: CustomPaint(
                      painter: OverlayAnnotationPainter(
                        annotations: _annotations,
                        pixelRatio: _dpr,
                        draft: _draftAnnotation,
                        hiddenIndices:
                            _textInputActive && _editingTextIndex != null
                            ? {_editingTextIndex!}
                            : const <int>{},
                      ),
                    ),
                  ),
                ),
              ),
            if (!_textInputActive &&
                _validSelectedTextIndex != null &&
                _selection != null)
              () {
                final rect = _textAnnotationLocalRect(_validSelectedTextIndex!);
                return Positioned(
                  left: rect.left - 3,
                  top: rect.top - 3,
                  width: rect.width + 6,
                  height: rect.height + 6,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      key: const Key('text-annotation-selection'),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: const Color(0xFF2B7FFF),
                          width: 1.5,
                        ),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                );
              }(),
            _buildInlineTextEditor(),
            if (localSelection != null)
              Positioned(
                left: localSelection.left + 6,
                top: localSelection.top + 6,
                child: IgnorePointer(
                  child: _SizeBadge(
                    key: const Key('selection-size-badge'),
                    text:
                        '${_selection!.width.round()} × ${_selection!.height.round()}',
                    hint: _activeTool == OverlayAnnotationTool.text
                        ? '$_inlineCopyKeyLabel 完成'
                        : (_canStepCandidateHierarchy
                              ? (_selectionLocked ? '滚轮切层级 · 双击完成' : '滚轮切层级')
                              : '双击完成'),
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
                    color: _textInputActive
                        ? _inlineTextColor
                        : (_validSelectedTextIndex != null
                              ? _annotations[_validSelectedTextIndex!].color
                              : _annotationColor),
                    hasAnnotations: _annotations.isNotEmpty,
                    onMode: _setMode,
                    onTool: (tool) {
                      if (_textInputActive) _finishInlineText(commit: true);
                      setState(() {
                        _activeTool = _activeTool == tool ? null : tool;
                        if (_activeTool != OverlayAnnotationTool.text) {
                          _selectedTextIndex = null;
                        }
                      });
                      _restoreFocusAfterToolbarAction();
                    },
                    onColor: _handleToolColorChange,
                    canModifyText:
                        _validSelectedTextIndex != null ||
                        (_textInputActive &&
                            _isValidTextIndex(_editingTextIndex)),
                    onFontSizeDelta: _handleFontSizeDelta,
                    onDeleteSelected: _deleteSelectedText,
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

  Widget _buildInlineTextEditor() {
    final rect = _inlineEditorLogicalRect();
    final fontLogical = _textFontSizePhysical / _dpr;
    final borderColor = _inlineTextColor.computeLuminance() > 0.75
        ? const Color(0xFF2B7FFF)
        : _inlineTextColor;
    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: Offstage(
        offstage: !_textInputActive,
        child: Focus(
          onKeyEvent: _onInlineTextKeyEvent,
          child: DecoratedBox(
            key: const Key('inline-text-container'),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.92),
              border: Border.all(color: borderColor, width: 1.5),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Padding(
              padding: const EdgeInsets.all(_inlineEditorInset),
              child: TextField(
                key: const Key('inline-text-input'),
                focusNode: _inlineTextFocusNode,
                controller: _textController,
                autofocus: false,
                maxLines: null,
                minLines: 1,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.done,
                // 外部点击由 _preHandleTextPointerDown 统一处理（提交、在新位置继续输入
                // 或触发工具栏动作）；绝不能让 TextField 默认 onTapOutside 在帧末调用
                // unfocus() 清掉刚打开的新输入框焦点（unfocus 默认会把焦点扔进裸 ModalScope）。
                onTapOutside: (_) {},
                cursorColor: const Color(0xFF2B7FFF),
                cursorWidth: 2,
                style: TextStyle(
                  color: _inlineTextColor,
                  fontSize: fontLogical,
                  fontWeight: FontWeight.w600,
                  height: kTextLineHeight,
                ),
                decoration: const InputDecoration(
                  isDense: true,
                  isCollapsed: true,
                  contentPadding: EdgeInsets.zero,
                  border: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  filled: false,
                  hintText: '',
                ),
                onSubmitted: (_) => _finishInlineText(commit: true),
              ),
            ),
          ),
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

class _SizeBadge extends StatelessWidget {
  const _SizeBadge({super.key, required this.text, this.hint = '双击完成'});

  final String text;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xCC10233F),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '$text · $hint',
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
    required this.canModifyText,
    required this.onMode,
    required this.onTool,
    required this.onColor,
    required this.onFontSizeDelta,
    required this.onDeleteSelected,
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
  final bool canModifyText;
  final ValueChanged<_Mode> onMode;
  final ValueChanged<OverlayAnnotationTool> onTool;
  final ValueChanged<Color> onColor;
  final ValueChanged<int> onFontSizeDelta;
  final VoidCallback onDeleteSelected;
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
                key: const Key('toolbar-font-decrease'),
                icon: Icons.text_decrease,
                tooltip: '减小字号',
                onPressed:
                    (canModifyText || activeTool == OverlayAnnotationTool.text)
                    ? () => onFontSizeDelta(-1)
                    : null,
              ),
              _actionIcon(
                key: const Key('toolbar-font-increase'),
                icon: Icons.text_increase,
                tooltip: '增大字号',
                onPressed:
                    (canModifyText || activeTool == OverlayAnnotationTool.text)
                    ? () => onFontSizeDelta(1)
                    : null,
              ),
              _actionIcon(
                key: const Key('toolbar-delete-text'),
                icon: Icons.delete_outline,
                tooltip: '删除选中文字',
                onPressed: canModifyText ? onDeleteSelected : null,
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
