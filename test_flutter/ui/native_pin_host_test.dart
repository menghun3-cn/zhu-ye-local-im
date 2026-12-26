import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/screenshot/native/native_pin_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('local_transfer/native_pin');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory directory;
  late PinStore store;
  late String pinPath;
  late Map<String, Map<Object?, Object?>> liveWindows;
  late List<Map<Object?, Object?>> acknowledged;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('native-pin-host-test-');
    pinPath = directory.path;
    store = PinStore(pinPath);
    liveWindows = {};
    acknowledged = [];
    NativePinHost.install();
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'registerHost':
          return true;
        case 'isPinAlive':
          final key = call.arguments['key'] as String;
          return liveWindows[key] ?? <Object?, Object?>{'alive': false};
        case 'hasLivePin':
          final pinId = call.arguments['pinId'] as String;
          final excluding = call.arguments['excludingKey'] as String;
          final found = liveWindows.entries.any(
            (entry) =>
                entry.key != excluding &&
                entry.value['alive'] == true &&
                entry.value['pinId'] == pinId,
          );
          return found;
        case 'pinClosedAck':
          acknowledged.add((call.arguments as Map).cast<Object?, Object?>());
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    NativePinHost.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  Future<void> emit(String method, Map<String, Object?> arguments) async {
    final handled = Completer<void>();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, arguments)),
      (_) => handled.complete(),
    );
    await handled.future;
  }

  test('恢复窗口存活时，旧窗口迟到的关闭和几何事件不破坏新记录', () async {
    await store.add(
      png: [1, 2, 3],
      id: 'pin-restored',
      x: 10,
      y: 20,
      width: 320,
      height: 180,
    );
    liveWindows['restored-new'] = <Object?, Object?>{
      'alive': true,
      'pinId': 'pin-restored',
    };

    await emit('pinClosed', {
      'key': 'old-window',
      'pinId': 'pin-restored',
      'pinPath': pinPath,
    });
    expect((await store.pins()).single.id, 'pin-restored');
    expect(acknowledged.single['key'], 'old-window');

    // 模拟 closeAll 已返回并释放 closed key 集合后，队列里才到达旧事件。
    NativePinHost.releaseClosedWindows();
    await emit('pinStateChanged', {
      'key': 'old-window',
      'pinId': 'pin-restored',
      'pinPath': pinPath,
      'x': 999,
      'y': 888,
      'width': 640,
      'height': 480,
      'alwaysOnTop': false,
    });
    var saved = (await store.pins()).single;
    expect((saved.x, saved.y, saved.width, saved.height), (10, 20, 320, 180));
    expect(saved.alwaysOnTop, isTrue);

    await emit('pinStateChanged', {
      'key': 'restored-new',
      'pinId': 'pin-restored',
      'pinPath': pinPath,
      'x': 200,
      'y': 160,
      'width': 320,
      'height': 180,
      'alwaysOnTop': true,
    });
    saved = (await store.pins()).single;
    expect((saved.x, saved.y), (200, 160));
  });

  test('closeAll 屏障后恢复的新 key 可以保存几何，旧 key 不再生效', () async {
    await store.add(
      png: [1, 2, 3],
      id: 'pin-barrier',
      x: 30,
      y: 40,
      width: 200,
      height: 100,
    );
    liveWindows['restored-barrier'] = <Object?, Object?>{
      'alive': true,
      'pinId': 'pin-barrier',
    };
    liveWindows['old-barrier'] = <Object?, Object?>{'alive': false};
    NativePinHost.releaseClosedWindows();

    await emit('pinStateChanged', {
      'key': 'old-barrier',
      'pinId': 'pin-barrier',
      'pinPath': pinPath,
      'x': 700,
      'y': 600,
      'width': 900,
      'height': 700,
      'alwaysOnTop': true,
    });
    var saved = (await store.pins()).single;
    expect((saved.x, saved.y, saved.width, saved.height), (30, 40, 200, 100));

    await emit('pinStateChanged', {
      'key': 'restored-barrier',
      'pinId': 'pin-barrier',
      'pinPath': pinPath,
      'x': 310,
      'y': 260,
      'width': 512,
      'height': 256,
      'alwaysOnTop': false,
    });
    saved = (await store.pins()).single;
    expect((saved.x, saved.y, saved.width, saved.height), (310, 260, 512, 256));
    expect(saved.alwaysOnTop, isFalse);
  });
}
