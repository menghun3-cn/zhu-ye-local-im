import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'screenshot_entry.dart';
import 'screenshot_index.dart';

/// Where this Device's screenshot history lives on disk.
///
/// One directory holds `index.json` plus one PNG per entry. The index is the
/// only file rewritten often; images are written atomically. Unreferenced
/// PNGs (for example after a crash or a damaged index) are left on disk and
/// never swept wholesale; a referenced entry whose PNG is missing is skipped
/// rather than left as a dead thumbnail. PNG files are deleted only when
/// explicitly removed via [remove] or evicted past [maxEntries] by [add].
///
/// Bounded at [maxEntries]: adding past the cap evicts the oldest, which is
/// also what keeps a folder of screenshots from growing without limit on a
/// machine that never cleans it.
final class ScreenshotLibrary {
  /// A library over [directory], created on first write.
  ScreenshotLibrary(this.directory, {this.maxEntries = 20});

  /// The directory `index.json` and the PNGs live in.
  final String directory;

  /// How many entries the history keeps.
  final int maxEntries;

  /// The index file's name inside [directory].
  static const indexFileName = 'index.json';

  late final _index = ScreenshotIndex('$directory/$indexFileName');

  /// Every entry, newest first, read from disk on every call so changes made
  /// by other window engines are immediately visible.
  Future<List<ScreenshotEntry>> entries() async {
    if (!await Directory(directory).exists()) return const [];
    return _index.locked(() async {
      final loaded = await _load();
      return List<ScreenshotEntry>.unmodifiable(loaded);
    });
  }

  /// Kept for call-site compatibility; [entries] always reads from disk.
  void reload() {}

  /// Records [png] as a new entry and returns it.
  ///
  /// [width] and [height] are the image's pixel size; the caller already
  /// knows them from the capture and pays nothing to say so.
  Future<ScreenshotEntry> add({
    required List<int> png,
    required int width,
    required int height,
    DateTime? at,
    String? id,
  }) => _index.locked(() async {
    final newId = id ?? _newId();
    _checkFileName('$newId.png');
    final resolved = ScreenshotEntry(
      id: newId,
      fileName: '$newId.png',
      createdAt: (at ?? DateTime.now()).toUtc(),
      width: width,
      height: height,
    );
    final list = await _load();
    await atomicWriteBytes(File(resolved.pathIn(directory)), png);
    final updated = [resolved, ...list];
    final kept = updated.take(maxEntries).toList();
    await _save(kept);
    for (final evicted in updated.skip(maxEntries)) {
      if (!kept.any((item) => item.fileName == evicted.fileName)) {
        await _deleteFile(evicted.fileName);
      }
    }
    return resolved;
  });

  /// Reads an entry's PNG bytes, or null when the file is gone.
  Future<Uint8List?> readPng(ScreenshotEntry entry) async {
    if (!isSafeImageFileName(entry.fileName)) return null;
    final file = File(entry.pathIn(directory));
    if (!await file.exists()) return null;
    try {
      return await file.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  /// Removes [entry] and its file.
  Future<void> remove(ScreenshotEntry entry) => _index.locked(() async {
    final list = await _load();
    final removedFiles = <String>{
      for (final item in list)
        if (item.id == entry.id && item.fileName == entry.fileName)
          item.fileName,
    };
    final remaining = [
      for (final item in list)
        if (item.id != entry.id || item.fileName != entry.fileName) item,
    ];
    await _save(remaining);
    for (final fileName in removedFiles) {
      if (!remaining.any((item) => item.fileName == fileName)) {
        await _deleteFile(fileName);
      }
    }
  });

  /// Replaces an entry's pixels in place — what the annotation editor does
  /// when the user marks up a history image.
  Future<void> replacePng(ScreenshotEntry entry, List<int> png) =>
      _index.locked(() async {
        _checkFileName(entry.fileName);
        await atomicWriteBytes(File(entry.pathIn(directory)), png);
      });

  /// 必须在 `_index.locked` 内调用（内部直接调用 `_index.write`，不可重入锁）。
  Future<List<ScreenshotEntry>> _load() async {
    final file = File(_index.path);
    if (!await file.exists()) return const [];
    final bytes = await file.readAsBytes();
    final decoded = <ScreenshotEntry>[];
    final seenIds = <String>{};
    final seenFiles = <String>{};
    var corrupted = false;
    try {
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is! List) {
        throw const FormatException('the index is a JSON array');
      }
      for (final item in raw) {
        try {
          if (item is! Map) {
            throw const FormatException('a screenshot entry must be an object');
          }
          final entry = ScreenshotEntry.fromJson(item.cast<String, Object?>());
          if (!seenIds.add(entry.id) || !seenFiles.add(entry.fileName)) {
            corrupted = true;
            continue;
          }
          decoded.add(entry);
        } on FormatException {
          corrupted = true;
        } on TypeError {
          corrupted = true;
        } on ArgumentError {
          corrupted = true;
        }
      }
    } on FormatException {
      corrupted = true;
      decoded.clear();
    } on TypeError {
      corrupted = true;
      decoded.clear();
    }
    final kept = <ScreenshotEntry>[];
    for (final entry in decoded) {
      if (await File(entry.pathIn(directory)).exists()) kept.add(entry);
    }
    if (corrupted) {
      // 先完整复制原文件字节做备份（失败则中止，绝不覆盖原索引），再原子写回有效记录。
      final backup = await backupCorruptIndex(file, bytes);
      await _save(kept);
      developer.log(
        '截图历史索引损坏，已备份到 ${backup.path} 并恢复 ${kept.length} 条记录',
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

  Future<void> _save(List<ScreenshotEntry> entries) async {
    await _index.write([for (final entry in entries) entry.toJson()]);
  }

  static void _checkFileName(String fileName) {
    if (!isSafeImageFileName(fileName)) {
      throw ArgumentError.value(fileName, 'fileName', '不安全的 PNG 文件名');
    }
  }

  String _newId() {
    final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final random = Random.secure().nextInt(0xFFFFFF).toRadixString(36);
    return '$stamp-$random';
  }
}
