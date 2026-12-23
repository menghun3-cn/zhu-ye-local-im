// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide TestWindow;
import 'package:local_transfer/app/app_controller.dart';
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/app.dart';
import 'package:local_transfer/ui/controller_scope.dart';
import 'package:local_transfer/ui/home_shell.dart';
import 'package:local_transfer/ui/l10n/generated/app_localizations.dart';
import 'package:local_transfer/ui/pages/my_page.dart';
import 'package:local_transfer/ui/pages/screenshot_page.dart';
import 'package:local_transfer/ui/screenshot/screenshot_service.dart';
import 'package:local_transfer/ui/screenshot/screenshot_window.dart';
import 'package:local_transfer/ui/seams.dart';
import 'package:local_transfer/ui/update_check.dart';

import '../support/ui_harness.dart';

const _windows = MethodChannel('mixin.one/desktop_multi_window');
const _windowChannels = MethodChannel(
  'mixin.one/desktop_multi_window/channels',
);
const _hotkeys = MethodChannel('local_transfer/screenshot_hotkey');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    ScreenshotPage.resetApplyLockForTesting();
    ScreenshotService.resetSetLockForTesting();
  });

  tearDown(() async {
    screenshotService = null;
    ScreenshotPage.resetApplyLockForTesting();
    ScreenshotService.resetSetLockForTesting();
    resetScreenshotWindowRegistry();
    messenger.setMockMethodCallHandler(_windows, null);
    messenger.setMockMethodCallHandler(_windowChannels, null);
    messenger.setMockMethodCallHandler(_hotkeys, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      null,
    );
  });

  Future<void> dispatchHotkey(WidgetTester tester) async {
    await messenger.handlePlatformMessage(
      _hotkeys.name,
      _hotkeys.codec.encodeMethodCall(const MethodCall('capture')),
      (_) {},
    );
    await tester.pump();
  }

  List<String> trackCreatedWindows() {
    final created = <String>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') {
        return [
          {'windowId': 'main', 'windowArgument': ''},
        ];
      }
      expect(call.method, 'createWindow');
      created.add(jsonDecode(call.arguments['arguments'])['t'] as String);
      return 'capture';
    });
    return created;
  }

  Future<ScriptedHostShell> startApp(
    WidgetTester tester, {
    ProfileStore? store,
  }) async {
    ScriptedUpdateChecker.install(UpdateCheck.unreachable);
    final host = ScriptedHostShell();
    final seams = PlatformSeams(
      store: store ?? MemoryProfileStore(),
      profilePath: null,
      messageStore: MemoryMessageStore(),
      messagePath: null,
      beacon: MemoryBeaconHub().a,
      clipboard: MemorySystemClipboard(),
      platform: DevicePlatform.windows,
      defaultIncomingDirectory: null,
      hostShell: host,
      controlsWindow: true,
      screenshotLibraryPath: 'history',
    );
    await tester.runAsync(
      () => tester.pumpWidget(LocalTransferApp(seams: seams)),
    );
    await pumpUntil(tester, () => screenshotService != null);
    expect(find.byType(HomeShell), findsOneWidget);
    return host;
  }

  testWidgets('主应用启动时检测默认快捷键冲突并提示更改路径', (tester) async {
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.arguments == null) return true;
      expect(call.arguments, [6, 0x41]);
      return false;
    });
    final host = await startApp(tester);
    await pumpUntil(tester, () => host.screenshotEnabledRequests.isNotEmpty);
    expect(host.screenshotEnabledRequests, [true]);
    expect(
      find.textContaining('Ctrl+Shift+A 不可用，请在「我的 → 截图」中更改'),
      findsOneWidget,
    );
    await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
  });

  testWidgets('注册结果晚于主窗口关闭时停止同步托盘状态', (tester) async {
    final registration = Completer<bool>();
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.arguments == null) return true;
      return registration.future;
    });
    final host = await startApp(tester);
    expect(host.screenshotEnabledRequests, isEmpty);
    await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
    expect(screenshotService, isNull);
    registration.complete(true);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(host.screenshotEnabledRequests, isEmpty);
  });

  testWidgets('主窗口空参数、无关窗口和损坏参数不阻断截图，重复呼出复用遮罩', (tester) async {
    final windows = <String, String>{
      'main': '',
      'foreign': 'plain text',
      'invalid': '{"t":"capture","lib":42}',
      'other': '{"t":"history"}',
    };
    final shown = <String>[];
    var created = 0;
    messenger.setMockMethodCallHandler(_hotkeys, (call) async => true);
    messenger.setMockMethodCallHandler(_windows, (call) async {
      switch (call.method) {
        case 'getAllWindows':
          return [
            for (final entry in windows.entries)
              {'windowId': entry.key, 'windowArgument': entry.value},
          ];
        case 'createWindow':
          created++;
          final id = 'capture-$created';
          windows[id] = call.arguments['arguments'] as String;
          return id;
        case 'window_show':
          shown.add(call.arguments['windowId'] as String);
          return null;
        default:
          fail(call.method);
      }
    });
    final service = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: 'pins',
    ))!;
    service.captureKeys = {'full': 'f8'};
    messenger.setMockMethodCallHandler(_windowChannels, (call) async {
      final targetChannel = call.arguments['channel'] as String;
      final alive = windows.keys.any(
        (id) => targetChannel == 'mixin.one/window_controller/$id',
      );
      if (!alive) {
        throw PlatformException(code: 'CHANNEL_UNREGISTERED');
      }
      return 'pong';
    });
    await service.openCapture();
    expect(jsonDecode(windows['capture-1']!), {
      't': 'capture',
      'lib': 'history',
      'pins': 'pins',
      'keys': {'full': 'f8'},
    });
    await service.openCapture();
    expect(created, 1);
    expect(shown.last, 'capture-1');
    windows.remove('capture-1');
    await service.openCapture();
    expect(created, 2);
    await service.dispose();
  });

  testWidgets('getAll 残留已关闭的僵尸窗口时跳过复用并新建截图窗口', (tester) async {
    final createdIds = <String>[];
    messenger.setMockMethodCallHandler(_windows, (call) async {
      switch (call.method) {
        case 'getAllWindows':
          return [
            {'windowId': 'dead-capture', 'windowArgument': '{"t":"capture"}'},
            {'windowId': 'main', 'windowArgument': ''},
          ];
        case 'createWindow':
          final id = 'live-capture-${createdIds.length + 1}';
          createdIds.add(id);
          return id;
        case 'window_show':
          fail('不能对僵尸窗口调用 show：${call.arguments}');
        default:
          fail('意外调用 ${call.method}');
      }
    });
    var livenessChecks = 0;
    final controller = await openScreenshotWindow(
      ScreenshotWindowKind.capture,
      isAlive: (candidate) async {
        livenessChecks++;
        return candidate.windowId != 'dead-capture';
      },
    );
    expect(livenessChecks, 1);
    expect(controller.windowId, 'live-capture-1');
    expect(createdIds, ['live-capture-1']);
  });

  testWidgets('Windows 遮罩初始化任务栏后才隐藏图标，Esc 只隐藏常驻遮罩而不销毁窗口', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (
      call,
    ) async {
      calls.add(call.method);
      return false;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: screenshotWindowRoot(
          const ScreenshotWindowArgs(kind: ScreenshotWindowKind.capture),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      calls,
      containsAllInOrder([
        'waitUntilReadyToShow',
        'setSkipTaskbar',
        'show',
        'focus',
      ]),
    );
    await tester.dragFrom(const Offset(40, 220), const Offset(150, 120));
    await tester.pump();
    final copy = find.widgetWithText(FilledButton, '完成');
    expect(tester.widget<FilledButton>(copy).onPressed, isNotNull);
    final press = await tester.startGesture(tester.getCenter(copy));
    await tester.pump();
    expect(
      tester.widget<FilledButton>(copy).onPressed,
      isNotNull,
      reason: '点击工具栏不能清掉刚框选的区域',
    );
    await press.cancel();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(calls, contains('hide'));
    expect(calls, isNot(contains('close')));
    expect(calls, isNot(contains('destroy')));
  }, skip: !Platform.isWindows);

  testWidgets('我的 → 截图，录入 Ctrl+Shift+F、保存、恢复默认', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    final checkedBindings = <Object?>[];
    final setBindings = <Object?>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'check') {
        checkedBindings.add(call.arguments);
      } else if (call.method == 'set') {
        setBindings.add(call.arguments);
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);
    await tester.tap(find.text('Ctrl+Shift+A'));
    await tester.pump();
    expect(find.text('按下组合键…'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpUntil(
      tester,
      () =>
          device.controller.screenshotHotkey == 'ctrl+shift+f' &&
          find.text('Ctrl+Shift+F').evaluate().isNotEmpty,
    );
    expect(find.text('Ctrl+Shift+F'), findsOneWidget);
    final saved = await device.store.load();
    expect((saved!['profile'] as Map)['screenshotHotkey'], 'ctrl+shift+f');
    await tester.tap(find.text('恢复默认').first);
    await pumpUntil(
      tester,
      () =>
          device.controller.screenshotHotkey == defaultScreenshotHotkey &&
          find.text('Ctrl+Shift+A').evaluate().isNotEmpty,
    );
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    expect(checkedBindings, [
      [6, 0x46],
      [6, 0x41],
    ]);
    expect(
      setBindings,
      containsAllInOrder([
        [6, 0x46],
        [6, 0x41],
      ]),
    );
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('系统拒绝新键时保留已保存的原键，原键仍能呼出截图', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    List<int>? registered;
    var rejected = 0;
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      expect(call.method, anyOf('set', 'check'));
      final binding = (call.arguments as List?)?.cast<int>();
      if (binding != null && binding.last == 0x77) {
        rejected++;
        return false;
      }
      if (call.method == 'set') registered = binding;
      return true;
    });
    final created = trackCreatedWindows();
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: device.controller.screenshotHotkey,
    );
    expect(registered, [6, 0x41]);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);
    await tester.tap(find.text('Ctrl+Shift+A'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await pumpUntil(
      tester,
      () =>
          rejected == 1 &&
          find.text(l10n.screenshotHotkeyUnavailable).evaluate().isNotEmpty,
    );
    expect(rejected, 1);
    expect(registered, [6, 0x41]);
    expect(screenshotService!.hotkeyUnavailable.value, isFalse);
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    final saved = await device.store.load();
    expect(
      (saved!['profile'] as Map)['screenshotHotkey'],
      defaultScreenshotHotkey,
    );
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsOneWidget);
    await dispatchHotkey(tester);
    expect(created, ['capture']);
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
    expect(registered, isNull);
  });
  testWidgets('启动注册默认键，收到 Windows 消息后创建遮罩，关闭后释放热键', (tester) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      calls.add(call);
      return true;
    });
    final created = trackCreatedWindows();
    final service = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    await service.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    expect(calls.single.arguments, [6, 0x41]);
    await dispatchHotkey(tester);
    expect(created, ['capture']);
    await service.syncHotkey(enabled: true, accelerator: 'ctrl+shift+f');
    expect(calls.last.arguments, [6, 0x46]);
    await service.syncHotkey(enabled: false, accelerator: 'ctrl+shift+f');
    expect(calls.last.arguments, isNull);
    await service.syncHotkey(enabled: false, accelerator: 'f24', editing: true);
    expect(calls.last.method, 'check');
    expect(calls.last.arguments, [0, 0x87]);
    await dispatchHotkey(tester);
    expect(created, ['capture']);
    await service.dispose();
  });

  testWidgets('原生通道已关闭时可安全释放，重复释放不会注销新服务的快捷键', (tester) async {
    final service = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    messenger.setMockMethodCallHandler(
      _hotkeys,
      (call) async => throw MissingPluginException(),
    );
    await service.dispose();
    var calls = 0;
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      calls++;
      return true;
    });
    await service.dispose();
    expect(
      await service.syncHotkey(
        enabled: true,
        accelerator: defaultScreenshotHotkey,
      ),
      isFalse,
    );
    expect(calls, 0);
  });

  testWidgets('启动冲突提示，组合键被占用时可手动输入并验证', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    final setCalls = <List<int>>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') {
        setCalls.add((call.arguments as List?)?.cast<int>() ?? const []);
      }
      return call.arguments == null || call.arguments[1] == 0x42;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsOneWidget);
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Ctrl+B');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '应用'))
          .onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), 'Shift ＋ Ctrl＋ B');
    await tester.pump();
    await tester.tap(find.text('应用'));
    await pumpUntil(
      tester,
      () =>
          device.controller.screenshotHotkey == 'ctrl+shift+b' &&
          find.text('Ctrl+Shift+B').evaluate().isNotEmpty &&
          setCalls.any((args) => args.length == 2 && args[1] == 0x42),
    );
    expect(device.controller.screenshotHotkey, 'ctrl+shift+b');
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsNothing);
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('切走我的页面后停止录入，避免其他窗口输入改掉截图键', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    messenger.setMockMethodCallHandler(_hotkeys, (call) async => true);
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);
    await tester.tap(find.text('Ctrl+Shift+A'));
    await tester.pump();
    await openTab(tester, l10n.tabConversation, window: windowA);
    await tester.sendKeyEvent(LogicalKeyboardKey.f7);
    await tester.pump();
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('并发打开同一钉图只创建一次窗口，子引擎冷启动 CHANNEL_UNREGISTERED 不误判死亡', (
    tester,
  ) async {
    screenshotWindowChannelRetryDelay = Duration.zero;
    addTearDown(() {
      screenshotWindowChannelRetryDelay = const Duration(milliseconds: 80);
    });
    final windows = <String, String>{'main': ''};
    var createCount = 0;
    messenger.setMockMethodCallHandler(_windows, (call) async {
      switch (call.method) {
        case 'getAllWindows':
          return [
            for (final entry in windows.entries)
              {'windowId': entry.key, 'windowArgument': entry.value},
          ];
        case 'createWindow':
          createCount++;
          final id = 'pin-window-$createCount';
          windows[id] = call.arguments['arguments'] as String;
          return id;
        case 'window_show':
          return null;
      }
      fail('意外调用 ${call.method}');
    });
    var ready = false;
    var pingAttempts = 0;
    messenger.setMockMethodCallHandler(_windowChannels, (call) async {
      if (call.method != 'invokeMethod') return null;
      pingAttempts++;
      if (!ready && pingAttempts < 3) {
        throw PlatformException(code: 'CHANNEL_UNREGISTERED');
      }
      ready = true;
      return 'pong';
    });

    final results = await tester.runAsync(() {
      final first = openScreenshotWindow(
        ScreenshotWindowKind.pin,
        pinPath: 'pins',
        pinId: 'p1',
      );
      final second = openScreenshotWindow(
        ScreenshotWindowKind.pin,
        pinPath: 'pins',
        pinId: 'p1',
      );
      return Future.wait([first, second]);
    });
    final controllers = results!;
    expect(createCount, 1);
    expect(controllers[0].windowId, controllers[1].windowId);

    // 已存在的窗口在冷启动注册 handler 期间前 2 次返回 CHANNEL_UNREGISTERED，
    // 第 3 次返回 pong，必须被判定为存活复用，而不是新建第二个钉图。
    ready = false;
    pingAttempts = 0;
    await tester.runAsync(
      () => openScreenshotWindow(
        ScreenshotWindowKind.pin,
        pinPath: 'pins',
        pinId: 'p1',
      ),
    );
    expect(createCount, 1);
    expect(pingAttempts, greaterThanOrEqualTo(3));
  });

  testWidgets('getAll 里早已关闭残留的旧窗口收到 CHANNEL_UNREGISTERED 立即判死不重试', (
    tester,
  ) async {
    var pings = 0;
    messenger.setMockMethodCallHandler(_windows, (call) async {
      if (call.method == 'getAllWindows') {
        return [
          {
            'windowId': 'stale-pin',
            'windowArgument': '{"t":"pin","pin":"stale"}',
          },
        ];
      }
      if (call.method == 'createWindow') return 'fresh-pin';
      if (call.method == 'window_show') return null;
      return null;
    });
    messenger.setMockMethodCallHandler(_windowChannels, (call) async {
      pings++;
      throw PlatformException(code: 'CHANNEL_UNREGISTERED');
    });
    final result = await tester.runAsync(
      () => openScreenshotWindow(ScreenshotWindowKind.pin, pinId: 'stale'),
    );
    expect(pings, 1);
    expect(result!.windowId, 'fresh-pin');
  });

  testWidgets('旧服务实例晚到 dispose 不会注销新服务实例的热键与回调', (tester) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      calls.add(call);
      return true;
    });
    final oldService = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    final newService = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    await oldService.dispose();
    expect(calls.where((c) => c.method == 'set'), isEmpty);

    await newService.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    expect(calls.last.method, 'set');
    expect(calls.last.arguments, [6, 0x41]);
    await newService.dispose();
    expect(calls.last.method, 'set');
    expect(calls.last.arguments, isNull);
  });

  testWidgets('过期改键请求返回 superseded 且不弹占用冲突提示', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    final slow = Completer<bool>();
    final received = <Object?>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      received.add(call.arguments);
      if (call.arguments is List && (call.arguments as List).last == 0x77) {
        return slow.future;
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    try {
      // 第一次输入被占用的 F8（慢响应未完成），紧接着改输入可用的 F9 成功。
      await tester.tap(find.text('手动输入'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'F8');
      await tester.pump();
      final applyButton = find.widgetWithText(FilledButton, '应用');
      await tester.tap(applyButton);
      await tester.pump();
      await tester.tap(find.text('手动输入'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'F9');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '应用'));
      await pumpUntil(tester, () => device.controller.screenshotHotkey == 'f9');
      expect(device.controller.screenshotHotkey, 'f9');
    } finally {
      // 无论前面断言是否失败都释放慢请求，避免残留未完成的异步链。
      if (!slow.isCompleted) slow.complete(false);
    }
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsNothing);
    expect(device.controller.screenshotHotkey, 'f9');
    await shutdown(tester, [device]);
  });

  testWidgets('持久化失败时全局快捷键回滚内存与系统注册且不保存坏配置', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    final bindings = <Object?>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      bindings.add(call.arguments);
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    store.failWrites = true;
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+G');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await pumpUntil(
      tester,
      () => find.text('保存配置失败，未更改截图快捷键').evaluate().isNotEmpty,
    );

    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    // 失败提示页面上不允许残留“已被占用”文案冒充写盘错误。
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsNothing);
    final saved = await store.load();
    expect(
      (saved?['profile'] as Map?)?['screenshotHotkey'],
      defaultScreenshotHotkey,
    );
    expect(saved.toString(), isNot(contains('ctrl+shift+g')));
    // 只发生了试注册 check，从未正式 set 成 ctrl+shift+g。
    expect(bindings, isNot(contains([6, 0x47])));
    await shutdown(tester, [device]);
  });

  testWidgets('截图内快捷键拒绝改绑到标注与撤销保留键并提示冲突', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    messenger.setMockMethodCallHandler(_hotkeys, (call) async => true);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    Future<void> recordRejectedChord({
      List<LogicalKeyboardKey>? modifiers,
      required LogicalKeyboardKey key,
      required String reason,
    }) async {
      await tester.tap(find.text('Q').first);
      await tester.pump();
      expect(find.text('按下组合键…'), findsOneWidget);
      for (final modifier in modifiers ?? const <LogicalKeyboardKey>[]) {
        await tester.sendKeyDownEvent(modifier);
      }
      await tester.sendKeyEvent(key);
      for (final modifier
          in (modifiers ?? const <LogicalKeyboardKey>[]).reversed) {
        await tester.sendKeyUpEvent(modifier);
      }
      await pumpUntil(
        tester,
        () => find.text('该组合键不可用于截图快捷键').evaluate().isNotEmpty,
      );
      expect(find.text('按下组合键…'), findsNothing, reason: '$reason 拒绝后应退出录入态');
      expect(
        find.text(l10n.screenshotHotkeyUnavailable),
        findsNothing,
        reason: '$reason 属于禁用组合而非系统占用，不得提示被占用文案',
      );
      expect(
        device.controller.screenshotCaptureKeys[CaptureAction.region],
        'q',
      );
      expect(
        device.controller.screenshotCaptureKeyWire['region'],
        isNot('ctrl+z'),
      );
      // 等当前 toast 退场后再测下一组按键，避免旧 toast 残留造成假阳性。
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('该组合键不可用于截图快捷键'), findsNothing);
    }

    // 框选区域默认是 Q，标注/撤销保留键与系统保留组合必须全部拒绝。
    await recordRejectedChord(key: LogicalKeyboardKey.keyA, reason: 'A 标注保留键');
    await recordRejectedChord(
      modifiers: [LogicalKeyboardKey.controlLeft],
      key: LogicalKeyboardKey.keyZ,
      reason: 'Ctrl+Z 撤销保留键',
    );
    await recordRejectedChord(
      modifiers: [LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.altLeft],
      key: LogicalKeyboardKey.tab,
      reason: 'Shift+Alt+Tab 系统切窗反向',
    );
    await recordRejectedChord(
      modifiers: [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft],
      key: LogicalKeyboardKey.escape,
      reason: 'Ctrl+Alt+Escape 系统菜单组合',
    );
    await recordRejectedChord(
      modifiers: [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft],
      key: LogicalKeyboardKey.space,
      reason: 'Ctrl+Alt+Space 窗口系统菜单',
    );
    await shutdown(tester, [device]);
  });

  testWidgets('截图内快捷键持久化失败时抛错并回滚内存与磁盘，不假报保存成功', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    await shutdown(tester, [device]);

    final device2 = await startUiDevice(
      tester,
      MemoryBeaconHub().b,
      'Bob',
      profileStore: store,
    );
    await tester.runAsync(() async {
      final controller = device2.controller;
      expect(controller.screenshotCaptureKeys[CaptureAction.region], 'q');
      store.failWrites = true;
      await expectLater(
        controller.setScreenshotCaptureKey(CaptureAction.region, 'z'),
        throwsA(isA<Exception>()),
      );
      expect(controller.screenshotCaptureKeys[CaptureAction.region], 'q');
      final saved = await store.load();
      final captureKeys = (saved?['profile'] as Map?)?['captureKeys'] as Map?;
      expect(captureKeys?['region'], isNot('z'));
      store.failWrites = false;
      await controller.setScreenshotCaptureKey(CaptureAction.region, 'z');
      expect(controller.screenshotCaptureKeys[CaptureAction.region], 'z');
      final savedOk = await store.load();
      expect(
        ((savedOk?['profile'] as Map?)?['captureKeys'] as Map?)?['region'],
        'z',
      );
    });
    await shutdown(tester, [device2]);
  });
  testWidgets('手动输入与录入拒绝 Win 组合、Alt+F4、裸 Shift+字母，保留原快捷键', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    final nativeCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      nativeCalls.add(call);
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    // 1. 手动输入：Win+D、Alt+F4、Shift+A 均禁用「应用」按钮，不发原生请求。
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    for (final bad in ['Win+D', 'Alt+F4', 'Shift+A', 'Ctrl+Alt+F4']) {
      await tester.enterText(find.byType(TextField), bad);
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '应用'))
            .onPressed,
        isNull,
        reason: bad,
      );
    }
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(nativeCalls, isEmpty);

    // 2. 录入框按下 Win+D：明确提示不可绑定、退出录制、不改配置。
    await tester.tap(find.text('Ctrl+Shift+A'));
    await tester.pump();
    expect(find.text('按下组合键…'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(find.text('按下组合键…'), findsNothing);
    expect(find.text('该组合键不可用于截图快捷键'), findsOneWidget);
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    expect(nativeCalls, isEmpty);

    // 3. 截图内快捷键按下 Win+Q / Alt+F4 同样拒绝并退出录制。
    await tester.tap(find.text('Q').first);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await pumpUntil(
      tester,
      () =>
          find.text('按下组合键…').evaluate().isEmpty &&
          find.text('该组合键不可用于截图快捷键').evaluate().isNotEmpty,
    );
    expect(find.text('按下组合键…'), findsNothing);
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsNothing);
    expect(device.controller.screenshotCaptureKeys[CaptureAction.region], 'q');
    expect(nativeCalls, isEmpty);

    await shutdown(tester, [device]);
  });

  testWidgets('连续 set 请求在原生通道串行执行，后请求不会被吞且最终注册最新键', (tester) async {
    final service = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    var inFlightSet = 0;
    var maxInFlightSet = 0;
    final nativeOrder = <String>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      final binding = (call.arguments as List?)?.cast<int>();
      if (call.method == 'check') {
        nativeOrder.add('start:check:${binding.toString()}');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        nativeOrder.add('end:check:${binding.toString()}');
        return true;
      }
      expect(call.method, 'set');
      inFlightSet++;
      if (inFlightSet > maxInFlightSet) maxInFlightSet = inFlightSet;
      nativeOrder.add('start:${call.method}:${binding.toString()}');
      if (binding != null && binding.last == 0x46) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      nativeOrder.add('end:${call.method}:${binding.toString()}');
      inFlightSet--;
      return true;
    });

    final results = await tester.runAsync(() {
      final first = service.syncHotkeyDetailed(
        enabled: true,
        accelerator: 'ctrl+shift+f',
      );
      final second = service.syncHotkeyDetailed(
        enabled: true,
        accelerator: 'ctrl+shift+g',
      );
      final third = service.checkHotkeyAvailability(
        enabled: true,
        accelerator: 'ctrl+shift+h',
      );
      return Future.wait([first, second, third]);
    });

    expect(results, [
      HotkeySyncStatus.accepted,
      HotkeySyncStatus.accepted,
      HotkeySyncStatus.accepted,
    ]);
    // 两次 set 绝不并发进入原生，原生最后的 set 一定是最后的 G 请求。
    expect(maxInFlightSet, 1);
    final setStarts = nativeOrder
        .where((entry) => entry.startsWith('start:set:'))
        .toList();
    expect(setStarts, ['start:set:[6, 70]', 'start:set:[6, 71]']);
    final lastSetStart = nativeOrder.lastIndexOf('start:set:[6, 71]');
    final lastSetEnd = nativeOrder.lastIndexOf('end:set:[6, 71]');
    expect(lastSetEnd, greaterThan(lastSetStart));
    expect(service.hotkeyUnavailable.value, isFalse);
    await tester.runAsync(() => service.dispose());
  });

  testWidgets('开关截图持久化失败时回滚开关状态并保持抛错', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    await shutdown(tester, [device]);

    final device2 = await startUiDevice(
      tester,
      MemoryBeaconHub().b,
      'Bob',
      profileStore: store,
    );
    // 截图开关默认开启；测试从开启切到关闭，验证写盘失败回滚为开启。
    expect(device2.controller.screenshotEnabled, isTrue);
    store.failWrites = true;
    await expectLater(
      device2.controller.setScreenshotEnabled(false),
      throwsA(isA<FileSystemException>()),
    );
    expect(device2.controller.screenshotEnabled, isTrue);
    final saved = (await store.load())!['profile'] as Map;
    expect(saved['screenshotEnabled'], isTrue);
    store.failWrites = false;
    await shutdown(tester, [device2]);
  });

  testWidgets('并发两次改键第一次延迟写盘失败后回滚，最终内存、磁盘与界面统一为第二次新键', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    final setBindings = <Object?>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') setBindings.add(call.arguments);
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);
    expect(find.text('Ctrl+Shift+A'), findsOneWidget);

    final firstEnteredSave = Completer<void>();
    final releaseFirstSave = Completer<void>();
    store.beforeSave = (json) async {
      final profile = json['profile']! as Map;
      if (profile['screenshotHotkey'] == 'ctrl+shift+f') {
        if (!firstEnteredSave.isCompleted) firstEnteredSave.complete();
        await releaseFirstSave.future;
        throw const FileSystemException('simulated slow disk failure');
      }
    };

    // 不用在 testWidgets 假时钟里裸 await 跨 Zone Completer（runAsync 内
    // await 假时钟 Zone 的 Completer 会因 FakeAsync 队列无人冲刷而死锁）；
    // 用错误/完成标志位 + pumpUntil 同时驱动真实队列与假时钟队列收敛。
    Object? firstError;
    var secondDone = false;
    await tester.runAsync(() async {
      device.controller
          .setScreenshotHotkey('ctrl+shift+f')
          .catchError((Object error) => firstError = error);
      unawaited(
        device.controller
            .setScreenshotHotkey('ctrl+shift+g')
            .then((_) => secondDone = true),
      );
    });
    await pumpUntil(tester, () => firstEnteredSave.isCompleted);
    expect(device.controller.screenshotHotkey, 'ctrl+shift+f');
    releaseFirstSave.complete();
    await pumpUntil(tester, () => firstError != null && secondDone);
    expect(firstError, isA<FileSystemException>());
    await pumpUntil(
      tester,
      () => find.text('Ctrl+Shift+G').evaluate().isNotEmpty,
    );

    expect(device.controller.screenshotHotkey, 'ctrl+shift+g');
    final persisted = (await store.load())!['profile']! as Map;
    expect(persisted['screenshotHotkey'], 'ctrl+shift+g');
    expect(find.text('Ctrl+Shift+G'), findsOneWidget);
    expect(find.text('Ctrl+Shift+A'), findsNothing);
    expect(tester.takeException(), isNull);
    await shutdown(tester, [device]);
  });

  testWidgets('原生正式注册新键失败且回滚首次写盘失败时重试写盘，内存磁盘与原生均恢复旧键 A', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    final nativeSetCalls = <Object?>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'check') return true; // 新键试注册通过
      if (call.method == 'set') {
        nativeSetCalls.add(call.arguments);
        // 正式注册新键 F（0x46）失败，其余（注销旧键、恢复旧键 A）成功。
        final args = call.arguments as List?;
        if (args != null && args.isNotEmpty && args[1] == 0x46) {
          return false;
        }
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    // 新键 B 落盘放行，随后进入回滚写回旧键 A 时人为让写盘失败。
    var failRollbackOnly = false;
    store.beforeSave = (json) async {
      final hotkey = (json['profile']! as Map)['screenshotHotkey'];
      // B 首次落盘成功后置位，确保只有「回滚写 A」这一次写盘失败；
      // 且 save 时控制器内存已是目标值，旧条件 memory==B 永远不成立。
      if (!failRollbackOnly && hotkey == 'ctrl+shift+f') {
        failRollbackOnly = true;
        return;
      }
      if (failRollbackOnly && hotkey == defaultScreenshotHotkey) {
        failRollbackOnly = false; // 只失败一次，后续手动清理恢复可写
        throw const FileSystemException('rollback write failed');
      }
    };

    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await pumpUntil(
      tester,
      () => find.text(l10n.screenshotHotkeyUnavailable).evaluate().isNotEmpty,
    );

    // 首次回滚写盘失败后兜底重试成功：内存、磁盘与原生全部恢复旧键 A。
    expect(nativeSetCalls.last, [6, 0x41]);
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    final saved = (await store.load())!['profile']! as Map;
    expect(saved['screenshotHotkey'], defaultScreenshotHotkey);
    expect(find.text(l10n.screenshotHotkeyUnavailable), findsOneWidget);
    expect(tester.takeException(), isNull);
    store.beforeSave = null;
    await shutdown(tester, [device]);
  });

  testWidgets('截图总开关写盘失败时弹出失败提示、开关回滚且不产生未捕获异步异常', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    messenger.setMockMethodCallHandler(_hotkeys, (call) async => true);
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    final switchFinder = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    store.failWrites = true;
    await tester.tap(switchFinder);
    await pumpUntil(
      tester,
      () => find.text('保存配置失败，未更改截图开关').evaluate().isNotEmpty,
    );

    expect(find.text('保存配置失败，未更改截图开关'), findsOneWidget);
    expect(find.textContaining('失败'), findsWidgets);
    expect(device.controller.screenshotEnabled, isTrue);
    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    final saved = (await store.load())!['profile']! as Map;
    expect(saved['screenshotEnabled'], isTrue);
    expect(tester.takeException(), isNull);
    store.failWrites = false;
    await shutdown(tester, [device]);
  });

  testWidgets('新键 B 落盘成功后用户又试冲突键 C，B 正式注册失败仍完整回滚内存磁盘与原生键为 A', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    final setCalls = <Object?>[];
    final bSetEntered = Completer<void>();
    final releaseBSet = Completer<void>();
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      final args = call.arguments as List?;
      final keyCode = args != null && args.length == 2 ? args[1] : null;
      if (call.method == 'check') {
        // 试注册：F(0x46) 预检通过，G(0x47) 预检返回冲突占用。
        return keyCode != 0x47;
      }
      setCalls.add(call.arguments);
      if (args != null && args.length == 2 && keyCode == 0x46) {
        if (!bSetEntered.isCompleted) bSetEntered.complete();
        await releaseBSet.future;
        return false; // 预检后被其他程序抢占，正式 set 失败
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    // 1. 提交新键 B = Ctrl+Shift+F，使其落盘成功并卡在原生正式 set 上。
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await tester.runAsync(() => bSetEntered.future);
    expect(device.controller.screenshotHotkey, 'ctrl+shift+f');

    // 2. B 的原生 set 还在阻塞时，用户又试了一个被占用的键 C = Ctrl+Shift+G：
    //    C 会递增 _applyGeneration 但因预检冲突不进入提交锁。
    await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+G');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    // 3. 放行 B 失败的 set，必须完整回滚 B 到 A，不得因 generation 过期跳过回滚。
    releaseBSet.complete();
    await pumpUntil(
      tester,
      () =>
          device.controller.screenshotHotkey == defaultScreenshotHotkey &&
          setCalls.any(
            (args) =>
                args is List &&
                args.length == 2 &&
                args[0] == 6 &&
                args[1] == 0x41,
          ),
    );
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    final saved = await device.store.load();
    expect(
      (saved!['profile'] as Map)['screenshotHotkey'],
      defaultScreenshotHotkey,
    );
    expect(find.text('Ctrl+Shift+A'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('改键写盘期间关闭总开关，原生热键保持注销且不被旧 enabled 快照复活', (tester) async {
    final store = _FailingProfileStore();
    List<int>? nativeRegistered;
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') {
        nativeRegistered = (call.arguments as List?)?.cast<int>();
      }
      return true;
    });
    final host = await startApp(tester, store: store);
    await pumpUntil(
      tester,
      () => screenshotService != null && nativeRegistered != null,
    );
    await openAppScreenshotPage(tester);
    final controller = ControllerScope.of(
      tester.element(find.byType(ScreenshotPage)),
    );

    final saveStarted = Completer<void>();
    final releaseSave = Completer<void>();
    store.beforeSave = (json) async {
      final profile = json['profile']! as Map;
      if (profile['screenshotHotkey'] == 'ctrl+shift+f' &&
          profile['screenshotEnabled'] == true) {
        if (!saveStarted.isCompleted) saveStarted.complete();
        await releaseSave.future;
      }
    };

    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await pumpUntil(tester, () => saveStarted.isCompleted);

    // 改键仍在写盘时关闭总开关（排在同一保存锁之后）。
    await tester.tap(find.byType(SwitchListTile));
    await tester.pump();
    releaseSave.complete();

    await pumpUntil(
      tester,
      () =>
          controller.screenshotHotkey == 'ctrl+shift+f' &&
          !controller.screenshotEnabled,
    );
    await pumpUntil(
      tester,
      () =>
          nativeRegistered == null &&
          !screenshotService!.applyingHotkeyChange.value,
    );
    await tester.runAsync(
      () => controller.setIncomingDirectory(r'D:\after-disable'),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(nativeRegistered, isNull, reason: '总开关关闭后任何迟到同步都不得把热键重新注册回来');
    expect(host.screenshotEnabledRequests.last, isFalse);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pump();
  });

  testWidgets('慢 set 期间状态又变化时 seen 只缓存已生效快照，后续变更不被吞', (tester) async {
    List<int>? nativeRegistered;
    var initialSetDone = false;
    final slowDisable = Completer<void>();
    var blockDisable = false;
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') {
        if (call.arguments == null && blockDisable) {
          await slowDisable.future;
          nativeRegistered = null;
        } else {
          nativeRegistered = (call.arguments as List).cast<int>();
        }
        if (nativeRegistered != null) initialSetDone = true;
      }
      return true;
    });
    final host = await startApp(tester);
    await pumpUntil(tester, () => initialSetDone && screenshotService != null);
    final controller = ControllerScope.of(
      tester.element(find.byType(HomeShell)),
    );
    // 关闭开关（set(null) 慢），在 set(null) 未返回时又把开关打开（enabled=true）。
    blockDisable = true;
    unawaited(controller.setScreenshotEnabled(false));
    await tester.runAsync(() async {
      while (controller.screenshotEnabled) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await controller.setScreenshotEnabled(true);
    });
    slowDisable.complete();
    await pumpUntil(
      tester,
      () =>
          controller.screenshotEnabled &&
          nativeRegistered != null &&
          !screenshotService!.applyingHotkeyChange.value,
    );
    expect(host.screenshotEnabledRequests.last, isTrue);
    // 再触发一次相同开关的通知或配置变更，原生仍保持开启状态。
    await tester.runAsync(() => controller.setScreenshotHotkey('ctrl+shift+f'));
    await pumpUntil(tester, () => nativeRegistered?[1] == 0x46);
    await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pump();
  });

  testWidgets('改键落盘后切走我的页面隐藏子页，慢 set 失败仍完整回滚内存磁盘与原生 A', (tester) async {
    final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
    List<int>? nativeRegistered = <int>[6, 0x41];
    final bSetStarted = Completer<void>();
    final releaseBSet = Completer<void>();
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') {
        final args = (call.arguments as List?)?.cast<int>();
        if (args != null && args[1] == 0x46) {
          if (!bSetStarted.isCompleted) bSetStarted.complete();
          await releaseBSet.future;
          return false;
        }
        nativeRegistered = args;
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await pumpUntil(
      tester,
      () => device.controller.screenshotHotkey == 'ctrl+shift+f',
    );
    await tester.runAsync(() => bSetStarted.future);
    // B 的原生 set 仍在原生侧阻塞时切到「传输」标签，使 ScreenshotPage 退出前台（isVisible=false）。
    await openTab(tester, l10n.tabTransfers, window: windowA);
    expect(
      find.descendant(
        of: find.byType(MyPage),
        matching: find.byType(ScreenshotPage),
      ),
      findsNothing,
    );
    releaseBSet.complete();
    await pumpUntil(
      tester,
      () =>
          device.controller.screenshotHotkey == defaultScreenshotHotkey &&
          nativeRegistered?[1] == 0x41,
    );
    await pumpUntil(
      tester,
      () => !screenshotService!.applyingHotkeyChange.value,
    );
    final saved = (await device.store.load())!['profile']! as Map;
    expect(saved['screenshotHotkey'], defaultScreenshotHotkey);
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    expect(nativeRegistered, [6, 0x41]);
    expect(tester.takeException(), isNull);
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('原生新键与恢复旧键 set 都失败且回滚写盘持续失败时如实提示，绝不谎称已恢复', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'check') return true;
      if (call.method == 'set') return false; // 正式 set 与恢复 set 全部失败
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    var failRollbackOnly = false;
    store.beforeSave = (json) async {
      final hotkey = (json['profile']! as Map)['screenshotHotkey'];
      if (!failRollbackOnly && hotkey == 'ctrl+shift+f') {
        failRollbackOnly = true; // 只放行 B 的第一次落盘，之后所有写盘失败
        return;
      }
      if (failRollbackOnly) {
        throw const FileSystemException('persistent rollback disk full');
      }
    };
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    const failedToast = '新快捷键不可用，且恢复原快捷键 Ctrl+Shift+A 失败，请手动重新设置截图快捷键';
    await pumpUntil(tester, () => find.text(failedToast).evaluate().isNotEmpty);
    expect(find.text(failedToast), findsOneWidget);
    expect(find.textContaining('已恢复原快捷键'), findsNothing);
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    store.beforeSave = null;
    await tester.runAsync(
      () => device.controller.restoreInMemoryScreenshotHotkey(
        defaultScreenshotHotkey,
      ),
    );
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('原生新键失败、回滚写盘持续失败但原生恢复 A 成功时如实提示磁盘未写回', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    List<int>? nativeRegistered = <int>[6, 0x41];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'check') return true;
      if (call.method == 'set') {
        final args = call.arguments as List?;
        if (args != null && args[1] == 0x46) return false;
        nativeRegistered = args?.cast<int>();
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await pumpWindow(tester, device);
    await openTab(tester, l10n.tabMy, window: windowA);
    await openMyCard(tester, l10n.myCardScreenshot, window: windowA);

    var failA = false;
    store.beforeSave = (json) async {
      final hotkey = (json['profile']! as Map)['screenshotHotkey'];
      if (!failA && hotkey == 'ctrl+shift+f') {
        failA = true; // B 首次写盘成功，此后 A 的回滚写盘全部失败
        return;
      }
      if (failA && hotkey == defaultScreenshotHotkey) {
        throw const FileSystemException('persistent rollback write failure');
      }
    };
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await pumpUntil(
      tester,
      () => find.textContaining('配置写回磁盘失败').evaluate().isNotEmpty,
    );
    expect(find.textContaining('重启后可能恢复为原保存值'), findsOneWidget);
    expect(nativeRegistered, [6, 0x41]);
    expect(device.controller.screenshotHotkey, defaultScreenshotHotkey);
    store.beforeSave = null;
    await tester.runAsync(
      () => device.controller.restoreInMemoryScreenshotHotkey(
        defaultScreenshotHotkey,
      ),
    );
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('非活跃旧 ScreenshotService 实例的迟到 set 不能覆盖活跃实例热键', (tester) async {
    List<int>? nativeRegistered;
    final setCalls = <Object?>[];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') {
        setCalls.add(call.arguments);
        nativeRegistered = (call.arguments as List?)?.cast<int>();
      }
      return true;
    });
    final oldService = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    await oldService.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    final newService = (await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    ))!;
    await newService.syncHotkey(enabled: true, accelerator: 'ctrl+shift+g');
    expect(nativeRegistered, [6, 0x47]);

    final status = await oldService.syncHotkeyDetailed(
      enabled: true,
      accelerator: 'ctrl+shift+b',
    );
    expect(status, HotkeySyncStatus.superseded);
    expect(nativeRegistered, [6, 0x47]);
    // 非活跃实例 dispose 也不会注销新实例的热键。
    await oldService.dispose();
    expect(nativeRegistered, [6, 0x47]);
    expect(setCalls.last, [6, 0x47]);
    await newService.dispose();
  });

  testWidgets('普通 _persist 与改键回滚并发时统一串行落盘，旧快照不会晚到覆盖磁盘 A', (tester) async {
    final store = _FailingProfileStore();
    final controller = LocalTransferController(
      store: store,
      beaconTransport: MemoryBeaconHub().a,
      clipboard: MemorySystemClipboard(),
      alias: 'Alice',
      platform: DevicePlatform.windows,
      sessionListenPort: 0,
      pairingPort: 0,
    );
    await tester.runAsync(controller.start);
    addTearDown(() => tester.runAsync(controller.close));

    await tester.runAsync(() async {
      await controller.setScreenshotHotkey('ctrl+shift+f');
      final bSnapshotEntered = Completer<void>();
      final releaseBSnapshot = Completer<void>();
      var blockNextBSave = true;
      store.beforeSave = (json) async {
        final hotkey = (json['profile']! as Map)['screenshotHotkey'];
        if (blockNextBSave && hotkey == 'ctrl+shift+f') {
          blockNextBSave = false;
          if (!bSnapshotEntered.isCompleted) bSnapshotEntered.complete();
          await releaseBSnapshot.future;
        }
      };
      // 改别名走普通 _persist（快照当前内存里的热键 B），卡在 store 写盘前。
      final oldPersist = controller.rename('NewAlias');
      await bSnapshotEntered.future;
      // 在旧 B 快照仍在写盘时发起回滚 A。
      final rollback = controller.restoreInMemoryScreenshotHotkey(
        defaultScreenshotHotkey,
      );
      // 给回滚任务留出进入执行/排队的时间，再放行旧的 B 快照。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      releaseBSnapshot.complete();
      await Future.wait([oldPersist, rollback]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final disk = (await store.load())!['profile']! as Map;
      expect(disk['screenshotHotkey'], defaultScreenshotHotkey);
      expect(disk['alias'], 'NewAlias');
      expect(controller.screenshotHotkey, defaultScreenshotHotkey);
    });
  });

  testWidgets('隔离页面（无全局监听兜底）：改键写盘中关闭开关，页面自身不写回 enabled=true', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    List<int>? nativeRegistered = <int>[6, 0x41];
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'set') {
        nativeRegistered = (call.arguments as List?)?.cast<int>();
      }
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: ControllerScope(
          controller: device.controller,
          child: const Scaffold(body: ScreenshotPage()),
        ),
      ),
    );
    await tester.pump();

    final saveStarted = Completer<void>();
    final releaseSave = Completer<void>();
    store.beforeSave = (json) async {
      final profile = json['profile']! as Map;
      if (profile['screenshotHotkey'] == 'ctrl+shift+f' &&
          profile['screenshotEnabled'] == true) {
        if (!saveStarted.isCompleted) saveStarted.complete();
        await releaseSave.future;
      }
    };
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    await pumpUntil(tester, () => saveStarted.isCompleted);

    await tester.tap(find.byType(SwitchListTile));
    await tester.pump();
    releaseSave.complete();
    await pumpUntil(
      tester,
      () =>
          !device.controller.screenshotEnabled &&
          !screenshotService!.applyingHotkeyChange.value &&
          device.controller.screenshotHotkey == 'ctrl+shift+f',
    );
    // 多给几个微任务/事件循环周期，确保所有页面发起过的 set 都已执行完。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      nativeRegistered,
      isNull,
      reason: '页面不得使用写盘前的 enabled=true 快照把热键重新注册回来',
    );
    expect(device.controller.screenshotEnabled, isFalse);
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });

  testWidgets('隔离页面（无全局监听兜底）：回滚写盘与原生恢复双失败时绝不弹已恢复或泛化占用提示', (tester) async {
    final store = _FailingProfileStore();
    final device = await startUiDevice(
      tester,
      MemoryBeaconHub().a,
      'Alice',
      profileStore: store,
    );
    messenger.setMockMethodCallHandler(_hotkeys, (call) async {
      if (call.method == 'check') return true;
      if (call.method == 'set') return false; // 新键与恢复旧键原生 set 全部失败
      return true;
    });
    screenshotService = await ScreenshotService.open(
      libraryPath: 'history',
      pinPath: null,
    );
    addTearDown(() => screenshotService = null);
    await screenshotService!.syncHotkey(
      enabled: true,
      accelerator: defaultScreenshotHotkey,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: ControllerScope(
          controller: device.controller,
          child: const Scaffold(body: ScreenshotPage()),
        ),
      ),
    );
    await tester.pump();

    var failRollbackOnly = false;
    store.beforeSave = (json) async {
      final hotkey = (json['profile']! as Map)['screenshotHotkey'];
      if (!failRollbackOnly && hotkey == 'ctrl+shift+f') {
        failRollbackOnly = true;
        return;
      }
      if (failRollbackOnly) {
        throw const FileSystemException('persistent rollback disk full');
      }
    };
    await tester.tap(find.text('手动输入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ctrl+Shift+F');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用'));
    const failedToast = '新快捷键不可用，且恢复原快捷键 Ctrl+Shift+A 失败，请手动重新设置截图快捷键';
    await pumpUntil(tester, () => find.text(failedToast).evaluate().isNotEmpty);
    expect(find.text(failedToast), findsOneWidget);
    expect(find.textContaining('已恢复原快捷键'), findsNothing);
    store.beforeSave = null;
    await shutdown(tester, [device]);
    await screenshotService!.dispose();
  });
}

Future<void> openAppScreenshotPage(WidgetTester tester) async {
  await tester.tap(find.text(l10n.tabMy).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.myCardScreenshot).first);
  await tester.pumpAndSettle();
  expect(find.byType(ScreenshotPage), findsOneWidget);
}

final class _FailingProfileStore implements ProfileStore {
  final _inner = MemoryProfileStore();
  bool failWrites = false;
  Future<void> Function(Map<String, Object?> json)? beforeSave;

  Map<String, Object?>? get data => _jsonOrNull;
  Map<String, Object?>? _jsonOrNull;

  @override
  Future<Map<String, Object?>?> load() => _inner.load();

  @override
  Future<void> save(Map<String, Object?> json) async {
    if (failWrites) throw const FileSystemException('simulated disk full');
    final hook = beforeSave;
    if (hook != null) await hook(json);
    await _inner.save(json);
    _jsonOrNull = await _inner.load();
  }
}
