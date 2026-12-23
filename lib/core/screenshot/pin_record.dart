library;

import 'screenshot_index.dart';

/// One image pinned to the desktop.
///
/// Persisted rather than session-only because a pin is the one screenshot
/// artefact the user deliberately placed on screen: losing it on restart
/// would be the feature forgetting the thing it was asked to remember. The
/// record carries the window's geometry and behaviour flags; the pixels are
/// a PNG file in the same directory, named by [id].
final class PinRecord {
  const PinRecord({
    required this.id,
    required this.fileName,
    required this.createdAt,
    this.x = 0,
    this.y = 0,
    this.width = 0,
    this.height = 0,
    this.alwaysOnTop = true,
    this.clickThrough = false,
    this.updatedAt,
    this.physical = true,
  });

  /// The pin's stable identity, also its file's base name.
  final String id;

  /// The PNG file inside the pins directory.
  final String fileName;

  /// When the pin was first placed, in UTC.
  final DateTime createdAt;

  /// 屏幕坐标和像素宽高；[physical] 为 `true` 时是物理像素，为 `false` 时是旧版
  /// 逻辑像素（乘 DPR 后才是物理值）。宽高为零时按 PNG 原始尺寸恢复。
  final double x;
  final double y;
  final double width;
  final double height;

  /// 坐标与宽高是否已经是物理像素。
  ///
  /// 新构造的记录默认是物理像素；[fromJson] 读取没有 `v: 2` 标记的旧索引时
  /// 设为 `false`，由 [PinStore.pins] 传入 DPR 时通过 [toPhysical] 一次性迁移。
  /// 注意：直接调用 [toJson] 会按物理像素版本格式（`v: 2`）输出；持久化列表时
  /// 由 `PinStore` 对未迁移记录保留无 `v` 的旧格式，避免误标单位。
  final bool physical;

  /// Whether the pin stays above other windows.
  final bool alwaysOnTop;

  /// Whether the mouse passes through the pin to the window beneath.
  ///
  /// [PinStore.update] can persist this for the current session, but
  /// [PinWindow] never restores `true` on launch and saves `false` for live
  /// geometry updates so a restarted pin stays interactive and closable.
  final bool clickThrough;

  /// When the geometry or flags last changed, in UTC.
  final DateTime? updatedAt;

  /// The full path [fileName] resolves to inside [directory].
  String pathIn(String directory) => '$directory/$fileName';

  /// A copy with the window-state fields replaced.
  PinRecord copyWith({
    double? x,
    double? y,
    double? width,
    double? height,
    bool? alwaysOnTop,
    bool? clickThrough,
    DateTime? updatedAt,
    bool? physical,
  }) => PinRecord(
    id: id,
    fileName: fileName,
    createdAt: createdAt,
    x: x ?? this.x,
    y: y ?? this.y,
    width: width ?? this.width,
    height: height ?? this.height,
    alwaysOnTop: alwaysOnTop ?? this.alwaysOnTop,
    clickThrough: clickThrough ?? this.clickThrough,
    updatedAt: updatedAt ?? this.updatedAt,
    physical: physical ?? this.physical,
  );

  /// 返回物理像素坐标版本的记录；已经是物理坐标时原样返回 [this]。
  PinRecord toPhysical(double dpr) {
    if (physical) return this;
    return copyWith(
      x: x * dpr,
      y: y * dpr,
      width: width * dpr,
      height: height * dpr,
      physical: true,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'file': fileName,
    'at': createdAt.toUtc().toIso8601String(),
    'v': 2,
    'x': x,
    'y': y,
    'w': width,
    'h': height,
    'top': alwaysOnTop,
    'pass': clickThrough,
    if (updatedAt != null) 'upd': updatedAt!.toUtc().toIso8601String(),
  };

  static PinRecord fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final file = json['file'];
    final at = json['at'];
    if (id is! String || file is! String || at is! String) {
      throw const FormatException('a pin record is incomplete');
    }
    final created = DateTime.tryParse(at);
    if (created == null) {
      throw FormatException('"at" is not an ISO-8601 timestamp: "$at"');
    }
    if (!isSafeImageFileName(file)) {
      throw FormatException('invalid pin file name: "$file"');
    }
    return PinRecord(
      id: id,
      fileName: file,
      createdAt: created,
      x: _number(json['x']),
      y: _number(json['y']),
      width: _number(json['w']),
      height: _number(json['h']),
      alwaysOnTop: json['top'] is bool ? json['top'] as bool : true,
      clickThrough: json['pass'] is bool ? json['pass'] as bool : false,
      updatedAt: _date(json['upd']),
      physical: json['v'] == 2 || json['physical'] == true,
    );
  }

  static double _number(Object? value) {
    if (value == null) return 0;
    if (value is! num || !value.isFinite) {
      throw const FormatException('pin geometry must be a finite number');
    }
    return value.toDouble();
  }

  static DateTime? _date(Object? value) {
    if (value is! String) return null;
    return DateTime.tryParse(value);
  }
}
