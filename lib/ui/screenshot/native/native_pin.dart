import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../overlay_annotation.dart';

/// 原生 Win32 钉图窗口通道。
///
/// 所有引擎都可以调用 [show] / [captureBgra] / [closePin]，其原生处理函数
/// 始终执行在 Win32 主线程（消息泵所在线程），因此从遮罩子引擎调用也能在
/// 同一次 MethodChannel 往返里完成「建窗 + 内存 DIB 绘制 + 上屏」，无子引擎
/// 冷启动、无 PNG 编解码、无等待剪贴板以外的 I/O。
///
/// 关闭、几何变化、编辑请求等原生→Dart 事件统一回传主引擎，由
/// [NativePinHost] 在单一 isolate 内操作 `PinStore`，避免先关后落盘竞态。
final class NativePin {
  NativePin._();

  static const MethodChannel _channel = MethodChannel(
    'local_transfer/native_pin',
  );

  /// 把内存中的 RGBA 像素直接显示为原生钉图窗口，并在上屏前写剪贴板。
  /// 返回 `null` 表示当前平台或宿主不支持原生钉图，调用方回退 Flutter 路径。
  static Future<({bool copied, int hwnd})?> show({
    required String key,
    required Uint8List rgba,
    required int width,
    required int height,
    required double x,
    required double y,
    String? pinId,
    String? pinPath,
    String? libraryPath,
    bool persistState = true,
    bool alwaysOnTop = true,
    bool copyToClipboard = true,
  }) async {
    if (kIsWeb || !Platform.isWindows) return null;
    try {
      final reply = await _channel.invokeMethod<Map<Object?, Object?>>('show', {
        'key': key,
        'pixels': rgba,
        'width': width,
        'height': height,
        'x': x,
        'y': y,
        'pinId': ?pinId,
        'pinPath': ?pinPath,
        'libraryPath': ?libraryPath,
        'persistState': persistState,
        'alwaysOnTop': alwaysOnTop,
        'copyToClipboard': copyToClipboard,
      });
      if (reply == null) return null;
      final hwnd = reply['hwnd'];
      if (hwnd is! int) return null;
      return (copied: reply['copied'] == true, hwnd: hwnd);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on Object {
      return null;
    }
  }

  /// 从磁盘恢复钉图（原生侧直接读 PNG 解码），适用于启动恢复。
  static Future<bool> restoreFromDisk({
    required String key,
    required String pinId,
    required String pinPath,
    required double x,
    required double y,
    double? width,
    double? height,
    bool alwaysOnTop = true,
  }) async {
    if (kIsWeb || !Platform.isWindows) return false;
    try {
      final reply = await _channel.invokeMethod<Map<Object?, Object?>>('show', {
        'key': key,
        'pinId': pinId,
        'pinPath': pinPath,
        'x': x,
        'y': y,
        if (width != null) 'width': width.round(),
        if (height != null) 'height': height.round(),
        'persistState': true,
        'alwaysOnTop': alwaysOnTop,
        'copyToClipboard': false,
      });
      final hwnd = reply?['hwnd'];
      return hwnd is int && hwnd > 0;
    } on Object {
      return false;
    }
  }

  /// 原生同步抓图，返回顶部向下的 RGBA 像素（无 PNG 编码/解码）。
  static Future<({Uint8List rgba, int width, int height, int left, int top})?>
  captureBgra({
    int hwnd = 0,
    double? left,
    double? top,
    double? width,
    double? height,
  }) async {
    if (kIsWeb || !Platform.isWindows) return null;
    try {
      final reply = await _channel.invokeMethod<Map<Object?, Object?>>(
        'captureBgra',
        {
          'hwnd': hwnd,
          'left': left?.round(),
          'top': top?.round(),
          'width': width?.round(),
          'height': height?.round(),
        },
      );
      final bytes = reply?['pixels'];
      final w = reply?['width'];
      final h = reply?['height'];
      final l = reply?['left'];
      final t = reply?['top'];
      if (bytes is! Uint8List || w is! int || h is! int) return null;
      return (
        rgba: bytes,
        width: w,
        height: h,
        left: l is int ? l : (left?.round() ?? 0),
        top: t is int ? t : (top?.round() ?? 0),
      );
    } on Object {
      return null;
    }
  }

  /// 原生侧主动关闭尚未落盘的钉图（落盘失败回滚）。
  static Future<void> closePin(String key) async {
    try {
      await _channel.invokeMethod<void>('closePin', {'key': key});
    } on Object {
      // 原生窗口已关闭或宿主不支持时忽略。
    }
  }

  /// 主引擎已处理完 pinClosed，通知原生窗口销毁 HWND。
  static Future<void> ackPinClosed(String key) async {
    try {
      await _channel.invokeMethod<void>('pinClosedAck', {'key': key});
    } on Object {
      // 窗口已销毁时忽略。
    }
  }

  /// 为恢复清除进程内旧钉图窗口。
  ///
  /// 不发送普通关闭事件，因此保留 `pins.json` 记录供随后恢复；方法结果等待
  /// 所有旧 HWND 完成销毁，避免旧窗口迟到的状态事件或确认影响新窗口。
  static Future<void> closeAll() async {
    try {
      await _channel.invokeMethod<void>('closeAll');
    } on Object {
      // 无原生钉图时忽略。
    }
  }

  /// 编辑器保存后刷新对应原生钉图（从磁盘重读 PNG）。
  static Future<void> refreshPins({String? pinId}) async {
    try {
      await _channel.invokeMethod<int>('refreshPins', {'pinId': ?pinId});
    } on Object {
      // 无原生钉图时忽略。
    }
  }

  /// 查询原生钉图是否仍存活及实时几何。
  static Future<Map<Object?, Object?>?> isPinAlive(String key) async {
    try {
      return await _channel.invokeMethod<Map<Object?, Object?>>('isPinAlive', {
        'key': key,
      });
    } on Object {
      return null;
    }
  }

  /// 查询同一钉图 ID 是否还有另一个仍存活、未进入关闭流程的窗口。
  ///
  /// 恢复会复用公开的钉图 ID，因此旧窗口迟到的关闭事件必须先核对这一点，
  /// 不能误删已经恢复出来的新窗口记录。
  static Future<bool> hasLivePin({
    required String pinId,
    required String excludingKey,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('hasLivePin', {
            'pinId': pinId,
            'excludingKey': excludingKey,
          }) ??
          false;
    } on Object {
      return false;
    }
  }

  /// 主引擎注册原生→Dart 事件监听，返回取消订阅回调。
  static void registerHostHandler({
    required FutureOr<void> Function(Map<Object?, Object?> args) onPinClosed,
    required FutureOr<void> Function(Map<Object?, Object?> args)
    onPinStateChanged,
    required FutureOr<void> Function(Map<Object?, Object?> args) onOpenEditor,
  }) {
    unawaited(_registerHost());
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (args is! Map<Object?, Object?>) return null;
      switch (call.method) {
        case 'pinClosed':
          await onPinClosed(args);
        case 'pinStateChanged':
          await onPinStateChanged(args);
        case 'openPinEditor':
          await onOpenEditor(args);
      }
      return true;
    });
  }

  static Future<void> _registerHost() async {
    try {
      await _channel.invokeMethod<Map<Object?, Object?>>('registerHost');
    } on Object {
      // 非 Windows、旧版宿主或测试替身没有该通道时继续运行 Flutter 路径。
    }
  }

  static void unregisterHostHandler() {
    _channel.setMethodCallHandler(null);
  }
}

Future<Uint8List?> encodeRgbaToPng(
  Uint8List rgba,
  int width,
  int height,
) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return null;
    return Uint8List.sublistView(data);
  } finally {
    image.dispose();
  }
}

/// 把标注按原图像素 1:1 合成到 RGBA 裸像素，与 [paintOverlayAnnotations] 完全
/// 共用同一套绘制逻辑；失败时返回原像素，绝不阻塞上屏。
Future<Uint8List> paintAnnotationsIntoRawRgba(
  Uint8List rgba,
  int width,
  int height,
  List<OverlayAnnotation> annotations, {
  ui.Image? sourceImage,
}) async {
  if (annotations.isEmpty) return rgba;
  ui.Image? owned;
  try {
    final image =
        sourceImage ??
        await () async {
          final completer = Completer<ui.Image>();
          ui.decodeImageFromPixels(
            rgba,
            width,
            height,
            ui.PixelFormat.rgba8888,
            completer.complete,
          );
          owned = await completer.future;
          return owned!;
        }();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(image, Offset.zero, Paint());
    paintOverlayAnnotations(
      canvas,
      annotations,
      selectionSizePhysical: Size(width.toDouble(), height.toDouble()),
    );
    final picture = recorder.endRecording();
    final rendered = await picture.toImage(width, height);
    try {
      final data = await rendered.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (data == null) return rgba;
      final out = Uint8List(data.lengthInBytes);
      out.setAll(
        0,
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      return out;
    } finally {
      rendered.dispose();
      picture.dispose();
    }
  } on Object {
    return rgba;
  } finally {
    owned?.dispose();
  }
}
