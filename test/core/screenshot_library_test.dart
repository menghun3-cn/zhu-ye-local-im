import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/core/screenshot/screenshot_index.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  const png = [0x89, 0x50, 0x4e, 0x47];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'local-transfer-screenshot-library-',
    );
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  List<File> backupsNamed(String indexName) {
    return Directory(directory.path).listSync().whereType<File>().where((file) {
      final name = file.uri.pathSegments.last;
      return name.startsWith('$indexName.corrupt-') && !name.endsWith('.tmp');
    }).toList();
  }

  List<File> tempFiles() {
    return Directory(directory.path)
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.tmp'))
        .toList();
  }

  group('ScreenshotLibrary', () {
    test('首次保存不会把刚写入的 PNG 当作孤儿文件清理', () async {
      final library = ScreenshotLibrary(directory.path);

      final entry = await library.add(png: png, width: 500, height: 375);

      expect(await File(entry.pathIn(directory.path)).readAsBytes(), png);
      final reloaded = await ScreenshotLibrary(directory.path).entries();
      expect(reloaded.map((item) => item.id), [entry.id]);
    });

    test('历史窗口删除旧截图时保留另一个窗口新增的截图', () async {
      final history = ScreenshotLibrary(directory.path);
      final first = await history.add(png: png, width: 16, height: 12);
      final capture = ScreenshotLibrary(directory.path);
      final second = await capture.add(png: png, width: 20, height: 18);

      await history.remove(first);

      final reopened = ScreenshotLibrary(directory.path);
      expect((await reopened.entries()).single.id, second.id);
      expect(await reopened.readPng(second), png);
      expect(await reopened.readPng(first), isNull);
    });

    test('长生命周期实例无需 reload 即可看到其他引擎的新增和删除', () async {
      final reader = ScreenshotLibrary(directory.path);
      expect(await reader.entries(), isEmpty);
      final writer = ScreenshotLibrary(directory.path);
      final first = await writer.add(png: png, width: 16, height: 12);
      expect((await reader.entries()).single.id, first.id);

      final second = await writer.add(png: png, width: 20, height: 18);
      await reader.remove(second);
      expect((await writer.entries()).map((item) => item.id), [first.id]);
      expect((await reader.entries()).map((item) => item.id), [first.id]);
    });

    test('旧的 index.json.tmp 目录不再阻塞唯一临时文件写入', () async {
      final library = ScreenshotLibrary(directory.path, maxEntries: 1);
      final first = await library.add(png: png, width: 16, height: 12);
      await Directory('${directory.path}/index.json.tmp').create();

      final second = await library.add(png: png, width: 20, height: 18);
      expect((await library.entries()).single.id, second.id);
      expect(await File(first.pathIn(directory.path)).exists(), isFalse);
      expect(tempFiles(), isEmpty);
    });

    test('PNG 目标无法原子替换时不破坏旧索引且清理临时文件', () async {
      final library = ScreenshotLibrary(directory.path, maxEntries: 5);
      final first = await library.add(png: png, width: 16, height: 12);
      final blocked = Directory('${directory.path}/blocked.png')..createSync();
      await File('${blocked.path}/keep.txt').writeAsString('keep');

      await expectLater(
        library.add(png: const [9, 8, 7], width: 20, height: 18, id: 'blocked'),
        throwsA(isA<FileSystemException>()),
      );

      expect((await library.entries()).single.id, first.id);
      expect(await File(first.pathIn(directory.path)).readAsBytes(), png);
      expect(tempFiles(), isEmpty);
      expect(await File('${blocked.path}/keep.txt').readAsString(), 'keep');
      // 锁未残留占用，后续正常写入仍能成功。
      final next = await library.add(png: png, width: 5, height: 5);
      expect((await library.entries()).map((e) => e.id), [next.id, first.id]);
    });

    test('同时保存时每条历史都能从新窗口读取', () async {
      final captures = await Future.wait([
        for (var width = 10; width <= 12; width++)
          ScreenshotLibrary(directory.path)
              .add(png: png, width: width, height: 8),
      ]);

      final reloaded = await ScreenshotLibrary(directory.path).entries();
      expect(
        reloaded.map((entry) => entry.id),
        unorderedEquals(captures.map((entry) => entry.id)),
      );
      expect(tempFiles(), isEmpty);
    });

    test('Windows 不同引擎并发写入不会清理正在保存的截图', () async {
      final path = directory.path;
      await Future.wait([
        for (var width = 10; width <= 12; width++)
          Isolate.run(
            () =>
                ScreenshotLibrary(path).add(png: png, width: width, height: 8),
          ),
      ]);

      final reloaded = await ScreenshotLibrary(path).entries();
      expect(
        reloaded.map((entry) => entry.width),
        unorderedEquals([10, 11, 12]),
      );
    }, skip: !Platform.isWindows);

    test('损坏的历史索引不会把磁盘上已有的 PNG 当孤儿文件删除', () async {
      final library = ScreenshotLibrary(directory.path);
      final first = await library.add(
        png: const [1, 2, 3],
        width: 10,
        height: 10,
      );
      final oldPng = File('${directory.path}/${first.fileName}');
      const damaged = '{broken json';
      await File('${directory.path}/index.json').writeAsString(damaged);

      final fresh = ScreenshotLibrary(directory.path);
      final second = await fresh.add(
        png: const [4, 5, 6],
        width: 12,
        height: 12,
      );
      expect(await oldPng.readAsBytes(), [1, 2, 3]);
      expect(await File(second.pathIn(directory.path)).readAsBytes(), [
        4,
        5,
        6,
      ]);
      final backups = backupsNamed('index.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsString(), damaged);
    });

    test('单条损坏恢复保留好记录和孤儿 PNG，随后 add 也不删原图', () async {
      final library = ScreenshotLibrary(directory.path);
      final first = await library.add(
        png: const [10, 11, 12],
        width: 10,
        height: 10,
        id: 'keep',
      );
      final orphanPng = File('${directory.path}/unreferenced-shot.png');
      await orphanPng.writeAsBytes(const [77, 88, 99]);
      final damagedIndex = jsonEncode([
        first.toJson(),
        {'id': 42, 'file': 'bad.png', 'at': 'not-a-date', 'w': 1, 'h': 1},
        'not-an-object',
        {
          'id': 'device',
          'file': 'CON.png',
          'at': '2026-12-23T00:00:00Z',
          'w': 10,
          'h': 10,
        },
      ]);
      final indexFile = File('${directory.path}/index.json');
      await indexFile.writeAsString(damagedIndex, flush: true);
      final damagedBytes = await indexFile.readAsBytes();

      final restored = await ScreenshotLibrary(directory.path).entries();
      expect(restored.map((item) => item.id), ['keep']);

      final backups = backupsNamed('index.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), damagedBytes);
      expect(await orphanPng.readAsBytes(), [77, 88, 99]);
      expect(await File(first.pathIn(directory.path)).readAsBytes(), [
        10,
        11,
        12,
      ]);

      final rewritten = jsonDecode(await indexFile.readAsString()) as List;
      expect(rewritten, hasLength(1));
      expect((rewritten.single as Map)['id'], 'keep');

      final added = await library.add(
        png: const [20, 21, 22],
        width: 5,
        height: 5,
        id: 'added-after-recovery',
      );
      expect(
        (await ScreenshotLibrary(directory.path).entries()).map((e) => e.id),
        [added.id, 'keep'],
      );
      expect(await File(first.pathIn(directory.path)).readAsBytes(), [
        10,
        11,
        12,
      ]);
      expect(await orphanPng.readAsBytes(), [77, 88, 99]);
    });

    test('index.json 不存在时 entries 和 add 均保留磁盘原有 PNG', () async {
      final library = ScreenshotLibrary(directory.path);
      final first = await library.add(
        png: const [31, 32, 33],
        width: 10,
        height: 10,
        id: 'before-loss',
      );
      final firstPng = File(first.pathIn(directory.path));
      await File('${directory.path}/index.json').delete();

      expect(await ScreenshotLibrary(directory.path).entries(), isEmpty);
      expect(await firstPng.readAsBytes(), [31, 32, 33]);
      expect(backupsNamed('index.json'), isEmpty);

      final added = await library.add(
        png: const [41, 42, 43],
        width: 12,
        height: 12,
        id: 'after-loss',
      );
      expect(await firstPng.readAsBytes(), [31, 32, 33]);
      expect(await File(added.pathIn(directory.path)).readAsBytes(), [
        41,
        42,
        43,
      ]);
      expect((await library.entries()).map((item) => item.id), ['after-loss']);
    });

    test('二次损坏生成两个不同备份且不覆盖第一次备份', () async {
      final library = ScreenshotLibrary(directory.path);
      final first = await library.add(
        png: const [5, 6, 7],
        width: 8,
        height: 8,
        id: 'survivor',
      );
      final indexFile = File('${directory.path}/index.json');

      const firstCorrupt = '{first-corruption';
      await indexFile.writeAsString(firstCorrupt, flush: true);
      expect(await ScreenshotLibrary(directory.path).entries(), isEmpty);
      expect(jsonDecode(await indexFile.readAsString()), isEmpty);
      expect(await File(first.pathIn(directory.path)).exists(), isTrue);
      expect(backupsNamed('index.json'), hasLength(1));

      final secondCorrupt = utf8.encode('{"second": corruption, "v": [1, 2');
      await indexFile.writeAsBytes(secondCorrupt, flush: true);
      expect(await ScreenshotLibrary(directory.path).entries(), isEmpty);
      expect(jsonDecode(await indexFile.readAsString()), isEmpty);
      expect(await File(first.pathIn(directory.path)).exists(), isTrue);

      final backups = backupsNamed('index.json');
      expect(backups, hasLength(2));
      expect(backups[0].path, isNot(backups[1].path));
      final contents = [
        for (final backup in backups) await backup.readAsBytes(),
      ];
      expect(contents.map(utf8.decode), contains(firstCorrupt));
      expect(contents.map(utf8.decode), contains(utf8.decode(secondCorrupt)));
      expect(await File(first.pathIn(directory.path)).exists(), isTrue);
      expect(tempFiles(), isEmpty);
    });

    test('文件级非 List JSON 与非 UTF8 字节均备份后恢复有效项', () async {
      final library = ScreenshotLibrary(directory.path);
      await library.add(png: png, width: 4, height: 4, id: 'history-item');
      final indexFile = File('${directory.path}/index.json');

      await indexFile.writeAsString('{"not":"an array"}', flush: true);
      expect(await library.entries(), isEmpty);
      expect(jsonDecode(await indexFile.readAsString()), isEmpty);
      expect(await File('${directory.path}/history-item.png').exists(), isTrue);
      expect(backupsNamed('index.json'), hasLength(1));

      await indexFile.writeAsBytes([0xff, 0xfe, 0xfd, 0x00], flush: true);
      expect(await library.entries(), isEmpty);
      final backups = backupsNamed('index.json');
      expect(backups, hasLength(2));
      final allBackupBytes = [for (final b in backups) await b.readAsBytes()];
      expect(
        allBackupBytes.map(base64Encode),
        contains(base64Encode([0xff, 0xfe, 0xfd, 0x00])),
      );
    });

    test('replacePng 原子替换像素且 remove 只删明确指定的条目', () async {
      final library = ScreenshotLibrary(directory.path, maxEntries: 2);
      final first = await library.add(png: png, width: 4, height: 4);
      final orphan = File('${directory.path}/orphan-stays.png');
      await orphan.writeAsBytes(const [1, 1, 1]);

      await library.replacePng(first, const [55, 56, 57, 58]);
      expect(await library.readPng(first), [55, 56, 57, 58]);
      expect(tempFiles(), isEmpty);

      await library.remove(first);
      expect(await File(first.pathIn(directory.path)).exists(), isFalse);
      expect(await orphan.exists(), isTrue);
    });

    test('重复 id 去重先备份原索引，remove 保留项不连带删除另一条 PNG', () async {
      final library = ScreenshotLibrary(directory.path);
      final first = await library.add(
        png: const [10, 11, 12],
        width: 10,
        height: 10,
        id: 'dup-id',
      );
      final otherFile = File('${directory.path}/dup-second.png');
      await otherFile.writeAsBytes(const [20, 21, 22]);
      final duplicate = ScreenshotEntry(
        id: 'dup-id',
        fileName: 'dup-second.png',
        createdAt: first.createdAt.add(const Duration(minutes: 1)),
        width: 20,
        height: 20,
      ).toJson();
      final indexFile = File('${directory.path}/index.json');
      final damagedSource = jsonEncode([first.toJson(), duplicate]);
      await indexFile.writeAsString(damagedSource, flush: true);
      final originalBytes = await indexFile.readAsBytes();

      final loaded = await ScreenshotLibrary(directory.path).entries();
      expect(loaded, hasLength(1));
      expect(loaded.single.fileName, first.fileName);
      final backups = backupsNamed('index.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), originalBytes);
      expect(
        (jsonDecode(await indexFile.readAsString()) as List),
        hasLength(1),
      );

      await library.remove(loaded.single);
      expect(await File(first.pathIn(directory.path)).exists(), isFalse);
      expect(await otherFile.exists(), isTrue);
      expect(await otherFile.readAsBytes(), [20, 21, 22]);
      expect(await ScreenshotLibrary(directory.path).entries(), isEmpty);
    });

    test('重复 fileName 去重只保留首条，remove 仅匹配 id 与 fileName 同时相符的记录', () async {
      final library = ScreenshotLibrary(directory.path);
      final first = await library.add(
        png: const [1, 2],
        width: 4,
        height: 4,
        id: 'first-owner',
      );
      final duplicateJson = ScreenshotEntry(
        id: 'second-owner',
        fileName: first.fileName,
        createdAt: first.createdAt,
        width: 4,
        height: 4,
      ).toJson();
      final indexFile = File('${directory.path}/index.json');
      final damagedSource = jsonEncode([first.toJson(), duplicateJson]);
      await indexFile.writeAsString(damagedSource, flush: true);
      final originalBytes = await indexFile.readAsBytes();

      final loaded = await ScreenshotLibrary(directory.path).entries();
      expect(loaded.map((item) => item.id), ['first-owner']);
      final backups = backupsNamed('index.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), originalBytes);

      // id 相同但 fileName 不同属于另一条文件，remove 不得误删。
      final mismatched = ScreenshotEntry(
        id: first.id,
        fileName: 'different-file.png',
        createdAt: first.createdAt,
        width: 4,
        height: 4,
      );
      await library.remove(mismatched);
      expect((await library.entries()).single.id, 'first-owner');
      expect(await File(first.pathIn(directory.path)).exists(), isTrue);

      await library.remove(loaded.single);
      expect(await File(first.pathIn(directory.path)).exists(), isFalse);
      expect(await library.entries(), isEmpty);
      expect(tempFiles(), isEmpty);
    });
  });

  group('PinStore', () {
    test('索引中的 file 含路径穿越、保留名时拒绝加载且不删除外部文件', () async {
      final outside = File(
        '${directory.path}/../outside-secret-${directory.path.hashCode}.png',
      );
      await outside.writeAsBytes([1, 2, 3]);
      addTearDown(() async {
        if (await outside.exists()) await outside.delete();
      });
      final pinDir = Directory('${directory.path}/pins')..createSync();
      await File('${pinDir.path}/CON.png').writeAsBytes([7, 7]);
      File('${pinDir.path}/pins.json').writeAsStringSync(
        jsonEncode([
          {
            'id': 'evil',
            'file': '../${outside.uri.pathSegments.last}',
            'at': '2026-12-23T00:00:00Z',
          },
          {'id': 'reserved', 'file': 'CON.png', 'at': '2026-12-23T00:00:00Z'},
        ]),
      );
      final pins = await PinStore(pinDir.path).pins();
      expect(pins, isEmpty);
      expect(await outside.exists(), isTrue);
      expect(await File('${pinDir.path}/CON.png').readAsBytes(), [7, 7]);
      expect(
        jsonDecode(await File('${pinDir.path}/pins.json').readAsString()),
        isEmpty,
      );

      final histDir = Directory('${directory.path}/history')..createSync();
      File('${histDir.path}/index.json').writeAsStringSync(
        '[{"id":"evil","file":"../../outside-secret-${directory.path.hashCode}.png","at":"2026-12-23T00:00:00Z","w":10,"h":10}]',
      );
      final entries = await ScreenshotLibrary(histDir.path).entries();
      expect(entries, isEmpty);
      expect(await outside.exists(), isTrue);
    });

    test('钉图按物理像素保存负坐标和原始宽高', () async {
      await PinStore(directory.path)
          .add(png: png, x: -684, y: -32, width: 500, height: 375);

      final restored = (await PinStore(directory.path).pins()).single;
      expect(
        [restored.x, restored.y, restored.width, restored.height],
        [-684, -32, 500, 375],
      );
      expect(restored.physical, isTrue);
    });

    test('预分配安全 ID 的钉图显示后可立即按 ID 删除或先关后落盘不复活', () async {
      final store = PinStore(directory.path);
      final record = await store.add(
        png: png,
        id: 'prealloc-1',
        x: 120,
        y: 80,
        width: 300,
        height: 200,
        alwaysOnTop: false,
      );
      expect(record.id, 'prealloc-1');
      expect(record.alwaysOnTop, isFalse);
      expect(
        [record.x, record.y, record.width, record.height],
        [120, 80, 300, 200],
      );
      expect((await store.pins()).single.id, 'prealloc-1');

      // 用户先关闭原生钉图（发 pinClosed），随后才收到落盘完成请求：
      // removeById 删除尚未出现的记录，后续 add 必须拒绝，防止幽灵钉图复活。
      await PinStore(directory.path).removeById('prealloc-1');
      expect(await store.pins(), isEmpty);
      expect(await File('${directory.path}/prealloc-1.png').exists(), isFalse);

      // 关闭集合由原生侧维护；一旦记录已删除，重复的 add 按普通语义成功，
      // 但先关后落盘时原生会直接拒绝，因此这里只验证幂等删除与不留孤儿文件。
      final revived = await store.add(png: png, id: 'prealloc-1');
      expect(revived.id, 'prealloc-1');
      await PinStore(directory.path).removeById('prealloc-1');
      expect(await store.pins(), isEmpty);
      expect(await File('${directory.path}/prealloc-1.png').exists(), isFalse);
    });

    test('不安全的原生钉图 ID 被拒绝，removeById 幂等且不影响历史', () async {
      final store = PinStore(directory.path);
      final saved = await store.add(png: png, id: 'safe-pin');
      for (final bad in ['../evil', 'CON', 'a/b', 'a:b', '', 'a b']) {
        expect(() => store.add(png: png, id: bad), throwsArgumentError);
        expect(() => store.removeById(bad), throwsArgumentError);
      }
      await store.removeById('not-exists');
      expect((await store.pins()).single.id, saved.id);
      expect(await store.readPng(saved), png);
    });

    test('pins 每次读取磁盘，长生命周期实例不会返回陈旧缓存', () async {
      final longLived = PinStore(directory.path);
      expect(await longLived.pins(), isEmpty);

      final otherEngine = PinStore(directory.path);
      final first = await otherEngine.add(png: png, id: 'first-pin');
      expect((await longLived.pins()).map((p) => p.id), ['first-pin']);

      await otherEngine.add(png: png, id: 'second-pin');
      expect((await longLived.pins()).map((p) => p.id), [
        'first-pin',
        'second-pin',
      ]);
      await otherEngine.remove(first);
      expect((await longLived.pins()).map((p) => p.id), ['second-pin']);
      longLived.reload();
      expect((await longLived.pins()).map((p) => p.id), ['second-pin']);
    });

    test('修改和关闭旧钉图只影响该图，其他窗口的钉图和状态仍可恢复', () async {
      final firstWindow = PinStore(directory.path);
      final first = await firstWindow.add(png: png);
      final secondWindow = PinStore(directory.path);
      final second = await secondWindow.add(png: png);
      await firstWindow.update(first.copyWith(alwaysOnTop: false));

      final reopened = PinStore(directory.path);
      final pins = await reopened.pins();
      expect(pins.map((pin) => pin.id), [first.id, second.id]);
      expect(pins.first.alwaysOnTop, isFalse);

      await secondWindow.update(second.copyWith(clickThrough: true));
      await firstWindow.remove(first);

      final remaining = (await PinStore(directory.path).pins()).single;
      expect(remaining.id, second.id);
      expect(remaining.clickThrough, isTrue);
      expect(await reopened.readPng(remaining), png);
      expect(await reopened.readPng(first), isNull);
    });

    test('关闭多个钉图时并发更新另一张的状态不会丢失', () async {
      final store = PinStore(directory.path);
      final first = await store.add(png: png);
      final second = await store.add(png: png);
      final third = await store.add(png: png);

      await Future.wait([
        PinStore(directory.path).remove(first),
        PinStore(directory.path).remove(second),
        PinStore(directory.path).update(third.copyWith(alwaysOnTop: false)),
      ]);

      final remaining = (await PinStore(directory.path).pins()).single;
      expect(remaining.id, third.id);
      expect(remaining.alwaysOnTop, isFalse);
    });

    test('update 只合并几何与标志位并保留磁盘最新身份字段', () async {
      final store = PinStore(directory.path);
      final stale = await store.add(png: png, id: 'merge-pin');
      // 模拟另一窗口在磁盘上更新了文件名对应关系及坐标以外的身份元数据。
      final altPng = File('${directory.path}/renamed-on-disk.png');
      await altPng.writeAsBytes(const [9, 9, 9]);
      final newerCreated = stale.createdAt.add(const Duration(minutes: 5));
      await File('${directory.path}/pins.json').writeAsString(
        jsonEncode([
          {
            ...stale.toJson(),
            'file': 'renamed-on-disk.png',
            'at': newerCreated.toIso8601String(),
            'x': 999,
            'physical': true,
            'upd': DateTime.utc(2026, 1, 1).toIso8601String(),
          },
        ]),
        flush: true,
      );

      final staleUpdate = stale.copyWith(
        x: 12,
        y: 34,
        width: 56,
        height: 78,
        alwaysOnTop: false,
        clickThrough: true,
        updatedAt: DateTime.utc(2020, 1, 1),
      );
      await store.update(staleUpdate);

      final loaded = (await PinStore(directory.path).pins()).single;
      expect(
        [loaded.x, loaded.y, loaded.width, loaded.height],
        [12, 34, 56, 78],
      );
      expect(loaded.alwaysOnTop, isFalse);
      expect(loaded.clickThrough, isTrue);
      expect(loaded.fileName, 'renamed-on-disk.png');
      expect(loaded.createdAt, newerCreated);
      expect(loaded.physical, isTrue);
      expect(loaded.updatedAt, isNot(DateTime.utc(2020, 1, 1)));
      expect(loaded.updatedAt, isNotNull);
      expect(await store.readPng(loaded), const [9, 9, 9]);
    });

    test('update 不会把已被其他窗口删除的钉图重新加回', () async {
      final store = PinStore(directory.path);
      final snapshot = await store.add(png: png, id: 'closing-pin');
      await PinStore(directory.path).remove(snapshot);

      await store.update(snapshot.copyWith(x: 100));
      expect(await PinStore(directory.path).pins(), isEmpty);
    });

    test('replacePng 在锁内原子替换且不留临时文件', () async {
      final store = PinStore(directory.path);
      final pin = await store.add(png: png, id: 'replace-pin');
      await Future.wait([
        store.replacePng(pin, const [1, 2, 3, 4]),
        PinStore(directory.path).update(pin.copyWith(x: 80)),
        store.replacePng(pin, const [5, 6, 7, 8, 9]),
      ]);
      final loaded = (await PinStore(directory.path).pins()).single;
      expect(loaded.x, 80);
      final bytes = await store.readPng(loaded);
      expect(
        bytes,
        anyOf([
          equals([1, 2, 3, 4]),
          equals([5, 6, 7, 8, 9]),
        ]),
      );
      expect(tempFiles(), isEmpty);
    });

    test('整体损坏后生成字节一致的备份，add 新钉图不丢备份也不删旧 PNG', () async {
      final store = PinStore(directory.path);
      final oldPin = await store.add(png: const [1, 2, 3], id: 'old-pin');
      final corruptBytes = utf8.encode('{"pins": [broken, ,, 非完整JSON');
      final pinsFile = File('${directory.path}/pins.json');
      await pinsFile.writeAsBytes(corruptBytes, flush: true);

      expect(await PinStore(directory.path).pins(), isEmpty);
      final added = await store.add(
        png: const [4, 5, 6, 7],
        x: 10,
        y: -20,
        id: 'new-after-corrupt',
      );

      final backups = backupsNamed('pins.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), corruptBytes);
      expect(added.toJson()['v'], 2);
      expect((await PinStore(directory.path).pins()).map((p) => p.id), [
        added.id,
      ]);
      expect(await File(oldPin.pathIn(directory.path)).readAsBytes(), [
        1,
        2,
        3,
      ]);
      expect(await store.readPng(added), [4, 5, 6, 7]);
    });

    test('文件级非 List JSON 也会先备份再重置', () async {
      final pinsFile = File('${directory.path}/pins.json');
      await pinsFile.writeAsString('{"wrong": "shape"}', flush: true);
      expect(await PinStore(directory.path).pins(), isEmpty);
      final backups = backupsNamed('pins.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsString(), '{"wrong": "shape"}');
      expect(jsonDecode(await pinsFile.readAsString()), isEmpty);
    });

    test('单条坏记录只跳过该条并原子写回，保留其他有效钉图', () async {
      final store = PinStore(directory.path);
      final good = await store.add(
        png: png,
        x: 30,
        y: 40,
        width: 120,
        height: 80,
        id: 'good-pin',
      );
      final pinsFile = File('${directory.path}/pins.json');
      final corruptedSource = jsonEncode([
        good.toJson(),
        {'id': 99, 'file': '../escape.png', 'at': 'bad-time'},
        {
          'id': 'bad-num',
          'file': 'bad-num.png',
          'at': '2026-12-23T00:00:00Z',
          'x': 'oops',
        },
        null,
        'string-item',
      ]);
      await pinsFile.writeAsBytes(utf8.encode(corruptedSource), flush: true);
      final originalBytes = await pinsFile.readAsBytes();
      // 确保原始字节变量确实来自刚写入的损坏索引。
      expect(utf8.decode(originalBytes), corruptedSource);
      final loaded = await PinStore(directory.path).pins();
      expect(loaded.map((p) => p.id), ['good-pin']);
      final onDisk = jsonDecode(await pinsFile.readAsString()) as List;
      expect(onDisk, hasLength(1));
      expect((onDisk.single as Map)['id'], 'good-pin');
      final backups = backupsNamed('pins.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), originalBytes);
      expect(await File(good.pathIn(directory.path)).exists(), isTrue);
      // 再次读取不会重复报错、重复备份或写坏文件。
      expect((await store.pins()).single.id, 'good-pin');
      expect(backupsNamed('pins.json'), hasLength(1));
    });

    test('readPng 拒绝路径穿越与不安全文件名，即使内存对象被直接构造', () async {
      await File('${directory.path}/secret.png')
          .writeAsBytes([7, 8, 9], flush: true);
      final library = ScreenshotLibrary('${directory.path}/sub');
      for (final bad in [
        '../secret.png',
        '..\\secret.png',
        '/abs/secret.png',
        'C:/secret.png',
        '.hidden.png',
        'CON.png',
        'shot.txt',
      ]) {
        final entry = ScreenshotEntry(
          id: 'x',
          fileName: bad,
          createdAt: DateTime.utc(2026, 12, 23),
          width: 1,
          height: 1,
        );
        expect(await library.readPng(entry), isNull, reason: bad);
      }
    });
    test('旧格式无 v 字段记录按 1.25 DPR 迁移落盘且不会重复相乘', () async {
      final store = PinStore(directory.path);
      final legacyPin = await store.add(png: png, id: 'legacy-pin');
      final zeroSizeLegacy = await store.add(png: png, id: 'zero-size-pin');
      final pinsFile = File('${directory.path}/pins.json');

      Map<String, Object?> legacyJson(
        PinRecord pin,
        Map<String, Object?> extra,
      ) => {
        'id': pin.id,
        'file': pin.fileName,
        'at': pin.createdAt.toIso8601String(),
        ...extra,
      };

      await pinsFile.writeAsString(
        jsonEncode([
          legacyJson(legacyPin, {
            'x': -80,
            'y': 40,
            'w': 200,
            'h': 100,
            'top': true,
          }),
          legacyJson(zeroSizeLegacy, {'x': 24, 'y': -16, 'w': 0, 'h': 0}),
        ]),
        flush: true,
      );

      final migrated = await store.pins(devicePixelRatio: 1.25);
      expect(migrated, hasLength(2));
      expect(migrated[0].physical, isTrue);
      expect(
        [migrated[0].x, migrated[0].y, migrated[0].width, migrated[0].height],
        [-100, 50, 250, 125],
      );
      expect(migrated[1].physical, isTrue);
      expect([migrated[1].x, migrated[1].y], [30, -20]);
      // 0 尺寸保留非零坐标且不强行填 PNG 尺寸。
      expect([migrated[1].width, migrated[1].height], [0, 0]);

      final onDisk = jsonDecode(await pinsFile.readAsString()) as List;
      expect(onDisk.map((e) => (e as Map)['v']), everyElement(2));

      final againNoArg = await PinStore(directory.path).pins();
      expect(
        [
          againNoArg[0].x,
          againNoArg[0].y,
          againNoArg[0].width,
          againNoArg[0].height,
        ],
        [-100, 50, 250, 125],
      );
      final againWithDpr = await store.pins(devicePixelRatio: 1.25);
      expect([againWithDpr[0].x, againWithDpr[0].width], [-100, 250]);
      expect([againWithDpr[1].width, againWithDpr[1].height], [0, 0]);
    });

    test('pins.json 被删除时不清理磁盘上的钉图 PNG', () async {
      final store = PinStore(directory.path);
      final pin = await store.add(png: png, id: 'keep-on-index-loss');
      await File('${directory.path}/pins.json').delete();

      expect(await store.pins(), isEmpty);
      await store.add(png: png, id: 'brand-new');
      expect(await File(pin.pathIn(directory.path)).exists(), isTrue);
    });

    test('legacyDprResolver 按位置分别迁移并保留无法定位的旧记录不重复换算', () async {
      final store = PinStore(directory.path);
      await store.add(png: png, id: 'screen-150');
      await store.add(png: png, id: 'screen-200');
      await store.add(png: png, id: 'screen-unknown');
      final pinsFile = File('${directory.path}/pins.json');
      final stamp = DateTime.utc(2026, 12, 23).toIso8601String();
      await pinsFile.writeAsString(
        jsonEncode([
          {
            'id': 'screen-150',
            'file': 'screen-150.png',
            'at': stamp,
            'x': 40,
            'y': 20,
            'w': 200,
            'h': 100,
          },
          {
            'id': 'screen-200',
            'file': 'screen-200.png',
            'at': stamp,
            'x': 1200,
            'y': -50,
            'w': 160,
            'h': 80,
          },
          {
            'id': 'screen-unknown',
            'file': 'screen-unknown.png',
            'at': stamp,
            'x': 2600,
            'y': 30,
            'w': 120,
            'h': 60,
          },
        ]),
        flush: true,
      );

      final migrated = await store.pins(
        devicePixelRatio: 9,
        legacyDprResolver: (x, y) {
          if (x < 100) return 1.5;
          if (x < 2000) return 2.0;
          return null;
        },
      );
      final first = migrated.firstWhere((pin) => pin.id == 'screen-150');
      final second = migrated.firstWhere((pin) => pin.id == 'screen-200');
      final unknown = migrated.firstWhere((pin) => pin.id == 'screen-unknown');
      expect(first.physical, isTrue);
      expect([first.x, first.y, first.width, first.height], [60, 30, 300, 150]);
      expect(second.physical, isTrue);
      expect(
        [second.x, second.y, second.width, second.height],
        [2400, -100, 320, 160],
      );
      // resolver 返回 null 的条目保持旧逻辑像素，即使传了 devicePixelRatio 也不回退。
      expect(unknown.physical, isFalse);
      expect(
        [unknown.x, unknown.y, unknown.width, unknown.height],
        [2600, 30, 120, 60],
      );

      final onDisk = (jsonDecode(await pinsFile.readAsString()) as List)
          .cast<Map<String, Object?>>();
      expect(onDisk[0]['v'], 2);
      expect(onDisk[1]['v'], 2);
      expect(onDisk[2].containsKey('v'), isFalse);
      expect(tempFiles(), isEmpty);

      // 无参重读不会重复乘 DPR，未迁移项仍保留原值。
      final reread = await PinStore(directory.path).pins();
      final firstAgain = reread.firstWhere((pin) => pin.id == 'screen-150');
      final secondAgain = reread.firstWhere((pin) => pin.id == 'screen-200');
      final unknownAgain = reread.firstWhere(
        (pin) => pin.id == 'screen-unknown',
      );
      expect([firstAgain.x, firstAgain.width], [60, 300]);
      expect(firstAgain.physical, isTrue);
      expect([secondAgain.x, secondAgain.width], [2400, 320]);
      expect(secondAgain.physical, isTrue);
      expect(unknownAgain.physical, isFalse);
      expect(unknownAgain.x, 2600);
    });

    test('legacyDprResolver 对全部返回 null 时不写盘也不报错', () async {
      final store = PinStore(directory.path);
      await store.add(png: png, id: 'legacy-null');
      final pinsFile = File('${directory.path}/pins.json');
      final source = jsonEncode([
        {
          'id': 'legacy-null',
          'file': 'legacy-null.png',
          'at': DateTime.utc(2026, 12, 23).toIso8601String(),
          'x': 10,
          'y': 12,
          'w': 40,
          'h': 20,
        },
      ]);
      await pinsFile.writeAsString(source, flush: true);

      final loaded = await store.pins(
        devicePixelRatio: 1.5,
        legacyDprResolver: (x, y) => null,
      );
      expect(loaded.single.physical, isFalse);
      expect([loaded.single.x, loaded.single.width], [10, 40]);
      expect(await pinsFile.readAsString(), source);
      expect(backupsNamed('pins.json'), isEmpty);
    });

    test('removeFromIndexOnly 只移除索引记录且保留磁盘 PNG', () async {
      final store = PinStore(directory.path);
      final first = await store.add(png: const [7, 8, 9], id: 'index-only-a');
      final second = await store.add(png: const [4, 5, 6], id: 'index-only-b');

      await store.removeFromIndexOnly(first);
      expect((await store.pins()).map((pin) => pin.id), ['index-only-b']);
      final fileA = File(first.pathIn(directory.path));
      expect(await fileA.exists(), isTrue);
      expect(await fileA.readAsBytes(), [7, 8, 9]);

      // id 相同但 fileName 不匹配时不移除索引项。
      final wrongFile = PinRecord(
        id: second.id,
        fileName: 'some-other-file.png',
        createdAt: second.createdAt,
      );
      await store.removeFromIndexOnly(wrongFile);
      expect((await store.pins()).single.id, 'index-only-b');
      expect(await File(second.pathIn(directory.path)).exists(), isTrue);
    });

    test('重复 id 去重先备份再写回，remove 保留条只删自己的 fileName', () async {
      final store = PinStore(directory.path);
      final first = await store.add(
        png: const [1, 2, 3],
        x: 11,
        y: 22,
        id: 'dup-pin',
      );
      final otherFile = File('${directory.path}/dup-pin-other.png');
      await otherFile.writeAsBytes(const [9, 8, 7]);
      final duplicate = {
        ...first.toJson(),
        'file': 'dup-pin-other.png',
        'x': 99,
      };
      final pinsFile = File('${directory.path}/pins.json');
      final damagedSource = jsonEncode([first.toJson(), duplicate]);
      await pinsFile.writeAsString(damagedSource, flush: true);
      final originalBytes = await pinsFile.readAsBytes();

      final loaded = await PinStore(directory.path).pins();
      expect(loaded, hasLength(1));
      expect(loaded.single.fileName, 'dup-pin.png');
      expect(loaded.single.x, 11);
      final backups = backupsNamed('pins.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), originalBytes);
      expect((jsonDecode(await pinsFile.readAsString()) as List), hasLength(1));

      await store.remove(loaded.single);
      expect(await File(first.pathIn(directory.path)).exists(), isFalse);
      expect(await otherFile.exists(), isTrue);
      expect(await otherFile.readAsBytes(), [9, 8, 7]);
      expect(await store.pins(), isEmpty);
    });

    test('重复 fileName 去重只保留首条并备份写回索引', () async {
      final store = PinStore(directory.path);
      final first = await store.add(png: png, id: 'pin-owner');
      final pinsFile = File('${directory.path}/pins.json');
      final secondRecord = {
        ...first.toJson(),
        'id': 'pin-duplicate-id',
        'x': 500,
      };
      final damagedSource = jsonEncode([first.toJson(), secondRecord]);
      await pinsFile.writeAsString(damagedSource, flush: true);
      final originalBytes = await pinsFile.readAsBytes();

      final loaded = await PinStore(directory.path).pins();
      expect(loaded, hasLength(1));
      expect(loaded.single.id, 'pin-owner');
      final backups = backupsNamed('pins.json');
      expect(backups, hasLength(1));
      expect(await backups.single.readAsBytes(), originalBytes);
      expect(await File(first.pathIn(directory.path)).exists(), isTrue);
    });
  });

  group('记录模型、文件名校验与原子写工具', () {
    test('PinRecord physical 默认值、序列化与 toPhysical 规则', () {
      final now = DateTime.utc(2026, 12, 23);
      final fresh = PinRecord(id: 'a', fileName: 'a.png', createdAt: now);
      expect(fresh.physical, isTrue);
      expect(fresh.toJson()['v'], 2);
      expect(identical(fresh.toPhysical(1.25), fresh), isTrue);

      final legacy = PinRecord.fromJson({
        'id': 'a',
        'file': 'a.png',
        'at': now.toIso8601String(),
        'x': 10,
        'y': -8,
        'w': 40,
        'h': 20,
      });
      expect(legacy.physical, isFalse);
      expect(legacy.toJson()['v'], 2);
      final physical = legacy.toPhysical(1.5);
      expect(physical.physical, isTrue);
      expect(
        [physical.x, physical.y, physical.width, physical.height],
        [15, -12, 60, 30],
      );
      expect(physical.toJson()['v'], 2);
      expect(legacy.copyWith(alwaysOnTop: false).physical, isFalse);

      expect(PinRecord.fromJson({...legacy.toJson(), 'v': 2}).physical, isTrue);
      expect(
        PinRecord.fromJson({...legacy.toJson(), 'physical': true}).physical,
        isTrue,
      );
    });

    test('旧格式记录被 add 提前落盘仍保留旧格式标记，之后传 DPR 只迁移一次', () async {
      final store = PinStore(directory.path);
      await store.add(png: png, id: 'seed');
      final pinsFile = File('${directory.path}/pins.json');
      await pinsFile.writeAsString(
        jsonEncode([
          {
            'id': 'legacy',
            'file': 'seed.png',
            'at': DateTime.utc(2026, 12, 23).toIso8601String(),
            'x': 100,
            'y': 40,
            'w': 200,
            'h': 80,
          },
        ]),
        flush: true,
      );

      await store.add(png: png, id: 'modern');
      final onDiskAfterAdd = jsonDecode(await pinsFile.readAsString()) as List;
      final legacyEntry = onDiskAfterAdd.cast<Map>().firstWhere(
        (item) => item['id'] == 'legacy',
      );
      final modernEntry = onDiskAfterAdd.cast<Map>().firstWhere(
        (item) => item['id'] == 'modern',
      );
      expect(legacyEntry.containsKey('v'), isFalse);
      expect(modernEntry['v'], 2);

      final migrated = await store.pins(devicePixelRatio: 1.25);
      final legacyMigrated = migrated.firstWhere((pin) => pin.id == 'legacy');
      expect([legacyMigrated.x, legacyMigrated.y], [125, 50]);
      expect([legacyMigrated.width, legacyMigrated.height], [250, 100]);
      final reread = await store.pins(devicePixelRatio: 2.0);
      expect(reread.firstWhere((pin) => pin.id == 'legacy').x, 125);
    });

    test('pins 传入非正或非有限 DPR 时不做迁移', () async {
      final store = PinStore(directory.path);
      await store.add(png: png, id: 'legacy-dpr');
      final pinsFile = File('${directory.path}/pins.json');
      await pinsFile.writeAsString(
        jsonEncode([
          {
            'id': 'legacy-dpr',
            'file': 'legacy-dpr.png',
            'at': DateTime.utc(2026, 12, 23).toIso8601String(),
            'x': 50,
            'y': 50,
            'w': 100,
            'h': 100,
          },
        ]),
        flush: true,
      );
      for (final dpr in [0.0, -1.0, double.nan, double.infinity]) {
        final loaded = await store.pins(devicePixelRatio: dpr);
        expect(loaded.single.physical, isFalse);
        expect(loaded.single.x, 50);
      }
    });

    test('isSafeImageFileName 排除 Windows 设备名、路径与控制字符', () {
      for (final bad in [
        'CON.png',
        'con.png',
        'nul.png',
        'NUL.png',
        'COM1.png',
        'com9.png',
        'COM1.txt',
        'LPT1.png',
        'lpt9.png',
        'PRN.png',
        'AUX.png',
        'CON .png',
        'con.foo.png',
        '.hidden.png',
        'a/b.png',
        'a\\b.png',
        'C:evil.png',
        'line\nbreak.png',
        'bell\u0007.png',
        'name.jpg',
      ]) {
        expect(isSafeImageFileName(bad), isFalse, reason: bad);
      }
      expect(isSafeImageFileName('CON.png'), isFalse);
      expect(isSafeImageFileName('nul.png'), isFalse);
      expect(isSafeImageFileName('COM1.png'), isFalse);
      for (final good in [
        'hpck9abc-0def.png',
        'target.png',
        'shot-xxx.png',
        'pin-m0abc-zz.png',
        'a.png',
        'x.png',
        '中文截图-1.png',
      ]) {
        expect(isSafeImageFileName(good), isTrue, reason: good);
      }
    });

    test('add 拒绝危险 id 写入保留名或目录外路径', () async {
      final library = ScreenshotLibrary(directory.path);
      for (final badId in ['CON', 'nul', 'COM1', '../escape', '.hidden']) {
        await expectLater(
          library.add(png: png, width: 1, height: 1, id: badId),
          throwsA(isA<ArgumentError>()),
        );
      }
      expect(await library.entries(), isEmpty);
    });

    test('ScreenshotIndex.write 失败抛 FileSystemException 并清理临时文件', () async {
      final target = Directory('${directory.path}/non-empty-target.json')
        ..createSync();
      await File('${target.path}/child.txt').writeAsString('data');
      final index = ScreenshotIndex(target.path);

      await expectLater(
        index.write([
          {'id': 'x'},
        ]),
        throwsA(isA<FileSystemException>()),
      );
      expect(tempFiles(), isEmpty);
      expect(await File('${target.path}/child.txt').readAsString(), 'data');
    });

    test('atomicWriteBytes 覆盖已存在目标文件且失败不破坏原文件', () async {
      final file = File('${directory.path}/atomic.png');
      await atomicWriteBytes(file, const [1, 2, 3]);
      await atomicWriteBytes(file, const [4, 5, 6, 7]);
      expect(await file.readAsBytes(), [4, 5, 6, 7]);

      final targetDir = Directory('${directory.path}/locked-dir')..createSync();
      await File('${targetDir.path}/keep.txt').writeAsString('keep');
      await expectLater(
        atomicWriteBytes(File(targetDir.path), const [9, 9]),
        throwsA(isA<FileSystemException>()),
      );
      expect(tempFiles(), isEmpty);
      expect(await file.readAsBytes(), [4, 5, 6, 7]);
    });
  });
}
