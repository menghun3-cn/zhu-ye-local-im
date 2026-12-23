import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/screenshot/native/win_desktop.dart';
import 'package:local_transfer/ui/screenshot/overlay_annotation.dart';
import 'package:local_transfer/ui/screenshot/screenshot_window.dart';
import 'package:local_transfer/ui/screenshot/windows/capture_overlay.dart';
import 'package:window_manager/window_manager.dart'
    show WindowListener, windowManager;

const _manager = MethodChannel('window_manager');
const _windows = MethodChannel('mixin.one/desktop_multi_window');
const _multiWindowChannels = MethodChannel(
  'mixin.one/desktop_multi_window/channels',
);
const _screen = Rect.fromLTWH(0, 0, 1920, 1080);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;

  const nativeOverlayKeyChannel = MethodChannel(
    'local_transfer/screenshot_overlay_key',
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('capture-overlay-');
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      return true;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_manager, null);
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null);
    messenger.setMockMethodCallHandler(_windows, null);
    messenger.setMockMethodCallHandler(_multiWindowChannels, null);
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      // Windows 下图片解码句柄短暂占用临时文件时不影响后续用例。
    }
  });

  /// 真实时钟推进一小段以完成跨引擎异步 IO / 图片编解码，再回到测试帧渲染，
  /// 避免在 tester.runAsync 内部调用 pump 或 tester.tap 造成死锁。
  /// [done] 首次满足后再推进 [settleSteps] 帧，确保同一 Future 链上排在
  /// [done] 条件之后的收尾步骤（写历史、打开窗口、hide 与状态重置）执行完。
  ///
  /// 注意：写剪贴板发生在历史落盘与关锁之前，不能只以 copied/windowCaptures
  /// 非空作为完成条件后立刻调用 `ScreenshotLibrary.entries()`，否则测试停止
  /// `pump()` 后 `add()` 内的原子写/重试 Future 会留在 FakeAsync 队列里不推进，
  /// 外部读库拿同一把锁死等。完整收尾以 `_resetAfterHide()` 执行完毕
  /// （选框尺寸标签消失、定格层移除）为准，兼容非 WDA 抓图前的临时 hide。

  Future<void> pumpRealAsync(
    WidgetTester tester, {
    bool Function()? done,
    int maxSteps = 80,
    int settleSteps = 5,
    Duration stepDuration = const Duration(milliseconds: 16),
  }) async {
    var settled = 0;
    for (var step = 0; step < maxSteps; step++) {
      if (done != null && done()) {
        if (settled >= settleSteps) return;
        settled++;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(stepDuration);
    }
  }

  bool overlayResetAfterHide() =>
      find.byKey(const Key('selection-size-badge')).evaluate().isEmpty &&
      find.byKey(const Key('overlay-frozen-preview')).evaluate().isEmpty;

  testWidgets('钉图保存选区物理原位与原始宽高、保留历史记录、写入剪贴板且不额外弹历史窗', (tester) async {
    final opened = <ScreenshotWindowKind>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') return [];
      if (call.method == 'createWindow') {
        final raw = (call.arguments as Map)['arguments'] as String;
        opened.add(ScreenshotWindowArgs.decode(raw)!.kind);
        return 'win';
      }
      return null;
    });
    final copied = <Uint8List>[];
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 120, height: 80)),
    );
    final outcome = await tester.runAsync(
      () => finishCapture(
        args: ScreenshotWindowArgs(
          kind: ScreenshotWindowKind.capture,
          libraryPath: directory.path,
          pinPath: '${directory.path}/pins',
        ),
        png: png,
        width: 120,
        height: 80,
        pin: true,
        origin: const Offset(-240, 160),
        copyToClipboardFn: (bytes) {
          copied.add(bytes);
          return true;
        },
      ),
    );
    expect(outcome, CaptureOutcome.pinned);
    expect(opened, [ScreenshotWindowKind.pin]);
    expect(copied.single, png);
    final pins = (await tester.runAsync(
      () => PinStore('${directory.path}/pins').pins(),
    ))!;
    final pin = pins.single;
    expect([pin.x, pin.y, pin.width, pin.height], [-240, 160, 120, 80]);
    final library = ScreenshotLibrary(directory.path);
    final entries = (await tester.runAsync(library.entries))!;
    expect(entries.single.width, 120);
    expect(await tester.runAsync(() => library.readPng(entries.single)), png);
  });

  testWidgets('写入历史磁盘失败时仍写入剪贴板并继续钉图流程', (tester) async {
    final blockedLibrary = File('${directory.path}/not-a-directory');
    await tester.runAsync(() => blockedLibrary.writeAsBytes([1, 2, 3]));
    final opened = <ScreenshotWindowKind>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') return [];
      if (call.method == 'createWindow') {
        final raw = (call.arguments as Map)['arguments'] as String;
        opened.add(ScreenshotWindowArgs.decode(raw)!.kind);
        return 'win';
      }
      return null;
    });
    final copied = <Uint8List>[];
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 64, height: 32)),
    );
    final outcome = await tester.runAsync(
      () => finishCapture(
        args: ScreenshotWindowArgs(
          kind: ScreenshotWindowKind.capture,
          libraryPath: blockedLibrary.path,
          pinPath: '${directory.path}/pins-ok',
        ),
        png: png,
        width: 64,
        height: 32,
        pin: true,
        origin: const Offset(10, 20),
        copyToClipboardFn: (bytes) {
          copied.add(bytes);
          return true;
        },
      ),
    );
    expect(outcome, CaptureOutcome.pinned);
    expect(copied.single, png);
    expect(opened, [ScreenshotWindowKind.pin]);
  });

  for (final clickToSelect in [false, true]) {
    testWidgets('窗口模式${clickToSelect ? "点击" : "悬停"}选中外部窗口后，完成走窗口抓取而非屏幕矩形', (
      tester,
    ) async {
      final managerCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_manager, (call) async {
        managerCalls.add(call);
        if (call.method == 'getId') return 555;
        return false;
      });
      final windowCaptures = <int>[];
      final screenCaptures = <Rect>[];
      final target = ForeignWindow(
        hwnd: 777,
        title: '目标窗口',
        bounds: const Rect.fromLTRB(100, 120, 380, 320),
        processId: 99999,
      );
      final points = <Offset>[];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          home: CaptureOverlay(
            args: const ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.capture,
            ),
            devicePixelRatio: 1,
            virtualScreenRect: _screen,
            cursorPosition: () => const Offset(160, 190),
            doubleClickTimeout: const Duration(milliseconds: 200),
            beforePixels: (_) async {},
            copyToClipboardFn: (_) => true,
            regionAt: (_) async => null,
            windowAt: (point) {
              points.add(point);
              return target;
            },
            captureWindowPixels: (hwnd) {
              windowCaptures.add(hwnd);
              return Uint8List.fromList(
                img.encodePng(img.Image(width: 280, height: 200)),
              );
            },
            captureScreenPixels: (rect) {
              screenCaptures.add(rect);
              return Uint8List.fromList(
                img.encodePng(img.Image(width: 80, height: 60)),
              );
            },
          ),
        ),
      );
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
      await tester.pump();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(150, 180));
      await mouse.moveTo(const Offset(160, 190));
      await pumpRealAsync(tester, maxSteps: 8);
      if (clickToSelect) {
        await mouse.down(const Offset(160, 190));
        await mouse.up();
        await tester.pump();
      }
      expect(points, isNotEmpty);
      expect(points.last, const Offset(160, 190));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpRealAsync(
        tester,
        done: overlayResetAfterHide,
        maxSteps: 120,
        settleSteps: 8,
      );
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(windowCaptures, [777]);
      expect(screenCaptures, isEmpty);
      expect(managerCalls.map((c) => c.method), contains('hide'));
      expect(managerCalls.map((c) => c.method), isNot(contains('destroy')));
    });
  }

  var overlayChannelSeq = 0;

  void mockChannels(List<MethodCall> managerCalls, List<String> opened) {
    overlayChannelSeq++;
    final currentWindowId = 'overlay-test-$overlayChannelSeq';
    messenger.setMockMethodCallHandler(_manager, (call) async {
      managerCalls.add(call);
      if (call.method == 'getId') return 555;
      return false;
    });
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getWindowDefinition') {
        return {'windowId': currentWindowId, 'windowArgument': ''};
      }
      if (call.method == 'getAllWindows') return [];
      if (call.method == 'createWindow') {
        final raw = (call.arguments as Map)['arguments'] as String;
        opened.add(ScreenshotWindowArgs.decode(raw)!.kind.name);
        return 'win-${opened.length}';
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_multiWindowChannels, (call) async {
      if (call.method == 'invokeMethod') {
        final args = call.arguments as Map;
        if (args['method'] == 'pinShown') return true;
        if (args['method'] == 'ping') return 'pong';
      }
      return null;
    });
  }

  const manualStart = Offset(300, 360);
  const manualEnd = Offset(620, 570);

  Future<void> pumpOverlay(
    WidgetTester tester, {
    required List<Rect> screenCaptures,
    required List<Uint8List> copied,
    Rect? Function(Offset point)? onRegionAt,
    Future<Rect?> Function(Offset point)? regionAtFuture,
    Offset initialCursor = const Offset(20, 20),
    ForeignWindow? Function(Offset point)? onWindowAt,
    bool Function(Uint8List png)? onCopyToClipboard,
    Uint8List? Function(Rect rect)? onCaptureScreenPixels,
    Uint8List? Function(int hwnd)? onCaptureWindowPixels,
    Rect screenRect = _screen,
    double devicePixelRatio = 1,
    Duration doubleClickTimeout = const Duration(milliseconds: 200),
    Map<String, String>? overlayKeys,
    bool Function(int hwnd, bool excluded)? setCaptureExclusion,
    Duration pinReadyTimeout = const Duration(seconds: 5),
  }) async {
    tester.view.devicePixelRatio = devicePixelRatio;
    tester.view.physicalSize = Size(
      screenRect.width + screenRect.left,
      screenRect.height + screenRect.top,
    );
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      MaterialApp(
        home: CaptureOverlay(
          args: ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.capture,
            libraryPath: directory.path,
            pinPath: '${directory.path}/pins',
            overlayKeys: overlayKeys,
          ),
          devicePixelRatio: devicePixelRatio,
          virtualScreenRect: screenRect,
          cursorPosition: () => initialCursor,
          doubleClickTimeout: doubleClickTimeout,
          pinReadyTimeout: pinReadyTimeout,
          setCaptureExclusion: setCaptureExclusion ?? (hwnd, excluded) => false,
          regionAt: regionAtFuture ?? (point) async => onRegionAt?.call(point),
          windowAt: onWindowAt ?? (_) => null,
          beforePixels: (_) async {},
          copyToClipboardFn: (bytes) {
            if (onCopyToClipboard != null) return onCopyToClipboard(bytes);
            copied.add(bytes);
            return true;
          },
          captureScreenPixels: (rect) {
            if (onCaptureScreenPixels != null) {
              return onCaptureScreenPixels(rect);
            }
            screenCaptures.add(rect);
            final image = img.Image(
              width: rect.width.round(),
              height: rect.height.round(),
            )..clear(img.ColorRgb8(0x2A, 0x8B, 0x66));
            return Uint8List.fromList(img.encodePng(image));
          },
          captureWindowPixels: onCaptureWindowPixels,
        ),
      ),
    );
    await pumpRealAsync(tester, maxSteps: 12);
  }

  void pointerDown(Offset position, Duration timestamp) {
    TestWidgetsFlutterBinding.instance.handlePointerEvent(
      PointerDownEvent(
        position: position,
        buttons: kPrimaryButton,
        pointer: 42,
        timeStamp: timestamp,
        kind: PointerDeviceKind.mouse,
      ),
    );
  }

  void pointerMove(Offset position, Duration timestamp) {
    TestWidgetsFlutterBinding.instance.handlePointerEvent(
      PointerMoveEvent(
        position: position,
        buttons: kPrimaryButton,
        pointer: 42,
        timeStamp: timestamp,
        kind: PointerDeviceKind.mouse,
      ),
    );
  }

  void pointerHover(Offset position, Duration timestamp) {
    TestWidgetsFlutterBinding.instance.handlePointerEvent(
      PointerHoverEvent(
        position: position,
        pointer: 42,
        timeStamp: timestamp,
        kind: PointerDeviceKind.mouse,
      ),
    );
  }

  void pointerUp(Offset position, Duration timestamp) {
    TestWidgetsFlutterBinding.instance.handlePointerEvent(
      PointerUpEvent(
        position: position,
        pointer: 42,
        timeStamp: timestamp,
        kind: PointerDeviceKind.mouse,
      ),
    );
  }

  void clickAt(Offset point, Duration timestamp) {
    pointerDown(point, timestamp);
    pointerUp(point, timestamp + const Duration(milliseconds: 10));
  }

  void dragFromTo(Offset start, Offset end, Duration startTime) {
    pointerDown(start, startTime);
    for (var step = 1; step <= 4; step++) {
      pointerMove(
        Offset.lerp(start, end, step / 4)!,
        startTime + Duration(milliseconds: 10 * step),
      );
    }
    pointerUp(end, startTime + const Duration(milliseconds: 50));
  }

  Future<void> pumpManualSelection(WidgetTester tester) async {
    dragFromTo(manualStart, manualEnd, const Duration(seconds: 1));
    await pumpRealAsync(tester, maxSteps: 4);
    expect(find.textContaining('320 × 210'), findsOneWidget);
  }

  Future<void> doubleClickAt(WidgetTester tester, Offset point) async {
    clickAt(point, const Duration(seconds: 3));
    await tester.pump();
    clickAt(point, const Duration(milliseconds: 3120));
    await tester.pump();
  }

  Future<void> doubleClickAtWithBaseTime(
    WidgetTester tester,
    Offset point,
    Duration baseTime,
  ) async {
    clickAt(point, baseTime);
    await tester.pump();
    clickAt(point, baseTime + const Duration(milliseconds: 120));
    await tester.pump();
  }

  testWidgets('默认模式鼠标悬停自动识别组件边界，单击候选框锁定后工具栏出现在选框下方', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    final queries = <Offset>[];
    const region = Rect.fromLTRB(320, 240, 760, 560);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      initialCursor: const Offset(400, 300),
      onRegionAt: (point) {
        queries.add(point);
        return region;
      },
    );
    await pumpRealAsync(tester, done: () => queries.isNotEmpty);
    await tester.pump();
    expect(find.textContaining('440 × 320'), findsOneWidget);

    // 未锁定时显示顶部紧凑工具栏（无标注按钮）；单击候选框锁定后显示选框下方完整工具栏。
    expect(find.byKey(const Key('tool-arrow')), findsNothing);
    clickAt(const Offset(500, 380), const Duration(seconds: 2));
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 4);

    expect(find.byKey(const Key('tool-arrow')), findsOneWidget);
    expect(find.byKey(const Key('tool-rect')), findsOneWidget);
    expect(find.byKey(const Key('tool-ellipse')), findsOneWidget);
    expect(find.byKey(const Key('tool-brush')), findsOneWidget);
    expect(find.byKey(const Key('tool-text')), findsOneWidget);
    expect(find.byKey(const Key('toolbar-pin')), findsOneWidget);
    expect(find.byKey(const Key('toolbar-finish')), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '完成'), findsOneWidget);

    final toolbarTopLeft = tester.getTopLeft(
      find.byKey(const Key('selection-toolbar')),
    );
    final toolbarSize = tester.getSize(
      find.byKey(const Key('selection-toolbar')),
    );
    expect(toolbarTopLeft.dy, greaterThanOrEqualTo(560));
    expect(toolbarTopLeft.dy + toolbarSize.height, lessThanOrEqualTo(1080));

    // 锁定后鼠标移动到其他位置不再改变已锁定选框。
    pointerHover(const Offset(1200, 900), const Duration(seconds: 5));
    await pumpRealAsync(tester, maxSteps: 8);
    expect(find.textContaining('440 × 320'), findsOneWidget);
  });

  testWidgets('选框贴近屏幕底部时，锁定后工具栏自动放到选框上方', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      initialCursor: const Offset(500, 900),
      onRegionAt: (_) => const Rect.fromLTRB(300, 820, 900, 1060),
    );
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('600 × 240').evaluate().isNotEmpty,
    );
    expect(find.textContaining('600 × 240'), findsOneWidget);

    clickAt(const Offset(500, 900), const Duration(seconds: 2));
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 4);

    final toolbarTop = tester.getTopLeft(
      find.byKey(const Key('selection-toolbar')),
    );
    final toolbarSize = tester.getSize(
      find.byKey(const Key('selection-toolbar')),
    );
    expect(toolbarTop.dy + toolbarSize.height, lessThanOrEqualTo(820));
    expect(toolbarTop.dy, greaterThanOrEqualTo(0));
  });

  testWidgets('框选后在选框内双击执行「完成」：只写剪贴板和历史，不弹历史窗也不创建钉图', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await doubleClickAt(tester, const Offset(460, 450));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(opened, isEmpty);
    expect(copied, hasLength(1));
    expect(screenCaptures, [const Rect.fromLTRB(300, 360, 620, 570)]);
    final decoded = img.decodePng(copied.single)!;
    expect([decoded.width, decoded.height], [320, 210]);
    expect(managerCalls.map((c) => c.method), contains('hide'));
    final entries = await tester.runAsync(() async {
      final pinsFile = File('${directory.path}/pins/pins.json');
      expect(await pinsFile.exists(), isFalse);
      return ScreenshotLibrary(directory.path).entries();
    });
    final resolvedEntries = entries!;
    expect(resolvedEntries, hasLength(1));
    expect(
      [resolvedEntries.single.width, resolvedEntries.single.height],
      [320, 210],
    );
  });

  testWidgets('双击松手处右下角边框线和左上角尺寸文字处都执行完成（只写剪贴板和历史）', (tester) async {
    for (final useCorner in [true, false]) {
      final managerCalls = <MethodCall>[];
      final opened = <String>[];
      final copied = <Uint8List>[];
      mockChannels(managerCalls, opened);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: copied,
        onRegionAt: (_) => null,
      );
      await pumpManualSelection(tester);
      final point = useCorner
          ? manualEnd
          : tester.getCenter(find.textContaining('320 × 210'));

      await doubleClickAt(tester, point);
      await pumpRealAsync(
        tester,
        done: overlayResetAfterHide,
        maxSteps: 120,
        settleSteps: 8,
      );
      expect(opened, isEmpty);
      final pins = await tester.runAsync(
        () => PinStore('${directory.path}/pins').pins(),
      );
      expect(pins, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('选框内慢速单击两次、选框外双击、平移选框或重画选框都不会误触发完成或钉图', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    clickAt(const Offset(460, 450), const Duration(seconds: 3));
    await tester.pump();
    clickAt(const Offset(460, 450), const Duration(milliseconds: 3500));
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 6);
    clickAt(const Offset(1200, 800), const Duration(seconds: 5));
    await tester.pump();
    clickAt(const Offset(1200, 800), const Duration(milliseconds: 5120));
    await pumpRealAsync(tester, maxSteps: 6);
    expect(opened, isEmpty);
    expect(copied, isEmpty);

    // 上面在空白处点击后选框已重置；重新框选后验证平移。
    await pumpManualSelection(tester);
    // 双击第一下后在选框内部拖动：按 Snipaste 语义平移选框（320×210 大小不变）且不完成。
    // 两次事件间隔取 350ms（超过测试双击窗口 200ms），确保不被判为双击完成。
    clickAt(const Offset(460, 450), const Duration(seconds: 6));
    await tester.pump();
    dragFromTo(
      const Offset(460, 450),
      const Offset(560, 530),
      const Duration(milliseconds: 6350),
    );
    await pumpRealAsync(tester, maxSteps: 6);
    expect(opened, isEmpty);
    expect(copied, isEmpty);
    expect(find.textContaining('320 × 210'), findsOneWidget);
    // 原选框 (300,360) 平移 (+100,+80) 后到 (400,440)，左上角尺寸标签随之移动。
    final badgeLeft = tester.getTopLeft(find.textContaining('320 × 210')).dx;
    expect(badgeLeft, closeTo(400 + 6 + 6, 4));

    // 在选框外拖动画新框：自由框选为 300×200 并锁定。
    dragFromTo(
      const Offset(100, 700),
      const Offset(400, 900),
      const Duration(seconds: 8),
    );
    await pumpRealAsync(tester, maxSteps: 6);
    expect(opened, isEmpty);
    expect(copied, isEmpty);
    expect(find.textContaining('300 × 200'), findsOneWidget);
  });

  testWidgets('Ctrl+Enter 原位原尺寸钉图并写入剪贴板与历史，且不额外弹历史窗', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(opened, ['pin']);
    expect(copied, hasLength(1));
    final pins = (await tester.runAsync(
      () => PinStore('${directory.path}/pins').pins(),
    ))!;
    expect(pins, hasLength(1));
    expect(pins.single.x, 300);
    expect(pins.single.y, 360);
    expect(pins.single.width, 320);
    expect(pins.single.height, 210);
  });

  testWidgets('未锁定的自动识别候选框内部拖动是重新自由框选而非平移候选框', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      initialCursor: const Offset(500, 450),
      onRegionAt: (point) {
        // 模拟鼠标悬停在未锁定的窗口候选框（80,80,1180,880）上。
        return const Rect.fromLTRB(80, 80, 1180, 880);
      },
    );
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('1100 × 800').evaluate().isNotEmpty,
    );
    expect(find.textContaining('1100 × 800'), findsOneWidget);

    // 用户不单击锁定，直接在候选框内部拖拽框选局部 (420,380) -> (740,590)。
    dragFromTo(
      const Offset(420, 380),
      const Offset(740, 590),
      const Duration(seconds: 2),
    );
    await pumpRealAsync(tester, maxSteps: 6);
    expect(find.textContaining('320 × 210'), findsOneWidget);
    expect(find.textContaining('1100 × 800'), findsNothing);

    await doubleClickAt(tester, const Offset(580, 480));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(screenCaptures, [const Rect.fromLTRB(420, 380, 740, 590)]);
    final png = img.decodePng(copied.single)!;
    expect([png.width, png.height], [320, 210]);
  });

  testWidgets('锁定选框后在选框内画标注，点击完成时按物理像素合成进 PNG 且支持 Ctrl+Z 撤销', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-brush')));
    await tester.pump();
    dragFromTo(
      const Offset(340, 460),
      const Offset(580, 460),
      const Duration(seconds: 10),
    );
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('toolbar-undo')))
          .onPressed,
      isNotNull,
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('toolbar-undo')))
          .onPressed,
      isNull,
    );

    dragFromTo(
      const Offset(340, 460),
      const Offset(580, 460),
      const Duration(seconds: 12),
    );
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('toolbar-undo')))
          .onPressed,
      isNotNull,
    );

    // 点工具栏「完成」按钮（合成鼠标点击，验证按钮事件链路）。
    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(copied, hasLength(1));
    expect(opened, isEmpty);
    final png = img.decodePng(copied.single)!;
    expect([png.width, png.height], [320, 210]);
    final strokePixel = png.getPixel(160, 100);
    expect(strokePixel.r, greaterThan(200));
    expect(strokePixel.g, lessThan(100));
    final corner = png.getPixel(10, 10);
    expect(corner.r, closeTo(0x2A, 2));
    expect(corner.g, closeTo(0x8B, 2));
    expect(corner.b, closeTo(0x66, 2));
  });

  testWidgets('箭头、矩形、椭圆、黄色文字标注都能生成并合成进剪贴板 PNG', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    for (final tool in ['arrow', 'rect', 'ellipse']) {
      await tester.tap(find.byKey(Key('tool-$tool')));
      await tester.pump();
      dragFromTo(
        const Offset(340, 400),
        const Offset(520, 500),
        const Duration(seconds: 20),
      );
      await tester.pump();
    }
    OverlayAnnotationPainter painter() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<OverlayAnnotationPainter>()
        .single;
    final baseline = painter().annotations;
    final baselineTextCount = baseline
        .where((a) => a.tool == OverlayAnnotationTool.text)
        .length;
    expect(baseline, hasLength(3));

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    // 选择黄色 0xFFFFC107 色点（工具栏第 2 个颜色圆点）。
    final yellowDots = find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).color ==
              const Color(0xFFFFC107) &&
          widget.constraints?.maxWidth == 14,
    );
    expect(yellowDots, findsOneWidget);
    await tester.tap(yellowDots);
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isNotEmpty,
    );
    expect(find.text('输入标注文字'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '重要');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isEmpty,
      maxSteps: 40,
      settleSteps: 8,
    );
    expect(find.text('输入标注文字'), findsNothing);
    expect(
      find.text('重要'),
      findsNothing,
      reason: '画布标注通过 CustomPaint 绘制而非 Text 控件',
    );
    final withText = painter().annotations;
    expect(withText, hasLength(baseline.length + 1));
    expect(
      withText.where((a) => a.tool == OverlayAnnotationTool.text),
      hasLength(baselineTextCount + 1),
    );
    expect(
      withText.any(
        (a) =>
            a.tool == OverlayAnnotationTool.text &&
            a.text == '重要' &&
            a.color == const Color(0xFFFFC107),
      ),
      isTrue,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('toolbar-undo')))
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(1));
    expect(opened, isEmpty);
    final png = img.decodePng(copied.single)!;
    expect([png.width, png.height], [320, 210]);
    var yellowPixels = 0;
    // 文字落点 (360,420) 相对选框左上 (300,360) 为 (60,60)，采样文字附近区域。
    for (var y = 58; y < 100; y++) {
      for (var x = 58; x < 140; x++) {
        final pixel = png.getPixel(x, y);
        if (pixel.r > 200 && pixel.g > 150 && pixel.b < 100) {
          yellowPixels++;
        }
      }
    }
    expect(yellowPixels, greaterThan(20), reason: '黄色文字像素数=$yellowPixels');
  });

  testWidgets('按 A 切箭头工具后画箭头合成进 PNG；画笔激活时双击选框中心也执行完成', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await tester.pump();
    final arrowButton = tester.widget<IconButton>(
      find.byKey(const Key('tool-arrow')),
    );
    expect(arrowButton.icon, isNotNull);
    dragFromTo(
      const Offset(330, 460),
      const Offset(570, 460),
      const Duration(seconds: 10),
    );
    await tester.pump();

    // 切到画笔工具后，在选框正中心（远离边缘）双击也必须完成截图且不留下红点。
    await tester.tap(find.byKey(const Key('tool-brush')));
    await tester.pump();
    await doubleClickAt(tester, const Offset(460, 465));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(opened, isEmpty);
    expect(copied, hasLength(1));
    final png = img.decodePng(copied.single)!;
    expect([png.width, png.height], [320, 210]);
    final shaft = png.getPixel(100, 100);
    expect(shaft.r, greaterThan(200));
    expect(shaft.g, lessThan(100));
    final awayFromArrow = png.getPixel(160, 105);
    expect(awayFromArrow.r, closeTo(0x2A, 2));
    expect(awayFromArrow.g, closeTo(0x8B, 2));
  });

  testWidgets('全屏模式按 B 切画笔拖动可在全屏图像上合成标注', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    dragFromTo(
      const Offset(200, 300),
      const Offset(500, 300),
      const Duration(seconds: 10),
    );
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('toolbar-undo')))
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(opened, isEmpty);
    final png = img.decodePng(copied.single)!;
    expect([png.width, png.height], [1920, 1080]);
    final stroke = png.getPixel(350, 300);
    expect(stroke.r, greaterThan(200));
    expect(stroke.g, lessThan(100));
  });

  testWidgets('UIA 识别超时先回退窗口高亮，迟到返回组件边界且未锁定时补更新', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    final completer = Completer<Rect?>();
    const windowBounds = Rect.fromLTRB(100, 100, 1100, 800);
    const buttonBounds = Rect.fromLTRB(240, 260, 480, 340);
    final targetWindow = ForeignWindow(
      hwnd: 88,
      title: '慢响应窗口',
      bounds: windowBounds,
      processId: 4321,
    );
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      initialCursor: const Offset(300, 300),
      regionAtFuture: (_) => completer.future,
      onWindowAt: (_) => targetWindow,
    );
    // 超过 160ms 超时时，高亮框必须先回退为窗口边界，而不是清空消失。
    await tester.pump(const Duration(milliseconds: 220));
    await pumpRealAsync(tester, maxSteps: 6);
    expect(find.textContaining('1000 × 700'), findsOneWidget);

    // 迟到的组件识别结果在鼠标未移开且未锁定时应当补更新到按钮边界。
    completer.complete(buttonBounds);
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('240 × 80').evaluate().isNotEmpty,
    );
    expect(find.textContaining('240 × 80'), findsOneWidget);
  });

  testWidgets('UIA 迟到返回时选框已锁定或鼠标已移开则不覆盖当前选框', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    final completer = Completer<Rect?>();
    final targetWindow = ForeignWindow(
      hwnd: 88,
      title: '慢响应窗口',
      bounds: const Rect.fromLTRB(100, 100, 1100, 800),
      processId: 4321,
    );
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      initialCursor: const Offset(300, 300),
      regionAtFuture: (_) => completer.future,
      onWindowAt: (_) => targetWindow,
    );
    await tester.pump(const Duration(milliseconds: 220));
    await pumpRealAsync(tester, maxSteps: 6);
    expect(find.textContaining('1000 × 700'), findsOneWidget);

    // 手动框选一个确定的新选区（锁定），随后迟到的旧查询返回不得覆盖它。
    dragFromTo(
      const Offset(500, 500),
      const Offset(700, 640),
      const Duration(seconds: 1),
    );
    await pumpRealAsync(tester, maxSteps: 6);
    expect(find.textContaining('200 × 140'), findsOneWidget);
    completer.complete(const Rect.fromLTRB(240, 260, 480, 340));
    await pumpRealAsync(tester, maxSteps: 8);
    expect(find.textContaining('200 × 140'), findsOneWidget);
    expect(find.textContaining('240 × 80'), findsNothing);
  });

  OverlayAnnotationPainter? findAnnotationPainter(WidgetTester tester) {
    for (final customPaint in tester.widgetList<CustomPaint>(
      find.byType(CustomPaint),
    )) {
      final painter = customPaint.painter;
      if (painter is OverlayAnnotationPainter) return painter;
    }
    return null;
  }

  testWidgets('finishCapture 在剪贴板返回 false、抛异常或 png 为 null 时返回 failed 且无副作用', (
    tester,
  ) async {
    final opened = <ScreenshotWindowKind>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') return [];
      if (call.method == 'createWindow') {
        final raw = (call.arguments as Map)['arguments'] as String;
        opened.add(ScreenshotWindowArgs.decode(raw)!.kind);
        return 'win';
      }
      return null;
    });
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 40, height: 30)),
    );
    final args = ScreenshotWindowArgs(
      kind: ScreenshotWindowKind.capture,
      libraryPath: directory.path,
      pinPath: '${directory.path}/pins',
    );

    final outcomes = await tester.runAsync(() async {
      final falseResult = await finishCapture(
        args: args,
        png: png,
        width: 40,
        height: 30,
        pin: true,
        origin: Offset.zero,
        copyToClipboardFn: (_) => false,
      );
      final throwResult = await finishCapture(
        args: args,
        png: png,
        width: 40,
        height: 30,
        pin: false,
        origin: Offset.zero,
        copyToClipboardFn: (_) => throw StateError('clipboard busy'),
      );
      final nullPngResult = await finishCapture(
        args: args,
        png: null,
        width: 0,
        height: 0,
        pin: false,
        origin: Offset.zero,
      );
      final entries = await ScreenshotLibrary(directory.path).entries();
      final pins = await PinStore('${directory.path}/pins').pins();
      return (
        falseResult,
        throwResult,
        nullPngResult,
        entries.length,
        pins.length,
      );
    });

    expect(outcomes, (
      CaptureOutcome.failed,
      CaptureOutcome.failed,
      CaptureOutcome.failed,
      0,
      0,
    ));
    expect(opened, isEmpty);
  });

  testWidgets('撤销标注通过新列表副本触发重绘：painter 数量减少且旧 painter shouldRepaint 为 true', (
    tester,
  ) async {
    mockChannels(<MethodCall>[], <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-brush')));
    await tester.pump();
    dragFromTo(
      const Offset(340, 440),
      const Offset(500, 440),
      const Duration(seconds: 10),
    );
    await tester.pump();
    dragFromTo(
      const Offset(340, 500),
      const Offset(500, 500),
      const Duration(seconds: 11),
    );
    await tester.pump();

    final beforeUndo = findAnnotationPainter(tester)!;
    expect(beforeUndo.annotations, hasLength(2));
    final oldListReference = beforeUndo.annotations;

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    final afterUndo = findAnnotationPainter(tester)!;
    expect(afterUndo.annotations, hasLength(1));
    expect(identical(oldListReference, afterUndo.annotations), isFalse);
    expect(beforeUndo.shouldRepaint(afterUndo), isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(findAnnotationPainter(tester), isNull);
  });

  testWidgets('窗口模式选中窗口 A 后即使其几何中心被窗口 B 覆盖，抓图仍用窗口 A 的 hwnd', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    final windowA = const ForeignWindow(
      hwnd: 777,
      title: '窗口A',
      bounds: Rect.fromLTRB(100, 100, 400, 300),
      processId: 1001,
    );
    final windowB = const ForeignWindow(
      hwnd: 888,
      title: '遮挡弹窗B',
      bounds: Rect.fromLTRB(180, 150, 320, 250),
      processId: 1002,
    );
    var coverCenter = false;
    final centerQueries = <Offset>[];
    final windowCaptures = <int>[];
    final screenCaptures = <Rect>[];

    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: [],
      initialCursor: const Offset(200, 160),
      onWindowAt: (point) {
        if ((point - windowA.bounds.center).distance < 1) {
          centerQueries.add(point);
          return coverCenter ? windowB : windowA;
        }
        return windowA;
      },
      onCaptureWindowPixels: (hwnd) {
        windowCaptures.add(hwnd);
        return Uint8List.fromList(
          img.encodePng(img.Image(width: 300, height: 200)),
        );
      },
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.pump();
    pointerHover(const Offset(200, 160), const Duration(seconds: 1));
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('300 × 200').evaluate().isNotEmpty,
    );
    expect(find.textContaining('300 × 200'), findsOneWidget);

    // 窗口 A 的几何中心 (250, 200) 被窗口 B 盖住：此时查询 center 会返回 B。
    coverCenter = true;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(windowCaptures, [777], reason: '必须抓已选中的窗口 A 而不是遮挡弹窗 B');
    expect(screenCaptures, isEmpty);
    expect(centerQueries, isEmpty, reason: '已保存目标窗口时不应按几何中心重新命中');
  });

  testWidgets('锁定选框往屏幕左上方大幅拖动平移时保持宽高不变且不越出屏幕边界', (tester) async {
    final screenCaptures = <Rect>[];
    final copied = <Uint8List>[];
    mockChannels(<MethodCall>[], <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    dragFromTo(
      const Offset(460, 450),
      const Offset(-300, -200),
      const Duration(seconds: 4),
    );
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 4);

    expect(find.textContaining('320 × 210'), findsOneWidget);
    final badgeTopLeft = tester.getTopLeft(find.textContaining('320 × 210'));
    expect(badgeTopLeft.dx, closeTo(12, 4));
    expect(badgeTopLeft.dy, closeTo(12, 4));

    await doubleClickAt(tester, const Offset(160, 105));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(screenCaptures, [const Rect.fromLTRB(0, 0, 320, 210)]);
  });

  testWidgets('常驻遮罩收到 activate 复用时按最新 virtualScreenRect 与 dpr 重设窗口与坐标换算', (
    tester,
  ) async {
    final managerCalls = <MethodCall>[];
    String? registeredChannel;
    messenger.setMockMethodCallHandler(_manager, (call) async {
      managerCalls.add(call);
      if (call.method == 'getId') return 555;
      return false;
    });
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getWindowDefinition') {
        return {'windowId': 'capture-1', 'windowArgument': ''};
      }
      if (call.method == 'getAllWindows') return [];
      return null;
    });
    messenger.setMockMethodCallHandler(_multiWindowChannels, (call) async {
      if (call.method == 'registerMethodHandler') {
        registeredChannel = (call.arguments as Map)['channel'] as String;
      }
      return null;
    });

    var currentScreen = const Rect.fromLTWH(0, 0, 1920, 1080);
    var currentDpr = 1.0;
    final screenCaptures = <Rect>[];
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Widget buildSubject() {
      tester.view.physicalSize = Size(
        currentScreen.width * currentDpr,
        currentScreen.height * currentDpr,
      );
      tester.view.devicePixelRatio = currentDpr;
      return MaterialApp(
        home: CaptureOverlay(
          args: const ScreenshotWindowArgs(kind: ScreenshotWindowKind.capture),
          devicePixelRatio: currentDpr,
          virtualScreenRect: currentScreen,
          cursorPosition: () => currentScreen.topLeft + const Offset(30, 30),
          doubleClickTimeout: const Duration(milliseconds: 200),
          regionAt: (_) async => null,
          windowAt: (_) => null,
          beforePixels: (_) async {},
          copyToClipboardFn: (_) => true,
          captureScreenPixels: (rect) {
            screenCaptures.add(rect);
            return Uint8List.fromList(
              img.encodePng(
                img.Image(
                  width: rect.width.round(),
                  height: rect.height.round(),
                ),
              ),
            );
          },
        ),
      );
    }

    await tester.pumpWidget(buildSubject());
    await pumpRealAsync(
      tester,
      done: () =>
          registeredChannel != null &&
          managerCalls.any((c) => c.method == 'show'),
    );
    expect(registeredChannel, isNotNull);

    currentScreen = const Rect.fromLTWH(-100, 50, 1600, 900);
    currentDpr = 2;
    await tester.pumpWidget(buildSubject());
    await tester.pump();

    managerCalls.clear();
    await messenger.handlePlatformMessage(
      _multiWindowChannels.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('methodCall', {
          'channel': 'mixin.one/window_controller/capture-1',
          'method': 'activate',
          'arguments': <String, String>{},
        }),
      ),
      (_) {},
    );
    await pumpRealAsync(
      tester,
      done: () =>
          managerCalls.where((c) => c.method == 'setBounds').length >= 2 &&
          managerCalls.any((c) => c.method == 'show'),
    );

    final boundsCalls = managerCalls
        .where((c) => c.method == 'setBounds')
        .map((c) => (c.arguments as Map).cast<String, Object?>())
        .toList();
    expect(
      boundsCalls.any((args) => args['x'] == -50 && args['y'] == 25),
      isTrue,
      reason:
          'setPosition 按新 _dpr=2 换算物理原点 (-100,50) -> (-50,25) ($boundsCalls)',
    );
    expect(
      boundsCalls.any((args) => args['width'] == 800 && args['height'] == 450),
      isTrue,
      reason: 'setSize 按新 _dpr=2 换算逻辑尺寸 (1600,900) -> (800,450) ($boundsCalls)',
    );
    expect(managerCalls.any((c) => c.method == 'hide'), isFalse);

    // 局部 (50,40) -> (150,140) 经 _toPhysical 应映射到物理
    // (-100+100, 50+80) -> (-100+300, 50+280) = (0,130) -> (200,330)。
    dragFromTo(
      const Offset(50, 40),
      const Offset(150, 140),
      const Duration(seconds: 5),
    );
    await pumpRealAsync(tester, maxSteps: 4);
    expect(find.textContaining('200 × 200'), findsOneWidget);
    await doubleClickAt(tester, const Offset(100, 90));
    await pumpRealAsync(tester, done: () => screenCaptures.isNotEmpty);
    expect(screenCaptures.single, const Rect.fromLTRB(0, 130, 200, 330));
  });

  testWidgets('遮罩开启 setPreventClose，收到 WM_CLOSE 或 onWindowClose 仅隐藏重置而不销毁', (
    tester,
  ) async {
    final managerCalls = <MethodCall>[];
    mockChannels(managerCalls, <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    expect(
      managerCalls
          .where((c) => c.method == 'setPreventClose')
          .map((c) => (c.arguments as Map)['isPreventClose']),
      contains(true),
    );

    managerCalls.clear();
    await messenger.handlePlatformMessage(
      _manager.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onEvent', {'eventName': 'close'}),
      ),
      (_) {},
    );
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 6);

    final methods = managerCalls.map((c) => c.method).toList();
    expect(methods, contains('hide'));
    expect(methods, isNot(contains('close')));
    expect(methods, isNot(contains('destroy')));
    expect(find.textContaining('320 × 210'), findsNothing);
    expect(windowManager.hasListeners, isTrue);

    // 直接调用公开回调接口同样走取消隐藏路径。
    await pumpManualSelection(tester);
    managerCalls.clear();
    (tester.state(find.byType(CaptureOverlay)) as WindowListener)
        .onWindowClose();
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 4);
    expect(managerCalls.map((c) => c.method), contains('hide'));
    expect(managerCalls.map((c) => c.method), isNot(contains('destroy')));
    expect(find.textContaining('320 × 210'), findsNothing);

    // dispose 后应注销 WindowListener，避免常驻单例持有已销毁 State。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    expect(windowManager.hasListeners, isFalse);
  });

  testWidgets('剪贴板写入失败或抛异常时不写历史/钉图/历史窗，保留选框与标注并提示，恢复后可重试成功', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    var clipboardBusy = true;
    var clipboardThrows = false;
    var clipboardAttempts = 0;
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
      onCopyToClipboard: (bytes) {
        clipboardAttempts++;
        if (clipboardThrows) throw StateError('clipboard locked');
        if (clipboardBusy) return false;
        copied.add(bytes);
        return true;
      },
    );
    await pumpManualSelection(tester);
    await tester.tap(find.byKey(const Key('tool-brush')));
    await tester.pump();
    dragFromTo(
      const Offset(340, 460),
      const Offset(560, 460),
      const Duration(seconds: 10),
    );
    await tester.pump();
    expect(findAnnotationPainter(tester)?.annotations, hasLength(1));

    Future<void> expectFailureKeepsSelection() async {
      final attemptsBefore = clipboardAttempts;
      managerCalls.clear();
      await tester.tap(find.byKey(const Key('toolbar-finish')));
      await pumpRealAsync(
        tester,
        done: () => clipboardAttempts > attemptsBefore,
        settleSteps: 12,
      );
      await tester.pump();
      expect(find.text('剪贴板被占用，写入失败，请重试'), findsOneWidget);
      expect(find.textContaining('320 × 210'), findsOneWidget);
      expect(findAnnotationPainter(tester)?.annotations, hasLength(1));
      expect(opened, isEmpty);
      expect(copied, isEmpty);
      final methods = managerCalls.map((c) => c.method).toList();
      expect(methods, isNot(contains('destroy')));
      final lastShow = methods.lastIndexOf('show');
      final lastHide = methods.lastIndexOf('hide');
      expect(
        lastShow,
        greaterThan(lastHide),
        reason: '抓图临时隐藏后失败必须恢复显示遮罩 ($methods)',
      );
      expect(
        await tester.runAsync(
          () => ScreenshotLibrary(directory.path).entries(),
        ),
        isEmpty,
      );
      expect(
        await tester.runAsync(() => PinStore('${directory.path}/pins').pins()),
        isEmpty,
      );
    }

    await expectFailureKeepsSelection();

    // 剪贴板回调抛异常同样按失败处理并保留现场。
    clipboardThrows = true;
    await expectFailureKeepsSelection();

    // 剪贴板恢复可用后原地重试成功，正常写剪贴板和历史，不弹历史窗。
    clipboardBusy = false;
    clipboardThrows = false;
    managerCalls.clear();
    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(1));
    expect(opened, isEmpty);
    expect(find.text('剪贴板被占用，写入失败，请重试'), findsNothing);
  });

  testWidgets('抓图 captureScreenPixels 返回 null 时保留选框不重置，恢复抓图后可正常完成', (
    tester,
  ) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    var captureSucceeds = false;
    await pumpOverlay(
      tester,
      screenCaptures: <Rect>[],
      copied: copied,
      onRegionAt: (_) => null,
      onCaptureScreenPixels: (rect) {
        if (!captureSucceeds) return null;
        return Uint8List.fromList(
          img.encodePng(
            img.Image(width: rect.width.round(), height: rect.height.round()),
          ),
        );
      },
    );
    await pumpManualSelection(tester);
    managerCalls.clear();

    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: () => find.text('抓图失败，选框已保留，请重试').evaluate().isNotEmpty,
    );

    expect(find.text('抓图失败，选框已保留，请重试'), findsOneWidget);
    expect(find.textContaining('320 × 210'), findsOneWidget);
    expect(copied, isEmpty);
    expect(opened, isEmpty);
    final methods = managerCalls.map((c) => c.method).toList();
    expect(
      methods.lastIndexOf('show'),
      greaterThan(methods.lastIndexOf('hide')),
    );
    expect(
      await tester.runAsync(() => ScreenshotLibrary(directory.path).entries()),
      isEmpty,
    );

    captureSucceeds = true;
    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(1));
    expect(opened, isEmpty);
  });

  testWidgets('UIA 抛 UIA_BUSY/异常时已有候选高亮保持不动，无候选框时回退窗口边界', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    var uiaBusy = false;
    var queryCount = 0;
    const region = Rect.fromLTRB(320, 240, 760, 560);
    const windowBounds = Rect.fromLTRB(100, 100, 1100, 800);
    final targetWindow = ForeignWindow(
      hwnd: 99,
      title: '底层窗口',
      bounds: windowBounds,
      processId: 1234,
    );
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      initialCursor: const Offset(400, 300),
      onRegionAt: (_) {
        queryCount++;
        if (uiaBusy) throw StateError('UIA_BUSY');
        return region;
      },
      onWindowAt: (_) => targetWindow,
    );
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('440 × 320').evaluate().isNotEmpty,
    );
    expect(find.textContaining('440 × 320'), findsOneWidget);

    uiaBusy = true;
    final beforeQueries = queryCount;
    pointerHover(const Offset(430, 320), const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    await pumpRealAsync(tester, maxSteps: 10);
    expect(queryCount, greaterThan(beforeQueries));
    expect(find.textContaining('440 × 320'), findsOneWidget);
    expect(find.textContaining('1000 × 700'), findsNothing);

    // 清空候选后再次遇到 UIA_BUSY：允许暂时回退底层窗口边界，避免高亮空白。
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pump();
    expect(find.textContaining('440 × 320'), findsNothing);
    pointerHover(const Offset(500, 420), const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 50));
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('1000 × 700').evaluate().isNotEmpty,
      maxSteps: 20,
    );
    expect(find.textContaining('1000 × 700'), findsOneWidget);
  });

  testWidgets('原生键盘通道拦截 Ctrl+Enter 直达钉图，即使引擎延迟派发导致 Dart 侧 Ctrl 已松开也不误判', (
    tester,
  ) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    final nativeCalls = <MethodCall>[];
    mockChannels(<MethodCall>[], opened);
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      nativeCalls.add(call);
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);
    expect(
      nativeCalls.any(
        (c) =>
            c.method == 'setOverlayState' &&
            c.arguments is Map &&
            (c.arguments as Map)['enabled'] == true &&
            (c.arguments as Map)['keys'] is List &&
            ((c.arguments as Map)['keys'] as List).contains('ctrl+enter'),
      ),
      isTrue,
      reason: '遮罩显示时必须开启原生按键快照拦截',
    );

    // 模拟真实键盘 Ctrl↓ 后按 Enter 随即松开 Ctrl：原生层用按键时刻的
    // GetKeyState 快照把 ctrl+enter 直接推给 Dart，此时 HardwareKeyboard
    // 里 Ctrl 已经处于未按下状态，原生事件依然必须按钉图处理。
    await messenger.handlePlatformMessage(
      nativeOverlayKeyChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('keyDown', <String, Object?>{'key': 'ctrl+enter'}),
      ),
      (_) {},
    );
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(opened, ['pin'], reason: '原生快照判定的 Ctrl+Enter 必须钉图而不是打开历史窗');
    expect(copied, hasLength(1));
  });

  testWidgets('原生键盘通道触发 Esc 取消遮罩且不关闭窗口，快捷键动作去重不重复执行', (tester) async {
    final managerCalls = <MethodCall>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, <String>[]);
    messenger.setMockMethodCallHandler(
      nativeOverlayKeyChannel,
      (call) async => true,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    Color? arrowBackground() => tester
        .widget<IconButton>(find.byKey(const Key('tool-arrow')))
        .style
        ?.backgroundColor
        ?.resolve({});
    final initialArrowColor = arrowBackground();

    await messenger.handlePlatformMessage(
      nativeOverlayKeyChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('keyDown', <String, Object?>{'key': 'a'}),
      ),
      (_) {},
    );
    await tester.pump();
    expect(
      arrowBackground(),
      isNot(initialArrowColor),
      reason: '原生通道也应能触发标注快捷键',
    );
    // 通过原生通道发送 escape 取消遮罩。
    await messenger.handlePlatformMessage(
      nativeOverlayKeyChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('keyDown', <String, Object?>{'key': 'escape'}),
      ),
      (_) {},
    );
    await pumpRealAsync(
      tester,
      done: () => managerCalls.any((c) => c.method == 'hide'),
    );
    expect(managerCalls.lastWhere((c) => c.method == 'hide').method, 'hide');
    expect(managerCalls.any((c) => c.method == 'destroy'), isFalse);
    expect(managerCalls.any((c) => c.method == 'close'), isFalse);
  });

  testWidgets('文字标注输入时 Enter、a 等键不被遮罩全局快捷键截胡，原生快捷键拦截同步关闭并在关闭后恢复', (
    tester,
  ) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    final nativeEnabled = <bool>[];
    final screenCaptures = <Rect>[];
    mockChannels(<MethodCall>[], opened);
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      if (call.method == 'setOverlayState') {
        nativeEnabled.add((call.arguments as Map)['enabled'] as bool);
      }
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);
    nativeEnabled.clear();

    // 打开文字标注对话框。
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () =>
          nativeEnabled.contains(false) &&
          find.text('输入标注文字').evaluate().isNotEmpty,
    );

    expect(find.text('输入标注文字'), findsOneWidget);
    expect(nativeEnabled, contains(false), reason: '文字输入对话框打开时必须暂停原生全局快捷键过滤');
    final lastDisable = nativeEnabled.lastIndexOf(false);
    expect(
      nativeEnabled.sublist(lastDisable + 1),
      isNot(contains(true)),
      reason: '对话框仍打开期间不得提前恢复原生拦截',
    );

    // 文本框聚焦时模拟输入 'a' 并发送 Enter（IME 上屏 + 提交动作）：
    // 若被遮罩全局快捷键截胡，enter 会触发截图完成而不是文本提交。
    await tester.enterText(find.byType(TextField), 'a');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpRealAsync(
      tester,
      done: () =>
          find.text('输入标注文字').evaluate().isEmpty &&
          nativeEnabled.isNotEmpty &&
          nativeEnabled.last == true,
      maxSteps: 40,
      settleSteps: 10,
    );

    expect(find.text('输入标注文字'), findsNothing, reason: '回车后对话框应关闭');
    final textAnnotations = find
        .byType(CustomPaint)
        .evaluate()
        .map((e) => e.widget)
        .whereType<CustomPaint>()
        .map((w) => w.painter)
        .whereType<OverlayAnnotationPainter>()
        .expand((p) => p.annotations)
        .where((a) => a.tool == OverlayAnnotationTool.text)
        .map((a) => a.text)
        .toList();
    expect(textAnnotations, contains('a'), reason: '文字标注 a 应写入画布绘制项');
    expect(copied, isEmpty, reason: '文字框回车绝不能触发完成截图');
    expect(screenCaptures, isEmpty, reason: '文字框回车绝不能触发抓图');
    expect(opened, isEmpty, reason: '文字框回车绝不能打开历史或钉图窗口');
    expect(nativeEnabled.last, isTrue, reason: '对话框关闭后必须恢复原生快捷键过滤');

    final arrowSelected = tester
        .widget<IconButton>(find.byKey(const Key('tool-arrow')))
        .style
        ?.backgroundColor
        ?.resolve({});
    expect(arrowSelected, isNot(const Color(0xFF2B7FFF)));

    // 文字工具在放置后仍保持激活（可连续放置文字）；用 IME 输入保留字母组合
    // 并通过确定按钮提交，验证控制器生命周期安全。
    clickAt(const Offset(380, 440), const Duration(seconds: 25));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isNotEmpty,
    );
    expect(find.text('输入标注文字'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'abt标注');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '确定'));
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isEmpty,
      maxSteps: 40,
      settleSteps: 10,
    );
    expect(
      find.text('输入标注文字'),
      findsNothing,
      reason: '确定后应关闭对话框且无 disposed 异常',
    );
    expect(copied, isEmpty);
  });

  testWidgets('原生拦截状态同步：锁定选框补入 Ctrl+Z/标注键，解锁移除，隐藏后原生保持禁用', (tester) async {
    final states = <Map<Object?, Object?>>[];
    mockChannels(<MethodCall>[], <String>[]);
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      if (call.method == 'setOverlayState') {
        states.add(Map<Object?, Object?>.from(call.arguments as Map));
      }
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      onRegionAt: (_) => null,
    );
    expect(states.last['enabled'], isTrue);
    expect(states.last['keys'], isNot(contains('ctrl+z')));

    // 拖框锁定：原生键表立即包含 Ctrl+Z 与标注键。
    await pumpManualSelection(tester);
    expect(states.last['enabled'], isTrue);
    for (final key in ['ctrl+z', 'a', 'r', 'o', 'b', 't']) {
      expect(
        (states.last['keys'] as List).contains(key),
        isTrue,
        reason: '锁定后原生键表必须包含 $key',
      );
    }

    // 点击选框外开始重新框选（未锁定时）会移除锁定专属键。
    pointerDown(const Offset(80, 80), const Duration(seconds: 5));
    await tester.pump();
    expect(
      (states.last['keys'] as List).contains('ctrl+z'),
      isFalse,
      reason: '解锁进入重新选框后必须从原生键表移除 ctrl+z',
    );
    pointerUp(const Offset(500, 500), const Duration(milliseconds: 5100));
    await pumpRealAsync(tester, maxSteps: 10);

    // Esc 取消隐藏遮罩后，最后一次原生状态必须是 enabled=false 且键表为空。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(
      tester,
      done: () => states.isNotEmpty && states.last['enabled'] == false,
      maxSteps: 20,
    );
    expect(states.last['enabled'], isFalse);
    expect(states.last['keys'], isEmpty);
  });

  testWidgets('文字标注对话框必须等原生 setOverlayState(false) 完成后才弹出', (tester) async {
    final disableCompleter = Completer<void>();
    var disableRequested = false;
    mockChannels(<MethodCall>[], <String>[]);
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      if (call.method == 'setOverlayState' &&
          (call.arguments as Map)['enabled'] == false) {
        disableRequested = true;
        await disableCompleter.future;
      }
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await pumpRealAsync(tester, done: () => disableRequested, maxSteps: 15);
    expect(disableRequested, isTrue);
    // 原生尚未确认关闭拦截，对话框绝不能提前出现。
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('输入标注文字'), findsNothing);

    disableCompleter.complete();
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isNotEmpty,
      maxSteps: 30,
    );
    expect(find.text('输入标注文字'), findsOneWidget);

    // 关闭对话框以便 tearDown 干净销毁。
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isEmpty,
      maxSteps: 30,
    );
  });

  testWidgets('钉图写库失败时明确提示已写入剪贴板和历史，不误报剪贴板占用或诱导重试', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(<MethodCall>[], opened);
    // 用一个普通文件路径充当钉图目录，让 PinStore 写 pins.json 必然失败，
    // 而历史库 directory.path 和剪贴板回调均正常成功。
    final pinBlocker = File('${directory.path}/pin-blocker');
    await tester.runAsync(() => pinBlocker.writeAsBytes([1, 2, 3]));

    await tester.pumpWidget(
      MaterialApp(
        home: CaptureOverlay(
          args: ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.capture,
            libraryPath: directory.path,
            pinPath: pinBlocker.path,
          ),
          devicePixelRatio: 1,
          virtualScreenRect: _screen,
          cursorPosition: () => const Offset(20, 20),
          doubleClickTimeout: const Duration(milliseconds: 200),
          regionAt: (_) async => null,
          beforePixels: (_) async {},
          copyToClipboardFn: (bytes) {
            copied.add(bytes);
            return true;
          },
          captureScreenPixels: (rect) => Uint8List.fromList(
            img.encodePng(
              img.Image(width: rect.width.round(), height: rect.height.round()),
            ),
          ),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpRealAsync(tester, maxSteps: 12);
    await pumpManualSelection(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('钉图保存失败').evaluate().isNotEmpty,
      maxSteps: 60,
      settleSteps: 8,
    );

    expect(find.text('钉图保存失败：截图已复制到剪贴板并写入历史，可在历史窗口查看'), findsOneWidget);
    expect(find.text('剪贴板被占用，写入失败，请重试'), findsNothing);
    expect(copied, hasLength(1));
    expect(opened, isEmpty, reason: '钉图失败不能偷偷改弹历史或钉图窗口');
    expect(
      await tester.runAsync(() => ScreenshotLibrary(directory.path).entries()),
      hasLength(1),
      reason: '历史 PNG 已保留，不应因误报剪贴板占用而重试产生重复历史',
    );
  });

  testWidgets('锁定普通选框内部显示四向十字箭头且拖拽平移和双击不被拦截，其余场景为十字准星', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    final screenCaptures = <Rect>[];
    final copied = <Uint8List>[];
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    final cursorFinder = find.byKey(const Key('selection-cursor-region'));
    MouseCursor cursorAtRegion() =>
        tester.widget<MouseRegion>(cursorFinder).cursor;

    expect(cursorAtRegion(), SystemMouseCursors.move);
    expect(tester.widget<MouseRegion>(cursorFinder).opaque, isFalse);
    expect(
      tester.widget<MouseRegion>(cursorFinder).hitTestBehavior,
      HitTestBehavior.translucent,
    );

    // 光标层在选框内部，必须不吞掉底层平移拖拽。
    dragFromTo(
      const Offset(460, 450),
      const Offset(560, 530),
      const Duration(seconds: 2),
    );
    await pumpRealAsync(tester, maxSteps: 6);
    expect(copied, isEmpty);
    expect(tester.getTopLeft(cursorFinder), const Offset(400, 440));
    expect(cursorAtRegion(), SystemMouseCursors.move);

    // 激活标注工具后内部用于绘制，切回十字准星。
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await pumpRealAsync(tester, maxSteps: 3);
    expect(cursorAtRegion(), SystemMouseCursors.precise);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await pumpRealAsync(tester, maxSteps: 3);
    expect(cursorAtRegion(), SystemMouseCursors.move);

    // 切到全屏后内部用于标注而非移动选区，保持十字准星。
    await doubleClickAt(tester, const Offset(480, 470));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(screenCaptures, [const Rect.fromLTRB(400, 440, 720, 650)]);
    expect(copied, hasLength(1));

    // 重新框选后点工具栏「完成」按钮，验证工具栏不受光标层影响且四向十字箭头恢复。
    await pumpManualSelection(tester);
    expect(cursorAtRegion(), SystemMouseCursors.move);
    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(2));

    // 切到全屏后内部用于标注而非移动选区，即使已锁定也保持十字准星。
    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await pumpRealAsync(tester, maxSteps: 4);
    expect(cursorFinder, findsOneWidget);
    expect(cursorAtRegion(), SystemMouseCursors.precise);
  });

  testWidgets('未锁定的自动识别候选框内部显示十字准星（内部拖拽为重新框选）', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      initialCursor: const Offset(500, 450),
      onRegionAt: (_) => const Rect.fromLTRB(80, 80, 1180, 880),
    );
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('1100 × 800').evaluate().isNotEmpty,
    );
    final cursorFinder = find.byKey(const Key('selection-cursor-region'));
    expect(cursorFinder, findsOneWidget);
    expect(
      tester.widget<MouseRegion>(cursorFinder).cursor,
      SystemMouseCursors.precise,
    );
  });

  testWidgets('原生 keyDown 通道送达 a 时切换箭头标注并将锁定选框光标切为十字准星', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);
    final cursorFinder = find.byKey(const Key('selection-cursor-region'));
    MouseCursor cursorAtRegion() =>
        tester.widget<MouseRegion>(cursorFinder).cursor;
    expect(cursorAtRegion(), SystemMouseCursors.move);

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'local_transfer/screenshot_overlay_key',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('keyDown', <String, Object?>{'key': 'a'}),
      ),
      (_) {},
    );
    await pumpRealAsync(tester, maxSteps: 4);
    expect(cursorAtRegion(), SystemMouseCursors.precise);

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'local_transfer/screenshot_overlay_key',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('keyDown', <String, Object?>{'key': 'a'}),
      ),
      (_) {},
    );
    await pumpRealAsync(tester, maxSteps: 4);
    expect(cursorAtRegion(), SystemMouseCursors.move);
  });

  testWidgets('WDA 截图排除生效时抓图阶段不隐藏遮罩，完成后才隐藏且不弹任何窗口', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);

    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CaptureOverlay(
          args: ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.capture,
            libraryPath: directory.path,
            pinPath: '${directory.path}/pins',
          ),
          devicePixelRatio: 1,
          virtualScreenRect: _screen,
          cursorPosition: () => const Offset(20, 20),
          doubleClickTimeout: const Duration(milliseconds: 200),
          regionAt: (_) async => null,
          setCaptureExclusion: (hwnd, excluded) => hwnd > 0,
          copyToClipboardFn: (bytes) {
            copied.add(bytes);
            return true;
          },
          captureScreenPixels: (rect) {
            managerCalls.add(const MethodCall('captureRectPixels', null));
            return Uint8List.fromList(
              img.encodePng(
                img.Image(
                  width: rect.width.round(),
                  height: rect.height.round(),
                ),
              ),
            );
          },
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpRealAsync(tester, maxSteps: 12);
    await pumpManualSelection(tester);

    managerCalls.clear();
    await doubleClickAt(tester, const Offset(460, 450));
    await pumpRealAsync(
      tester,
      done: () => managerCalls.any((c) => c.method == 'hide'),
      settleSteps: 8,
    );

    expect(copied, hasLength(1));
    expect(opened, isEmpty, reason: '完成只写剪贴板和历史，不打开任何窗口');
    final methods = managerCalls.map((c) => c.method).toList();
    final captureIndex = methods.indexOf('captureRectPixels');
    final hideIndex = methods.indexOf('hide');
    expect(captureIndex, greaterThanOrEqualTo(0));
    expect(
      hideIndex,
      greaterThan(captureIndex),
      reason: 'WDA 生效时抓图瞬间遮罩不应提前隐藏，只在完成后隐藏 ($methods)',
    );
    expect(
      methods.where((m) => m == 'hide').length,
      1,
      reason: '抓图阶段隐藏再显示正是闪烁来源，WDA 模式下应只 hide 一次 ($methods)',
    );
  });

  testWidgets('WDA 钉图时先显示原图定格层与蓝框，等钉图窗口回报已显示后再隐藏遮罩', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    var pinReady = false;
    var pinShownInvocations = 0;
    messenger.setMockMethodCallHandler(_multiWindowChannels, (call) async {
      if (call.method == 'invokeMethod') {
        final args = call.arguments as Map;
        if (args['method'] == 'pinShown') {
          pinShownInvocations++;
          if (!pinReady) {
            throw PlatformException(
              code: 'CHANNEL_UNREGISTERED',
              message: 'not ready yet',
            );
          }
          return true;
        }
        if (args['method'] == 'ping') return 'pong';
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(_multiWindowChannels, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CaptureOverlay(
          args: ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.capture,
            libraryPath: directory.path,
            pinPath: '${directory.path}/pins',
          ),
          devicePixelRatio: 1,
          virtualScreenRect: _screen,
          cursorPosition: () => const Offset(20, 20),
          doubleClickTimeout: const Duration(milliseconds: 200),
          regionAt: (_) async => null,
          setCaptureExclusion: (hwnd, excluded) => hwnd > 0,
          pinReadyTimeout: const Duration(seconds: 5),
          copyToClipboardFn: (bytes) {
            copied.add(bytes);
            return true;
          },
          captureScreenPixels: (rect) => Uint8List.fromList(
            img.encodePng(
              img.Image(width: rect.width.round(), height: rect.height.round()),
            ),
          ),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await pumpRealAsync(tester, maxSteps: 12);
    await pumpManualSelection(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

    await pumpRealAsync(
      tester,
      done: () => pinShownInvocations > 0,
      settleSteps: 2,
    );
    expect(copied, hasLength(1));
    expect(opened, ['pin']);
    expect(
      find.byKey(const Key('overlay-frozen-preview')),
      findsOneWidget,
      reason: '钉图尚未回报显示完成时，选框位置应保留原图定格层而非空屏',
    );
    expect(
      managerCalls.map((c) => c.method),
      isNot(contains('hide')),
      reason: '钉图显示完成前绝不允许先隐藏遮罩造成选框消失空档',
    );

    pinReady = true;
    await pumpRealAsync(
      tester,
      done: () => managerCalls.any((c) => c.method == 'hide'),
      settleSteps: 8,
    );
    expect(pinShownInvocations, greaterThan(1));
    expect(
      find.byKey(const Key('overlay-frozen-preview')),
      findsNothing,
      reason: '遮罩隐藏并重置后必须清掉定格图状态，下次唤起不残留',
    );
    expect(opened, ['pin'], reason: '钉图完成不弹历史窗');
  });

  MouseRegion outerMouseRegion(WidgetTester tester) {
    final rootStack = find
        .descendant(
          of: find.byKey(const Key('capture-overlay-root')),
          matching: find.byType(Stack),
        )
        .first;
    return tester.widget<MouseRegion>(
      find.descendant(of: rootStack, matching: find.byType(MouseRegion)).first,
    );
  }

  void drawCircleAt(Offset center, double radius, Duration startTime) {
    const segments = 16;
    Offset pointAt(int index) {
      final angle = 2 * math.pi * index / segments;
      return center +
          Offset(math.cos(angle) * radius, math.sin(angle) * radius);
    }

    pointerDown(pointAt(0), startTime);
    for (var i = 1; i <= segments; i++) {
      pointerMove(pointAt(i), startTime + Duration(milliseconds: i * 2));
    }
    pointerUp(pointAt(segments), startTime + const Duration(milliseconds: 40));
  }

  testWidgets('文字工具（T）激活时双击选框直接完成：写剪贴板和历史、不弹文字框也不弹历史窗、不建钉图', (tester) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    mockChannels(managerCalls, opened);
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    await doubleClickAt(tester, const Offset(460, 450));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    // 继续推进远超 200ms doubleClickTimeout 的假时钟，确认延迟弹框 Timer 已彻底取消。
    await tester.pump(const Duration(milliseconds: 500));
    await pumpRealAsync(tester, maxSteps: 6);

    expect(find.text('输入标注文字'), findsNothing);
    expect(opened, isEmpty, reason: '双击完成不弹历史窗或钉图窗');
    expect(copied, hasLength(1));
    expect(screenCaptures, [const Rect.fromLTRB(300, 360, 620, 570)]);
    expect(overlayResetAfterHide(), isTrue);
    final entries = await tester.runAsync(
      () => ScreenshotLibrary(directory.path).entries(),
    );
    expect(entries, hasLength(1));
    final pins = await tester.runAsync(
      () => PinStore('${directory.path}/pins').pins(),
    );
    expect(pins, isEmpty);
  });

  testWidgets('文字工具单击延迟弹框：200ms 窗口内不弹框，超过窗口后弹出输入框', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('输入标注文字'), findsNothing);

    await tester.pump(const Duration(milliseconds: 150));
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isNotEmpty,
      maxSteps: 40,
      settleSteps: 6,
    );
    expect(find.text('输入标注文字'), findsOneWidget);
    expect(copied, isEmpty);
    expect(opened, isEmpty);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await pumpRealAsync(
      tester,
      done: () => find.text('输入标注文字').evaluate().isEmpty,
      maxSteps: 40,
      settleSteps: 6,
    );
    expect(find.text('输入标注文字'), findsNothing);
  });

  testWidgets('文字工具单击后 200ms 内第二次点击取消文字弹框并完成截图', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('输入标注文字'), findsNothing);

    // 第二次松手时间戳距第一次松手为 120ms，落在 200ms 双击窗口内。
    clickAt(const Offset(360, 420), const Duration(milliseconds: 22120));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    await tester.pump(const Duration(milliseconds: 500));
    await pumpRealAsync(tester, maxSteps: 6);

    expect(find.text('输入标注文字'), findsNothing);
    expect(copied, hasLength(1));
    expect(opened, isEmpty);
    expect(overlayResetAfterHide(), isTrue);
    final entries = await tester.runAsync(
      () => ScreenshotLibrary(directory.path).entries(),
    );
    expect(entries, hasLength(1));
    final pins = await tester.runAsync(
      () => PinStore('${directory.path}/pins').pins(),
    );
    expect(pins, isEmpty);
  });

  testWidgets('窗口模式选中窗口后按 A 拖动保留箭头标注且双击仍抓目标 hwnd 完成', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    final windowCaptures = <int>[];
    mockChannels(<MethodCall>[], opened);
    const target = ForeignWindow(
      hwnd: 777,
      title: '目标窗口',
      bounds: Rect.fromLTRB(100, 120, 380, 320),
      processId: 99999,
    );
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      initialCursor: const Offset(160, 190),
      onWindowAt: (_) => target,
      onCaptureWindowPixels: (hwnd) {
        windowCaptures.add(hwnd);
        return Uint8List.fromList(
          img.encodePng(img.Image(width: 280, height: 200)),
        );
      },
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.pump();
    pointerHover(const Offset(160, 190), const Duration(seconds: 1));
    await pumpRealAsync(
      tester,
      done: () => find.textContaining('280 × 200').evaluate().isNotEmpty,
    );
    clickAt(const Offset(160, 190), const Duration(seconds: 2));
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 4);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(
      tester
          .widget<MouseRegion>(find.byKey(const Key('selection-cursor-region')))
          .cursor,
      SystemMouseCursors.precise,
      reason: '窗口模式下即使未激活工具或激活工具，选框光标都保持十字准星',
    );
    dragFromTo(
      const Offset(150, 180),
      const Offset(320, 280),
      const Duration(seconds: 5),
    );
    await tester.pump();

    final annotations = findAnnotationPainter(tester)?.annotations;
    expect(annotations, hasLength(1), reason: '窗口模式下按 A 拖动的箭头标注必须保留');
    expect(annotations!.single.tool, OverlayAnnotationTool.arrow);
    expect(find.textContaining('280 × 200'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(findAnnotationPainter(tester)?.annotations, hasLength(1));

    await doubleClickAtWithBaseTime(
      tester,
      const Offset(200, 200),
      const Duration(seconds: 10),
    );
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(windowCaptures, [777]);
    expect(screenCaptures, isEmpty);
    expect(copied, hasLength(1));
    expect(opened, isEmpty);
    final pins = await tester.runAsync(
      () => PinStore('${directory.path}/pins').pins(),
    );
    expect(pins, isEmpty);
  });

  testWidgets('窗口模式双击选框走 captureWindowPixels 抓目标 hwnd，写剪贴板与历史且不弹窗不钉图', (
    tester,
  ) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    final windowCaptures = <int>[];
    mockChannels(managerCalls, opened);
    const target = ForeignWindow(
      hwnd: 777,
      title: '目标窗口',
      bounds: Rect.fromLTRB(100, 120, 380, 320),
      processId: 99999,
    );
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      initialCursor: const Offset(160, 190),
      onWindowAt: (_) => target,
      onCaptureWindowPixels: (hwnd) {
        windowCaptures.add(hwnd);
        return Uint8List.fromList(
          img.encodePng(img.Image(width: 280, height: 200)),
        );
      },
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.pump();
    clickAt(const Offset(160, 190), const Duration(seconds: 2));
    await tester.pump();
    await pumpRealAsync(tester, maxSteps: 4);
    expect(find.textContaining('280 × 200'), findsOneWidget);

    await doubleClickAtWithBaseTime(
      tester,
      const Offset(200, 200),
      const Duration(seconds: 10),
    );
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(windowCaptures, [777], reason: '双击窗口选框必须走窗口抓图并使用选中窗口 hwnd');
    expect(screenCaptures, isEmpty, reason: '窗口模式双击不得退化为屏幕矩形抓图');
    expect(copied, hasLength(1));
    expect(opened, isEmpty, reason: '双击完成不弹历史窗、不建钉图窗');
    expect(managerCalls.map((c) => c.method), contains('hide'));
    expect(overlayResetAfterHide(), isTrue);
    final entries = await tester.runAsync(
      () => ScreenshotLibrary(directory.path).entries(),
    );
    expect(entries, hasLength(1));
    final pins = await tester.runAsync(
      () => PinStore('${directory.path}/pins').pins(),
    );
    expect(pins, isEmpty);
  });

  testWidgets('非 WDA 钉图过渡：定格层先重显遮罩并等待 pinShown，期间不最终隐藏，ready 后才 hide 并重置', (
    tester,
  ) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    var pinReady = false;
    var pinShownInvocations = 0;
    messenger.setMockMethodCallHandler(_multiWindowChannels, (call) async {
      if (call.method == 'invokeMethod') {
        final args = call.arguments as Map;
        if (args['method'] == 'pinShown') {
          pinShownInvocations++;
          if (!pinReady) {
            throw PlatformException(
              code: 'CHANNEL_UNREGISTERED',
              message: 'not ready yet',
            );
          }
          return true;
        }
        if (args['method'] == 'ping') return 'pong';
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(_multiWindowChannels, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
      setCaptureExclusion: (_, _) => false,
    );
    await pumpManualSelection(tester);
    managerCalls.clear();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpRealAsync(
      tester,
      done: () => pinShownInvocations > 0,
      maxSteps: 120,
      settleSteps: 4,
    );

    expect(copied, hasLength(1));
    expect(opened, ['pin']);
    expect(find.byKey(const Key('overlay-frozen-preview')), findsOneWidget);
    List<String> methods() => managerCalls.map((c) => c.method).toList();
    expect(methods().where((m) => m == 'hide').length, 1);
    final firstHide = methods().indexOf('hide');
    final reShow = managerCalls.indexWhere(
      (c) =>
          c.method == 'show' &&
          c.arguments is Map &&
          (c.arguments as Map)['inactive'] == true,
    );
    expect(
      reShow,
      greaterThan(firstHide),
      reason: '非 WDA 路径定格预览挂载后必须无焦点重显遮罩 ($methods)',
    );

    await pumpRealAsync(tester, maxSteps: 8, settleSteps: 0);
    expect(find.byKey(const Key('overlay-frozen-preview')), findsOneWidget);
    expect(
      methods().where((m) => m == 'hide').length,
      1,
      reason: 'pinShown 未就绪前不得执行最终 hide ($methods)',
    );

    pinReady = true;
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(const Key('overlay-frozen-preview')).evaluate().isEmpty &&
          methods().lastIndexOf('hide') > reShow,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(pinShownInvocations, greaterThan(1));
    expect(overlayResetAfterHide(), isTrue);
    expect(methods().where((m) => m == 'hide').length, 2);
    expect(
      methods().lastIndexOf('hide'),
      greaterThan(methods().lastIndexOf('show')),
    );
    expect(opened, ['pin']);
  });

  testWidgets('钉图等待 pinShown 期间按 Esc 立即取消等待并在极短时间内隐藏重置遮罩', (tester) async {
    final managerCalls = <MethodCall>[];
    final windowCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    mockChannels(managerCalls, opened);
    messenger.setMockMethodCallHandler(_windows, (call) async {
      windowCalls.add(call);
      if (call.method == 'getWindowDefinition') {
        return {'windowId': 'esc-pin-overlay', 'windowArgument': ''};
      }
      if (call.method == 'getAllWindows') return [];
      if (call.method == 'createWindow') {
        final raw = (call.arguments as Map)['arguments'] as String;
        opened.add(ScreenshotWindowArgs.decode(raw)!.kind.name);
        return 'pin-window';
      }
      return null;
    });
    var pinShownInvocations = 0;
    messenger.setMockMethodCallHandler(_multiWindowChannels, (call) async {
      if (call.method == 'invokeMethod') {
        final args = call.arguments as Map;
        if (args['method'] == 'pinShown') {
          pinShownInvocations++;
          throw PlatformException(
            code: 'CHANNEL_UNREGISTERED',
            message: 'never ready',
          );
        }
        if (args['method'] == 'ping') return 'pong';
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(_multiWindowChannels, null),
    );

    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
      setCaptureExclusion: (hwnd, excluded) => hwnd > 0,
      pinReadyTimeout: const Duration(seconds: 5),
    );
    await pumpManualSelection(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpRealAsync(
      tester,
      done: () =>
          pinShownInvocations > 0 &&
          find.byKey(const Key('overlay-frozen-preview')).evaluate().isNotEmpty,
      maxSteps: 120,
      settleSteps: 4,
    );
    expect(managerCalls.map((c) => c.method), isNot(contains('hide')));
    managerCalls.clear();
    windowCalls.clear();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    // 仅推进 50ms 假时钟即应触发取消与 hide，远小于 5s pinReadyTimeout。
    await tester.pump(const Duration(milliseconds: 50));
    expect(managerCalls.map((c) => c.method), contains('hide'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(tester, maxSteps: 10, settleSteps: 2);

    expect(overlayResetAfterHide(), isTrue);
    expect(find.byKey(const Key('overlay-frozen-preview')), findsNothing);
    expect(find.byKey(const Key('selection-size-badge')), findsNothing);
    expect(managerCalls.map((c) => c.method), isNot(contains('close')));
    expect(managerCalls.map((c) => c.method), isNot(contains('destroy')));
    // 取消后 _captureRunSeq 失效，不得再走 pinReadyTimeout 兜底 show 或二次完成。
    expect(windowCalls.where((c) => c.method == 'window_show'), isEmpty);
    expect(copied, hasLength(1));
    expect(managerCalls.where((c) => c.method == 'hide').length, 1);
  });

  testWidgets('画笔闭合小圈保留标注且连续两笔小圈不触发完成，切换箭头原地短击双击仍完成', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    const circleCenter = Offset(430, 450);
    drawCircleAt(circleCenter, 15, const Duration(seconds: 20));
    await tester.pump();

    final firstAnnotations = findAnnotationPainter(tester)?.annotations;
    expect(firstAnnotations, hasLength(1));
    expect(firstAnnotations!.single.tool, OverlayAnnotationTool.brush);
    expect(
      (firstAnnotations.single.points.first -
              firstAnnotations.single.points.last)
          .distance,
      lessThan(1),
      reason: '小圈首尾基本重合，用于验证按轨迹长度而非位移判断有效笔触',
    );

    await tester.pump(const Duration(milliseconds: 100));
    drawCircleAt(circleCenter, 15, const Duration(milliseconds: 20100));
    await tester.pump();
    expect(findAnnotationPainter(tester)?.annotations, hasLength(2));

    await pumpRealAsync(tester, maxSteps: 10, settleSteps: 2);
    expect(copied, isEmpty, reason: '连续两笔有效小圈不能触发双击完成');
    expect(screenCaptures, isEmpty);
    expect(opened, isEmpty);
    expect(find.byKey(const Key('selection-size-badge')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(findAnnotationPainter(tester)?.annotations, hasLength(2));

    clickAt(const Offset(500, 480), const Duration(seconds: 25));
    await tester.pump();
    clickAt(const Offset(500, 480), const Duration(milliseconds: 25120));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(copied, hasLength(1), reason: '箭头原地短击未形成有效笔触，双击仍应优先完成');
    expect(screenCaptures, [const Rect.fromLTRB(300, 360, 620, 570)]);
    expect(opened, isEmpty, reason: '双击完成不弹历史窗');
    expect(overlayResetAfterHide(), isTrue);
  });

  testWidgets('改绑完成快捷键为 Ctrl+D 后 Enter 不触发完成或工具栏按钮，Ctrl+D 正常完成', (
    tester,
  ) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: screenCaptures,
      copied: copied,
      onRegionAt: (_) => null,
      overlayKeys: {CaptureAction.copy.wireName: 'ctrl+d'},
    );
    await pumpManualSelection(tester);

    final toolbarFocus = tester.widget<Focus>(
      find
          .ancestor(
            of: find.byKey(const Key('toolbar-finish')),
            matching: find.byType(Focus),
          )
          .first,
    );
    expect(
      toolbarFocus.descendantsAreFocusable,
      isFalse,
      reason: '工具栏按钮默认不可被 Tab 聚焦，避免劫持回车',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await pumpRealAsync(tester, maxSteps: 10, settleSteps: 4);
    expect(copied, isEmpty);
    expect(screenCaptures, isEmpty);
    expect(opened, isEmpty);
    expect(find.byKey(const Key('selection-size-badge')), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(1));
    expect(opened, isEmpty);
    expect(overlayResetAfterHide(), isTrue);
  });

  testWidgets('光标规则：根层始终十字准星，锁定普通选框无工具时为移动光标，激活工具恢复十字准星', (tester) async {
    mockChannels(<MethodCall>[], <String>[]);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: [],
      onRegionAt: (_) => null,
    );
    final cursorFinder = find.byKey(const Key('selection-cursor-region'));
    expect(outerMouseRegion(tester).cursor, SystemMouseCursors.precise);
    expect(cursorFinder, findsNothing);

    await pumpManualSelection(tester);
    expect(outerMouseRegion(tester).cursor, SystemMouseCursors.precise);
    expect(cursorFinder, findsOneWidget);
    expect(
      tester.widget<MouseRegion>(cursorFinder).cursor,
      SystemMouseCursors.move,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(outerMouseRegion(tester).cursor, SystemMouseCursors.precise);
    expect(
      tester.widget<MouseRegion>(cursorFinder).cursor,
      SystemMouseCursors.precise,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(
      tester.widget<MouseRegion>(cursorFinder).cursor,
      SystemMouseCursors.move,
    );

    pointerHover(const Offset(1200, 800), const Duration(seconds: 30));
    await tester.pump();
    expect(outerMouseRegion(tester).cursor, SystemMouseCursors.precise);
    expect(
      tester.getRect(cursorFinder).contains(const Offset(1200, 800)),
      isFalse,
    );
  });

  testWidgets('finishCapture 等待异步剪贴板 Future 完成后才落历史，剪贴板失败时短路不建钉图', (
    tester,
  ) async {
    final opened = <ScreenshotWindowKind>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') return [];
      if (call.method == 'createWindow') {
        final raw = (call.arguments as Map)['arguments'] as String;
        opened.add(ScreenshotWindowArgs.decode(raw)!.kind);
        return 'win-async';
      }
      return null;
    });
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 40, height: 30)),
    );
    final args = ScreenshotWindowArgs(
      kind: ScreenshotWindowKind.capture,
      libraryPath: directory.path,
      pinPath: '${directory.path}/pins',
    );

    // 场景一：pin: false 下异步剪贴板未完成前不写历史；complete(true) 后落历史且不弹任何窗口。
    final first = await tester.runAsync(() async {
      final clipboardCompleter = Completer<bool>();
      var clipboardCalled = false;
      var completed = false;
      CaptureOutcome? outcome;
      try {
        final future =
            finishCapture(
              args: args,
              png: png,
              width: 40,
              height: 30,
              pin: false,
              origin: const Offset(15, 25),
              copyToClipboardFn: (_) {
                clipboardCalled = true;
                return clipboardCompleter.future;
              },
            ).then((value) {
              completed = true;
              outcome = value;
              return value;
            });

        await Future<void>.delayed(const Duration(milliseconds: 80));
        final completedBefore = completed;
        final historyBefore = await ScreenshotLibrary(directory.path).entries();
        final pinsBefore = await PinStore('${directory.path}/pins').pins();

        clipboardCompleter.complete(true);
        final result = await future;
        final historyAfter = await ScreenshotLibrary(directory.path).entries();
        return (
          clipboardCalled: clipboardCalled,
          completedBefore: completedBefore,
          historyBeforeCount: historyBefore.length,
          pinsBeforeCount: pinsBefore.length,
          result: result,
          outcome: outcome,
          historyAfterCount: historyAfter.length,
        );
      } finally {
        if (!clipboardCompleter.isCompleted) clipboardCompleter.complete(false);
      }
    });

    expect(first, isNotNull);
    expect(first!.clipboardCalled, isTrue);
    expect(
      first.completedBefore,
      isFalse,
      reason: '异步剪贴板 Future 未完成前 finishCapture 绝不能提前结束',
    );
    expect(first.historyBeforeCount, 0, reason: '异步剪贴板未完成前不得写历史');
    expect(first.pinsBeforeCount, 0);
    expect(first.result, CaptureOutcome.copied);
    expect(first.outcome, CaptureOutcome.copied);
    expect(first.historyAfterCount, 1);
    expect(opened, isEmpty, reason: 'pin: false 不弹历史窗也不建钉图窗');

    // 场景二：pin: true 下异步剪贴板未完成时不写历史/不建钉图；complete(false) 后短路所有后续副作用。
    final second = await tester.runAsync(() async {
      final clipboardCompleter = Completer<bool>();
      var completed = false;
      try {
        final future =
            finishCapture(
              args: args,
              png: png,
              width: 40,
              height: 30,
              pin: true,
              origin: const Offset(15, 25),
              copyToClipboardFn: (_) => clipboardCompleter.future,
            ).then((value) {
              completed = true;
              return value;
            });

        await Future<void>.delayed(const Duration(milliseconds: 80));
        final completedBefore = completed;
        final historyBeforeCount = (await ScreenshotLibrary(
          directory.path,
        ).entries()).length;
        final pinsBeforeCount = (await PinStore(
          '${directory.path}/pins',
        ).pins()).length;

        clipboardCompleter.complete(false);
        final result = await future;
        final historyAfterCount = (await ScreenshotLibrary(
          directory.path,
        ).entries()).length;
        final pinsAfterCount = (await PinStore(
          '${directory.path}/pins',
        ).pins()).length;
        return (
          completedBefore: completedBefore,
          historyBeforeCount: historyBeforeCount,
          pinsBeforeCount: pinsBeforeCount,
          result: result,
          historyAfterCount: historyAfterCount,
          pinsAfterCount: pinsAfterCount,
        );
      } finally {
        if (!clipboardCompleter.isCompleted) clipboardCompleter.complete(false);
      }
    });

    expect(second, isNotNull);
    expect(second!.completedBefore, isFalse);
    expect(second.historyBeforeCount, 1);
    expect(second.pinsBeforeCount, 0);
    expect(second.result, CaptureOutcome.failed);
    expect(second.historyAfterCount, 1, reason: '剪贴板失败不得追加历史');
    expect(second.pinsAfterCount, 0, reason: '剪贴板失败不得落盘钉图');
    expect(opened, isEmpty, reason: '剪贴板失败不得创建钉图窗口');
  });
}
