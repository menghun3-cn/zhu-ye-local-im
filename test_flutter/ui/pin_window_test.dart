import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/screenshot/screenshot_window.dart';
import 'package:local_transfer/ui/screenshot/windows/pin_window.dart';

const _manager = MethodChannel('window_manager');
const _windows = MethodChannel('mixin.one/desktop_multi_window');
const _multiChannels = MethodChannel('mixin.one/desktop_multi_window/channels');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late PinStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('local-transfer-pin-');
    store = PinStore(directory.path);
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
  });

  void clearManagerMocks(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _manager,
      null,
    );
  }

  for (final close in ['Esc', '悬停关闭', '右键关闭', '系统关闭']) {
    testWidgets('钉图按原图物理像素显示，$close 只移除当前钉图', (tester) async {
      addTearDown(() {
        clearManagerMocks(tester);
        return tester.pumpWidget(const SizedBox.shrink());
      });
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_manager, (call) async {
        calls.add(call);
        if (call.method == 'getBounds') {
          return {'x': 200.0, 'y': 150.0, 'width': 478.0, 'height': 378.0};
        }
        if (call.method == 'getId') return 1;
        return false;
      });
      Future<void> waitFor(String method) async {
        for (var attempt = 0; attempt < 150; attempt++) {
          await tester.pump();
          if (calls.any((call) => call.method == method)) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        fail('等待 $method 超时，已调用 ${calls.map((call) => call.method)}');
      }

      tester.view.devicePixelRatio = 1.25;
      addTearDown(tester.view.resetDevicePixelRatio);
      final legacy = close == 'Esc';
      final width = legacy ? 548 : 478;
      final height = legacy ? 490 : 378;
      final png = img.encodePng(img.Image(width: width, height: height));
      await tester.runAsync(() async {
        final pin = await store.add(png: png, id: 'target');
        if (!legacy) {
          await store.update(
            pin.copyWith(x: 240, y: 160, width: 478, height: 378),
          );
        }
        await tester.pumpWidget(
          MaterialApp(
            home: PinWindow(
              args: ScreenshotWindowArgs(
                kind: ScreenshotWindowKind.pin,
                pinPath: directory.path,
                pinId: pin.id,
              ),
            ),
          ),
        );
      });
      await waitFor('show');
      await tester.runAsync(
        () => PinStore(directory.path).add(png: png, id: 'other'),
      );
      await tester.pumpAndSettle();
      final size = calls
          .where((call) => call.method == 'setBounds')
          .map((call) => call.arguments as Map)
          .firstWhere((args) => args.containsKey('width'));
      final scale = size['devicePixelRatio'] as double;
      expect(size['width'] * scale, closeTo(width, 0.01));
      expect(size['height'] * scale, closeTo(height, 0.01));
      if (!legacy) {
        expect(size['x'] * scale, closeTo(240, 0.01));
        expect(size['y'] * scale, closeTo(160, 0.01));
      }
      expect(calls.map((call) => call.method), contains('setAsFrameless'));
      expect(find.byIcon(Icons.close), findsNothing);
      final borderFinder = find.byKey(const Key('pin-identification-border'));
      expect(borderFinder, findsOneWidget);
      expect(
        find.descendant(of: borderFinder, matching: find.byType(CustomPaint)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: borderFinder,
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.color != null,
          ),
        ),
        findsNothing,
        reason: '边框绝不能带底色蒙层',
      );
      switch (close) {
        case 'Esc':
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        case '悬停关闭':
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: const Offset(30, 30));
          addTearDown(mouse.removePointer);
          await tester.pump();
          await tester.tap(find.byIcon(Icons.close));
        case '右键关闭':
          await tester.tapAt(const Offset(50, 50), buttons: kSecondaryButton);
          await tester.pumpAndSettle();
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
        case '系统关闭':
          await messenger.handlePlatformMessage(
            _manager.name,
            _manager.codec.encodeMethodCall(
              const MethodCall('onEvent', {'eventName': 'close'}),
            ),
            (_) {},
          );
      }
      await waitFor('close');
      await tester.runAsync(() async {
        final pins = await PinStore(directory.path).pins();
        expect(pins.map((pin) => pin.id), ['other']);
        expect(await File('${directory.path}/target.png').exists(), isFalse);
      });
      expect(calls.map((call) => call.method), isNot(contains('destroy')));
    });
  }

  testWidgets('钉图图片读取完成前收到系统关闭不会抛异常或卡住关闭状态', (tester) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_manager, (call) async {
      calls.add(call);
      if (call.method == 'getId') return 1;
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_manager, null));

    final png = img.encodePng(img.Image(width: 64, height: 48));
    await tester.runAsync(() async {
      await store.add(png: png, id: 'loading-pin');
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: 'loading-pin',
            ),
          ),
        ),
      );
    });
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    for (var attempt = 0; attempt < 50; attempt++) {
      await tester.pump();
      if (calls.any((call) => call.method == 'close')) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(tester.takeException(), isNull);
    expect(calls.map((call) => call.method), contains('close'));
    expect(calls.map((call) => call.method), isNot(contains('show')));
    await tester.runAsync(() async {
      final remaining = await PinStore(directory.path).pins();
      expect(remaining.map((pin) => pin.id), isNot(contains('loading-pin')));
    });
  });

  testWidgets('钉图识别边框只画边缘，真实渲染后图片内部像素保持原色不被蒙层遮挡', (tester) async {
    addTearDown(() => messenger.setMockMethodCallHandler(_manager, null));
    messenger.setMockMethodCallHandler(_manager, (call) async {
      if (call.method == 'getId') return 1;
      return false;
    });
    tester.view.devicePixelRatio = 1.25;
    tester.view.physicalSize = const Size(250, 187.5);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final source = img.Image(width: 200, height: 150)
      ..clear(img.ColorRgba8(42, 139, 102, 255));
    final png = Uint8List.fromList(img.encodePng(source));
    final captureKey = GlobalKey();
    await tester.runAsync(() async {
      await store.add(
        png: png,
        id: 'opaque-pin',
        x: 0,
        y: 0,
        width: 200,
        height: 150,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: captureKey,
            child: PinWindow(
              args: ScreenshotWindowArgs(
                kind: ScreenshotWindowKind.pin,
                pinPath: directory.path,
                pinId: 'opaque-pin',
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (find.byType(RawImage).evaluate().isNotEmpty) break;
      }
      await tester.pump(const Duration(milliseconds: 50));
      final boundary =
          captureKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final pixelRatio = tester.view.devicePixelRatio;
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      image.dispose();
      final stride = image.width;
      Uint8List pixelAt(int x, int y) {
        final offset = (y * stride + x) * 4;
        return bytes.buffer.asUint8List(offset, 4);
      }

      for (final p in [
        [100, 75],
        [20, 20],
        [180, 130],
        [10, 75],
      ]) {
        final pixel = pixelAt(p[0], p[1]);
        expect(pixel[3], 255, reason: '位置 $p 不应被半透明层覆盖');
        expect(
          (pixel[0] - 42).abs() +
              (pixel[1] - 139).abs() +
              (pixel[2] - 102).abs(),
          lessThanOrEqualTo(3),
          reason:
              '钉图内部 (${p[0]},${p[1]}) 必须保持原图绿色，实际 RGB=${pixel[0]},${pixel[1]},${pixel[2]}',
        );
      }
      // 边缘像素应为识别蓝框（外 1px 深色 + 内 2px 蓝色）。${image.width}x${image.height} edge0..7=${[for (var x = 0; x < 8; x++) pixelAt(x, 75).sublist(0, 3).join(',')].join(' | ')}');
      // 边缘像素应为识别蓝框：物理 x=0 深色、x=1~2 纯蓝（B=255）、x>=3 原图绿。
      final outerPx = pixelAt(0, 75);
      expect(outerPx[0], lessThan(30));
      expect(outerPx[2], lessThan(90));
      for (final bx in [1, 2]) {
        final bluePx = pixelAt(bx, 75);
        expect(bluePx[2], greaterThan(240), reason: 'x=$bx 应为纯蓝识别框');
        expect(bluePx[2] - bluePx[0], greaterThan(150));
      }
      final innerAfterBorder = pixelAt(3, 75);
      expect(
        (innerAfterBorder[0] - 42).abs() +
            (innerAfterBorder[1] - 139).abs() +
            (innerAfterBorder[2] - 102).abs(),
        lessThanOrEqualTo(3),
        reason: 'x=3 起必须完全是原图绿色像素',
      );
    });
  });

  testWidgets('钉图加载途中收到 Alt+F4 会删除记录且后续初始化不再重新显示窗口', (tester) async {
    final calls = <MethodCall>[];
    final blockFrameless = Completer<void>();
    final reachedFrameless = Completer<void>();
    messenger.setMockMethodCallHandler(_manager, (call) async {
      calls.add(call);
      if (call.method == 'setAsFrameless') {
        if (!reachedFrameless.isCompleted) reachedFrameless.complete();
        await blockFrameless.future;
      }
      if (call.method == 'getId') return 1;
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_manager, null));

    final png = img.encodePng(img.Image(width: 64, height: 48));
    await tester.runAsync(() async {
      await store.add(png: png, id: 'race-pin');
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: 'race-pin',
            ),
          ),
        ),
      );
    });

    for (
      var attempt = 0;
      attempt < 100 && !reachedFrameless.isCompleted;
      attempt++
    ) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(reachedFrameless.isCompleted, isTrue);

    await messenger.handlePlatformMessage(
      _manager.name,
      _manager.codec.encodeMethodCall(
        const MethodCall('onEvent', {'eventName': 'close'}),
      ),
      (_) {},
    );
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.pump();
      if (calls.any((call) => call.method == 'close')) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(calls.map((call) => call.method), contains('close'));

    blockFrameless.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(calls.map((call) => call.method), isNot(contains('show')));
    await tester.runAsync(() async {
      final remaining = await PinStore(directory.path).pins();
      expect(remaining.map((pin) => pin.id), isNot(contains('race-pin')));
    });
  });

  testWidgets('钉图先设置稳定标题并在 show 后恢复置顶，旧版逻辑像素记录按 DPR 迁移', (tester) async {
    final methodCalls = <MethodCall>[];
    addTearDown(() => clearManagerMocks(tester));
    messenger.setMockMethodCallHandler(_manager, (call) async {
      methodCalls.add(call);
      if (call.method == 'getBounds') {
        return {'x': 100.0, 'y': 80.0, 'width': 200.0, 'height': 100.0};
      }
      if (call.method == 'getId') return 0;
      if (call.method == 'isAlwaysOnTop') return true;
      return false;
    });

    // 手工写入旧版（无 v 字段、逻辑像素）pins.json。
    final png = img.encodePng(img.Image(width: 200, height: 100));
    await tester.runAsync(() async {
      await File('${directory.path}/legacy.png').writeAsBytes(png);
      await File('${directory.path}/pins.json').writeAsString(
        '[{"id":"legacy","file":"legacy.png","at":"2026-12-01T00:00:00Z",'
        '"x":80,"y":64,"w":160,"h":80,"top":true}]',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            devicePixelRatio: 1.25,
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: 'legacy',
            ),
          ),
        ),
      );
    });
    for (var i = 0; i < 150; i++) {
      await tester.pump();
      if (methodCalls.any(
        (c) =>
            c.method == 'setAlwaysOnTop' &&
            methodCalls.any((b) => b.method == 'show'),
      )) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    final methods = methodCalls.map((c) => c.method).toList();
    expect(methods, contains('setTitle'));
    expect(methods.indexOf('setTitle'), lessThan(methods.indexOf('setBounds')));
    expect(
      methods.lastIndexOf('setAlwaysOnTop'),
      greaterThan(methods.lastIndexOf('show')),
    );
    final bounds = methodCalls
        .where((c) => c.method == 'setBounds')
        .map((c) => c.arguments as Map)
        .firstWhere((m) => m.containsKey('width'));
    final dpr = bounds['devicePixelRatio'] as double;
    // 逻辑 x=80, y=64, w=160, h=80 在 1.25 DPR 下迁移为物理 100, 80, 200, 100。
    expect((bounds['x'] as num) * dpr, closeTo(100, 0.01));
    expect((bounds['y'] as num) * dpr, closeTo(80, 0.01));
    expect((bounds['width'] as num) * dpr, closeTo(200, 0.01));
    expect((bounds['height'] as num) * dpr, closeTo(100, 0.01));

    await tester.runAsync(() async {
      final migrated = await PinStore(directory.path).pins();
      expect(migrated.single.physical, isTrue);
      expect(migrated.single.width, closeTo(200, 0.01));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('编辑器标注替换钉图 PNG 后，钉图重新获焦时刷新为新图', (tester) async {
    addTearDown(() {
      clearManagerMocks(tester);
      return tester.pumpWidget(const SizedBox.shrink());
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      if (call.method == 'getBounds') {
        return {'x': 10.0, 'y': 10.0, 'width': 40.0, 'height': 30.0};
      }
      if (call.method == 'getId') return 0;
      return false;
    });
    final red = img.encodePng(img.Image(width: 40, height: 30));
    final blueImg = img.Image(width: 40, height: 30)
      ..clear(img.ColorRgba8(0, 80, 220, 255));
    final blue = img.encodePng(blueImg);
    late PinRecord pin;
    await tester.runAsync(() async {
      pin = await store.add(
        png: red,
        id: 'edit-refresh',
        x: 10,
        y: 10,
        width: 40,
        height: 30,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: pin.id,
            ),
          ),
        ),
      );
    });
    for (var i = 0; i < 80; i++) {
      await tester.pump();
      if (find.byType(RawImage).evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(find.byType(RawImage), findsOneWidget);

    final initialImage = tester.widget<RawImage>(find.byType(RawImage)).image;
    await tester.runAsync(() async {
      await PinStore(directory.path).replacePng(pin, blue);
    });
    await messenger.handlePlatformMessage(
      _manager.name,
      _manager.codec.encodeMethodCall(
        const MethodCall('onEvent', {'eventName': 'focus'}),
      ),
      (_) {},
    );
    for (var i = 0; i < 80; i++) {
      await tester.pump();
      final current = tester.widget<RawImage>(find.byType(RawImage)).image;
      if (current != null && !identical(current, initialImage)) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    final rawImage = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(identical(rawImage, initialImage), isFalse, reason: '获焦后应加载新图片');
    final data = await tester.runAsync(
      () => rawImage.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    final pixel = data!.buffer.asUint8List(0, 4);
    expect(pixel[2], greaterThan(180), reason: '获焦后应显示编辑后的蓝色新图');
    expect(pixel[0], lessThan(30));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('钉图调用原生无边框不可缩放窗口配置且不调用会返回 HTNOWHERE 的 setResizable(false)', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    final nativeWindowCalls = <MethodCall>[];
    const nativeWindowChannel = MethodChannel(
      'local_transfer/screenshot_overlay_key',
    );
    messenger.setMockMethodCallHandler(_manager, (call) async {
      calls.add(call);
      if (call.method == 'getId') return 321;
      if (call.method == 'getBounds') {
        return {'x': 100.0, 'y': 80.0, 'width': 200.0, 'height': 120.0};
      }
      return false;
    });
    messenger.setMockMethodCallHandler(nativeWindowChannel, (call) async {
      nativeWindowCalls.add(call);
      return true;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(nativeWindowChannel, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    final png = img.encodePng(img.Image(width: 200, height: 120));
    await tester.runAsync(() async {
      final pin = await store.add(png: png, id: 'native-frame-pin');
      await store.update(pin.copyWith(x: 100, y: 80, width: 200, height: 120));
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: pin.id,
            ),
          ),
        ),
      );
    });
    for (var i = 0; i < 100; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      if (nativeWindowCalls.any(
        (c) => c.method == 'configureNonResizableWindow',
      )) {
        break;
      }
    }
    expect(
      nativeWindowCalls.any((c) => c.method == 'configureNonResizableWindow'),
      isTrue,
    );
    expect(
      calls.where(
        (c) =>
            c.method == 'setResizable' && c.arguments['isResizable'] == false,
      ),
      isEmpty,
      reason: 'window_manager 0.5.2 在 setResizable(false) 时对 WM_NCHITTEST 返回 HTNOWHERE',
    );
  });

  testWidgets('钉图 onWindowMoved 后触发 180ms 防抖原生尺寸校准，保持物理尺寸不被跨屏 DPI 缩放', (
    tester,
  ) async {
    final nativeCalls = <MethodCall>[];
    const nativeWindowChannel = MethodChannel(
      'local_transfer/screenshot_overlay_key',
    );
    messenger.setMockMethodCallHandler(_manager, (call) async {
      if (call.method == 'getId') return 321;
      if (call.method == 'getBounds') {
        return {'x': 100.0, 'y': 80.0, 'width': 200.0, 'height': 120.0};
      }
      return false;
    });
    messenger.setMockMethodCallHandler(nativeWindowChannel, (call) async {
      nativeCalls.add(call);
      return true;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(nativeWindowChannel, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    final png = img.encodePng(img.Image(width: 200, height: 120));
    await tester.runAsync(() async {
      final pin = await store.add(png: png, id: 'dpi-pin');
      await store.update(pin.copyWith(x: 100, y: 80, width: 200, height: 120));
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: pin.id,
            ),
          ),
        ),
      );
    });
    for (var i = 0; i < 80; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      if (nativeCalls.isNotEmpty) break;
    }
    final beforeMoveCount = nativeCalls
        .where((c) => c.method == 'configureNonResizableWindow')
        .length;
    expect(beforeMoveCount, greaterThan(0));

    // 模拟移动结束后触发 onWindowMoved 事件。
    await messenger.handlePlatformMessage(
      _manager.name,
      _manager.codec.encodeMethodCall(
        const MethodCall('onEvent', {'eventName': 'moved'}),
      ),
      (_) {},
    );
    // 推进 widget 测试的假时钟以触发 180ms 防抖 Timer。
    await tester.pump(const Duration(milliseconds: 250));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 350)),
    );
    await tester.pump();
    final afterMoveCount = nativeCalls
        .where((c) => c.method == 'configureNonResizableWindow')
        .length;
    expect(
      afterMoveCount,
      greaterThan(beforeMoveCount),
      reason: 'onWindowMoved 后必须经过防抖再次锁定物理窗口尺寸',
    );
  });

  testWidgets('钉图在 show 前已完成图片挂载和首帧渲染，且尺寸位置在 show 前已就绪', (tester) async {
    final calls = <MethodCall>[];
    var rawImageMountedAtShow = false;
    var persistentFrameCount = 0;
    void onPersistentFrame(Duration _) {
      if (find.byType(RawImage).evaluate().isNotEmpty) persistentFrameCount++;
    }

    WidgetsBinding.instance.addPersistentFrameCallback(onPersistentFrame);
    addTearDown(() => persistentFrameCount = -1);
    messenger.setMockMethodCallHandler(_manager, (call) async {
      calls.add(call);
      if (call.method == 'show') {
        rawImageMountedAtShow = find.byType(RawImage).evaluate().isNotEmpty;
      }
      if (call.method == 'getBounds') {
        return {'x': 120.0, 'y': 90.0, 'width': 240.0, 'height': 150.0};
      }
      if (call.method == 'getId') return 1;
      return false;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    final png = img.encodePng(img.Image(width: 240, height: 150));
    await tester.runAsync(() async {
      final pin = await store.add(
        png: png,
        id: 'ready-first-frame',
        x: 120,
        y: 90,
        width: 240,
        height: 150,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: pin.id,
            ),
          ),
        ),
      );
    });
    for (var i = 0; i < 150; i++) {
      await tester.pump();
      if (calls.any((c) => c.method == 'show')) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }

    final methods = calls.map((c) => c.method).toList();
    expect(methods, contains('show'));
    expect(
      rawImageMountedAtShow,
      isTrue,
      reason: '调用 show() 时图片必须已经挂载到 widget 树，不能先 show 再 setState 出图',
    );
    expect(
      persistentFrameCount,
      greaterThan(0),
      reason: '调用 show() 前必须已经完成至少一帧含图片的渲染，避免窗口先亮空帧',
    );
    final boundsIndex = methods.indexOf('setBounds');
    final showIndex = methods.indexOf('show');
    expect(boundsIndex, isNonNegative);
    expect(boundsIndex, lessThan(showIndex));
  });

  testWidgets('PinWindow 挂载不覆盖 main 注册的 pinShown 探活 handler', (tester) async {
    addTearDown(() async {
      clearManagerMocks(tester);
      messenger.setMockMethodCallHandler(_windows, null);
      // 不覆盖 _multiChannels 入站分发器；仅 mock 出站调用在下方完成，测试后恢复 null 由框架处理。
      await tester.pumpWidget(const SizedBox.shrink());
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      if (call.method == 'getId') return 0;
      return false;
    });
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getWindowDefinition') {
        return {
          'windowId': 'pin-handler-keep',
          'windowArgument': const ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.pin,
          ).encode(),
        };
      }
      return null;
    });
    // mock 出站 registerMethodHandler，入站仍走插件真实 handler 分发。
    messenger.setMockMethodCallHandler(_multiChannels, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(_multiChannels, null));

    await tester.runAsync(() async {
      // 与 main() 启动子引擎时一致：先注册 pinShownReady，再挂载 PinWindow。
      registerScreenshotWindowPing(
        pinShownReady: () => isPinWindowShownReadyInCurrentEngine,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final png = img.encodePng(img.Image(width: 40, height: 30));
      await store.add(png: png, id: 'pin-handler-keep');
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: 'pin-handler-keep',
            ),
          ),
        ),
      );
      for (var i = 0; i < 100; i++) {
        await tester.pump();
        if (isPinWindowShownReadyInCurrentEngine) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(isPinWindowShownReadyInCurrentEngine, isTrue);

    Object? pinShownReply;
    await messenger.handlePlatformMessage(
      _multiChannels.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('methodCall', {
          'channel': 'mixin.one/window_controller/pin-handler-keep',
          'method': 'pinShown',
          'arguments': null,
        }),
      ),
      (data) => pinShownReply = data,
    );
    expect(pinShownReply, isNotNull);
    final decoded = const StandardMethodCodec().decodeEnvelope(
      pinShownReply! as ByteData,
    );
    expect(
      decoded,
      isTrue,
      reason: 'PinWindow 挂载后 pinShown handler 必须仍在且汇报已显示',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(isPinWindowShownReadyInCurrentEngine, isFalse);
  });

  testWidgets('收到 activate 或 historyChanged 时通过图片刷新回调更新钉图内容', (tester) async {
    addTearDown(() async {
      clearManagerMocks(tester);
      messenger.setMockMethodCallHandler(_windows, null);
      messenger.setMockMethodCallHandler(_multiChannels, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      if (call.method == 'getId') return 0;
      return false;
    });
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getWindowDefinition') {
        return {
          'windowId': 'pin-refresh-chan',
          'windowArgument': const ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.pin,
          ).encode(),
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_multiChannels, (call) async => null);

    final redPng = Uint8List.fromList(
      img.encodePng(
        img.Image(width: 40, height: 30)
          ..clear(img.ColorRgba8(220, 20, 20, 255)),
      ),
    );
    final bluePng = Uint8List.fromList(
      img.encodePng(
        img.Image(width: 40, height: 30)
          ..clear(img.ColorRgba8(20, 40, 220, 255)),
      ),
    );
    final greenPng = Uint8List.fromList(
      img.encodePng(
        img.Image(width: 40, height: 30)
          ..clear(img.ColorRgba8(20, 200, 40, 255)),
      ),
    );
    late PinRecord pin;
    await tester.runAsync(() async {
      pin = await store.add(
        png: redPng,
        id: 'pin-refresh-chan',
        x: 0,
        y: 0,
        width: 40,
        height: 30,
      );
      registerScreenshotWindowPing();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: pin.id,
            ),
          ),
        ),
      );
    });
    Future<void> waitUntilImageColor(int channelIndex, String label) async {
      for (var i = 0; i < 100; i++) {
        await tester.pump();
        if (find.byType(RawImage).evaluate().isNotEmpty) {
          final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
          final data = await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          );
          final pixel = data!.buffer.asUint8List(0, 4);
          if (pixel[channelIndex] > 170) return;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      fail('等待钉图刷新到目标颜色超时：$label');
    }

    await waitUntilImageColor(0, '初始红色');

    Future<Object?> invokePinMethod(String method) async {
      Object? reply;
      await messenger.handlePlatformMessage(
        _multiChannels.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('methodCall', {
            'channel': 'mixin.one/window_controller/pin-refresh-chan',
            'method': method,
            'arguments': null,
          }),
        ),
        (data) => reply = data,
      );
      return reply == null
          ? null
          : const StandardMethodCodec().decodeEnvelope(reply! as ByteData);
    }

    await tester.runAsync(() async {
      await PinStore(directory.path).replacePng(pin, bluePng);
    });
    expect(
      await tester.runAsync(() => invokePinMethod('historyChanged')),
      isTrue,
    );
    await waitUntilImageColor(2, 'historyChanged 刷新为蓝色');

    await tester.runAsync(() async {
      await PinStore(directory.path).replacePng(pin, greenPng);
    });
    await tester.runAsync(() => invokePinMethod('activate'));
    await waitUntilImageColor(1, 'activate 刷新为绿色');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('PNG 文件损坏无法解码时只剔除索引保留磁盘 PNG 且不显示窗口', (tester) async {
    final calls = <MethodCall>[];
    addTearDown(() async {
      clearManagerMocks(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      calls.add(call);
      if (call.method == 'getId') return 0;
      return false;
    });

    const brokenBytes = <int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
      1,
      2,
      3,
    ];
    await tester.runAsync(() async {
      await File('${directory.path}/broken.png').writeAsBytes(brokenBytes);
      await File('${directory.path}/pins.json').writeAsString(
        '[{"id":"broken","file":"broken.png","at":"2026-12-01T00:00:00Z",'
        '"x":10,"y":20,"w":40,"h":30,"top":true}]',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PinWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinPath: directory.path,
              pinId: 'broken',
            ),
          ),
        ),
      );
      for (var i = 0; i < 150; i++) {
        await tester.pump();
        if (calls.any((c) => c.method == 'close')) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });

    expect(calls.map((c) => c.method), contains('close'));
    expect(calls.map((c) => c.method), isNot(contains('show')));
    await tester.runAsync(() async {
      expect(await PinStore(directory.path).pins(), isEmpty);
      final file = File('${directory.path}/broken.png');
      expect(await file.exists(), isTrue, reason: '解码失败只剔索引，不删除用户磁盘文件');
      expect(await file.readAsBytes(), brokenBytes);
    });
    expect(tester.takeException(), isNull);
  });
}
