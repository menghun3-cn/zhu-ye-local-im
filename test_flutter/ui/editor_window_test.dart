// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/screenshot/screenshot_window.dart';
import 'package:local_transfer/ui/screenshot/windows/editor_window.dart';

const _manager = MethodChannel('window_manager');
const _screen = MethodChannel('dev.leanflutter.plugins/screen_retriever');
const _windows = MethodChannel('mixin.one/desktop_multi_window');
const _multiChannels = MethodChannel('mixin.one/desktop_multi_window/channels');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late ScreenshotLibrary library;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('local-transfer-editor-');
    library = ScreenshotLibrary(directory.path);
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (await directory.exists()) await directory.delete(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
  });

  void installManagerMock(List<MethodCall> calls, {int hwnd = 1}) {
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
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(_manager, (call) async {
      calls.add(call);
      if (call.method == 'getId') return hwnd;
      if (call.method == 'getBounds') {
        return {'x': 0.0, 'y': 0.0, 'width': 640.0, 'height': 480.0};
      }
      return false;
    });
  }

  Future<void> waitForMethod(
    WidgetTester tester,
    List<MethodCall> calls,
    String method,
  ) async {
    for (var attempt = 0; attempt < 200; attempt++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (calls.any((c) => c.method == method)) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail('等待 $method 超时，已收到：${calls.map((c) => c.method).toList()}');
  }

  testWidgets('标注编辑器取消关闭子窗口只发 close，绝不调用会退出主进程的 destroy', (tester) async {
    final calls = <MethodCall>[];
    installManagerMock(calls);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(_screen, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    late ScreenshotEntry entry;
    await tester.runAsync(() async {
      final png = img.encodePng(img.Image(width: 80, height: 60));
      entry = await library.add(
        png: png,
        width: 80,
        height: 60,
        id: 'edit-cancel',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditor(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.editor,
              libraryPath: directory.path,
              entryId: entry.id,
            ),
          ),
        ),
      );
    });
    await waitForMethod(tester, calls, 'show');
    await tester.tap(find.text('取消'));
    await waitForMethod(tester, calls, 'close');

    expect(calls.map((c) => c.method), isNot(contains('destroy')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('标注编辑器完成保存后原地替换像素并安全关闭子窗口', (tester) async {
    final calls = <MethodCall>[];
    installManagerMock(calls);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(_screen, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    late ScreenshotEntry entry;
    final originalPng = img.encodePng(
      img.Image(width: 80, height: 60)
        ..clear(img.ColorRgba8(40, 140, 100, 255)),
    );
    await tester.runAsync(() async {
      entry = await library.add(
        png: originalPng,
        width: 80,
        height: 60,
        id: 'edit-save',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditor(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.editor,
              libraryPath: directory.path,
              entryId: entry.id,
            ),
          ),
        ),
      );
    });
    await waitForMethod(tester, calls, 'show');
    final canvas = find.byType(InteractiveViewer);
    expect(canvas, findsOneWidget);
    final topLeft = tester.getTopLeft(canvas);
    await tester.dragFrom(topLeft + const Offset(30, 30), const Offset(40, 20));
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await waitForMethod(tester, calls, 'close');

    await tester.runAsync(() async {
      final updated = await library.readPng(entry);
      expect(updated, isNotNull);
      expect(updated, isNot(equals(originalPng)), reason: '完成保存应写入合成后的新像素');
      final decoded = img.decodePng(updated!);
      expect(decoded?.width, 80);
      expect(decoded?.height, 60);
    });
    expect(calls.map((c) => c.method), isNot(contains('destroy')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('标注编辑器找不到目标记录时不弹窗并安全关闭自身 HWND', (tester) async {
    final calls = <MethodCall>[];
    installManagerMock(calls);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(_screen, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditor(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.editor,
              libraryPath: directory.path,
              entryId: 'missing-entry-id',
            ),
          ),
        ),
      );
    });
    await waitForMethod(tester, calls, 'close');

    expect(calls.map((c) => c.method), isNot(contains('show')));
    expect(calls.map((c) => c.method), isNot(contains('destroy')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑钉图保存后立即通知已打开的钉图与历史窗静默刷新', (tester) async {
    resetScreenshotWindowRegistry();
    addTearDown(resetScreenshotWindowRegistry);
    final calls = <MethodCall>[];
    installManagerMock(calls);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_manager, null);
      messenger.setMockMethodCallHandler(_screen, null);
      messenger.setMockMethodCallHandler(_windows, null);
      messenger.setMockMethodCallHandler(_multiChannels, null);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    final pinNotified = <String>[];
    final historyNotified = <String>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') {
        return [
          {
            'windowId': 'pin-1',
            'windowArgument': const ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.pin,
              pinId: 'pin-edit-1',
            ).encode(),
          },
          {
            'windowId': 'hist-1',
            'windowArgument': const ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.history,
            ).encode(),
          },
        ];
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_multiChannels, (call) async {
      if (call.method != 'invokeMethod') return null;
      final args = call.arguments as Map;
      final channel = args['channel'] as String?;
      final method = args['method'] as String?;
      if (method == 'ping') return 'pong';
      if (method == 'historyChanged') {
        if (channel == 'mixin.one/window_controller/pin-1') {
          pinNotified.add(method!);
        } else if (channel == 'mixin.one/window_controller/hist-1') {
          historyNotified.add(method!);
        }
      }
      return true;
    });

    late PinRecord pin;
    final originalPng = img.encodePng(
      img.Image(width: 80, height: 60)..clear(img.ColorRgba8(30, 80, 160, 255)),
    );
    await tester.runAsync(() async {
      pin = await PinStore(directory.path)
          .add(png: originalPng, id: 'pin-edit-1');
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditor(
            args: ScreenshotWindowArgs(
              kind: ScreenshotWindowKind.editor,
              pinPath: directory.path,
              pinId: pin.id,
            ),
          ),
        ),
      );
    });
    await waitForMethod(tester, calls, 'show');
    final canvas = find.byType(InteractiveViewer);
    final topLeft = tester.getTopLeft(canvas);
    await tester.dragFrom(topLeft + const Offset(20, 20), const Offset(40, 25));
    await tester.pump();

    calls.clear();
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await waitForMethod(tester, calls, 'close');
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 50 && (pinNotified.isEmpty || historyNotified.isEmpty);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });

    expect(pinNotified, isNotEmpty, reason: '编辑钉图保存后必须立即刷新已打开的钉图窗口');
    expect(historyNotified, isNotEmpty);
    expect(calls.map((c) => c.method), isNot(contains('show')));
    expect(calls.map((c) => c.method), isNot(contains('focus')));
    expect(tester.takeException(), isNull);
  });
}
