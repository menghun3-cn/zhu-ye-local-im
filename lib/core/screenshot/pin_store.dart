import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'pin_record.dart';
import 'screenshot_index.dart';

/// Where this Device's pinned images live on disk.
///
/// Sibling of [ScreenshotLibrary]'s directory: `pins.json` plus one PNG per
/// pin. The store owns both the list and the files, because a pin whose file
/// is gone is a window that can only draw a placeholder — the record and the
/// pixels have to be forgotten together.
final class PinStore {
  /// A store over [directory], created on first write.
  PinStore(this.directory);

  /// The directory `pins.json` and the pin PNGs live in.
  final String directory;

  static const indexFileName = 'pins.json';

  late final _index = ScreenshotIndex('$directory/$indexFileName');

  /// Every pin, in placement order, read from disk on every call.
  ///
  /// 新记录及已升级记录保存的是物理像素坐标（`v: 2`）。旧版 `pins.json` 没有
  /// `v` 字段，记录的是 `window_manager` 逻辑像素；传入 [devicePixelRatio]
  /// 时会在锁内把这些旧记录换算为物理像素并一次性原子写回 `pins.json`，
  /// 后续无参调用 [pins] 不会重复换算。不传 [devicePixelRatio] 时按原值返回。
  /// 未迁移旧记录即使因其他写入操作提前落盘，也会保留无 `v` 的旧格式标记，
  /// 不会在后续读取时被误判为物理坐标。
  ///
  /// 多显示器缩放不同时可传 [legacyDprResolver] 按每条旧记录的逻辑左上角
  /// `(x, y)` 返回所在显示器 DPR：传了 resolver 时完全以其返回值为准（返回
  /// null 或无效值表示无法定位该条所属显示器，该条保留旧格式不强行乘其他
  /// 显示器的 DPR，也不回退到 [devicePixelRatio]）；未传 resolver 时使用
  /// [devicePixelRatio] 迁移所有旧记录。
  Future<List<PinRecord>> pins({
    double? devicePixelRatio,
    double? Function(double x, double y)? legacyDprResolver,
  }) async {
    if (!await Directory(directory).exists()) return const [];
    return _index.locked(() async {
      var list = await _load();
      bool validDpr(double? dpr) => dpr != null && dpr.isFinite && dpr > 0;
      double? fallback = devicePixelRatio;
      if (!validDpr(fallback)) fallback = null;
      if (list.any((pin) => !pin.physical) &&
          (legacyDprResolver != null || fallback != null)) {
        var changed = false;
        list = [
          for (final pin in list)
            if (pin.physical)
              pin
            else
              () {
                if (legacyDprResolver != null) {
                  double? resolvedDpr;
                  try {
                    resolvedDpr = legacyDprResolver(pin.x, pin.y);
                  } on Object {
                    resolvedDpr = null;
                  }
                  if (resolvedDpr == null) return pin;
                  final dpr = resolvedDpr;
                  if (!dpr.isFinite || dpr <= 0) return pin;
                  changed = true;
                  return pin.toPhysical(dpr);
                }
                final dpr = fallback;
                if (dpr == null) return pin;
                changed = true;
                return pin.toPhysical(dpr);
              }(),
        ];
        if (changed) await _save(list);
      }
      return List<PinRecord>.unmodifiable(list);
    });
  }

  /// 保留给既有调用方兼容；[pins] 每次都重新读取磁盘，无需清缓存。
  void reload() {}

  /// Writes [png] as a new pin and returns its record.
  ///
  /// 直接钉图使用截图区域的物理屏幕坐标和像素宽高（写入 `v: 2`）。历史截图及旧记录
  /// 缺少尺寸时，钉图窗口从 PNG 读取原始像素宽高。
  Future<PinRecord> add({
    required List<int> png,
    double x = 0,
    double y = 0,
    double width = 0,
    double height = 0,
    DateTime? at,
    String? id,
    bool alwaysOnTop = true,
  }) {
    final newId = id ?? _newId();
    if (!isSafePinId(newId)) {
      throw ArgumentError.value(id, 'id', '不安全的钉图 ID');
    }
    _checkFileName('$newId.png');
    return _index.locked(() async {
      final record = PinRecord(
        id: newId,
        fileName: '$newId.png',
        createdAt: (at ?? DateTime.now()).toUtc(),
        x: x,
        y: y,
        width: width,
        height: height,
        alwaysOnTop: alwaysOnTop,
      );
      final list = await _load();
      await atomicWriteBytes(File(record.pathIn(directory)), png);
      await _save([...list, record]);
      return record;
    });
  }

  /// Reads a pin's PNG bytes, or null when the file is gone.
  Future<Uint8List?> readPng(PinRecord pin) async {
    if (!isSafeImageFileName(pin.fileName)) return null;
    final file = File(pin.pathIn(directory));
    if (!await file.exists()) return null;
    try {
      return await file.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  /// Persists a pin's new window state.
  ///
  /// 在锁内重新读取最新列表，只合并几何与标志位；`id`、`fileName`、
  /// `createdAt`、`physical` 保留磁盘最新值，避免旧快照覆盖并发修改。
  /// 若该钉图已被其他窗口关闭删除，不会重新加回。
  Future<void> update(PinRecord pin) => _index.locked(() async {
    final list = await _load();
    final now = DateTime.now().toUtc();
    await _save([
      for (final item in list)
        item.id == pin.id
            ? item.copyWith(
                x: pin.x,
                y: pin.y,
                width: pin.width,
                height: pin.height,
                alwaysOnTop: pin.alwaysOnTop,
                clickThrough: pin.clickThrough,
                updatedAt: now,
              )
            : item,
    ]);
  });

  /// Replaces a pin's pixels — what the annotation editor does when a pinned
  /// image is marked up.
  Future<void> replacePng(PinRecord pin, List<int> png) =>
      _index.locked(() async {
        _checkFileName(pin.fileName);
        await atomicWriteBytes(File(pin.pathIn(directory)), png);
      });

  /// Removes [pin] and its file.
  Future<void> remove(PinRecord pin) => _index.locked(() async {
    final list = await _load();
    final removedFiles = <String>{
      for (final item in list)
        if (item.id == pin.id && item.fileName == pin.fileName) item.fileName,
    };
    if (removedFiles.isEmpty) return;
    final remaining = [
      for (final item in list)
        if (item.id != pin.id || item.fileName != pin.fileName) item,
    ];
    await _save(remaining);
    for (final fileName in removedFiles) {
      if (!remaining.any((item) => item.fileName == fileName)) {
        await _deleteFile(fileName);
      }
    }
  });

  /// 按钉图 [id] 删除对应记录及其 PNG 文件，不影响其他钉图或截图历史。
  ///
  /// 原生钉图窗口的关闭回调可能早于或晚于后台 `add` 完成到达，按 id 幂等删除
  /// 可以覆盖「尚未落盘」与「已落盘」两种时序而不抛错。
  Future<void> removeById(String id) {
    if (!isSafePinId(id)) {
      throw ArgumentError.value(id, 'id', '不安全的钉图 ID');
    }
    final fileName = '$id.png';
    return _index.locked(() async {
      final list = await _load();
      final remaining = [
        for (final item in list)
          if (item.id != id || item.fileName != fileName) item,
      ];
      if (remaining.length != list.length) {
        await _save(remaining);
      }
      if (!remaining.any((item) => item.fileName == fileName)) {
        await _deleteFile(fileName);
      }
    });
  }

  /// 只从索引移除 [pin] 对应记录，保留磁盘 PNG 文件。
  ///
  /// 用于 PNG 文件本身已损坏、窗口无法解码显示的场景：把坏记录从索引剔除，
  /// 避免每次启动恢复钉图时都闪开闪关，同时不删除用户磁盘上的原始文件。
  Future<void> removeFromIndexOnly(PinRecord pin) => _index.locked(() async {
    final list = await _load();
    final remaining = [
      for (final item in list)
        if (item.id != pin.id || item.fileName != pin.fileName) item,
    ];
    if (remaining.length != list.length) await _save(remaining);
  });

  /// 必须在 `_index.locked` 内调用（内部直接调用 `_index.write`，不可重入锁）。
  Future<List<PinRecord>> _load() async {
    final file = File(_index.path);
    if (!await file.exists()) return const [];
    final bytes = await file.readAsBytes();
    Object? decodedJson;
    var fileCorrupted = false;
    try {
      decodedJson = jsonDecode(utf8.decode(bytes));
      if (decodedJson is! List) {
        throw const FormatException('the pins index is a JSON array');
      }
    } on FormatException {
      fileCorrupted = true;
    }
    if (fileCorrupted) {
      // 先完整复制原文件字节做备份（失败则中止，绝不覆盖原文件），再写回空索引。
      final backup = await backupCorruptIndex(file, bytes);
      const kept = <PinRecord>[];
      await _save(kept);
      developer.log('钉图索引整体损坏，已备份到 ${backup.path} 并重置为空列表', name: 'screenshot');
      return kept;
    }

    final raw = decodedJson! as List<Object?>;
    final decoded = <PinRecord>[];
    final seenIds = <String>{};
    final seenFiles = <String>{};
    var itemCorrupted = false;
    for (final item in raw) {
      try {
        if (item is! Map) {
          throw const FormatException('a pin record must be an object');
        }
        final record = PinRecord.fromJson(item.cast<String, Object?>());
        // 手改或损坏导致的重复 id / 重复文件名只保留首条，防止按 id 删除时
        // 连带删掉另一条记录或同一文件。
        if (!seenIds.add(record.id) || !seenFiles.add(record.fileName)) {
          itemCorrupted = true;
          continue;
        }
        decoded.add(record);
      } on FormatException {
        itemCorrupted = true;
      } on TypeError {
        itemCorrupted = true;
      } on ArgumentError {
        itemCorrupted = true;
      }
    }
    final kept = <PinRecord>[];
    for (final pin in decoded) {
      if (await File(pin.pathIn(directory)).exists()) kept.add(pin);
    }
    // 单条坏记录先从索引剔除，但覆盖前必须先完整备份原始字节（备份失败中止
    // 写回，绝不丢用户原数据）。仅 PNG 缺失的条目只是跳过，不删任何 PNG。
    if (itemCorrupted) {
      final backup = await backupCorruptIndex(file, bytes);
      await _save(kept);
      developer.log(
        '钉图索引含损坏条目，已备份到 ${backup.path} 并保留 ${kept.length} 条有效记录',
        name: 'screenshot',
      );
      return kept;
    }
    if (kept.length != decoded.length) {
      await _save(kept);
      developer.log(
        '钉图索引已剔除无效或图片缺失的记录，保留 ${kept.length} 条',
        name: 'screenshot',
      );
    }
    return kept;
  }

  Future<void> _deleteFile(String fileName) async {
    if (!isSafeImageFileName(fileName)) return;
    try {
      await File('$directory/$fileName').delete();
    } on FileSystemException {
      // Already gone is the goal state.
    }
  }

  Future<void> _save(List<PinRecord> pins) async {
    await _index.write([
      for (final pin in pins)
        if (pin.physical) pin.toJson() else {...pin.toJson()}..remove('v'),
    ]);
  }

  static void _checkFileName(String fileName) {
    if (!isSafeImageFileName(fileName)) {
      throw ArgumentError.value(fileName, 'fileName', '不安全的 PNG 文件名');
    }
  }

  String _newId() {
    final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final random = Random.secure().nextInt(0xFFFFFF).toRadixString(36);
    return 'pin-$stamp-$random';
  }
}

/// 校验外部传入的钉图 ID 是否只含安全字符（用于原生钉图通道参数）。
bool isSafePinId(String id) =>
    id.isNotEmpty &&
    id.length <= 128 &&
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$').hasMatch(id) &&
    isSafeImageFileName('$id.png') &&
    !const {
      'CON',
      'PRN',
      'AUX',
      'NUL',
      'COM1',
      'COM2',
      'COM3',
      'COM4',
      'COM5',
      'COM6',
      'COM7',
      'COM8',
      'COM9',
      'LPT1',
      'LPT2',
      'LPT3',
      'LPT4',
      'LPT5',
      'LPT6',
      'LPT7',
      'LPT8',
      'LPT9',
    }.contains(id.toUpperCase());
