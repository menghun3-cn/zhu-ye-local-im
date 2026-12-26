import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

const double _kMinCandidateSide = 4.0;
const double _kEdgeTolerance = 4.0;
const double _kContainmentSlop = 1.0;
const int _kMaxParsedCandidates = 512;

/// 一次自动识别得到的候选边界集合（物理像素）。
final class RegionCandidateSet {
  const RegionCandidateSet({
    required this.rects,
    required this.queryPoint,
    this.windowHwnd = 0,
    this.windowBounds,
    this.preferredIndex,
  });

  /// 包含 [queryPoint] 或同属一条层级链的候选，最小在前、整窗在后。
  final List<Rect> rects;

  /// 发起查询时的物理像素点。
  final Offset queryPoint;

  /// 目标顶层窗口句柄（0 表示未知）。
  final int windowHwnd;

  /// 目标顶层窗口可视外框（物理像素，可空）。
  final Rect? windowBounds;

  /// 原生建议优先选中的候选下标（通常为最小交互控件，例如按钮本身而非内部文字）；
  /// 原生未给出建议或下标无效时为 null，由上层按候选链首项处理。
  final int? preferredIndex;

  bool get isEmpty => rects.isEmpty;

  bool get isNotEmpty => rects.isNotEmpty;
}

/// 生成一条严格嵌套的候选链（从小到大）。
///
/// 只保留包含 [anchor] 的矩形，按面积从小到大排序后，从最小矩形开始向后遍历：
/// 只保留完整包含前一个已保留矩形（允许 1px 容差）的更大矩形，丢弃互不包含的
/// 平行兄弟；相邻四边差之和 `< 4` 的近似矩形只保留一个。
List<Rect> mergeNestedCandidateChain(Iterable<Rect> rects, Offset anchor) {
  if (!anchor.isFinite) return const <Rect>[];
  final containing = <Rect>[];
  for (final raw in rects) {
    if (!raw.isFinite || raw.isEmpty) continue;
    if (raw.width < _kMinCandidateSide || raw.height < _kMinCandidateSide) {
      continue;
    }
    if (!_containsPointSlop(raw, anchor, _kContainmentSlop)) continue;
    if (containing.any((kept) => _rectsNearlyEqual(kept, raw))) continue;
    containing.add(raw);
  }
  if (containing.isEmpty) return const <Rect>[];

  final indexed =
      <_RankedRect>[
        for (var i = 0; i < containing.length; i++)
          _RankedRect(containing[i], i, _rectArea(containing[i])),
      ]..sort((a, b) {
        final byArea = a.area.compareTo(b.area);
        return byArea != 0 ? byArea : a.index.compareTo(b.index);
      });

  final chain = <Rect>[indexed.first.rect];
  for (var i = 1; i < indexed.length; i++) {
    final next = indexed[i].rect;
    final last = chain.last;
    if (_rectsNearlyEqual(next, last)) continue;
    if (_containsRectSlop(next, last, _kContainmentSlop) &&
        _rectArea(next) > _rectArea(last)) {
      chain.add(next);
    }
  }
  return chain;
}

/// 合并首响应 Win32 候选与 UIA 精化候选，输出一条严格嵌套链（从小到大）。
///
/// 优先以 [refined]（UIA 链）作为主链；[base]（原生 HWND 链）中能与主链严格
/// 构成父子包含关系的矩形会被合并进来，与 UIA 主链交叉重叠（互不包含）的
/// 中间容器不会打断链的单调嵌套关系。
List<Rect> mergeCandidateStacks(
  List<Rect> base,
  List<Rect> refined,
  Offset anchor,
) {
  final baseChain = mergeNestedCandidateChain(base, anchor);
  final refinedChain = mergeNestedCandidateChain(refined, anchor);
  if (refinedChain.isEmpty) return baseChain;
  if (baseChain.isEmpty) return refinedChain;

  final compatibleBase = <Rect>[
    for (final b in baseChain)
      if (refinedChain.every(
        (r) =>
            _containsRectSlop(b, r, _kContainmentSlop) ||
            _containsRectSlop(r, b, _kContainmentSlop),
      ))
        b,
  ];
  return mergeNestedCandidateChain(<Rect>[
    ...refinedChain,
    ...compatibleBase,
  ], anchor);
}

/// 容错解析 `candidatesAt` 返回的 Map。
RegionCandidateSet parseCandidatesReply(
  Object? reply,
  Offset fallbackQueryPoint,
) {
  final map = reply is Map ? reply : null;
  final rawHwnd = map?['hwnd'] ?? map?['windowHwnd'];
  final hwnd = _asInt(rawHwnd) ?? 0;
  final windowBounds = map == null ? null : _asRect(map['windowRect']);
  final rects = _parseRectList(map?['candidates']);
  final queryPoint = _validPoint(fallbackQueryPoint)
      ? fallbackQueryPoint
      : (windowBounds?.center ?? Offset.zero);
  return RegionCandidateSet(
    rects: List<Rect>.unmodifiable(rects),
    queryPoint: queryPoint,
    windowHwnd: hwnd > 0 ? hwnd : 0,
    windowBounds: _validBounds(windowBounds) ? windowBounds : null,
    preferredIndex: _validIndex(_asInt(map?['preferredIndex']), rects.length),
  );
}

/// 容错解析 `refineAt` 返回的 Map。
RegionCandidateSet parseRefineReply(Object? reply, Offset fallbackQueryPoint) {
  final map = reply is Map ? reply : null;
  final rects = _parseRectList(map?['candidates']);
  final queryPoint = _validPoint(fallbackQueryPoint)
      ? fallbackQueryPoint
      : Offset.zero;
  return RegionCandidateSet(
    rects: List<Rect>.unmodifiable(rects),
    queryPoint: queryPoint,
    preferredIndex: _validIndex(_asInt(map?['preferredIndex']), rects.length),
  );
}

int? _validIndex(int? index, int length) {
  if (index == null || index < 0 || index >= length) return null;
  return index;
}

/// 候选列表重排/链化去重后，将原始 [preferredIndex] 重新映射为新列表下标。
/// 找不到对应的近似矩形（或原始下标无效）时返回 null。
int? remapPreferredIndex(
  List<Rect> originalRects,
  List<Rect> remappedRects,
  int? preferredIndex,
) {
  final originalIndex = _validIndex(preferredIndex, originalRects.length);
  if (originalIndex == null || remappedRects.isEmpty) return null;
  final target = originalRects[originalIndex];
  for (var i = 0; i < remappedRects.length; i++) {
    if (_rectsNearlyEqual(remappedRects[i], target)) return i;
  }
  return null;
}

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite) return value.toInt();
  return null;
}

Rect? _asRect(Object? value) {
  if (value is! List || value.length != 4) return null;
  final coords = <double>[];
  for (final item in value) {
    if (item is! num || !item.isFinite) return null;
    final d = item.toDouble();
    if (!d.isFinite) return null;
    coords.add(d);
  }
  return Rect.fromLTRB(coords[0], coords[1], coords[2], coords[3]);
}

List<Rect> _parseRectList(Object? value) {
  if (value is! List) return const <Rect>[];
  final result = <Rect>[];
  final limit = math.min(value.length, _kMaxParsedCandidates);
  for (var i = 0; i < limit; i++) {
    final rect = _asRect(value[i]);
    if (rect != null && _validBounds(rect)) result.add(rect);
  }
  return result;
}

bool _validBounds(Rect? rect) =>
    rect != null &&
    rect.isFinite &&
    !rect.isEmpty &&
    rect.width >= _kMinCandidateSide &&
    rect.height >= _kMinCandidateSide;

bool _validPoint(Offset point) => point.isFinite;

bool _containsPointSlop(Rect rect, Offset point, double slop) {
  return point.dx >= rect.left - slop &&
      point.dx <= rect.right + slop &&
      point.dy >= rect.top - slop &&
      point.dy <= rect.bottom + slop;
}

bool _containsRectSlop(Rect outer, Rect inner, double slop) {
  return outer.left <= inner.left + slop &&
      outer.top <= inner.top + slop &&
      outer.right >= inner.right - slop &&
      outer.bottom >= inner.bottom - slop;
}

bool _rectsNearlyEqual(Rect a, Rect b) {
  final diff =
      (a.left - b.left).abs() +
      (a.top - b.top).abs() +
      (a.right - b.right).abs() +
      (a.bottom - b.bottom).abs();
  return diff < _kEdgeTolerance;
}

double _rectArea(Rect rect) =>
    math.max(0.0, rect.width) * math.max(0.0, rect.height);

final class _RankedRect {
  _RankedRect(this.rect, this.index, this.area);

  final Rect rect;
  final int index;
  final double area;
}
