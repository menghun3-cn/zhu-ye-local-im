import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_transfer/ui/screenshot/native/win_desktop.dart';

void expectStrictlyNestedChain(List<Rect> rects) {
  for (var i = 0; i < rects.length; i++) {
    final rect = rects[i];
    expect(rect.isFinite, isTrue);
    expect(rect.width, greaterThanOrEqualTo(4));
    expect(rect.height, greaterThanOrEqualTo(4));
    if (i == 0) continue;
    final prev = rects[i - 1];
    expect(prev.left, greaterThanOrEqualTo(rect.left - 1));
    expect(prev.top, greaterThanOrEqualTo(rect.top - 1));
    expect(prev.right, lessThanOrEqualTo(rect.right + 1));
    expect(prev.bottom, lessThanOrEqualTo(rect.bottom + 1));
    expect(rect.width * rect.height, greaterThan(prev.width * prev.height));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const uiaChannel = MethodChannel('local_transfer/screenshot_uia');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('RegionCandidateSet', () {
    test('默认值与 isEmpty/isNotEmpty', () {
      const empty = RegionCandidateSet(
        rects: <Rect>[],
        queryPoint: Offset(10, 20),
      );
      expect(empty.isEmpty, isTrue);
      expect(empty.isNotEmpty, isFalse);
      expect(empty.windowHwnd, 0);
      expect(empty.windowBounds, isNull);

      const nonEmpty = RegionCandidateSet(
        rects: <Rect>[Rect.fromLTWH(0, 0, 10, 10)],
        queryPoint: Offset(5, 5),
        windowHwnd: 42,
        windowBounds: Rect.fromLTWH(0, 0, 100, 100),
      );
      expect(nonEmpty.isEmpty, isFalse);
      expect(nonEmpty.isNotEmpty, isTrue);
      expect(nonEmpty.windowHwnd, 42);
    });
  });

  group('mergeNestedCandidateChain', () {
    const anchor = Offset(50, 50);

    test('只保留包含 anchor 的矩形并组成升序单链', () {
      final chain = mergeNestedCandidateChain([
        const Rect.fromLTRB(0, 0, 200, 200),
        const Rect.fromLTRB(40, 40, 60, 60),
        const Rect.fromLTRB(0, 0, 100, 100),
        const Rect.fromLTRB(200, 200, 300, 300), // 不含 anchor
        const Rect.fromLTRB(0, 0, 45, 100), // 不含 anchor
      ], anchor);
      expect(chain, [
        const Rect.fromLTRB(40, 40, 60, 60),
        const Rect.fromLTRB(0, 0, 100, 100),
        const Rect.fromLTRB(0, 0, 200, 200),
      ]);
    });

    test('包含 anchor 但互不包含的交叉矩形不会同时进链（从最小项开始筛）', () {
      // A = [0,0,80,80]，B = [30,30,120,120]，anchor (50,50) 都在里面但互不包含
      final chain = mergeNestedCandidateChain([
        const Rect.fromLTRB(0, 0, 80, 80),
        const Rect.fromLTRB(30, 30, 120, 120),
        const Rect.fromLTRB(-20, -20, 150, 150),
      ], anchor);
      expect(chain, [
        const Rect.fromLTRB(0, 0, 80, 80),
        const Rect.fromLTRB(-20, -20, 150, 150),
      ]);
      expectStrictlyNestedChain(chain);
    });

    test('1px 包含容差内保留，超出 1px 容差不包含则丢弃', () {
      final allowed = mergeNestedCandidateChain([
        const Rect.fromLTRB(10, 10, 50, 50),
        const Rect.fromLTRB(9.5, 9.5, 52, 52), // 四边差之和 5 >= 4，左/上外扩 0.5px
      ], const Offset(30, 30));
      expect(allowed, [
        const Rect.fromLTRB(10, 10, 50, 50),
        const Rect.fromLTRB(9.5, 9.5, 52, 52),
      ]);

      final rejected = mergeNestedCandidateChain([
        const Rect.fromLTRB(10, 10, 50, 50),
        const Rect.fromLTRB(15, 15, 60, 60), // 左边 15 > 10+1
      ], const Offset(30, 30));
      expect(rejected, [const Rect.fromLTRB(10, 10, 50, 50)]);
    });

    test('四边差之和 < 4 的相邻近似矩形合并为一个', () {
      final chain = mergeNestedCandidateChain([
        const Rect.fromLTRB(0, 0, 100, 100),
        const Rect.fromLTRB(1, 1, 100, 100), // 差 2
        const Rect.fromLTRB(0, 0, 200, 200),
      ], anchor);
      expect(chain, [
        const Rect.fromLTRB(0, 0, 100, 100),
        const Rect.fromLTRB(0, 0, 200, 200),
      ]);
    });

    test('边界点：点在右/下边缘外 1px 内仍视为包含', () {
      final chain = mergeNestedCandidateChain([
        const Rect.fromLTRB(0, 0, 100, 100),
      ], const Offset(100.5, 100.5));
      expect(chain, hasLength(1));
    });

    test('非有限 anchor 或全部矩形无效时返回空', () {
      expect(mergeNestedCandidateChain([], anchor), isEmpty);
      expect(
        mergeNestedCandidateChain([
          const Rect.fromLTRB(0, 0, 10, 10),
        ], const Offset(double.nan, 0)),
        isEmpty,
      );
    });
  });

  group('mergeCandidateStacks', () {
    const anchor = Offset(50, 50);

    test('原生与 UIA 互不交叉时互补最小项与父级容器', () {
      final merged = mergeCandidateStacks(
        [
          const Rect.fromLTRB(20, 20, 80, 80), // 原生更小的按钮
          const Rect.fromLTRB(0, 0, 200, 200), // 原生窗口外框
        ],
        [
          const Rect.fromLTRB(25, 25, 75, 75), // UIA 内部图标
          const Rect.fromLTRB(10, 10, 150, 150), // UIA 面板
        ],
        anchor,
      );
      expectStrictlyNestedChain(merged);
      for (final rect in merged) {
        expect(rect.contains(anchor), isTrue);
      }
      expect(merged.first, const Rect.fromLTRB(25, 25, 75, 75));
      expect(merged.last, const Rect.fromLTRB(0, 0, 200, 200));
    });

    test('原生容器与 UIA 面板交叉重叠时优先保留 UIA 链且最终为严格单链', () {
      // 原生 hwnd 链：[0,0,300,300]（容器），[30,10,160,120]（与 UIA 面板交叉）
      final base = [
        const Rect.fromLTRB(30, 10, 160, 120),
        const Rect.fromLTRB(0, 0, 300, 300),
      ];
      // UIA 链：[40,40,90,90]，[20,30,180,110]，[0,0,300,300]
      final refined = [
        const Rect.fromLTRB(40, 40, 90, 90),
        const Rect.fromLTRB(20, 30, 180, 110),
        const Rect.fromLTRB(0, 0, 300, 300),
      ];
      final merged = mergeCandidateStacks(base, refined, anchor);
      expectStrictlyNestedChain(merged);
      expect(merged, contains(refined[0]));
      expect(merged, contains(refined[1]));
      expect(merged, contains(refined[2]));
      // 交叉的 [30,10,160,120] 不保留
      expect(merged, isNot(contains(base[0])));
    });

    test('一侧为空时回退另一侧的嵌套链', () {
      final base = [
        const Rect.fromLTRB(0, 0, 100, 100),
        const Rect.fromLTRB(10, 10, 60, 60),
      ];
      expect(mergeCandidateStacks(base, const [], anchor), hasLength(2));
      expect(mergeCandidateStacks(const [], base, anchor), hasLength(2));
      expect(mergeCandidateStacks(const [], const [], anchor), isEmpty);
    });
  });

  group('parseCandidatesReply / parseRefineReply', () {
    const fallbackPoint = Offset(123, 456);

    test('parseCandidatesReply 正常解析 hwnd、windowRect 与 candidates', () {
      final result = parseCandidatesReply({
        'hwnd': 0x123456,
        'pid': 4321,
        'windowRect': Float64List.fromList([0, 0, 800, 600]),
        'candidates': [
          [10, 10, 50, 50],
          Float64List.fromList([0, 0, 800, 600]),
        ],
      }, fallbackPoint);
      expect(result.windowHwnd, 0x123456);
      expect(result.windowBounds, const Rect.fromLTWH(0, 0, 800, 600));
      expect(result.queryPoint, fallbackPoint);
      expect(result.rects, [
        const Rect.fromLTRB(10, 10, 50, 50),
        const Rect.fromLTWH(0, 0, 800, 600),
      ]);
    });

    test('parseCandidatesReply 兼容 windowHwnd 字段与 double 型句柄', () {
      final result = parseCandidatesReply({'windowHwnd': 99.0}, fallbackPoint);
      expect(result.windowHwnd, 99);
      expect(result.rects, isEmpty);
      expect(result.windowBounds, isNull);
    });

    test('parseCandidatesReply 脏数据不抛异常，逐条过滤坏矩形', () {
      final result = parseCandidatesReply({
        'hwnd': 'bad-hwnd',
        'windowRect': [0, 0, double.nan, 100],
        'candidates': [
          null,
          'not-a-list',
          [1, 2, 3], // 长度不足
          [0, 0, 'x', 50], // 非数值
          [0, 0, double.infinity, 50], // 无穷
          [0, 0, 2, 50], // 宽 < 4
          [50, 50, 10, 90], // 负宽度
          [5, 5, 45, 55], // 有效
        ],
      }, fallbackPoint);
      expect(result.windowHwnd, 0);
      expect(result.windowBounds, isNull);
      expect(result.queryPoint, fallbackPoint);
      expect(result.rects, [const Rect.fromLTRB(5, 5, 45, 55)]);
    });

    test('parseCandidatesReply 对 null、非 Map、空 Map 容错', () {
      for (final bad in <Object?>[
        null,
        42,
        'string',
        <Object?>[],
        <String, Object?>{},
      ]) {
        final result = parseCandidatesReply(bad, fallbackPoint);
        expect(result.rects, isEmpty);
        expect(result.windowHwnd, 0);
        expect(result.windowBounds, isNull);
        expect(result.queryPoint, fallbackPoint);
      }
    });

    test('parseRefineReply 正常解析与脏数据容错', () {
      final ok = parseRefineReply({
        'queryId': 77,
        'candidates': [
          [10, 10, 40, 40],
          [0, 0, 200, 200],
        ],
      }, fallbackPoint);
      expect(ok.rects, [
        const Rect.fromLTRB(10, 10, 40, 40),
        const Rect.fromLTRB(0, 0, 200, 200),
      ]);
      expect(ok.queryPoint, fallbackPoint);
      expect(ok.windowHwnd, 0);

      expect(parseRefineReply(null, fallbackPoint).rects, isEmpty);
      expect(
        parseRefineReply({'candidates': 'broken'}, fallbackPoint).rects,
        isEmpty,
      );
      expect(
        parseRefineReply({
          'candidates': [
            [0, 0, 2, 2],
            [0, 0, double.nan, 10],
            [0, 0, 100, 100],
          ],
        }, fallbackPoint).rects,
        [const Rect.fromLTRB(0, 0, 100, 100)],
      );
    });
  });

  group('regionCandidatesAtPoint / refineRegionCandidates 通道桥接', () {
    tearDown(() {
      messenger.setMockMethodCallHandler(uiaChannel, null);
    });

    test('regionCandidatesAtPoint 传 [dx, dy] 并返回规范化嵌套链', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        received = call;
        return <String, Object?>{
          'hwnd': 12345,
          'pid': 678,
          'windowRect': <double>[0, 0, 500, 400],
          'candidates': <Object?>[
            <double>[0, 0, 500, 400],
            <double>[40, 40, 80, 80], // 无序输入
            <double>[10, 10, 100, 100],
            <double>[200, 200, 300, 300], // 不含 anchor，应被链化剔除
            <double>[40, 40, 80, 80], // 重复，应去重
          ],
        };
      });

      const point = Offset(60, 50);
      final result = await regionCandidatesAtPoint(point);
      expect(received?.method, 'candidatesAt');
      expect(received?.arguments, <double>[60, 50]);
      expect(result.queryPoint, point);
      expect(result.windowHwnd, 12345);
      expect(result.windowBounds, const Rect.fromLTWH(0, 0, 500, 400));
      expect(result.rects, [
        const Rect.fromLTRB(40, 40, 80, 80),
        const Rect.fromLTRB(10, 10, 100, 100),
        const Rect.fromLTRB(0, 0, 500, 400),
      ]);
      expectStrictlyNestedChain(result.rects);
    });

    test(
      'regionCandidatesAtPoint 收到 null 或 PlatformException 时安静回退不抛异常',
      () async {
        messenger.setMockMethodCallHandler(uiaChannel, (call) async => null);
        if (!Platform.isWindows) return;

        final nullResult = await regionCandidatesAtPoint(
          const Offset(-99999, -99999),
        );
        expect(nullResult.rects, isEmpty);
        expect(nullResult.windowHwnd, 0);

        messenger.setMockMethodCallHandler(uiaChannel, (call) async {
          throw PlatformException(code: 'NOT_IMPLEMENTED_TEST');
        });
        final errResult = await regionCandidatesAtPoint(
          const Offset(-99999, -99999),
        );
        expect(errResult.rects, isEmpty);

        messenger.setMockMethodCallHandler(uiaChannel, (call) async {
          throw MissingPluginException();
        });
        final missingResult = await regionCandidatesAtPoint(
          const Offset(-99999, -99999),
        );
        expect(missingResult.rects, isEmpty);
      },
    );

    test(
      'regionCandidatesAtPoint 在 hwnd 有效但 candidates 为空时用 windowBounds 兜底',
      () async {
        messenger.setMockMethodCallHandler(uiaChannel, (call) async {
          return <String, Object?>{
            'hwnd': 777,
            'pid': 123,
            'windowRect': <double>[10, 20, 210, 120],
            'candidates': <Object?>[],
          };
        });
        const point = Offset(50, 60);
        final result = await regionCandidatesAtPoint(point);
        expect(result.windowHwnd, 777);
        expect(result.rects, [const Rect.fromLTRB(10, 20, 210, 120)]);
      },
    );

    test(
      'refineRegionCandidates 传 [px, py, topHwnd, queryId] 并规范化返回链',
      () async {
        MethodCall? received;
        messenger.setMockMethodCallHandler(uiaChannel, (call) async {
          received = call;
          return <String, Object?>{
            'queryId': 42,
            'candidates': <Object?>[
              <double>[0, 0, 400, 300],
              <double>[20, 20, 60, 60],
              <double>[100, 100, 160, 160], // 平行兄弟/远离 anchor
            ],
          };
        });

        const point = Offset(40, 40);
        final result = await refineRegionCandidates(point, 987654, 42);
        expect(received?.method, 'refineAt');
        expect(received?.arguments, <Object>[40.0, 40.0, 987654, 42]);
        expect(result.queryPoint, point);
        expect(result.windowHwnd, 987654);
        expect(result.rects, [
          const Rect.fromLTRB(20, 20, 60, 60),
          const Rect.fromLTRB(0, 0, 400, 300),
        ]);
      },
    );

    test('refineRegionCandidates 在取消/空回复/平台异常时返回空 rects 且不抛出', () async {
      const point = Offset(40, 40);

      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        return <String, Object?>{'queryId': 1, 'candidates': <Object?>[]};
      });
      expect((await refineRegionCandidates(point, 10, 1)).rects, isEmpty);

      messenger.setMockMethodCallHandler(uiaChannel, (call) async => null);
      expect((await refineRegionCandidates(point, 10, 2)).rects, isEmpty);

      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        throw PlatformException(code: 'UIA_BUSY');
      });
      final busyResult = await refineRegionCandidates(point, 10, 3);
      expect(busyResult.rects, isEmpty);
      expect(busyResult.windowHwnd, 10);
      expect(busyResult.queryPoint, point);
    });

    test('旧接口 regionAtPoint 保持签名与行为兼容（regionAt 不变）', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        received = call;
        return <double>[10, 20, 110, 70];
      });
      final rect = await regionAtPoint(const Offset(30, 40));
      expect(received?.method, 'regionAt');
      expect(received?.arguments, <double>[30, 40]);
      expect(rect, const Rect.fromLTRB(10, 20, 110, 70));
    });
  });

  group('preferredIndex 与 remapPreferredIndex 映射', () {
    const windowRect = Rect.fromLTRB(0, 0, 400, 300);
    const buttonRect = Rect.fromLTRB(40, 40, 120, 76);
    const groupRect = Rect.fromLTRB(20, 20, 200, 150);
    const siblingRect = Rect.fromLTRB(250, 180, 320, 220);
    const anchor = Offset(60, 50);

    test('乱序、重复与平行兄弟被链化剔除后仍映射到同一按钮矩形', () {
      final original = <Rect>[
        windowRect,
        buttonRect,
        siblingRect, // 不含 anchor，链化时被剔除
        buttonRect, // 重复矩形
        groupRect,
      ];
      final remapped = mergeNestedCandidateChain(original, anchor);
      expect(remapped, [buttonRect, groupRect, windowRect]);

      final preferred = remapPreferredIndex(original, remapped, 1);
      expect(preferred, isNotNull);
      expect(remapped[preferred!], buttonRect);
      // 指向重复的 buttonRect（下标 3）也应映射到链中唯一的按钮矩形。
      final dupPreferred = remapPreferredIndex(original, remapped, 3);
      expect(dupPreferred, preferred);
    });

    test('null、负数、越界下标与空重排列表均返回 null', () {
      const original = [buttonRect, groupRect];
      const remapped = [buttonRect, groupRect];
      expect(remapPreferredIndex(original, remapped, null), isNull);
      expect(remapPreferredIndex(original, remapped, -1), isNull);
      expect(remapPreferredIndex(original, remapped, 2), isNull);
      expect(remapPreferredIndex(original, remapped, 999), isNull);
      expect(remapPreferredIndex(original, const [], 0), isNull);
      expect(remapPreferredIndex(const [], remapped, 0), isNull);
    });

    test('目标矩形不在重排链中（被过滤或交叉重叠剔除）时返回 null', () {
      const original = [buttonRect, siblingRect];
      final remapped = mergeNestedCandidateChain(original, anchor);
      expect(remapped, [buttonRect]);
      expect(remapPreferredIndex(original, remapped, 1), isNull);

      // 交叉重叠但不构成包含关系的矩形会被 mergeCandidateStacks 剔除。
      const cross = Rect.fromLTRB(100, 60, 250, 120);
      const crossAnchor = Offset(120, 80);
      final merged = mergeCandidateStacks([groupRect], [cross], crossAnchor);
      expect(merged, [cross]);
      expect(remapPreferredIndex([groupRect, cross], merged, 0), isNull);
      expect(remapPreferredIndex([groupRect, cross], merged, 1), 0);
    });

    test('四边近似（容差内）的候选去重后仍映射到保留矩形', () {
      const nearlySame = Rect.fromLTRB(40.5, 40.5, 120.5, 76.5); // 差值和 2 < 4
      const original = [nearlySame, groupRect];
      final remapped = mergeNestedCandidateChain(original, anchor);
      expect(remapped.length, 2);
      final preferred = remapPreferredIndex(original, remapped, 0);
      expect(preferred, isNotNull);
      expect(remapped[preferred!], nearlySame);
    });

    test('refineRegionCandidates 端到端把原生 preferredIndex 映射到规范化链下标', () async {
      messenger.setMockMethodCallHandler(uiaChannel, (call) async {
        expect(call.method, 'refineAt');
        return <String, Object?>{
          'queryId': 9,
          'preferredIndex': 1,
          'candidates': <Object?>[
            [0, 0, 400, 300],
            [40, 40, 120, 76], // 按钮在原始下标 1
            [20, 20, 200, 150],
            [40, 40, 120, 76], // 重复
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(uiaChannel, null));
      final result = await refineRegionCandidates(anchor, 321, 9);
      expect(result.rects, [buttonRect, groupRect, windowRect]);
      expect(result.preferredIndex, 0);
      expect(result.rects[result.preferredIndex!], buttonRect);
    });

    test(
      'regionCandidatesAtPoint 端到端透传并重映射 candidatesAt 的 preferredIndex',
      () async {
        messenger.setMockMethodCallHandler(uiaChannel, (call) async {
          expect(call.method, 'candidatesAt');
          return <String, Object?>{
            'hwnd': 654,
            'windowRect': [0, 0, 400, 300],
            'preferredIndex': 2,
            'candidates': <Object?>[
              [0, 0, 400, 300],
              [20, 20, 200, 150],
              [40, 40, 120, 76], // 按钮在原始下标 2
            ],
          };
        });
        addTearDown(() => messenger.setMockMethodCallHandler(uiaChannel, null));
        final result = await regionCandidatesAtPoint(anchor);
        expect(result.rects, [buttonRect, groupRect, windowRect]);
        expect(result.preferredIndex, 0);
        expect(result.rects[result.preferredIndex!], buttonRect);
      },
    );
  });
}
