import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/screenshot/screenshot_window.dart';
import 'package:local_transfer/ui/screenshot/windows/history_window.dart';

const _manager = MethodChannel('window_manager');
const _windows = MethodChannel('mixin.one/desktop_multi_window');
const _multiChannels = MethodChannel('mixin.one/desktop_multi_window/channels');
const _screen = MethodChannel('dev.leanflutter.plugins/screen_retriever');

void main() {
  testWidgets('历史窗口在第二次截图完成及重新获焦时刷新缩略图', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(_screen, null);
      messenger.setMockMethodCallHandler(_windows, null);
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      if (call.method == 'getBounds') {
        return {'x': 0.0, 'y': 0.0, 'width': 640.0, 'height': 480.0};
      }
      return false;
    });
    messenger.setMockMethodCallHandler(_screen, (call) async {
      const display = {
        'id': 'primary',
        'size': {'width': 1920.0, 'height': 1080.0},
        'visiblePosition': {'dx': 0.0, 'dy': 0.0},
      };
      return switch (call.method) {
        'getPrimaryDisplay' => display,
        'getAllDisplays' => {
          'displays': [display],
        },
        'getCursorScreenPoint' => {'dx': 0.0, 'dy': 0.0},
        _ => fail(call.method),
      };
    });

    Future<void> showImages(int count) async {
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.pump();
        if (find.byType(Image).evaluate().length == count) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(find.byType(Image), findsNWidgets(count));
    }

    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'local-transfer-history-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final captures = ScreenshotLibrary(directory.path);
      final first = img.encodePng(img.Image(width: 8, height: 6));
      final second = img.encodePng(img.Image(width: 10, height: 8));
      await captures.add(png: first, width: 8, height: 6);
      await tester.pumpWidget(
        MaterialApp(
          home: HistoryWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.history,
              libraryPath: directory.path,
            ),
          ),
        ),
      );
      await showImages(1);
      for (final action in ['钉图', '标注', '复制', '保存', '删除']) {
        expect(find.byTooltip(action).hitTestable(), findsOneWidget);
      }
      final latest = await captures.add(png: second, width: 10, height: 8);
      await messenger.handlePlatformMessage(
        _windows.name,
        _windows.codec.encodeMethodCall(const MethodCall('onWindowsChanged')),
        (_) {},
      );
      await showImages(2);
      final images = tester.widgetList<Image>(find.byType(Image));
      expect((images.first.image as MemoryImage).bytes, second);
      expect((images.last.image as MemoryImage).bytes, first);

      await captures.remove(latest);
      await messenger.handlePlatformMessage(
        _manager.name,
        _manager.codec.encodeMethodCall(
          const MethodCall('onEvent', {'eventName': 'focus'}),
        ),
        (_) {},
      );
      await showImages(1);
      expect(
        (tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes,
        first,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('收到 historyChanged 不弹窗不抢焦点静默刷新，原地替换 PNG 后同一 id 也更新缩略图', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final managerCalls = <MethodCall>[];
    final windowPluginCalls = <MethodCall>[];
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(_screen, null);
      messenger.setMockMethodCallHandler(_windows, null);
      messenger.setMockMethodCallHandler(_multiChannels, null);
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      managerCalls.add(call);
      if (call.method == 'getBounds') {
        return {'x': 0.0, 'y': 0.0, 'width': 640.0, 'height': 480.0};
      }
      return false;
    });
    messenger.setMockMethodCallHandler(_screen, (call) async {
      const display = {
        'id': 'primary',
        'size': {'width': 1920.0, 'height': 1080.0},
        'visiblePosition': {'dx': 0.0, 'dy': 0.0},
      };
      return switch (call.method) {
        'getPrimaryDisplay' => display,
        'getAllDisplays' => {
          'displays': [display],
        },
        'getCursorScreenPoint' => {'dx': 0.0, 'dy': 0.0},
        _ => fail(call.method),
      };
    });
    messenger.setMockMethodCallHandler(_windows, (call) async {
      windowPluginCalls.add(call);
      if (call.method == 'getWindowDefinition') {
        return {
          'windowId': 'hist-refresh-1',
          'windowArgument': const ScreenshotWindowArgs(
            kind: ScreenshotWindowKind.history,
          ).encode(),
        };
      }
      if (call.method == 'getAllWindows') return <Object?>[];
      return null;
    });
    // 不覆盖插件自己在 _multiChannels 上注册的入站分发 handler：mock handler
    // 只会拦截出站 invokeMethod（如 registerMethodHandler），入站消息走
    // handlePlatformMessage 交给插件真实分发器，端到端验证 handler 注册与调用。
    messenger.setMockMethodCallHandler(_multiChannels, (call) async => null);

    Future<void> deliverWindowMethod(String channelId, String method) async {
      final envelope = <String, Object?>{
        'channel': 'mixin.one/window_controller/$channelId',
        'method': method,
        'arguments': null,
      };
      await messenger.handlePlatformMessage(
        _multiChannels.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('methodCall', envelope),
        ),
        (_) {},
      );
    }

    Future<void> waitForBytes(List<int> expected, int count) async {
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.pump();
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        if (images.length == count &&
            images.any(
              (w) => _bytesEqual(((w.image as MemoryImage).bytes), expected),
            )) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('等待缩略图刷新超时');
    }

    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'local-transfer-history-silent-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final library = ScreenshotLibrary(directory.path);
      final source = img.Image(width: 12, height: 10)
        ..clear(img.ColorRgba8(220, 30, 30, 255));
      final redPng = Uint8List.fromList(img.encodePng(source));
      final entry = await library.add(
        png: redPng,
        width: 12,
        height: 10,
        id: 'same-id',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: HistoryWindow(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.history,
              libraryPath: directory.path,
              pinPath: directory.path,
            ),
          ),
        ),
      );
      await waitForBytes(redPng, 1);
      // 等待 registerScreenshotWindowPing 异步注册完窗口方法 handler。
      for (var i = 0; i < 50; i++) {
        if (windowPluginCalls.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final blueSource = img.Image(width: 12, height: 10)
        ..clear(img.ColorRgba8(30, 60, 220, 255));
      final bluePng = Uint8List.fromList(img.encodePng(blueSource));
      await library.replacePng(entry, bluePng);
      final managerBefore = managerCalls.length;
      final windowsBefore = windowPluginCalls.length;

      // 投递真实 methodCall 报文（channel 为本窗口 id）。
      final envelope = <String, Object?>{
        'channel': 'mixin.one/window_controller/hist-refresh-1',
        'method': 'historyChanged',
        'arguments': null,
      };
      Object? replyEnvelope;
      await messenger.handlePlatformMessage(
        _multiChannels.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('methodCall', envelope),
        ),
        (data) => replyEnvelope = data,
      );
      expect(replyEnvelope, isNotNull);
      // 验证 handler 正常返回（非 errorEnvelope）。
      expect(
        () => const StandardMethodCodec().decodeEnvelope(
          replyEnvelope! as ByteData,
        ),
        returnsNormally,
      );

      await waitForBytes(bluePng, 1);
      // historyChanged 不得触发 window_manager.show / focus 或跨窗口 window_show。
      final laterManagerCalls = managerCalls.sublist(managerBefore);
      expect(
        laterManagerCalls.any((c) => c.method == 'show' || c.method == 'focus'),
        isFalse,
      );
      final laterWindowCalls = windowPluginCalls.sublist(windowsBefore);
      expect(
        laterWindowCalls.map((c) => c.method),
        isNot(contains('window_show')),
      );
      await deliverWindowMethod('hist-refresh-1', 'ping');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
