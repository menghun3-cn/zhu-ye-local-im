import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

const _windowsDeviceNames = {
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
};

const _shortRetryDelays = [
  Duration(milliseconds: 20),
  Duration(milliseconds: 20),
  Duration(milliseconds: 20),
];

const _indexRetryDelays = [
  Duration(milliseconds: 20),
  Duration(milliseconds: 50),
  Duration(milliseconds: 100),
];

int _tempCounter = 0;
final Random _random = Random.secure();

/// 校验索引里的 PNG 文件名是否安全：仅允许当前目录下的普通 `.png` 文件，
/// 排除路径分隔符、盘符、控制字符以及 Windows 设备保留名（含 `CON.png` 等形式）。
bool isSafeImageFileName(String file) {
  if (file.length <= 4 || !file.endsWith('.png')) return false;
  if (file.startsWith('.')) return false;
  if (file.contains('/') || file.contains('\\') || file.contains(':')) {
    return false;
  }
  for (final codeUnit in file.codeUnits) {
    if (codeUnit < 0x20 || codeUnit == 0x7f) return false;
  }
  final baseName = file.substring(0, file.length - 4).toUpperCase();
  if (_windowsDeviceNames.contains(baseName)) return false;
  // Windows 按首个点之前的干名识别设备名，并忽略其尾部空格与点（如 `CON .png`）。
  final dotIndex = baseName.indexOf('.');
  final stem = (dotIndex < 0 ? baseName : baseName.substring(0, dotIndex))
      .replaceAll(RegExp(r'[ .]+$'), '');
  if (stem.isEmpty || _windowsDeviceNames.contains(stem)) return false;
  return true;
}

/// 将 [bytes] 通过同目录临时文件加原子改名写入 [file]，避免半截目标文件。
Future<void> atomicWriteBytes(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final temp = _uniqueTempFile(file.path);
  try {
    await temp.writeAsBytes(bytes, flush: true);
  } on FileSystemException {
    await _deleteTempQuietly(temp);
    rethrow;
  }
  await _renameWithRetry(temp, file.path, _shortRetryDelays);
}

/// 把损坏的索引原文件按字节复制到唯一的 `<原文件名>.corrupt-<时间戳>` 备份。
///
/// 必须在 [ScreenshotIndex.locked] 内调用；绝不改名移走原文件，也不覆盖已有备份。
Future<File> backupCorruptIndex(File file, List<int> originalBytes) async {
  final stamp = _formatBackupStamp(DateTime.now());
  var candidate = '${file.path}.corrupt-$stamp';
  var sequence = 1;
  while (await File(candidate).exists()) {
    candidate = '${file.path}.corrupt-$stamp-${sequence++}';
  }
  final backup = File(candidate);
  await atomicWriteBytes(backup, originalBytes);
  return backup;
}

File _uniqueTempFile(String targetPath) {
  final counter = _tempCounter++;
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final entropy = _random.nextInt(0xFFFFFFFF).toRadixString(16);
  return File('$targetPath.$pid.$stamp.$counter.$entropy.tmp');
}

Future<void> _renameWithRetry(
  File temp,
  String targetPath,
  List<Duration> retryDelays,
) async {
  for (var attempt = 0; ; attempt++) {
    try {
      await temp.rename(targetPath);
      return;
    } on FileSystemException {
      if (attempt >= retryDelays.length) {
        await _deleteTempQuietly(temp);
        rethrow;
      }
      await Future<void>.delayed(retryDelays[attempt]);
    }
  }
}

Future<void> _deleteTempQuietly(File temp) async {
  try {
    if (await temp.exists()) await temp.delete();
  } on FileSystemException {
    // 尽力清理失败时保留原写入异常向上抛出。
  }
}

String _formatBackupStamp(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  String three(int value) => value.toString().padLeft(3, '0');
  final year = time.year.toString().padLeft(4, '0');
  return '$year${two(time.month)}${two(time.day)}'
      '${two(time.hour)}${two(time.minute)}${two(time.second)}'
      '${three(time.millisecond)}';
}

final class ScreenshotIndex {
  ScreenshotIndex(this.path);

  final String path;
  static final _pending = <String, Future<void>>{};

  Future<Result> locked<Result>(Future<Result> Function() action) async {
    final previous = _pending[path];
    final done = Completer<void>();
    _pending[path] = done.future;
    try {
      if (previous != null) await previous;
      final guard = File('$path.lock');
      await guard.parent.create(recursive: true);
      final handle = await guard.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.blockingExclusive);
        return await action();
      } finally {
        await handle.close();
      }
    } finally {
      done.complete();
      if (_pending[path] == done.future) _pending.remove(path);
    }
  }

  Future<void> write(List<Map<String, Object?>> records) async {
    final content = const JsonEncoder.withIndent('  ').convert(records);
    final target = File(path);
    await target.parent.create(recursive: true);
    final temp = _uniqueTempFile(path);
    try {
      await temp.writeAsString(content, flush: true);
    } on FileSystemException {
      await _deleteTempQuietly(temp);
      rethrow;
    }
    await _renameWithRetry(temp, path, _indexRetryDelays);
  }
}
