import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/core.dart';
import '../screenshot_window.dart';
import 'native_pin.dart';

/// 主引擎内唯一管理原生 Win32 钉图事务的控制器。
///
/// 原生钉图窗口在遮罩子引擎里一次 MethodChannel 往返即可上屏，此后所有涉及
/// `PinStore` 的写入（新建、位置、置顶、关闭、标注刷新）都由本控制器在主引擎
/// 串行处理，避免多个 Flutter isolate 同时写 `pins.json` 与「先显示后落盘」
/// 期间的关闭竞态。
final class NativePinHost {
  NativePinHost._();

  static NativePinHost? _active;
  static final AsyncMutex _storeLock = AsyncMutex();

  /// 原生侧已经通知关闭的窗口 key。恢复后的钉图会复用记录 ID，但使用新的
  /// 窗口 key；按 key 隔离可以只丢弃旧窗口迟到的状态事件。
  static final Set<String> _closedWindowKeys = {};

  static void install() {
    if (_active != null) return;
    final host = NativePinHost._();
    _active = host;
    NativePin.registerHostHandler(
      onPinClosed: (args) => host._onPinClosed(args),
      onPinStateChanged: (args) => host._onPinStateChanged(args),
      onOpenEditor: (args) => host._onOpenEditor(args),
    );
  }

  static void dispose() {
    final active = _active;
    if (active == null) return;
    _active = null;
    _closedWindowKeys.clear();
    NativePin.unregisterHostHandler();
  }

  /// 预先分配一个安全的钉图 ID，供遮罩在原生窗口上屏时立即使用。
  static String allocatePinId() {
    final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final random = Random.secure().nextInt(0xFFFFFF).toRadixString(36);
    return 'pin-$stamp-$random';
  }

  /// `closeAll` 已等到全部旧窗口确认关闭后，释放其窗口 key 记录。
  static void releaseClosedWindows() => _closedWindowKeys.clear();

  /// 标注编辑器保存后刷新原生钉图。
  static Future<void> refreshSavedPin(String pinId) =>
      NativePin.refreshPins(pinId: pinId);

  Future<void> _onPinClosed(Map<Object?, Object?> args) async {
    final key = args['key'] as String?;
    final pinId = args['pinId'] as String?;
    final pinPath = args['pinPath'] as String?;
    if (key == null) return;
    if (pinId != null && pinPath != null && isSafePinId(pinId)) {
      _rememberClosedWindow(key);
      // closeAll 会无事件销毁旧窗口并等待屏障。通道队列里仍可能留下旧窗口
      // 关闭前发出的 pinClosed；若同名 ID 已有恢复窗口，迟到事件只确认销毁
      // 旧 HWND，绝不能删除新窗口的记录。
      final hasReplacement = await NativePin.hasLivePin(
        pinId: pinId,
        excludingKey: key,
      );
      if (!hasReplacement) {
        await _storeLock.run(() async {
          try {
            await PinStore(pinPath).removeById(pinId);
          } on FileSystemException catch (error) {
            debugPrint('移除原生钉图失败：$error');
          }
        });
      }
    }
    await NativePin.ackPinClosed(key);
  }

  Future<void> _onPinStateChanged(Map<Object?, Object?> args) async {
    final key = args['key'] as String?;
    final pinId = args['pinId'] as String?;
    final pinPath = args['pinPath'] as String?;
    if (pinId == null || pinPath == null || !isSafePinId(pinId)) return;
    if (key != null && _closedWindowKeys.contains(key)) return;
    if (key != null) {
      // 旧窗口在 closeAll 的无事件销毁前可能已经排入一条状态事件。屏障
      // 释放后它才抵达时，closed key 集合也已被清空；以原生实时存活状态
      // 为准，可阻止旧几何覆盖刚恢复的新窗口记录。
      final state = await NativePin.isPinAlive(key);
      if (state?['alive'] != true || state?['pinId'] != pinId) return;
    }
    final x = _asDouble(args['x']);
    final y = _asDouble(args['y']);
    final width = _asDouble(args['width']);
    final height = _asDouble(args['height']);
    final alwaysOnTop = args['alwaysOnTop'] != false;
    await _storeLock.run(() async {
      final store = PinStore(pinPath);
      final pins = await store.pins();
      for (final pin in pins) {
        if (pin.id == pinId) {
          await store.update(
            pin.copyWith(
              x: x,
              y: y,
              width: width,
              height: height,
              alwaysOnTop: alwaysOnTop,
              clickThrough: false,
            ),
          );
          break;
        }
      }
    });
  }

  Future<void> _onOpenEditor(Map<Object?, Object?> args) async {
    final pinPath = args['pinPath'] as String?;
    final pinId = args['pinId'] as String?;
    if (pinPath == null || pinId == null) return;
    await openScreenshotWindow(
      ScreenshotWindowKind.editor,
      libraryPath: args['libraryPath'] as String?,
      pinPath: pinPath,
      pinId: pinId,
      exactTarget: true,
    );
  }

  static void _rememberClosedWindow(String key) {
    _closedWindowKeys
      ..remove(key)
      ..add(key);
    if (_closedWindowKeys.length > 4096) {
      _closedWindowKeys.remove(_closedWindowKeys.first);
    }
  }

  static double _asDouble(Object? value) =>
      value is num && value.isFinite ? value.toDouble() : 0;
}
