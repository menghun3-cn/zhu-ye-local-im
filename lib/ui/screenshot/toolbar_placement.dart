import 'dart:ui' show Offset, Rect, Size;

/// 选框工具栏落在选框的哪个方位。
enum ToolbarPlacementSide { below, above, insideBottom, insideTop }

/// 选框工具栏定位结果。
final class ToolbarPlacement {
  const ToolbarPlacement({required this.topLeft, required this.side});

  /// 工具栏左上角在遮罩窗口内的局部逻辑坐标。
  final Offset topLeft;
  final ToolbarPlacementSide side;
}

/// 计算选框工具栏的位置：默认放在选框正下方居中；下方空间不够放上方居中；
/// 上下都不够（例如选框很高）时放进选框内部底部，再退到内部顶部。
///
/// 水平方向始终以选框水平中心对齐，但夹在遮罩可视区域内，保证工具栏完整可见、
/// 不被屏幕右边缘裁掉。所有输入与输出均为遮罩窗口的局部逻辑像素。
ToolbarPlacement placeSelectionToolbar({
  required Rect selection,
  required Size toolbarSize,
  required Size viewportSize,
  double margin = 8,
}) {
  final double minX = margin;
  final double maxX = (viewportSize.width - toolbarSize.width - margin).clamp(
    0.0,
    double.infinity,
  );
  final centeredLeft = selection.center.dx - toolbarSize.width / 2;
  final left = (centeredLeft.clamp(
    minX,
    maxX < minX ? minX : maxX,
  )).clamp(0.0, double.infinity).toDouble();

  final double minY = margin;
  final double maxY = (viewportSize.height - toolbarSize.height - margin).clamp(
    0.0,
    double.infinity,
  );
  double clampY(double value) =>
      value.clamp(minY, maxY < minY ? minY : maxY).toDouble();

  final belowTop = selection.bottom + margin;
  if (belowTop + toolbarSize.height <= viewportSize.height) {
    return ToolbarPlacement(
      topLeft: Offset(left, belowTop),
      side: ToolbarPlacementSide.below,
    );
  }
  final aboveTop = selection.top - toolbarSize.height - margin;
  if (aboveTop >= 0) {
    return ToolbarPlacement(
      topLeft: Offset(left, aboveTop),
      side: ToolbarPlacementSide.above,
    );
  }
  final insideBottomTop = selection.bottom - toolbarSize.height - margin;
  if (insideBottomTop >= 0 &&
      selection.height >= toolbarSize.height + margin * 2) {
    return ToolbarPlacement(
      topLeft: Offset(left, clampY(insideBottomTop)),
      side: ToolbarPlacementSide.insideBottom,
    );
  }
  final insideTopTop = selection.top + margin;
  return ToolbarPlacement(
    topLeft: Offset(left, clampY(insideTopTop)),
    side: ToolbarPlacementSide.insideTop,
  );
}
