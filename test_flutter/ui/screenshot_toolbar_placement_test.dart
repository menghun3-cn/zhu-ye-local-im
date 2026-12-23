import 'dart:ui' show Offset, Rect, Size;

import 'package:local_transfer/ui/screenshot/toolbar_placement.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const viewport = Size(1920, 1080);
  const toolbar = Size(560, 44);

  test('选框下方空间充足时工具栏放在正下方居中', () {
    final result = placeSelectionToolbar(
      selection: const Rect.fromLTWH(400, 200, 500, 300),
      toolbarSize: toolbar,
      viewportSize: viewport,
    );
    expect(result.side, ToolbarPlacementSide.below);
    expect(result.topLeft.dy, 508);
    expect(result.topLeft.dx, closeTo(650 - 280, 0.001));
  });

  test('选框贴屏幕底部导致下方放不下时翻到选框上方', () {
    final result = placeSelectionToolbar(
      selection: const Rect.fromLTWH(400, 800, 500, 270),
      toolbarSize: toolbar,
      viewportSize: viewport,
    );
    expect(result.side, ToolbarPlacementSide.above);
    expect(result.topLeft.dy, 800 - 44 - 8);
  });

  test('选框又高又贴底上下都放不下时退到选框内部底部', () {
    final result = placeSelectionToolbar(
      selection: const Rect.fromLTWH(400, 5, 500, 1070),
      toolbarSize: toolbar,
      viewportSize: viewport,
    );
    expect(result.side, ToolbarPlacementSide.insideBottom);
    expect(result.topLeft.dy, 1075 - 44 - 8);
  });

  test('工具栏水平方向自动夹在遮罩可视区内不越界', () {
    final leftEdge = placeSelectionToolbar(
      selection: const Rect.fromLTWH(0, 100, 40, 40),
      toolbarSize: toolbar,
      viewportSize: viewport,
    );
    expect(leftEdge.topLeft.dx, 8);

    final rightEdge = placeSelectionToolbar(
      selection: const Rect.fromLTWH(1890, 100, 30, 40),
      toolbarSize: toolbar,
      viewportSize: viewport,
    );
    expect(rightEdge.topLeft.dx, 1920 - 560 - 8);
  });

  test('带负原点的遮罩局部坐标同样按局部坐标计算', () {
    final result = placeSelectionToolbar(
      selection: const Rect.fromLTWH(100, 200, 300, 100),
      toolbarSize: toolbar,
      viewportSize: viewport,
    );
    expect(result.topLeft, const Offset(8, 308));
  });
}
