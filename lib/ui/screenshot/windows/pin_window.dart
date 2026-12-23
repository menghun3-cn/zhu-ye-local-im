import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../../core/core.dart';
import '../native/win_desktop.dart';
import '../screenshot_window.dart';

/// A pinned screenshot: a small always-on-top window floating over other
/// apps, exactly what Snipaste's pin is for.
///
/// The window is frameless with a 1px dark + 2px blue identification border
/// around the image, so a pin is distinguishable from ordinary desktop
/// content. Dragging works anywhere on it. A right-click menu carries
/// close/copy/save/topmost/click-through/edit, Esc and a hover top-right ×
/// also close it, and double-click opens the annotation editor.
class PinWindow extends StatefulWidget {
  const PinWindow({super.key, required this.args, this.devicePixelRatio});

  final ScreenshotWindowArgs args;

  /// 测试可注入真实物理 DPR；默认在原生窗口上读 `GetDpiForWindow`。
  final double? devicePixelRatio;

  @override
  State<PinWindow> createState() => _PinWindowState();
}

/// 钉图识别边框颜色：与遮罩的绿色选框区分，保证在白底和深色背景上都醒目。
const Color kPinBorderColor = Color(0xFF2B7FFF);

class _PinWindowState extends State<PinWindow> with WindowListener {
  PinStore? _store;
  PinRecord? _record;
  Uint8List? _png;
  ui.Image? _image;
  bool _clickThrough = false;
  bool _hovered = false;
  bool _closing = false;
  Timer? _boundsDebounce;
  Timer? _dpiCalibTimer;
  Offset? _originPhysical;
  Size? _expectedPhysicalSize;
  bool _calibrating = false;
  bool _reloadingImage = false;
  bool _refreshPending = false;

  @override
  void initState() {
    super.initState();
    isPinWindowShownReadyInCurrentEngine = false;
    setPinWindowImageRefreshCallback(_refreshImage);
    WidgetsBinding.instance.addPostFrameCallback((_) => _enter());
  }

  @override
  void dispose() {
    isPinWindowShownReadyInCurrentEngine = false;
    setPinWindowImageRefreshCallback(null);
    windowManager.removeListener(this);
    _boundsDebounce?.cancel();
    _dpiCalibTimer?.cancel();
    _image?.dispose();
    super.dispose();
  }

  @override
  void onWindowMoved() {
    _scheduleSaveState();
    _scheduleDpiCalibration();
  }

  @override
  void onWindowResized() {
    _scheduleSaveState();
    _scheduleDpiCalibration();
  }

  @override
  void onWindowFocus() {
    unawaited(_refreshImage());
  }

  void _scheduleDpiCalibration() {
    if (_closing || _expectedPhysicalSize == null) return;
    _dpiCalibTimer?.cancel();
    _dpiCalibTimer = Timer(const Duration(milliseconds: 180), () {
      if (_closing || !mounted || _calibrating) return;
      unawaited(_applyPhysicalPlacement());
    });
  }

  Future<void> _refreshImage() async {
    final store = _store;
    final record = _record;
    if (store == null || record == null || _closing || !mounted) return;
    // 并发收到 activate / historyChanged / 获焦刷新时不能丢弃后到的请求：
    // 编辑器可能正在上一次 readPng 之后才原子写完新 PNG，用脏标记重跑一轮。
    if (_reloadingImage) {
      _refreshPending = true;
      return;
    }
    _reloadingImage = true;
    try {
      do {
        _refreshPending = false;
        final png = await store.readPng(record);
        if (png == null || _closing || !mounted) break;
        if (_png == null || !_sameBytes(_png!, png)) {
          final decoded = await decodeImageFromList(png);
          if (_closing || !mounted) {
            decoded.dispose();
            break;
          }
          final old = _image;
          setState(() {
            _png = png;
            _image = decoded;
          });
          old?.dispose();
        }
      } while (_refreshPending && !_closing && mounted);
    } on Exception catch (error) {
      debugPrint('钉图重新加载图片失败：$error');
    } finally {
      _reloadingImage = false;
    }
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.lengthInBytes != b.lengthInBytes) return false;
    for (var i = 0; i < a.lengthInBytes; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _scheduleSaveState() {
    _boundsDebounce?.cancel();
    _boundsDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!_closing) unawaited(_saveState());
    });
  }

  Future<void> _enter() async {
    await windowManager.ensureInitialized();
    if (!mounted || _closing) return;
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    // 标题在读盘、解码和等待首帧之前就设置好，外部按标题查找钉图窗口时
    // 不会在「空标题的 800×600 默认窗口」阶段误判为不存在。
    await windowManager.setTitle(_title);
    if (!mounted || _closing) return;
    final path = widget.args.pinPath;
    final id = widget.args.pinId;
    if (path == null || id == null) {
      await _closeWithoutRecord();
      return;
    }
    final store = PinStore(path);
    final pins = await store.pins(
      devicePixelRatio: await _placementDpr(),
      legacyDprResolver: legacyPinDprResolver(),
    );
    if (!mounted || _closing) return;
    final index = pins.indexWhere((pin) => pin.id == id);
    final record = index < 0 ? null : pins[index];
    _store = store;
    _record = record;
    final png = record == null ? null : await store.readPng(record);
    if (!mounted || _closing) return;
    if (record == null || png == null) {
      await _closeWithoutRecord();
      return;
    }
    final ui.Image image;
    try {
      image = await decodeImageFromList(png);
    } on Exception catch (error) {
      debugPrint('钉图解码失败：$error');
      // 只剔除索引中的坏记录、保留磁盘 PNG 原文件，避免每次启动都闪开闪关。
      try {
        await store.removeFromIndexOnly(record);
      } on FileSystemException catch (removeError) {
        debugPrint('剔除损坏钉图索引失败：$removeError');
      }
      await _closeWithoutRecord();
      return;
    }
    if (!mounted || _closing) {
      image.dispose();
      return;
    }
    _store = store;
    _record = record;
    _png = png;
    _image = image;
    final dpr = await _placementDpr();
    final hasSize = record.width > 0 && record.height > 0;
    final physicalSize = Size(
      hasSize ? record.width : image.width.toDouble(),
      hasSize ? record.height : image.height.toDouble(),
    );
    // 位置与尺寸独立判断：旧记录可能没有尺寸但已有有效非零位置，不能
    // 因为尺寸缺失就把用户摆好的位置重置到 (24,24) 级联位置。
    final hasPosition =
        record.x != 0 ||
        record.y != 0 ||
        (record.width > 0 && record.height > 0);
    _originPhysical = hasPosition
        ? Offset(record.x, record.y)
        : Offset(24, 24) * (index % 8 + 1).toDouble() * dpr;
    _expectedPhysicalSize = physicalSize;
    // 鼠标穿透只在当前会话内生效：若持久化为 true 并在重启后直接恢复，
    // 窗口收不到鼠标事件，用户将无法右键关闭或按 Esc 关闭钉图。
    _clickThrough = false;
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        title: _title,
        alwaysOnTop: record.alwaysOnTop,
        skipTaskbar: true,
        backgroundColor: Colors.transparent,
        minimumSize: const Size(1, 1),
      ),
    );
    if (!mounted || _closing) return;
    // 关键顺序：先把图片挂载到 widget 树并等首帧渲染完，再在隐藏状态下把
    // 窗口无边框化并校准到目标物理像素外框，最后一次性 show()。
    // 绝不在 setState 前 show()，否则窗口第一次可见时是空帧或加载圈。
    setState(() {});
    await _waitForFrameRendered();
    if (!mounted || _closing) return;
    await windowManager.setAsFrameless();
    if (!mounted || _closing) return;
    // 不调用 windowManager.setResizable(false)：window_manager 0.5.2 在
    // is_resizable_ 为 false 时对 WM_NCHITTEST 直接返回 HTNOWHERE。改由原生
    // 去掉 WS_THICKFRAME 等边框样式实现不可缩放，保留插件 is_resizable_ = true。
    final rootHwnd = await _tryGetRootHwnd();
    if (rootHwnd != null) {
      await configureNativeNonResizableWindow(rootHwnd);
    }
    if (!mounted || _closing) return;
    final activeDpr = windowManager.getDevicePixelRatio();
    await windowManager.setBounds(
      null,
      position: _originPhysical! / activeDpr,
      size: physicalSize / activeDpr,
    );
    if (!mounted || _closing) return;
    if (Platform.isWindows && rootHwnd != null && rootHwnd > 0) {
      // 隐藏状态直接用物理像素把外框一次定准（不携带 SWP_SHOWWINDOW），
      // 避免先按逻辑像素显示再二次缩放造成的跳动。
      setPhysicalWindowRect(
        rootHwnd,
        left: _originPhysical!.dx,
        top: _originPhysical!.dy,
        width: physicalSize.width,
        height: physicalSize.height,
        alwaysOnTop: record.alwaysOnTop,
        show: false,
        activate: false,
      );
      await _waitForFrameRendered();
      if (!mounted || _closing) return;
    }
    await windowManager.show();
    if (!mounted || _closing) return;
    // window_manager 的 setBounds 用 HWND_TOP 调 SetWindowPos 会把窗口移出
    // topmost 组；必须在 show/setBounds 之后重新断言置顶。
    await windowManager.setAlwaysOnTop(record.alwaysOnTop);
    await _applyPhysicalPlacement();
    if (!mounted || _closing) return;
    isPinWindowShownReadyInCurrentEngine = true;
  }

  /// 等待包含当前已解码图片的一帧完成构建并提交渲染。
  ///
  /// 带 250ms 超时兜底：测试环境锁定帧调度或窗口异常时绝不卡死初始化。
  Future<void> _waitForFrameRendered() async {
    await Future.any<void>([
      WidgetsBinding.instance.endOfFrame,
      Future<void>.delayed(const Duration(milliseconds: 250)),
    ]);
  }

  Future<int?> _tryGetRootHwnd() async {
    try {
      final id = await windowManager.getId();
      return id > 0 ? id : null;
    } on Object {
      return null;
    }
  }

  Future<double> _placementDpr() async {
    final injected = widget.devicePixelRatio;
    if (injected != null && injected > 0) return injected;
    try {
      final id = await windowManager.getId();
      if (id > 0 && Platform.isWindows) {
        final scale = windowDpiScale(id);
        if (scale != null && scale > 0) return scale;
      }
    } on Object {
      // 忽略句柄查询异常，回退到 window_manager 当前 DPR。
    }
    final views = WidgetsBinding.instance.platformDispatcher.views;
    return views.isEmpty
        ? windowManager.getDevicePixelRatio()
        : views.first.devicePixelRatio;
  }

  Future<void> _applyPhysicalPlacement() async {
    final expected = _expectedPhysicalSize;
    if (expected == null || _closing || !mounted || _calibrating) return;
    _calibrating = true;
    try {
      final id = await windowManager.getId();
      if (Platform.isWindows && id > 0) {
        await configureNativeNonResizableWindow(id);
        if (_closing || !mounted) return;
        final physical = physicalWindowRect(id);
        if (physical != null) {
          setPhysicalWindowRect(
            id,
            left: physical.left,
            top: physical.top,
            width: expected.width,
            height: expected.height,
            alwaysOnTop: await windowManager.isAlwaysOnTop(),
            show: false,
            activate: false,
          );
          return;
        }
      }
    } on Object {
      // 窗口关闭过程中或测试环境下通道不可用/返回值异常，不影响钉图显示。
    } finally {
      _calibrating = false;
    }
  }

  Future<void> _closeWithoutRecord() async {
    _closing = true;
    _boundsDebounce?.cancel();
    try {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    } on PlatformException {
      // 测试环境或原生窗口已销毁时通道可能不可用。
    }
  }

  Future<void> _applyClickThrough(bool enabled) async {
    setClickThrough(await windowManager.getId(), enabled);
  }

  String get _title => '钉图 ${widget.args.pinId}';

  /// 一次读取物理像素几何与单次 DPR 回退值，避免分两次读 `getBounds()` 与
  /// `getDevicePixelRatio()` 时跨显示器移动导致 DPR 不一致。
  Future<({double x, double y, double width, double height})?>
  _readPhysicalGeometry() async {
    if (Platform.isWindows) {
      try {
        final id = await windowManager.getId();
        final rect = id > 0 ? physicalWindowRect(id) : null;
        if (rect != null) {
          return (
            x: rect.left,
            y: rect.top,
            width: rect.width,
            height: rect.height,
          );
        }
      } on Object {
        // 测试假句柄或原生查询不可用时走 window_manager 逻辑坐标回退。
      }
    }
    final bounds = await windowManager.getBounds();
    if (_closing || !mounted) return null;
    final dpr = windowManager.getDevicePixelRatio();
    final safeDpr = dpr.isFinite && dpr > 0 ? dpr : 1.0;
    return (
      x: bounds.left * safeDpr,
      y: bounds.top * safeDpr,
      width: bounds.width * safeDpr,
      height: bounds.height * safeDpr,
    );
  }

  Future<void> _saveState() async {
    final record = _record;
    final store = _store;
    if (record == null || store == null || _closing || !mounted) return;
    try {
      final geometry = await _readPhysicalGeometry();
      if (geometry == null || _closing || !mounted) return;
      await store.update(
        record.copyWith(
          x: geometry.x,
          y: geometry.y,
          width: geometry.width,
          height: geometry.height,
          alwaysOnTop: await windowManager.isAlwaysOnTop(),
          clickThrough: false,
        ),
      );
      _originPhysical = Offset(geometry.x, geometry.y);
    } on PlatformException {
      // 窗口正在销毁时通道不可用，忽略迟到的位置保存。
    } on FileSystemException {
      // 磁盘暂不可写时忽略本次防抖保存，下次移动再试。
    }
  }

  Future<void> _toggleTopmost() async {
    final next = !(await windowManager.isAlwaysOnTop());
    await windowManager.setAlwaysOnTop(next);
    _record = _record?.copyWith(alwaysOnTop: next);
    await _saveState();
    if (mounted) setState(() {});
  }

  Future<void> _toggleClickThrough() async {
    _clickThrough = !_clickThrough;
    await _applyClickThrough(_clickThrough);
    // 穿透仅会话内生效：磁盘与 _record 均保持 false，重启后恢复可交互。
    _record = _record?.copyWith(clickThrough: false);
    await _saveState();
    if (mounted) setState(() {});
  }

  Future<void> _copy() async {
    final png = _png;
    if (png != null) copyToClipboard(png);
  }

  Future<void> _saveAs() async {
    final png = _png;
    if (png == null) return;
    final location = await getSaveLocation(
      suggestedName: 'pin-${DateTime.now().millisecondsSinceEpoch}.png',
      acceptedTypeGroups: [
        XTypeGroup(label: 'PNG', extensions: ['png']),
      ],
    );
    final path = location?.path;
    if (path == null) return;
    await File(path).writeAsBytes(png, flush: true);
  }

  Future<void> _edit() async {
    await openScreenshotWindow(
      ScreenshotWindowKind.editor,
      pinPath: widget.args.pinPath,
      pinId: widget.args.pinId,
      exactTarget: true,
    );
  }

  @override
  void onWindowClose() => unawaited(_close());

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _boundsDebounce?.cancel();
    final store = _store;
    final record = _record;
    final path = widget.args.pinPath;
    final id = widget.args.pinId;
    try {
      if (store != null && record != null) {
        await store.remove(record);
      } else if (path != null && id != null) {
        final loadingStore = PinStore(path);
        for (final pin in await loadingStore.pins()) {
          if (pin.id == id) await loadingStore.remove(pin);
        }
      }
    } on FileSystemException catch (error) {
      debugPrint('移除钉图失败：$error');
      _closing = false;
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('关闭钉图失败，请重试')));
      }
      return;
    }
    try {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    } on PlatformException {
      // 原生窗口已经关闭时通道不可用。
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final safeDpr = dpr.isFinite && dpr > 0 ? dpr : 1.0;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            unawaited(_close());
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: image == null
            ? const Center(child: CircularProgressIndicator())
            : MouseRegion(
                cursor: SystemMouseCursors.move,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      onPanStart: (_) => windowManager.startDragging(),
                      onDoubleTap: _edit,
                      onSecondaryTapUp: (details) =>
                          _menu(details.globalPosition),
                      child: RawImage(image: image, fit: BoxFit.contain),
                    ),
                    // 只画边缘实心描边矩形（外 1px 深色 + 紧邻内 2px 蓝色），
                    // 不铺任何底色、不留透明缝，也不依赖 Border 的中心线描边
                    // 对齐。物理像素 0 为深色、1~2 为纯蓝、3 起完全是原图像素。
                    Positioned.fill(
                      key: const Key('pin-identification-border'),
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _PinBorderPainter(dpr: safeDpr),
                        ),
                      ),
                    ),
                    if (_hovered)
                      Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: IconButton.filled(
                            tooltip: '关闭钉图 (Esc)',
                            onPressed: _close,
                            style: IconButton.styleFrom(
                              backgroundColor: const Color(0xBF000000),
                              foregroundColor: Colors.white,
                              hoverColor: const Color(0xFFC42B1C),
                              minimumSize: const Size.square(28),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            icon: const Icon(Icons.close, size: 18),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }

  void _menu(Offset position) {
    final bounds = Offset.zero & (context.findRenderObject() as RenderBox).size;
    showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(position & Size.zero, bounds),
      items: [
        const PopupMenuItem(value: 'close', child: Text('关闭')),
        const PopupMenuItem(value: 'copy', child: Text('复制')),
        const PopupMenuItem(value: 'save', child: Text('另存为')),
        const PopupMenuItem(value: 'topmost', child: Text('置顶切换')),
        const PopupMenuItem(value: 'through', child: Text('鼠标穿透')),
        const PopupMenuItem(value: 'edit', child: Text('标注')),
      ],
    ).then((value) {
      switch (value) {
        case 'copy':
          _copy();
        case 'save':
          _saveAs();
        case 'topmost':
          _toggleTopmost();
        case 'through':
          _toggleClickThrough();
        case 'edit':
          _edit();
        case 'close':
          _close();
      }
    });
  }
}

class _PinBorderPainter extends CustomPainter {
  const _PinBorderPainter({required this.dpr});

  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final outer = (1 / dpr).clamp(0.5 / dpr, w / 2);
    final inner = (2 / dpr).clamp(0.0, w / 2 - outer);
    final outerPaint = Paint()
      ..color = const Color(0xFF10233F)
      ..style = PaintingStyle.fill;
    final innerPaint = Paint()
      ..color = kPinBorderColor
      ..style = PaintingStyle.fill;
    void frame(double inset, double thickness, Paint paint) {
      if (thickness <= 0) return;
      canvas.drawRect(Rect.fromLTWH(0, inset, w, thickness), paint);
      canvas.drawRect(
        Rect.fromLTWH(0, h - inset - thickness, w, thickness),
        paint,
      );
      canvas.drawRect(
        Rect.fromLTWH(inset, inset, thickness, h - inset * 2),
        paint,
      );
      canvas.drawRect(
        Rect.fromLTWH(w - inset - thickness, inset, thickness, h - inset * 2),
        paint,
      );
    }

    frame(0, outer, outerPaint);
    frame(outer, inner, innerPaint);
  }

  @override
  bool shouldRepaint(_PinBorderPainter oldDelegate) => oldDelegate.dpr != dpr;
}
