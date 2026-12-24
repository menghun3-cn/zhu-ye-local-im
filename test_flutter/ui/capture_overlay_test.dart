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
    Future<RegionCandidateSet> Function(Offset point)? onCandidatesAt,
    Future<RegionCandidateSet> Function(Offset point, int topHwnd)?
    onRefineCandidates,
    bool Function(bool enabled, int rootHwnd)? setInlineTextModeFn,
    bool Function()? isNativeImeComposingFn,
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
          candidatesAt: onCandidatesAt,
          refineCandidates: onRefineCandidates,
          setInlineTextModeFn: setInlineTextModeFn,
          isNativeImeComposingFn: isNativeImeComposingFn,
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

  List<OverlayAnnotation> textItemsOf(WidgetTester tester) => find
      .byType(CustomPaint)
      .evaluate()
      .map((e) => e.widget)
      .whereType<CustomPaint>()
      .map((w) => w.painter)
      .whereType<OverlayAnnotationPainter>()
      .fold<List<OverlayAnnotation>>(
        const [],
        (items, painter) => [
          ...items,
          ...painter.annotations.where(
            (a) => a.tool == OverlayAnnotationTool.text,
          ),
        ],
      );

  Future<void> placeText(
    WidgetTester tester, {
    required Offset at,
    required Duration ts,
    required String content,
  }) async {
    const inlineField = Key('inline-text-input');
    clickAt(at, ts);
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isNotEmpty,
      maxSteps: 30,
    );
    await tester.enterText(find.byKey(inlineField), content);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isEmpty &&
          !find
              .byType(EditableText)
              .evaluate()
              .any((e) => (e.widget as EditableText).focusNode.hasFocus),
      maxSteps: 40,
      settleSteps: 4,
    );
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
    const inlineField = Key('inline-text-input');
    expect(find.byKey(inlineField), findsOneWidget);
    expect(find.text('输入标注文字'), findsNothing, reason: '不再弹出模态输入对话框');
    await pumpRealAsync(
      tester,
      done: () =>
          tester
              .widget<TextField>(find.byKey(inlineField))
              .focusNode
              ?.hasFocus ==
          true,
      maxSteps: 40,
    );
    await tester.enterText(find.byKey(inlineField), '重要');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isEmpty,
      maxSteps: 40,
      settleSteps: 8,
    );
    expect(find.byKey(inlineField), findsNothing);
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
    const inlineField = Key('inline-text-input');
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

    // 激活文字工具后单击画布：内联输入框立即出现，无模态弹窗。
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();
    expect(find.byKey(inlineField), findsOneWidget);
    expect(find.text('输入标注文字'), findsNothing);
    await pumpRealAsync(
      tester,
      done: () =>
          nativeEnabled.contains(false) &&
          tester
                  .widget<TextField>(find.byKey(inlineField))
                  .focusNode
                  ?.hasFocus ==
              true,
      maxSteps: 40,
      settleSteps: 4,
    );

    expect(nativeEnabled, contains(false), reason: '内联文字输入期间必须暂停原生全局快捷键过滤');
    final lastDisable = nativeEnabled.lastIndexOf(false);
    expect(
      nativeEnabled.sublist(lastDisable + 1),
      isNot(contains(true)),
      reason: '内联输入仍激活期间不得提前恢复原生拦截',
    );

    // 输入 a 后按 Enter：确认文字而不触发完成截图。
    await tester.enterText(find.byKey(inlineField), 'a');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isEmpty &&
          nativeEnabled.isNotEmpty &&
          nativeEnabled.last == true,
      maxSteps: 40,
      settleSteps: 10,
    );

    expect(find.byKey(inlineField), findsNothing, reason: '回车后内联输入框应关闭');
    List<String> currentTextAnnotations() => find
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
    expect(currentTextAnnotations(), contains('a'), reason: '文字标注 a 应写入画布绘制项');
    expect(copied, isEmpty, reason: '文字输入回车绝不能触发完成截图');
    expect(screenCaptures, isEmpty, reason: '文字输入回车绝不能触发抓图');
    expect(opened, isEmpty, reason: '文字输入回车绝不能打开历史或钉图窗口');
    expect(nativeEnabled.last, isTrue, reason: '输入框关闭且焦点归还后必须恢复原生快捷键过滤');

    final arrowSelected = tester
        .widget<IconButton>(find.byKey(const Key('tool-arrow')))
        .style
        ?.backgroundColor
        ?.resolve({});
    expect(arrowSelected, isNot(const Color(0xFF2B7FFF)));

    // 连续在另一处放置第二段文字（时间戳间隔 > 双击窗口），用 IME action 提交。
    clickAt(const Offset(440, 480), const Duration(seconds: 25));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isNotEmpty,
      maxSteps: 30,
    );
    expect(find.byKey(inlineField), findsOneWidget);
    await tester.enterText(find.byKey(inlineField), 'abt标注');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isEmpty &&
          nativeEnabled.isNotEmpty &&
          nativeEnabled.last == true,
      maxSteps: 40,
      settleSteps: 10,
    );
    expect(find.byKey(inlineField), findsNothing);
    expect(currentTextAnnotations(), ['a', 'abt标注']);
    expect(copied, isEmpty);
    expect(nativeEnabled.last, isTrue);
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

  testWidgets('内联文字输入框立即显示，但必须等原生 setOverlayState(false) 完成后才获取键盘焦点', (
    tester,
  ) async {
    final disableCompleter = Completer<void>();
    var disableRequested = false;
    const inlineField = Key('inline-text-input');
    mockChannels(<MethodCall>[], <String>[]);
    messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
      if (call.method == 'setOverlayState' &&
          (call.arguments as Map)['enabled'] == false) {
        disableRequested = true;
        await disableCompleter.future;
      }
      return true;
    });
    addTearDown(() {
      if (!disableCompleter.isCompleted) disableCompleter.complete();
      messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, null);
    });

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
    await pumpRealAsync(tester, done: () => disableRequested, maxSteps: 15);
    expect(disableRequested, isTrue);

    expect(find.byKey(inlineField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(inlineField)).focusNode?.hasFocus,
      isFalse,
      reason: '原生拦截仍开启时输入框不能拿焦点，否则首字母会被吞',
    );

    disableCompleter.complete();
    await pumpRealAsync(
      tester,
      done: () =>
          tester
              .widget<TextField>(find.byKey(inlineField))
              .focusNode
              ?.hasFocus ==
          true,
      maxSteps: 40,
    );
    expect(find.byKey(inlineField), findsOneWidget);

    // 真实键盘输入后内联输入框拿到焦点、原生拦截已关闭，字母不被截胡。
    // 注意 Windows 键盘插件在测试里不上屏字母字符，故用输入法通道上屏与真实按键路径配合验证。
    await tester.enterText(find.byKey(inlineField), 'q');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byKey(inlineField)).controller?.text,
      'q',
    );
    // 第一次 Esc 只取消当前内联输入（丢弃文字、不关闭遮罩），第二次 Esc 才退出截图。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isEmpty &&
          find.byKey(const Key('selection-size-badge')).evaluate().isNotEmpty,
      maxSteps: 40,
      settleSteps: 4,
    );
    expect(find.byKey(inlineField), findsNothing);
    expect(find.byKey(const Key('selection-size-badge')), findsOneWidget);
    expect(textItemsOf(tester), isEmpty, reason: 'Esc 取消内联编辑不应留下未确认的文字标注');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(tester, done: overlayResetAfterHide, maxSteps: 40);
    expect(overlayResetAfterHide(), isTrue);
  });

  group('自动识别候选栈与层级切换', () {
    const buttonRect = Rect.fromLTRB(220, 200, 360, 244); // 140×44
    const groupRect = Rect.fromLTRB(200, 180, 420, 300); // 220×120
    const panelRect = Rect.fromLTRB(160, 150, 500, 380); // 340×230
    const windowRect = Rect.fromLTRB(100, 100, 900, 700); // 800×600
    final anchor = const Offset(280, 220);

    RegionCandidateSet setOf(List<Rect> rects, {int hwnd = 777}) =>
        RegionCandidateSet(
          rects: rects,
          queryPoint: anchor,
          windowHwnd: hwnd,
          windowBounds: windowRect,
        );

    Future<void> scrollAt(WidgetTester tester, Offset local, double dy) async {
      final scrollPointer = TestPointer(77, PointerDeviceKind.mouse);
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.addPointer(location: local),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        PointerHoverEvent(
          position: local,
          pointer: 77,
          kind: PointerDeviceKind.mouse,
        ),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.scroll(Offset(0, dy)),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.removePointer(),
      );
      await tester.pump();
    }

    testWidgets('candidatesAt 快路径立即高亮最小候选且不经过 160ms 超时回退', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      final candidatesCalls = <Offset>[];
      var refineCalls = 0;
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (point) async {
          candidatesCalls.add(point);
          return setOf([windowRect, buttonRect]);
        },
        onRefineCandidates: (_, _) async {
          refineCalls++;
          return setOf([windowRect, panelRect, groupRect, buttonRect]);
        },
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
        settleSteps: 2,
      );
      expect(find.textContaining('140 × 44'), findsOneWidget);
      expect(candidatesCalls, isNotEmpty);
      expect(candidatesCalls.last, anchor);

      // 等精化返回后：候选层级已扩充，但当前高亮的按钮选框保持不跳动。
      await pumpRealAsync(tester, done: () => refineCalls >= 1, maxSteps: 60);
      await pumpRealAsync(tester, maxSteps: 6);
      expect(find.textContaining('140 × 44'), findsOneWidget);
    });

    testWidgets('精化合并层级后当前选框不跳，滚轮上下循环切换父子层级且不重新发查询', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      var candidatesCalls = 0;
      var refineCalls = 0;
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (_) async {
          candidatesCalls++;
          return setOf([windowRect, buttonRect]);
        },
        onRefineCandidates: (_, _) async {
          refineCalls++;
          return setOf([
            windowRect,
            panelRect,
            groupRect,
            buttonRect,
          ], hwnd: 777);
        },
      );
      await pumpRealAsync(
        tester,
        done: () =>
            refineCalls >= 1 &&
            find.textContaining('滚轮切层级').evaluate().isNotEmpty,
        maxSteps: 60,
        settleSteps: 4,
      );
      expect(find.textContaining('140 × 44'), findsOneWidget);
      final callsBeforeScroll = candidatesCalls;

      // 向下滚：子按钮 → GroupBox 220×120 → Panel 340×230 → 窗口 800×600 → 回到按钮。
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('220 × 120'), findsOneWidget);
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('340 × 230'), findsOneWidget);
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('800 × 600'), findsOneWidget);
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('140 × 44'), findsOneWidget);

      // 向上滚：直接回到窗口/最大层，再向下回到按钮。
      await scrollAt(tester, anchor, -120);
      expect(find.textContaining('800 × 600'), findsOneWidget);
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('140 × 44'), findsOneWidget);
      expect(candidatesCalls, callsBeforeScroll, reason: '切换层级不应重新发起慢查询');
    });

    testWidgets('方向键上下与原生 keyDown up/down 均可切换层级；方向键已绑定动作时不抢占', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (_) async => setOf([windowRect, buttonRect]),
        onRefineCandidates: (_, _) async =>
            setOf([windowRect, groupRect, buttonRect]),
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 60,
        settleSteps: 8,
      );
      // 给候选栈时间完成精化合并（_hoverCandidates 已扩到 3 层）。
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('滚轮切层级').evaluate().isNotEmpty,
        maxSteps: 60,
        settleSteps: 4,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await pumpRealAsync(tester, maxSteps: 4);
      expect(find.textContaining('220 × 120'), findsOneWidget);

      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'local_transfer/screenshot_overlay_key',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('keyDown', <String, Object?>{'key': 'down'}),
        ),
        (_) {},
      );
      await pumpRealAsync(tester, maxSteps: 4);
      expect(find.textContaining('800 × 600'), findsOneWidget);

      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'local_transfer/screenshot_overlay_key',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('keyDown', <String, Object?>{'key': 'up'}),
        ),
        (_) {},
      );
      await pumpRealAsync(tester, maxSteps: 4);
      expect(find.textContaining('220 × 120'), findsOneWidget);
    });

    testWidgets('锁定候选后滚轮仍可切换已识别层级；拖动平移后清空层级不再响应滚轮', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (_) async => setOf([windowRect, buttonRect]),
        onRefineCandidates: (_, _) async =>
            setOf([windowRect, groupRect, buttonRect]),
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      await pumpRealAsync(tester, maxSteps: 25);
      await scrollAt(tester, anchor, 120);
      expect(
        find.textContaining('220 × 120'),
        findsOneWidget,
        reason: '锁定前滚到父层',
      );

      clickAt(anchor, const Duration(seconds: 10));
      await pumpRealAsync(tester, maxSteps: 6);
      expect(
        find.byKey(const Key('tool-arrow')),
        findsOneWidget,
        reason: '已锁定显示完整工具栏',
      );
      expect(find.textContaining('220 × 120'), findsOneWidget);
      // 锁定态未激活工具时：滚轮继续在已识别层级内切换，无需重新发查询。
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('800 × 600'), findsOneWidget);
      await scrollAt(tester, anchor, -120);
      expect(find.textContaining('220 × 120'), findsOneWidget);

      // 激活工具时不响应层级滚轮（避免与标注工具冲突）。
      await tester.tap(find.byKey(const Key('tool-arrow')));
      await tester.pump();
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('220 × 120'), findsOneWidget);
      await tester.tap(find.byKey(const Key('tool-arrow')));
      await tester.pump();

      // 锁定态内部按住拖动平移后，候选层级栈被清空，再滚轮不再改变尺寸。
      dragFromTo(
        anchor,
        anchor + const Offset(40, 20),
        const Duration(seconds: 12),
      );
      await pumpRealAsync(tester, maxSteps: 6);
      await scrollAt(tester, anchor + const Offset(40, 20), 120);
      expect(find.textContaining('220 × 120'), findsOneWidget);
      expect(find.textContaining('800 × 600'), findsNothing);
    });

    testWidgets('鼠标移开后迟到的精化不污染新位置候选层级', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      final refineCompleter = Completer<RegionCandidateSet>();
      var anchorRefineStarted = false;
      const otherButton = Rect.fromLTRB(620, 420, 750, 468); // 130×48
      const otherWindow = Rect.fromLTRB(560, 380, 1000, 680);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (point) async {
          if ((point - anchor).distance < 20) {
            return RegionCandidateSet(
              rects: const [windowRect, buttonRect],
              queryPoint: point,
              windowHwnd: 777,
              windowBounds: windowRect,
            );
          }
          return RegionCandidateSet(
            rects: const [otherWindow, otherButton],
            queryPoint: point,
            windowHwnd: 778,
            windowBounds: otherWindow,
          );
        },
        onRefineCandidates: (point, _) {
          if ((point - anchor).distance < 20) {
            anchorRefineStarted = true;
            return refineCompleter.future;
          }
          return Future.value(
            RegionCandidateSet(rects: const [otherButton], queryPoint: point),
          );
        },
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      // 移到新位置前先推进超过调度延迟，使第一次 refine 真正在途。
      await tester.pump(const Duration(milliseconds: 200));
      await pumpRealAsync(tester, maxSteps: 10);
      expect(anchorRefineStarted, isTrue, reason: '旧位置 UIA 精化已发出并在途');

      // 移出原按钮区域到新按钮中心（原按钮 220..360×200..244，新点 680,444）。
      pointerHover(const Offset(680, 444), const Duration(seconds: 5));
      await tester.pump();
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('130 × 48').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      expect(find.textContaining('130 × 48'), findsOneWidget);
      expect(find.textContaining('140 × 44'), findsNothing);

      // 旧位置迟到的精化返回也不能把旧层级塞回当前候选栈。
      if (!refineCompleter.isCompleted) {
        refineCompleter.complete(
          setOf([windowRect, panelRect, groupRect, buttonRect]),
        );
      }
      await pumpRealAsync(tester, maxSteps: 10);
      expect(find.textContaining('220 × 120'), findsNothing);
      expect(find.textContaining('340 × 230'), findsNothing);
      expect(find.textContaining('130 × 48'), findsOneWidget);
    });

    testWidgets('旧位置迟到的精化返回空列表不触发清空或多余重试', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      final firstCompleter = Completer<RegionCandidateSet>();
      var firstCalls = 0;
      var secondCalls = 0;
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (point) async {
          if ((point - anchor).distance < 20) {
            return setOf(const [windowRect, buttonRect]);
          }
          return setOf(const [windowRect, groupRect], hwnd: 778);
        },
        onRefineCandidates: (point, _) {
          if ((point - anchor).distance < 20) {
            firstCalls++;
            return firstCompleter.future;
          }
          secondCalls++;
          return Future.value(setOf(const [windowRect, groupRect], hwnd: 778));
        },
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      await tester.pump(const Duration(milliseconds: 200));
      await pumpRealAsync(tester, maxSteps: 10);
      expect(firstCalls, 1);

      const otherPoint = Offset(410, 250);
      pointerHover(otherPoint, const Duration(seconds: 5));
      await tester.pump();
      await pumpRealAsync(tester, done: () => secondCalls >= 1, maxSteps: 40);
      expect(secondCalls, 1);

      firstCompleter.complete(
        RegionCandidateSet(rects: const [], queryPoint: anchor),
      );
      // 推进超过旧 epoch 空结果的重试窗口（260ms），旧空回包也不得重试或清空新候选。
      await tester.pump(const Duration(milliseconds: 400));
      await pumpRealAsync(tester, maxSteps: 15);
      expect(firstCalls, 1, reason: '旧 epoch 的空精化结果绝不能再排重试');
      expect(find.textContaining('220 × 120'), findsOneWidget);
    });

    testWidgets('切到父层后光标在选框内微移保持当前层级，移出父层后恢复子组件识别', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      var candidatesCalls = 0;
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (point) async {
          candidatesCalls++;
          return RegionCandidateSet(
            rects: [
              windowRect,
              buttonRect,
              if ((point - anchor).distance < 10) groupRect else buttonRect,
            ],
            queryPoint: point,
            windowHwnd: 777,
            windowBounds: windowRect,
          );
        },
        onRefineCandidates: (point, _) async =>
            setOf(const [windowRect, groupRect, buttonRect]),
      );
      await pumpRealAsync(
        tester,
        done: () =>
            find.textContaining('140 × 44').evaluate().isNotEmpty &&
            find.textContaining('滚轮切层级').evaluate().isNotEmpty,
        maxSteps: 60,
        settleSteps: 4,
      );

      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('220 × 120'), findsOneWidget);
      final callsAfterScroll = candidatesCalls;

      // 在父层（200..420 × 180..300）内部微移 20px（<64px 阈值且未移出选框）不重新识别。
      await tester.pump(const Duration(milliseconds: 80));
      pointerHover(anchor + const Offset(20, 10), const Duration(seconds: 10));
      await tester.pump(const Duration(milliseconds: 80));
      await pumpRealAsync(tester, maxSteps: 10);
      expect(candidatesCalls, callsAfterScroll);
      expect(find.textContaining('220 × 120'), findsOneWidget);

      // 移到父层外（480, 300 超出当前选框）恢复识别。
      pointerHover(const Offset(480, 300), const Duration(seconds: 11));
      await tester.pump(const Duration(milliseconds: 80));
      await pumpRealAsync(
        tester,
        done: () => candidatesCalls > callsAfterScroll,
        maxSteps: 40,
      );
      expect(candidatesCalls, greaterThan(callsAfterScroll));
    });

    testWidgets('手动滚轮切到父层后，在父层内微移（原按钮外）并单击锁定仍保持父层尺寸', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      const tinyChild = Rect.fromLTRB(
        305,
        244,
        345,
        268,
      ); // 40×24，在 buttonRect 下方
      var candidatesCalls = 0;
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (point) async {
          candidatesCalls++;
          return RegionCandidateSet(
            rects: const [windowRect, buttonRect, tinyChild],
            queryPoint: point,
            windowHwnd: 777,
            windowBounds: windowRect,
          );
        },
        onRefineCandidates: (_, _) async =>
            setOf(const [windowRect, groupRect, buttonRect]),
      );
      await pumpRealAsync(
        tester,
        done: () =>
            find.textContaining('140 × 44').evaluate().isNotEmpty &&
            find.textContaining('滚轮切层级').evaluate().isNotEmpty,
        maxSteps: 60,
        settleSteps: 4,
      );

      // 滚轮向上切到 GroupBox 220×120（若精化尚未展开 groupRect 则多等一拍）。
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('滚轮切层级').evaluate().isNotEmpty,
        maxSteps: 40,
        settleSteps: 2,
      );
      await scrollAt(tester, anchor, 120);
      expect(find.textContaining('220 × 120'), findsOneWidget);
      final callsAfterScroll = candidatesCalls;

      // 移到 GroupBox 内部、但已在原按钮 buttonRect 之外的新位置 (320, 256)：
      // 若手动切层保持失效，快路径会重查并把选框缩成 tinyChild 40×24。
      const movedPoint = Offset(320, 256);
      await tester.pump(const Duration(milliseconds: 80));
      pointerHover(movedPoint, const Duration(seconds: 20));
      await tester.pump(const Duration(milliseconds: 100));
      await pumpRealAsync(tester, maxSteps: 8);
      expect(
        find.textContaining('220 × 120'),
        findsOneWidget,
        reason: '手动切层后在当前选框内微移不得缩回更小子组件',
      );
      expect(candidatesCalls, callsAfterScroll, reason: '选框内微移不触发重复快路径查询');

      clickAt(movedPoint, const Duration(seconds: 21));
      await pumpRealAsync(
        tester,
        done: () => find.byKey(const Key('tool-arrow')).evaluate().isNotEmpty,
        maxSteps: 20,
      );
      expect(find.byKey(const Key('tool-arrow')), findsOneWidget);
      expect(find.textContaining('220 × 120'), findsOneWidget);
      expect(find.textContaining('40 × 24'), findsNothing);
    });

    testWidgets('慢 UIA 精化在途时选框内微移不自我取消也不并发重发，完成后尾随补查到最新点', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      final firstCompleter = Completer<RegionCandidateSet>();
      final secondCompleter = Completer<RegionCandidateSet>();
      final refinePoints = <Offset>[];
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (point) async => RegionCandidateSet(
          rects: const [windowRect, buttonRect],
          queryPoint: point,
          windowHwnd: 777,
          windowBounds: windowRect,
        ),
        onRefineCandidates: (point, _) {
          refinePoints.add(point);
          if (refinePoints.length == 1) return firstCompleter.future;
          if (refinePoints.length == 2) return secondCompleter.future;
          return Future.value(setOf(const [windowRect, groupRect, buttonRect]));
        },
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 40,
        settleSteps: 4,
      );
      await tester.pump(const Duration(milliseconds: 150));
      await pumpRealAsync(tester, maxSteps: 6);
      expect(refinePoints, hasLength(1), reason: '首次精化已进入在途状态');

      // 步骤 A：在 buttonRect（220..360 × 200..244）内微移约 18px（<24px 且 >16px），
      // 不离开选框、不递增 epoch；在途期间绝不并发发第二个 refine。
      const microPoint = Offset(298, 224);
      await tester.pump(const Duration(milliseconds: 40));
      pointerHover(microPoint, const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 120));
      await pumpRealAsync(tester, maxSteps: 8);
      expect(refinePoints, hasLength(1), reason: '同一选框内微移期间不得并发发起第二次精化');

      firstCompleter.complete(setOf(const [windowRect, groupRect, buttonRect]));
      await pumpRealAsync(
        tester,
        done: () => refinePoints.length >= 2,
        maxSteps: 40,
      );
      expect(
        refinePoints,
        hasLength(2),
        reason: '首次精化完成后必须按 _lastQueryPhysical 触发一次尾随补查',
      );
      expect((refinePoints[1] - microPoint).distance, lessThan(1));

      // 步骤 B：第二次精化在途时再在 buttonRect 内移动 >24px（仍在选框内），
      // 旧锚点结果返回后不得把选框拽回旧点，且应针对最新位置尾随补查。
      const farPoint = Offset(342, 236); // 距 microPoint ~46px，仍在 buttonRect 内
      await tester.pump(const Duration(milliseconds: 40));
      pointerHover(farPoint, const Duration(seconds: 35));
      await tester.pump(const Duration(milliseconds: 120));
      await pumpRealAsync(tester, maxSteps: 8);
      expect(refinePoints, hasLength(2), reason: '第二次在途期间同样不并发重发');

      secondCompleter.complete(
        setOf(const [windowRect, groupRect, buttonRect]),
      );
      await pumpRealAsync(
        tester,
        done: () => refinePoints.length >= 3,
        maxSteps: 40,
      );
      expect(refinePoints, hasLength(3), reason: '偏离旧锚点 >24px 完成后应尾随补查最新点');
      expect((refinePoints[2] - farPoint).distance, lessThan(1));
    });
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

  testWidgets('内联文字确认后即使桌面静止不再产生新帧，快捷键拦截也会在限时内恢复且 A/Enter 立即可用', (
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

    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    clickAt(const Offset(440, 420), const Duration(seconds: 20));
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(const Key('inline-text-input')).evaluate().isNotEmpty,
      maxSteps: 20,
    );
    await tester.enterText(find.byKey(const Key('inline-text-input')), 'ok');
    await tester.pump();

    // 模拟真实桌面：按下 Enter 提交文字后画面静止，不再有任何 pointer/key 事件。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byKey(const Key('inline-text-input')), findsNothing);

    // 只推进真实时钟让 Timer 触发，但不 pump 任何新帧：必须靠非帧回调恢复原生拦截。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pump();

    Future<bool?> sendNativeKey(String key) async {
      Object? reply;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'local_transfer/screenshot_overlay_key',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('keyDown', <String, Object?>{'key': key}),
        ),
        (data) {
          reply = data == null
              ? null
              : const StandardMethodCodec().decodeEnvelope(data);
        },
      );
      await tester.pump();
      return reply is bool ? reply as bool : null;
    }

    // 工具处于 T（文字）时按一次 A 应切到箭头（工具仍激活），再按一次 A 退出到无工具。
    expect(await sendNativeKey('a'), isTrue);
    final cursorFinder = find.byKey(const Key('selection-cursor-region'));
    expect(
      tester.widget<MouseRegion>(cursorFinder).cursor,
      SystemMouseCursors.precise,
      reason: '静止桌面下 Enter 提交文字后按 A 必须被拦截为切换箭头工具，不能被 routePending 吞掉',
    );

    // 切回无工具态，模拟两次按 A 后光标恢复四向十字箭头。
    expect(await sendNativeKey('a'), isTrue);
    expect(
      tester.widget<MouseRegion>(cursorFinder).cursor,
      SystemMouseCursors.move,
    );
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

  testWidgets('文字工具（T）激活时单击立即内联输入，不触发双击完成，确认文字后再按 Enter 完成且不弹历史窗', (
    tester,
  ) async {
    final managerCalls = <MethodCall>[];
    final opened = <String>[];
    final copied = <Uint8List>[];
    final screenCaptures = <Rect>[];
    const inlineField = Key('inline-text-input');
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
    clickAt(const Offset(460, 450), const Duration(seconds: 30));
    await tester.pump();
    expect(find.byKey(inlineField), findsOneWidget);
    expect(find.textContaining('Enter 完成'), findsOneWidget);

    await tester.enterText(find.byKey(inlineField), 'hello');
    await tester.pump();
    // 点在输入框外快速连点（460+130=590 超出输入框宽度 480 范围，仍在选框内），
    // 第一次点击先提交当前文字、第二次开启新输入，绝不能触发双击完成截图。
    clickAt(
      const Offset(590, 500),
      const Duration(seconds: 30, milliseconds: 80),
    );
    await tester.pump();
    clickAt(
      const Offset(590, 500),
      const Duration(seconds: 30, milliseconds: 140),
    );
    await tester.pump();
    expect(copied, isEmpty, reason: 'T 工具下单击/双击不得误触发完成截图');

    await pumpRealAsync(
      tester,
      done: () => textItemsOf(tester).isNotEmpty,
      maxSteps: 40,
      settleSteps: 6,
    );
    // 第一段（输入了 hello）被点击外空白提交保留。
    expect(textItemsOf(tester).any((a) => a.text == 'hello'), isTrue);
    expect(textItemsOf(tester).length, lessThanOrEqualTo(2));

    // 先退出当前可能新开的空输入框（空文字确认后无新增标注），回到非输入态。
    if (find.byKey(inlineField).evaluate().isNotEmpty) {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await pumpRealAsync(
        tester,
        done: () => find.byKey(inlineField).evaluate().isEmpty,
        maxSteps: 40,
        settleSteps: 4,
      );
    }
    await pumpRealAsync(
      tester,
      done: () => !find
          .byType(EditableText)
          .evaluate()
          .any((e) => (e.widget as EditableText).focusNode.hasFocus),
      maxSteps: 40,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );

    expect(find.byKey(inlineField), findsNothing);
    expect(opened, isEmpty, reason: '完成不弹历史窗或钉图窗');
    expect(copied, hasLength(1));
    expect(screenCaptures, [const Rect.fromLTRB(300, 360, 620, 570)]);
    expect(overlayResetAfterHide(), isTrue);
    final entries = await tester.runAsync(
      () => ScreenshotLibrary(directory.path).entries(),
    );
    expect(entries, hasLength(1));
  });

  testWidgets('文字工具单击立即原位出现内联输入框（无 200ms 延迟、非模态对话框）', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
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

    expect(find.byKey(inlineField), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('输入标注文字'), findsNothing);
    final topLeft = tester.getTopLeft(
      find.byKey(const Key('inline-text-container')),
    );
    expect((topLeft.dx - 360).abs(), lessThanOrEqualTo(6));
    expect((topLeft.dy - 420).abs(), lessThanOrEqualTo(6));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isEmpty,
      maxSteps: 30,
    );
    expect(copied, isEmpty);
    expect(opened, isEmpty);
  });

  testWidgets('T 工具连续点击两处不同位置：第一处文字确认保留，第二处立即原位打开输入框且不误判双击', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 22));
    await tester.pump();
    expect(find.byKey(inlineField), findsOneWidget);
    await tester.enterText(find.byKey(inlineField), '第一段');
    await tester.pump();

    clickAt(const Offset(430, 470), const Duration(milliseconds: 22090));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () {
        final tf = find.byKey(inlineField);
        if (tf.evaluate().isEmpty) return false;
        final field = tester.widget<TextField>(tf);
        return textItemsOf(tester).any((a) => a.text == '第一段') &&
            field.controller?.text.isEmpty == true;
      },
      maxSteps: 40,
      settleSteps: 4,
    );

    expect(copied, isEmpty, reason: '连续放置文字不得触发完成截图');
    final topLeft = tester.getTopLeft(
      find.byKey(const Key('inline-text-container')),
    );
    expect((topLeft.dx - 430).abs(), lessThanOrEqualTo(6));
    expect((topLeft.dy - 470).abs(), lessThanOrEqualTo(6));

    await tester.enterText(find.byKey(inlineField), '第二段');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isEmpty,
      maxSteps: 40,
      settleSteps: 6,
    );
    expect(textItemsOf(tester).map((a) => a.text).toList(), ['第一段', '第二段']);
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

  testWidgets('单击已有文字显示选中框且不进入编辑；拖动文字改变位置并合成进 PNG', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
    const selectionBorder = Key('text-annotation-selection');
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
      setCaptureExclusion: (hwnd, excluded) => true,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    await placeText(
      tester,
      at: const Offset(360, 420),
      ts: const Duration(seconds: 40),
      content: '移动我',
    );
    expect(textItemsOf(tester).single.points.single, const Offset(60, 60));
    expect(find.byKey(selectionBorder), findsOneWidget);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    clickAt(const Offset(520, 510), const Duration(seconds: 43));
    await tester.pump();
    expect(find.byKey(selectionBorder), findsNothing);

    clickAt(const Offset(375, 431), const Duration(seconds: 45));
    await tester.pump();
    expect(find.byKey(selectionBorder), findsOneWidget);
    expect(find.byKey(inlineField), findsNothing, reason: '单击已生成文字只选中，不进入编辑');
    expect(copied, isEmpty);

    dragFromTo(
      const Offset(375, 431),
      const Offset(455, 481),
      const Duration(seconds: 47),
    );
    await tester.pump();
    final movedItem = textItemsOf(tester).single;
    expect(movedItem.points.single.dx, closeTo(140, 2));
    expect(movedItem.points.single.dy, closeTo(110, 2));
    expect(find.byKey(inlineField), findsNothing, reason: '拖动文字不得误触发原位编辑');
    expect(find.byKey(selectionBorder), findsOneWidget);

    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(1));
    final png = img.decodePng(copied.single)!;
    var oldRed = 0;
    var newRed = 0;
    for (var y = 58; y < 92; y++) {
      for (var x = 58; x < 130; x++) {
        final p = png.getPixel(x, y);
        if (p.r > 180 && p.g < 100 && p.b < 100) oldRed++;
      }
    }
    for (var y = 110; y < 148; y++) {
      for (var x = 140; x < 210; x++) {
        final p = png.getPixel(x, y);
        if (p.r > 180 && p.g < 100 && p.b < 100) newRed++;
      }
    }
    expect(oldRed, 0, reason: '旧位置不应残留红色文字像素');
    expect(newRed, greaterThan(20), reason: '新位置应合成出红色文字像素，newRed=$newRed');
  });

  testWidgets('双击已有文字进入原位编辑，Enter 确认更新原标注不新增，Esc 取消保留原文', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    await placeText(
      tester,
      at: const Offset(360, 420),
      ts: const Duration(seconds: 50),
      content: '原文',
    );
    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();

    await doubleClickAtWithBaseTime(
      tester,
      const Offset(375, 431),
      const Duration(seconds: 55),
    );
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isNotEmpty &&
          tester
                  .widget<TextField>(find.byKey(inlineField))
                  .focusNode
                  ?.hasFocus ==
              true,
      maxSteps: 40,
      settleSteps: 4,
    );
    expect(copied, isEmpty, reason: '双击已有文字绝不触发完成截图');
    expect(
      tester.widget<TextField>(find.byKey(inlineField)).controller?.text,
      '原文',
    );
    final painter = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<OverlayAnnotationPainter>()
        .single;
    expect(painter.hiddenIndices, {0});

    await tester.enterText(find.byKey(inlineField), '修改后');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isEmpty &&
          textItemsOf(tester).first.text == '修改后',
      maxSteps: 40,
      settleSteps: 4,
    );
    expect(textItemsOf(tester), hasLength(1));
    expect(textItemsOf(tester).single.points.single, const Offset(60, 60));

    // 再次双击改成别的再按 Esc：保留已确认的「修改后」。
    clickAt(const Offset(375, 431), const Duration(seconds: 56));
    await tester.pump();
    clickAt(
      const Offset(375, 431),
      const Duration(seconds: 56, milliseconds: 120),
    );
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isNotEmpty,
      maxSteps: 30,
    );
    await tester.enterText(find.byKey(inlineField), '不要这段');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(
      tester,
      done: () =>
          find.byKey(inlineField).evaluate().isEmpty &&
          textItemsOf(tester).isNotEmpty,
      maxSteps: 40,
      settleSteps: 4,
    );
    expect(textItemsOf(tester), hasLength(1));
    expect(textItemsOf(tester).single.text, '修改后');
    expect(find.byKey(const Key('selection-size-badge')), findsOneWidget);
  });

  testWidgets('选中文字后改颜色、调字号、按 Delete 删除；二次编辑删空确认也移除文字', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    await placeText(
      tester,
      at: const Offset(360, 420),
      ts: const Duration(seconds: 60),
      content: '样式',
    );
    expect(textItemsOf(tester).single.color, const Color(0xFFE53935));

    await tester.tap(find.byKey(const Key('toolbar-font-increase')));
    await tester.pump();
    expect(effectiveTextFontSize(textItemsOf(tester).single), greaterThan(18));

    final blueDot = find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).color ==
              const Color(0xFF2B7FFF) &&
          widget.constraints?.maxWidth == 14,
    );
    await tester.tap(blueDot);
    await tester.pump();
    expect(textItemsOf(tester).single.color, const Color(0xFF2B7FFF));
    expect(textItemsOf(tester).single.text, '样式');

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(textItemsOf(tester), isEmpty);
    expect(find.byKey(const Key('text-annotation-selection')), findsNothing);

    clickAt(const Offset(370, 430), const Duration(seconds: 65));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isNotEmpty,
      maxSteps: 30,
    );
    await tester.enterText(find.byKey(inlineField), '待删');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isEmpty,
      maxSteps: 30,
      settleSteps: 4,
    );
    expect(textItemsOf(tester), hasLength(1));

    await doubleClickAtWithBaseTime(
      tester,
      const Offset(382, 440),
      const Duration(seconds: 68),
    );
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isNotEmpty,
      maxSteps: 30,
    );
    await tester.enterText(find.byKey(inlineField), '');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isEmpty,
      maxSteps: 30,
      settleSteps: 4,
    );
    expect(textItemsOf(tester), isEmpty);
  });

  testWidgets('Shift+Enter 换行、IME 组合串期间 Enter/Esc 不提交不取消', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 70));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () =>
          tester
              .widget<TextField>(find.byKey(inlineField))
              .focusNode
              ?.hasFocus ==
          true,
      maxSteps: 40,
    );

    await tester.enterText(find.byKey(inlineField), '第一行');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      find.byKey(inlineField),
      findsOneWidget,
      reason: 'Shift+Enter 只换行不关闭输入框',
    );
    expect(
      tester.widget<TextField>(find.byKey(inlineField)).controller?.text,
      '第一行\n',
    );

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '第一行\nnihao',
        selection: TextSelection.collapsed(offset: 9),
        composing: TextRange(start: 4, end: 9),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(
      find.byKey(inlineField),
      findsOneWidget,
      reason: 'IME 组合串期间 Enter/Esc 交还输入法',
    );

    await tester.enterText(find.byKey(inlineField), '第一行\n你好');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isEmpty,
      maxSteps: 30,
    );
    expect(textItemsOf(tester), isEmpty);
  });

  testWidgets('内联编辑中直接点击「完成」按钮或按 Ctrl+Enter：先提交文字再抓图且不丢字', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const inlineField = Key('inline-text-input');
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
      setCaptureExclusion: (hwnd, excluded) => true,
    );
    await pumpManualSelection(tester);

    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 80));
    await tester.pump();
    expect(find.byKey(inlineField), findsOneWidget);
    await tester.enterText(find.byKey(inlineField), '别丢字');
    await tester.pump();

    await tester.tap(find.byKey(const Key('toolbar-finish')));
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(copied, hasLength(1), reason: '点完成按钮时内联输入的文字必须随截图一起提交');
    final png = img.decodePng(copied.single)!;
    var redPixels = 0;
    for (var y = 55; y < 105; y++) {
      for (var x = 56; x < 130; x++) {
        final p = png.getPixel(x, y);
        if (p.r > 180 && p.g < 100 && p.b < 100) redPixels++;
      }
    }
    expect(redPixels, greaterThan(20), reason: '完成截图 PNG 中应包含内联输入文字的像素');

    opened.clear();
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => null,
      setCaptureExclusion: (hwnd, excluded) => true,
    );
    await pumpManualSelection(tester);
    await tester.tap(find.byKey(const Key('tool-text')));
    await tester.pump();
    clickAt(const Offset(360, 420), const Duration(seconds: 85));
    await tester.pump();
    await pumpRealAsync(
      tester,
      done: () => find.byKey(inlineField).evaluate().isNotEmpty,
      maxSteps: 30,
    );
    await tester.enterText(find.byKey(inlineField), '钉住');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpRealAsync(
      tester,
      done: overlayResetAfterHide,
      maxSteps: 120,
      settleSteps: 8,
    );
    expect(opened, contains('pin'), reason: 'Ctrl+Enter 应提交文字并钉图');
  });

  testWidgets('全屏模式与窗口模式下同样支持原位输入、选中拖动与二次编辑', (tester) async {
    final opened = <String>[];
    final copied = <Uint8List>[];
    const windowBounds = Rect.fromLTRB(200, 150, 700, 520);
    mockChannels(<MethodCall>[], opened);
    await pumpOverlay(
      tester,
      screenCaptures: [],
      copied: copied,
      onRegionAt: (_) => windowBounds,
      onWindowAt: (_) => const ForeignWindow(
        hwnd: 991,
        title: '目标窗口',
        bounds: windowBounds,
        processId: 1234,
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    await placeText(
      tester,
      at: const Offset(420, 300),
      ts: const Duration(seconds: 90),
      content: '全屏字',
    );
    expect(textItemsOf(tester).single.points.single, const Offset(420, 300));
    dragFromTo(
      const Offset(430, 310),
      const Offset(500, 350),
      const Duration(seconds: 93),
    );
    await tester.pump();
    expect(textItemsOf(tester).single.points.single.dx, closeTo(490, 2));
    expect(textItemsOf(tester).single.points.single.dy, closeTo(340, 2));

    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.pump();
    clickAt(windowBounds.center, const Duration(seconds: 96));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.pump();
    await placeText(
      tester,
      at: const Offset(250, 200),
      ts: const Duration(seconds: 99),
      content: '窗口字',
    );
    expect(textItemsOf(tester).single.points.single, const Offset(50, 50));
    expect(copied, isEmpty);
  });
  group('内联与自动识别防回归补强', () {
    const inlineField = Key('inline-text-input');

    bool dispatchHardwareKey(
      LogicalKeyboardKey logical,
      PhysicalKeyboardKey physical, {
      bool down = true,
    }) {
      final KeyEvent event = down
          ? KeyDownEvent(
              physicalKey: physical,
              logicalKey: logical,
              character: null,
              timeStamp: Duration.zero,
            )
          : KeyUpEvent(
              physicalKey: physical,
              logicalKey: logical,
              timeStamp: Duration.zero,
            );
      // 测试需要在零 pump 的同一同步栈内立即判断按键是否被路由消费（验证 pending 窗口期），
      // 因此直接使用同步入口 keyMessageHandler。
      // ignore: deprecated_member_use
      return ServicesBinding.instance.keyEventManager.keyMessageHandler!(
        // ignore: deprecated_member_use
        KeyMessage([event], null),
      );
    }

    testWidgets('二次编辑中点击工具栏删除按钮：删除正在编辑的那一条且不串索引、不复活、不触发完成', (tester) async {
      for (final editFirst in [true, false]) {
        final opened = <String>[];
        final copied = <Uint8List>[];
        mockChannels(<MethodCall>[], opened);
        await pumpOverlay(
          tester,
          screenCaptures: [],
          copied: copied,
          onRegionAt: (_) => null,
          // 把完成改绑为 ctrl+d：严格区分「Enter 完成截图」与「Enter 确认文字」，
          // 删除后再按 Enter 若误完成截图或复活文字都会立刻暴露。
          overlayKeys: {CaptureAction.copy.wireName: 'ctrl+d'},
        );
        await pumpManualSelection(tester);

        await tester.tap(find.byKey(const Key('tool-text')));
        await tester.pump();
        await placeText(
          tester,
          at: const Offset(360, 420),
          ts: const Duration(seconds: 30),
          content: 'AAA',
        );
        await placeText(
          tester,
          at: const Offset(460, 480),
          ts: const Duration(seconds: 34),
          content: 'BBB',
        );
        await tester.tap(find.byKey(const Key('tool-text')));
        await tester.pump();
        expect(textItemsOf(tester).map((e) => e.text).toList(), ['AAA', 'BBB']);

        final target = editFirst
            ? const Offset(374, 428)
            : const Offset(474, 488);
        await doubleClickAtWithBaseTime(
          tester,
          target,
          const Duration(seconds: 40),
        );
        await pumpRealAsync(
          tester,
          done: () => find.byKey(inlineField).evaluate().isNotEmpty,
          maxSteps: 30,
        );
        expect(find.byKey(inlineField), findsOneWidget);
        await tester.enterText(find.byKey(inlineField), 'EDITING');
        await tester.pump();

        final deleteButton = find.byKey(const Key('toolbar-delete-text'));
        expect(deleteButton, findsOneWidget);
        await tester.tap(deleteButton);
        await pumpRealAsync(
          tester,
          done: () => find.byKey(inlineField).evaluate().isEmpty,
          maxSteps: 30,
          settleSteps: 3,
        );

        final remaining = textItemsOf(tester).map((e) => e.text).toList();
        expect(
          remaining,
          editFirst ? ['BBB'] : ['AAA'],
          reason: 'editFirst=$editFirst 删除目标文字后剩余内容必须精确',
        );
        expect(
          find.byKey(const Key('text-annotation-selection')),
          findsNothing,
        );
        expect(copied, isEmpty);

        // 删除后再按 Enter：完成键已改绑为 Ctrl+D，Enter 若未绑定会走 handled 吞掉，
        // 绝不能复活被删文字、绝不能完成截图、也不能残留内联焦点把字打进别的输入框。
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await pumpRealAsync(tester, maxSteps: 6);
        expect(
          textItemsOf(tester).map((e) => e.text).toList(),
          editFirst ? ['BBB'] : ['AAA'],
        );
        expect(copied, isEmpty);
        expect(find.byKey(const Key('selection-size-badge')), findsOneWidget);
        expect(find.byKey(inlineField), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    });

    testWidgets(
      '选中文字时若 Delete 已改绑给取消动作：Flutter 与原生 keyDown 两路均执行取消而不删文字留在截图态',
      (tester) async {
        Future<void> prepareSelectedText(
          WidgetTester tester,
          Duration base,
        ) async {
          mockChannels(<MethodCall>[], <String>[]);
          await pumpOverlay(
            tester,
            screenCaptures: [],
            copied: [],
            onRegionAt: (_) => null,
            overlayKeys: {CaptureAction.cancel.wireName: 'delete'},
          );
          await pumpManualSelection(tester);
          await tester.tap(find.byKey(const Key('tool-text')));
          await tester.pump();
          await placeText(
            tester,
            at: const Offset(360, 420),
            ts: base,
            content: '保留我',
          );
          await tester.tap(find.byKey(const Key('tool-text')));
          await tester.pump();
          clickAt(const Offset(374, 428), base + const Duration(seconds: 3));
          await pumpRealAsync(
            tester,
            done: () => find
                .byKey(const Key('text-annotation-selection'))
                .evaluate()
                .isNotEmpty,
            maxSteps: 20,
          );
          expect(
            find.byKey(const Key('text-annotation-selection')),
            findsOneWidget,
          );
        }

        // 1) Flutter 路径
        await prepareSelectedText(tester, const Duration(seconds: 50));
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await pumpRealAsync(tester, done: overlayResetAfterHide, maxSteps: 30);
        expect(
          overlayResetAfterHide(),
          isTrue,
          reason: 'Flutter Delete 改绑给取消后必须隐藏退出遮罩，而不是仅删除文字留在截图态',
        );

        // 2) 原生 keyDown 路径
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await prepareSelectedText(tester, const Duration(seconds: 60));
        final completer = Completer<void>();
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'local_transfer/screenshot_overlay_key',
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('keyDown', <String, Object?>{'key': 'delete'}),
          ),
          (_) => completer.complete(),
        );
        await completer.future;
        await pumpRealAsync(tester, done: overlayResetAfterHide, maxSteps: 30);
        expect(
          overlayResetAfterHide(),
          isTrue,
          reason: '原生 keyDown delete 改绑给取消后同样必须执行取消动作',
        );
      },
    );

    testWidgets('默认未改绑时 Delete 删除选中文字，且不进入原生拦截绑定表', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      final states = <Map<String, Object?>>[];
      messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
        if (call.method == 'setOverlayState') {
          states.add(Map<String, Object?>.from(call.arguments as Map));
        }
        return true;
      });
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        onRegionAt: (_) => null,
      );
      await pumpManualSelection(tester);
      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      await placeText(
        tester,
        at: const Offset(360, 420),
        ts: const Duration(seconds: 60),
        content: '默认删',
      );
      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      clickAt(const Offset(374, 428), const Duration(seconds: 63));
      await pumpRealAsync(
        tester,
        done: () => find
            .byKey(const Key('text-annotation-selection'))
            .evaluate()
            .isNotEmpty,
        maxSteps: 20,
      );
      final enabledKeys =
          states.lastWhere((s) => s['enabled'] == true)['keys'] as List;
      expect(enabledKeys, isNot(contains('delete')));
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await pumpRealAsync(tester, maxSteps: 6);
      expect(textItemsOf(tester), isEmpty);
    });

    testWidgets('改绑完成键后 T 工具尺寸徽标显示实际绑定标签而非写死 Enter 完成', (tester) async {
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        onRegionAt: (_) => null,
        overlayKeys: {CaptureAction.copy.wireName: 'ctrl+d'},
      );
      await pumpManualSelection(tester);
      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      expect(find.textContaining('Ctrl+D 完成'), findsOneWidget);
      expect(find.textContaining('Enter 完成'), findsNothing);
    });

    testWidgets('平移选框后清空候选栈，小幅平移几像素再滚轮也不会瞬移回旧候选位置', (tester) async {
      const buttonRect = Rect.fromLTRB(220, 200, 360, 244);
      const windowRect = Rect.fromLTRB(100, 100, 900, 700);
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: const Offset(280, 220),
        onCandidatesAt: (p) async => RegionCandidateSet(
          rects: const [windowRect, buttonRect],
          queryPoint: p,
          windowHwnd: 777,
          windowBounds: windowRect,
        ),
        onRefineCandidates: (p, _) async => RegionCandidateSet(
          rects: const [windowRect, buttonRect],
          queryPoint: p,
          windowHwnd: 777,
        ),
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      clickAt(const Offset(280, 220), const Duration(seconds: 10));
      await pumpRealAsync(
        tester,
        done: () => find.byKey(const Key('tool-arrow')).evaluate().isNotEmpty,
        maxSteps: 20,
      );
      dragFromTo(
        const Offset(280, 220),
        const Offset(288, 228),
        const Duration(seconds: 12),
      );
      await pumpRealAsync(tester, maxSteps: 6);
      expect(find.textContaining('140 × 44'), findsOneWidget);
      final posBefore = tester.getTopLeft(find.textContaining('140 × 44'));
      expect(posBefore, isNot(const Offset(226, 206)));

      final scrollPointer = TestPointer(88, PointerDeviceKind.mouse);
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.addPointer(location: const Offset(288, 228)),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.scroll(const Offset(0, 120)),
      );
      await tester.pump();
      expect(find.textContaining('800 × 600'), findsNothing);
      expect(tester.getTopLeft(find.textContaining('140 × 44')), posBefore);
    });

    testWidgets(
      '同步 FFI 内联模式：不等 setOverlayState(false) 异步返回即同步聚焦，关闭后零帧恢复快捷键与 Esc',
      (tester) async {
        final disableCompleter = Completer<void>();
        var disableRequested = false;
        mockChannels(<MethodCall>[], <String>[]);
        messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (
          call,
        ) async {
          if (call.method == 'setOverlayState' &&
              (call.arguments as Map)['enabled'] == false) {
            disableRequested = true;
            await disableCompleter.future;
          }
          return true;
        });
        addTearDown(() {
          if (!disableCompleter.isCompleted) disableCompleter.complete();
        });

        final ffiCalls = <bool>[];
        await pumpOverlay(
          tester,
          screenCaptures: [],
          copied: [],
          onRegionAt: (_) => null,
          setInlineTextModeFn: (enabled, rootHwnd) {
            ffiCalls.add(enabled);
            return true;
          },
        );
        await pumpManualSelection(tester);

        await tester.tap(find.byKey(const Key('tool-text')));
        await tester.pump();
        clickAt(const Offset(360, 420), const Duration(seconds: 70));
        await tester.pump();
        await tester.pump();

        expect(ffiCalls, isNotEmpty);
        expect(ffiCalls.first, isTrue);
        expect(find.byKey(inlineField), findsOneWidget);
        expect(disableRequested, isTrue);
        expect(disableCompleter.isCompleted, isFalse);
        final field = tester.widget<TextField>(find.byKey(inlineField));
        expect(
          field.focusNode?.hasFocus,
          isTrue,
          reason: 'FFI 同步直通下聚焦不得等待异步 setOverlayState',
        );
        final localRect = tester.getRect(find.byKey(inlineField));
        expect(localRect.left, closeTo(360 - 4, 6));

        dispatchHardwareKey(LogicalKeyboardKey.keyA, PhysicalKeyboardKey.keyA);
        dispatchHardwareKey(
          LogicalKeyboardKey.keyA,
          PhysicalKeyboardKey.keyA,
          down: false,
        );
        await tester.pump();
        expect(find.byKey(inlineField), findsOneWidget);

        disableCompleter.complete();
        await pumpRealAsync(
          tester,
          done: () => find.byKey(inlineField).evaluate().isNotEmpty,
          maxSteps: 5,
          settleSteps: 1,
        );
        await tester.enterText(find.byKey(inlineField), '首字保留');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        // 只推进真实时钟 150ms，不 pump 新帧：FFI 直通模式的开启与关闭都是同步的。
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        expect(ffiCalls.last, isFalse);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'capture-overlay-root',
          reason: '结束内联后焦点必须同步回到根节点而非停留在输入框或外层裸 scope',
        );

        // 全程零 pump：立即发送硬件 A 键，若 _textInputRoutePending 卡死会返回 false。
        final handledA = dispatchHardwareKey(
          LogicalKeyboardKey.keyA,
          PhysicalKeyboardKey.keyA,
        );
        dispatchHardwareKey(
          LogicalKeyboardKey.keyA,
          PhysicalKeyboardKey.keyA,
          down: false,
        );
        expect(handledA, isTrue, reason: '关闭内联后零帧立即按 A 必须被根焦点接住');
        await tester.pump();
        expect(
          textItemsOf(tester).single.text,
          '首字保留',
          reason: '提交的文字在下一帧渲染时合成进标注层',
        );
        expect(
          tester
              .widget<MouseRegion>(
                find.byKey(const Key('selection-cursor-region')),
              )
              .cursor,
          SystemMouseCursors.precise,
          reason: '按 A 已切到箭头工具，选框光标恢复十字准星',
        );

        // 切回文字工具 T 并开内联
        await tester.tap(find.byKey(const Key('tool-text')));
        await tester.pump();
        clickAt(const Offset(440, 440), const Duration(seconds: 74));
        await tester.pump();
        expect(find.byKey(inlineField), findsOneWidget);

        final handledEsc1 = dispatchHardwareKey(
          LogicalKeyboardKey.escape,
          PhysicalKeyboardKey.escape,
        );
        dispatchHardwareKey(
          LogicalKeyboardKey.escape,
          PhysicalKeyboardKey.escape,
          down: false,
        );
        expect(handledEsc1, isTrue);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'capture-overlay-root',
          reason: '第一次 Esc 关闭内联后焦点已同步回根节点（无需 pump 帧）',
        );

        final handledEsc2 = dispatchHardwareKey(
          LogicalKeyboardKey.escape,
          PhysicalKeyboardKey.escape,
        );
        dispatchHardwareKey(
          LogicalKeyboardKey.escape,
          PhysicalKeyboardKey.escape,
          down: false,
        );
        expect(handledEsc2, isTrue);
        expect(ffiCalls.last, isFalse);

        await pumpRealAsync(tester, done: overlayResetAfterHide, maxSteps: 40);
        expect(overlayResetAfterHide(), isTrue);
      },
    );

    testWidgets(
      '非 FFI 回退内联 pending 窗口期：改绑 cancel 为 q 时按 q 不误杀整张截图，字面 Esc 仍可退出',
      (tester) async {
        final disableCompleter = Completer<void>();
        var disableRequested = false;
        mockChannels(<MethodCall>[], <String>[]);
        messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (
          call,
        ) async {
          if (call.method == 'setOverlayState' &&
              (call.arguments as Map)['enabled'] == false) {
            disableRequested = true;
            await disableCompleter.future;
          }
          return true;
        });
        addTearDown(() {
          if (!disableCompleter.isCompleted) disableCompleter.complete();
        });

        await pumpOverlay(
          tester,
          screenCaptures: [],
          copied: [],
          onRegionAt: (_) => null,
          overlayKeys: {CaptureAction.cancel.wireName: 'q'},
          // 不注入 setInlineTextModeFn：测试进程无 FFI 导出符号 -> 走回退模式
        );
        await pumpManualSelection(tester);

        await tester.tap(find.byKey(const Key('tool-text')));
        await tester.pump();
        clickAt(const Offset(360, 420), const Duration(seconds: 80));
        await tester.pump();
        await pumpRealAsync(tester, done: () => disableRequested, maxSteps: 20);
        disableCompleter.complete();
        await pumpRealAsync(
          tester,
          done: () =>
              tester
                  .widget<TextField>(find.byKey(inlineField))
                  .focusNode
                  ?.hasFocus ==
              true,
          maxSteps: 30,
        );

        // 挂起恢复拦截的 setOverlayState(enabled:true)，并冻结时钟推进防止 400ms 兜底提前触发：
        // 只通过同步 HardwareKeyboard.handleKeyEvent 在 enableCompleter 完成前发送按键。
        final enableCompleter = Completer<void>();
        var enableRequested = false;
        messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (
          call,
        ) async {
          if (call.method == 'setOverlayState') {
            if ((call.arguments as Map)['enabled'] == true) {
              enableRequested = true;
              await enableCompleter.future;
            }
            return true;
          }
          return true;
        });
        addTearDown(() {
          if (!enableCompleter.isCompleted) enableCompleter.complete();
        });

        await tester.enterText(find.byKey(inlineField), '内容');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await pumpRealAsync(tester, done: () => enableRequested, maxSteps: 20);
        expect(find.byKey(inlineField), findsNothing);
        expect(enableCompleter.isCompleted, isFalse);

        final handledQ = dispatchHardwareKey(
          LogicalKeyboardKey.keyQ,
          PhysicalKeyboardKey.keyQ,
        );
        dispatchHardwareKey(
          LogicalKeyboardKey.keyQ,
          PhysicalKeyboardKey.keyQ,
          down: false,
        );
        expect(handledQ, isFalse, reason: 'pending 窗口期改绑的 q 必须被忽略，不得执行取消截图');
        await tester.pump();
        expect(find.byKey(const Key('selection-size-badge')), findsOneWidget);
        expect(overlayResetAfterHide(), isFalse);

        final handledEsc = dispatchHardwareKey(
          LogicalKeyboardKey.escape,
          PhysicalKeyboardKey.escape,
        );
        dispatchHardwareKey(
          LogicalKeyboardKey.escape,
          PhysicalKeyboardKey.escape,
          down: false,
        );
        expect(handledEsc, isTrue, reason: 'pending 窗口期字面 Esc 必须立即生效');
        await pumpRealAsync(tester, done: overlayResetAfterHide, maxSteps: 30);
        expect(overlayResetAfterHide(), isTrue);
        enableCompleter.complete();
      },
    );

    testWidgets('精化结果自动把未锁定选框收敛到精准按钮，已锁定后迟到精化不抢选框但仍可滚轮切层级', (tester) async {
      const buttonRect = Rect.fromLTRB(220, 200, 360, 244); // 140×44
      const groupRect = Rect.fromLTRB(200, 180, 420, 300); // 220×120
      const windowRect = Rect.fromLTRB(100, 100, 900, 700); // 800×600
      const anchor = Offset(280, 220);

      Future<void> pumpCase(
        WidgetTester tester, {
        required bool lockBeforeRefine,
      }) async {
        final completer = Completer<RegionCandidateSet>();
        mockChannels(<MethodCall>[], <String>[]);
        await pumpOverlay(
          tester,
          screenCaptures: [],
          copied: [],
          initialCursor: anchor,
          onCandidatesAt: (p) async => RegionCandidateSet(
            rects: const [windowRect],
            queryPoint: p,
            windowHwnd: 777,
            windowBounds: windowRect,
          ),
          onRefineCandidates: (p, _) => completer.future,
        );
        await pumpRealAsync(
          tester,
          done: () => find.textContaining('800 × 600').evaluate().isNotEmpty,
          maxSteps: 40,
        );
        await tester.pump(const Duration(milliseconds: 120));
        await pumpRealAsync(tester, maxSteps: 6);

        if (lockBeforeRefine) {
          clickAt(anchor, const Duration(seconds: 10));
          await pumpRealAsync(tester, maxSteps: 6);
          expect(find.byKey(const Key('tool-arrow')), findsOneWidget);
        }

        if (!completer.isCompleted) {
          completer.complete(
            RegionCandidateSet(
              rects: const [windowRect, groupRect, buttonRect],
              queryPoint: anchor,
              windowHwnd: 777,
              preferredIndex: 2,
            ),
          );
        }
        await pumpRealAsync(tester, maxSteps: 10);
      }

      // 1) 未锁定且未手动切层级：自动收敛到 140×44
      await pumpCase(tester, lockBeforeRefine: false);
      expect(find.textContaining('140 × 44'), findsOneWidget);
      expect(find.textContaining('800 × 600'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      // 2) 精化返回前已锁定 800×600：迟到精化绝不改选框；滚轮可切到新补入的层级
      await pumpCase(tester, lockBeforeRefine: true);
      expect(find.textContaining('800 × 600'), findsOneWidget);
      expect(find.textContaining('140 × 44'), findsNothing);

      final scrollPointer = TestPointer(99, PointerDeviceKind.mouse);
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.addPointer(location: anchor),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.scroll(const Offset(0, -120)),
      );
      await tester.pump();
      expect(find.textContaining('220 × 120'), findsOneWidget);
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.scroll(const Offset(0, -120)),
      );
      await tester.pump();
      expect(find.textContaining('140 × 44'), findsOneWidget);
    });

    testWidgets('用户在快路径高亮后立即锁定（精化尚在途），精化返回后锁定选框不动且滚轮层级已就绪', (tester) async {
      const buttonRect = Rect.fromLTRB(220, 200, 360, 244);
      const groupRect = Rect.fromLTRB(200, 180, 420, 300);
      const windowRect = Rect.fromLTRB(100, 100, 900, 700);
      const anchor = Offset(280, 220);

      final completer = Completer<RegionCandidateSet>();
      var refineCalls = 0;
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (p) async => RegionCandidateSet(
          rects: const [windowRect, buttonRect],
          queryPoint: p,
          windowHwnd: 777,
          windowBounds: windowRect,
        ),
        onRefineCandidates: (p, _) {
          refineCalls++;
          return completer.future;
        },
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      // 在精化返回前立刻锁定按钮
      clickAt(anchor, const Duration(seconds: 10));
      await pumpRealAsync(tester, maxSteps: 6);
      expect(find.byKey(const Key('tool-arrow')), findsOneWidget);

      completer.complete(
        RegionCandidateSet(
          rects: const [windowRect, groupRect, buttonRect],
          queryPoint: anchor,
          windowHwnd: 777,
          preferredIndex: 1,
        ),
      );
      await pumpRealAsync(tester, maxSteps: 10);
      expect(
        find.textContaining('140 × 44'),
        findsOneWidget,
        reason: '锁定选框不能被精化改动',
      );
      expect(find.textContaining('滚轮切层级'), findsOneWidget);

      final scrollPointer = TestPointer(102, PointerDeviceKind.mouse);
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.addPointer(location: anchor),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.scroll(const Offset(0, 120)),
      );
      await tester.pump();
      expect(find.textContaining('220 × 120'), findsOneWidget);
      expect(refineCalls, greaterThanOrEqualTo(0));
    });

    testWidgets('用户滚轮手动切到父层后，迟到精化不抢占手动切过的选框', (tester) async {
      const buttonRect = Rect.fromLTRB(220, 200, 360, 244);
      const groupRect = Rect.fromLTRB(200, 180, 420, 300);
      const windowRect = Rect.fromLTRB(100, 100, 900, 700);
      const anchor = Offset(280, 220);

      final completer = Completer<RegionCandidateSet>();
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        initialCursor: anchor,
        onCandidatesAt: (p) async => RegionCandidateSet(
          rects: const [windowRect, buttonRect],
          queryPoint: p,
          windowHwnd: 777,
          windowBounds: windowRect,
        ),
        onRefineCandidates: (p, _) => completer.future,
      );
      await pumpRealAsync(
        tester,
        done: () => find.textContaining('140 × 44').evaluate().isNotEmpty,
        maxSteps: 30,
      );
      await tester.pump(const Duration(milliseconds: 120));
      await pumpRealAsync(tester, maxSteps: 4);

      final scrollPointer = TestPointer(101, PointerDeviceKind.mouse);
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.addPointer(location: anchor),
      );
      TestWidgetsFlutterBinding.instance.handlePointerEvent(
        scrollPointer.scroll(const Offset(0, 120)),
      );
      await tester.pump();
      expect(find.textContaining('800 × 600'), findsOneWidget);

      completer.complete(
        RegionCandidateSet(
          rects: const [windowRect, groupRect, buttonRect],
          queryPoint: anchor,
          windowHwnd: 777,
          preferredIndex: 2,
        ),
      );
      await pumpRealAsync(tester, maxSteps: 10);
      expect(
        find.textContaining('800 × 600'),
        findsOneWidget,
        reason: '用户手动切过的层级不被迟到精化覆盖',
      );
      expect(find.textContaining('140 × 44'), findsNothing);
    });
  });

  group('内联文字原生 FFI 回退、原生 keyDown 分发与 IMM 组合串保护', () {
    const inlineField = Key('inline-text-input');

    Future<void> sendNativeKeyDown(WidgetTester tester, String key) async {
      final completer = Completer<ByteData?>();
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'local_transfer/screenshot_overlay_key',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('keyDown', <String, Object?>{'key': key}),
        ),
        completer.complete,
      );
      final reply = await completer.future;
      if (reply != null) {
        // 解码回包确保原生处理函数已完整执行且无平台异常。
        StandardMethodCodec().decodeEnvelope(reply);
      }
    }

    testWidgets('注入的 setInlineTextModeFn 返回 false（原生拒绝句柄）时回退异步关拦截后再聚焦', (
      tester,
    ) async {
      mockChannels(<MethodCall>[], <String>[]);
      final overlayStateEnabled = <bool>[];
      messenger.setMockMethodCallHandler(nativeOverlayKeyChannel, (call) async {
        if (call.method == 'setOverlayState') {
          overlayStateEnabled.add((call.arguments as Map)['enabled'] == true);
        }
        return true;
      });
      final calls = <(bool, int)>[];
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        onRegionAt: (_) => null,
        setInlineTextModeFn: (enabled, rootHwnd) {
          calls.add((enabled, rootHwnd));
          return false;
        },
      );
      await pumpManualSelection(tester);

      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      clickAt(const Offset(360, 420), const Duration(seconds: 90));
      await tester.pump();
      expect(calls, isNotEmpty);
      expect(calls.first.$1, isTrue, reason: '开启内联时必须先尝试 FFI 同步直通');

      await pumpRealAsync(
        tester,
        done: () =>
            tester
                .widget<TextField>(find.byKey(inlineField))
                .focusNode
                ?.hasFocus ==
            true,
        maxSteps: 40,
      );
      await tester.enterText(find.byKey(inlineField), '回退可用');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await pumpRealAsync(
        tester,
        done: () =>
            find.byKey(inlineField).evaluate().isEmpty &&
            textItemsOf(tester).isNotEmpty,
        maxSteps: 40,
        settleSteps: 4,
      );
      expect(textItemsOf(tester).single.text, '回退可用');
      expect(overlayResetAfterHide(), isFalse, reason: '确认文字不得退出截图遮罩');
      final firstDisable = overlayStateEnabled.indexOf(false);
      final firstEnableAfterDisable = firstDisable >= 0
          ? overlayStateEnabled.indexOf(true, firstDisable + 1)
          : -1;
      expect(
        firstDisable,
        greaterThanOrEqualTo(0),
        reason: '非 FFI 回退聚焦前须先异步关闭原生拦截',
      );
      expect(
        firstEnableAfterDisable,
        greaterThan(firstDisable),
        reason: '非 FFI 回退退出内联后必须等 setOverlayState(enabled:true) 恢复原生拦截',
      );
    });

    testWidgets('原生 keyDown 在内联态分发 shift+enter 换行、enter 提交文字且不退出遮罩', (
      tester,
    ) async {
      mockChannels(<MethodCall>[], <String>[]);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        onRegionAt: (_) => null,
        setInlineTextModeFn: (enabled, rootHwnd) => true,
      );
      await pumpManualSelection(tester);

      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      clickAt(const Offset(360, 420), const Duration(seconds: 95));
      await tester.pump();
      expect(find.byKey(inlineField), findsOneWidget);
      await tester.enterText(find.byKey(inlineField), '第一行');
      await tester.pump();

      await sendNativeKeyDown(tester, 'shift+enter');
      await tester.pump();
      expect(
        find.byKey(inlineField),
        findsOneWidget,
        reason: '原生 shift+enter 只换行不关闭输入框',
      );
      expect(
        tester.widget<TextField>(find.byKey(inlineField)).controller?.text,
        '第一行\n',
      );

      await tester.enterText(find.byKey(inlineField), '第一行\n第二行');
      await tester.pump();
      await sendNativeKeyDown(tester, 'enter');
      await pumpRealAsync(
        tester,
        done: () => find.byKey(inlineField).evaluate().isEmpty,
        maxSteps: 30,
        settleSteps: 3,
      );
      expect(textItemsOf(tester), hasLength(1));
      expect(textItemsOf(tester).single.text, '第一行\n第二行');
      expect(
        overlayResetAfterHide(),
        isFalse,
        reason: '原生 enter 只确认本条文字，绝不触发完成截图或关闭遮罩',
      );
    });

    testWidgets('原生 keyDown ctrl+enter（含 ctrl+shift+enter）提交内联文字并立即钉图', (
      tester,
    ) async {
      final opened = <String>[];
      mockChannels(<MethodCall>[], opened);
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        onRegionAt: (_) => null,
        setCaptureExclusion: (hwnd, excluded) => true,
        setInlineTextModeFn: (enabled, rootHwnd) => true,
      );
      await pumpManualSelection(tester);

      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      clickAt(const Offset(360, 420), const Duration(seconds: 100));
      await tester.pump();
      expect(find.byKey(inlineField), findsOneWidget);
      await tester.enterText(find.byKey(inlineField), '原生钉图');
      await tester.pump();

      await sendNativeKeyDown(tester, 'ctrl+enter');
      await pumpRealAsync(
        tester,
        done: () => overlayResetAfterHide() && opened.contains('pin'),
        maxSteps: 120,
        settleSteps: 6,
      );
      expect(opened, contains('pin'), reason: '原生 ctrl+enter 提交文字并打开钉图窗口');

      // 第二轮验证 ctrl+shift+enter 不被吞成无动作。
      await pumpOverlay(
        tester,
        screenCaptures: [],
        copied: [],
        onRegionAt: (_) => null,
        setCaptureExclusion: (hwnd, excluded) => true,
        setInlineTextModeFn: (enabled, rootHwnd) => true,
      );
      await pumpManualSelection(tester);
      await tester.tap(find.byKey(const Key('tool-text')));
      await tester.pump();
      clickAt(const Offset(360, 420), const Duration(seconds: 120));
      await tester.pump();
      await tester.enterText(find.byKey(inlineField), '组合钉图');
      await tester.pump();
      opened.clear();

      await sendNativeKeyDown(tester, 'ctrl+shift+enter');
      await pumpRealAsync(
        tester,
        done: () => overlayResetAfterHide() && opened.contains('pin'),
        maxSteps: 120,
        settleSteps: 6,
      );
      expect(opened, contains('pin'), reason: 'ctrl+shift+enter 也不得吞键无动作');
    });

    testWidgets(
      '原生 IMM 组合串非空（Flutter composing 尚未同步）时硬件 Enter/Esc 与原生 keyDown 均不误触',
      (tester) async {
        mockChannels(<MethodCall>[], <String>[]);
        var nativeComposing = false;
        await pumpOverlay(
          tester,
          screenCaptures: [],
          copied: [],
          onRegionAt: (_) => null,
          setInlineTextModeFn: (enabled, rootHwnd) => true,
          isNativeImeComposingFn: () => nativeComposing,
        );
        await pumpManualSelection(tester);

        await tester.tap(find.byKey(const Key('tool-text')));
        await tester.pump();
        clickAt(const Offset(360, 420), const Duration(seconds: 130));
        await tester.pump();
        expect(find.byKey(inlineField), findsOneWidget);
        await tester.enterText(find.byKey(inlineField), '拼音中');
        await tester.pump();

        nativeComposing = true;
        // Flutter composing 为空，但原生 IMM 报告组合串非空。
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await sendNativeKeyDown(tester, 'enter');
        await tester.pump();
        await sendNativeKeyDown(tester, 'ctrl+enter');
        await pumpRealAsync(tester, maxSteps: 10);
        expect(
          find.byKey(inlineField),
          findsOneWidget,
          reason: 'IMM 组合串期间 Enter/Esc/Ctrl+Enter 必须交还输入法，不得提交或退出',
        );
        expect(textItemsOf(tester), isEmpty);
        expect(overlayResetAfterHide(), isFalse);

        nativeComposing = false;
        await sendNativeKeyDown(tester, 'enter');
        await pumpRealAsync(
          tester,
          done: () => find.byKey(inlineField).evaluate().isEmpty,
          maxSteps: 30,
          settleSteps: 3,
        );
        expect(textItemsOf(tester), hasLength(1));
        expect(textItemsOf(tester).single.text, '拼音中');
        expect(overlayResetAfterHide(), isFalse);
      },
    );
  });
}
