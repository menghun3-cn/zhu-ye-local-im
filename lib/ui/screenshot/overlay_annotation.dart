import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';

/// 文字标注默认字号（物理像素，与 `strokeWidth == 3` 时的历史字号一致）。
const double kDefaultTextFontSize = 18;

/// 文字标注行高倍数；预览、内联输入框与 PNG 合成共用，保证字形位置一致。
const double kTextLineHeight = 1.25;

/// 文字标注的基准字号（物理像素，未乘绘制 [scale]）。
double effectiveTextFontSize(OverlayAnnotation annotation) =>
    textFontSizeFor(annotation.fontSize, strokeWidth: annotation.strokeWidth);

double textFontSizeFor(double? fontSize, {double strokeWidth = 3}) {
  final fallback = math.max(6.0, kDefaultTextFontSize * (strokeWidth / 3));
  if (fontSize == null || !fontSize.isFinite || fontSize <= 0) return fallback;
  return math.max(6.0, fontSize);
}

/// 构造与最终 PNG 合成完全一致的文字样式（逻辑尺寸 = 物理字号 × [scale]）。
TextStyle overlayTextStyle(OverlayAnnotation annotation, {double scale = 1}) =>
    TextStyle(
      color: annotation.color,
      fontSize: effectiveTextFontSize(annotation) * scale,
      fontWeight: FontWeight.w600,
      height: kTextLineHeight,
    );

/// 文字标注在选框内的软换行宽度（物理像素）：选框剩余可用宽度，至少 48px
/// 避免贴右缘落笔时一字一行。预览、内联输入框、PNG 合成共用同一口径，
/// 保证「输入框里看到的换行」与「导出 PNG 里的换行」完全一致。
double overlayTextWrapWidthPhysical(
  OverlayAnnotation annotation, {
  required double selectionWidthPhysical,
}) {
  final available = selectionWidthPhysical - annotation.points.first.dx;
  return math.max(math.min(48.0, selectionWidthPhysical), available);
}

/// 计算一条文字标注在指定 [scale] 下的排版外框尺寸（相对于文本左上角）。
/// [maxWidthPhysical] 为选框内的最大排版宽度（物理像素），传入时与预览/导出
/// 使用相同的软换行边界；为空表示不限宽。
Size measureOverlayText(
  OverlayAnnotation annotation, {
  double scale = 1,
  double? maxWidthPhysical,
}) {
  if (annotation.text.isEmpty) return Size.zero;
  final painter =
      TextPainter(
        text: TextSpan(
          text: annotation.text,
          style: overlayTextStyle(annotation, scale: scale),
        ),
        textDirection: TextDirection.ltr,
      )..layout(
        maxWidth: maxWidthPhysical != null
            ? maxWidthPhysical * scale
            : double.infinity,
      );
  try {
    return painter.size;
  } finally {
    painter.dispose();
  }
}

enum OverlayAnnotationTool { arrow, rect, ellipse, brush, text }

@immutable
final class OverlayAnnotation {
  const OverlayAnnotation({
    required this.tool,
    required this.color,
    required this.points,
    this.text = '',
    this.strokeWidth = 3,
    this.fontSize,
  });

  final OverlayAnnotationTool tool;
  final Color color;

  /// 相对于选框左上角的物理像素坐标。brush 为轨迹点序列；
  /// arrow/rect/ellipse 为 [起点, 当前终点]；text 为 [落点]。
  final List<Offset> points;
  final String text;
  final double strokeWidth;

  /// 文字字号（物理像素）；仅对 `text` 工具有效，为空时按 `strokeWidth` 推导。
  final double? fontSize;

  /// 返回一个新实例：brush 追加一个轨迹点；arrow/rect/ellipse 替换末点；
  /// 若 points 为空则初始化为 [point]。
  OverlayAnnotation updatedWith(Offset point) {
    final List<Offset> nextPoints;
    switch (tool) {
      case OverlayAnnotationTool.brush:
        nextPoints = [...points, point];
      case OverlayAnnotationTool.arrow:
      case OverlayAnnotationTool.rect:
      case OverlayAnnotationTool.ellipse:
        nextPoints = points.isEmpty ? [point] : [...points.take(1), point];
      case OverlayAnnotationTool.text:
        nextPoints = [point];
    }
    return OverlayAnnotation(
      tool: tool,
      color: color,
      points: nextPoints,
      text: text,
      strokeWidth: strokeWidth,
      fontSize: fontSize,
    );
  }

  OverlayAnnotation copyWith({
    OverlayAnnotationTool? tool,
    Color? color,
    List<Offset>? points,
    String? text,
    double? strokeWidth,
    double? fontSize,
  }) {
    return OverlayAnnotation(
      tool: tool ?? this.tool,
      color: color ?? this.color,
      points: points ?? this.points,
      text: text ?? this.text,
      strokeWidth: strokeWidth ?? this.strokeWidth,
      fontSize: fontSize ?? this.fontSize,
    );
  }
}

/// 把标注绘制到 [canvas] 上。[scale] 用于把物理像素坐标换算为当前绘制表面的尺寸
/// （例如预览 CustomPaint 逻辑尺寸为选框物理尺寸 / dpr，则 scale = 1 / dpr；合成到原图时 scale = 1）。
void paintOverlayAnnotations(
  Canvas canvas,
  List<OverlayAnnotation> annotations, {
  double scale = 1,
  Size? selectionSizePhysical,
}) {
  final effectiveScale = scale.isFinite && scale > 0 ? scale : 1.0;
  for (final annotation in annotations) {
    _paintAnnotation(
      canvas,
      annotation,
      effectiveScale,
      selectionSizePhysical: selectionSizePhysical,
    );
  }
}

/// 把 [annotations] 按原图物理像素 1:1 合成到 [png] 上并返回新的 PNG 字节。
/// 当 annotations 为空时原样返回 png（同一实例即可，不重编码）。
/// 若 PNG 无法解码则返回 null，不得抛未捕获异常。
Future<Uint8List?> renderAnnotatedPng(
  Uint8List png,
  List<OverlayAnnotation> annotations,
) async {
  if (annotations.isEmpty) {
    return png;
  }

  ui.Codec? codec;
  ui.Image? sourceImage;
  ui.Picture? picture;
  ui.Image? renderedImage;
  try {
    codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    sourceImage = frame.image;
    if (sourceImage.width <= 0 || sourceImage.height <= 0) {
      return null;
    }

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(sourceImage, Offset.zero, Paint());
    paintOverlayAnnotations(
      canvas,
      annotations,
      selectionSizePhysical: Size(
        sourceImage.width.toDouble(),
        sourceImage.height.toDouble(),
      ),
    );
    picture = recorder.endRecording();

    renderedImage = await picture.toImage(
      sourceImage.width,
      sourceImage.height,
    );
    final byteData = await renderedImage.toByteData(
      format: ui.ImageByteFormat.png,
    );
    if (byteData == null) {
      return null;
    }
    return byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
  } catch (_) {
    return null;
  } finally {
    renderedImage?.dispose();
    picture?.dispose();
    sourceImage?.dispose();
    codec?.dispose();
  }
}

/// 用于在选框上预览标注的 CustomPainter。预览坐标为相对选框左上角的逻辑像素坐标，
/// 因此构造时传入 [pixelRatio]（即选框所在窗口的 devicePixelRatio），内部按 1/pixelRatio 调用 paintOverlayAnnotations。
class OverlayAnnotationPainter extends CustomPainter {
  const OverlayAnnotationPainter({
    required this.annotations,
    required this.pixelRatio,
    this.draft,
    this.hiddenIndices = const <int>{},
  });

  final List<OverlayAnnotation> annotations;
  final double pixelRatio;
  final OverlayAnnotation? draft;

  /// 内联二次编辑期间暂时不在画布底层绘制的标注下标（避免与输入框重影）。
  final Set<int> hiddenIndices;

  @override
  void paint(Canvas canvas, Size size) {
    final ratio = pixelRatio.isFinite && pixelRatio > 0 ? pixelRatio : 1.0;
    final scale = 1 / ratio;
    final selectionSizePhysical = Size(size.width * ratio, size.height * ratio);
    for (var i = 0; i < annotations.length; i++) {
      if (hiddenIndices.contains(i)) continue;
      _paintAnnotation(
        canvas,
        annotations[i],
        scale,
        selectionSizePhysical: selectionSizePhysical,
      );
    }
    final currentDraft = draft;
    if (currentDraft != null) {
      paintOverlayAnnotations(
        canvas,
        [currentDraft],
        scale: scale,
        selectionSizePhysical: selectionSizePhysical,
      );
    }
  }

  @override
  bool shouldRepaint(OverlayAnnotationPainter oldDelegate) =>
      !listEquals(oldDelegate.annotations, annotations) ||
      oldDelegate.pixelRatio != pixelRatio ||
      oldDelegate.draft != draft ||
      !setEquals(oldDelegate.hiddenIndices, hiddenIndices);
}

void _paintAnnotation(
  Canvas canvas,
  OverlayAnnotation annotation,
  double scale, {
  Size? selectionSizePhysical,
}) {
  final points = [
    for (final point in annotation.points)
      if (point.dx.isFinite && point.dy.isFinite) point * scale,
  ];
  if (points.isEmpty) {
    return;
  }

  final strokeWidth =
      annotation.strokeWidth.isFinite && annotation.strokeWidth > 0
      ? annotation.strokeWidth * scale
      : 3 * scale;
  final strokePaint = Paint()
    ..color = annotation.color
    ..style = PaintingStyle.stroke
    ..strokeWidth = strokeWidth
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;

  switch (annotation.tool) {
    case OverlayAnnotationTool.arrow:
      _paintArrow(canvas, points, strokeWidth, annotation.color);
    case OverlayAnnotationTool.rect:
      if (points.length >= 2) {
        canvas.drawRect(
          Rect.fromPoints(points.first, points.last),
          strokePaint,
        );
      } else {
        canvas.drawCircle(
          points.first,
          strokeWidth / 2,
          strokePaint..style = PaintingStyle.fill,
        );
      }
    case OverlayAnnotationTool.ellipse:
      if (points.length >= 2) {
        canvas.drawOval(
          Rect.fromPoints(points.first, points.last),
          strokePaint,
        );
      } else {
        canvas.drawCircle(
          points.first,
          strokeWidth / 2,
          strokePaint..style = PaintingStyle.fill,
        );
      }
    case OverlayAnnotationTool.brush:
      if (points.length >= 2) {
        final path = Path()..moveTo(points.first.dx, points.first.dy);
        for (final point in points.skip(1)) {
          path.lineTo(point.dx, point.dy);
        }
        canvas.drawPath(path, strokePaint);
      } else {
        canvas.drawCircle(
          points.first,
          strokeWidth / 2,
          Paint()
            ..color = annotation.color
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      }
    case OverlayAnnotationTool.text:
      if (annotation.text.isNotEmpty) {
        // 文字统一按物理像素（scale=1）做 TextPainter 排版断行，再整体缩放
        // 绘制到预览/导出坐标系，避免小字号（如 14.4px）排版与导出 18px 排版
        // 因 hinting/避头尾规则产生折行差异。
        final anchorPhysical = annotation.points.first;
        canvas.save();
        canvas.translate(anchorPhysical.dx * scale, anchorPhysical.dy * scale);
        canvas.scale(scale);
        _paintText(
          canvas,
          Offset.zero,
          annotation,
          1,
          selectionSizePhysical: selectionSizePhysical,
        );
        canvas.restore();
      }
  }
}

void _paintArrow(
  Canvas canvas,
  List<Offset> points,
  double strokeWidth,
  Color color,
) {
  if (points.length < 2) {
    canvas.drawCircle(
      points.first,
      strokeWidth / 2,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    return;
  }

  final start = points.first;
  final end = points.last;
  final delta = end - start;
  final distance = delta.distance;
  if (distance < 1e-6) {
    canvas.drawCircle(
      start,
      strokeWidth / 2,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    return;
  }

  final direction = delta / distance;
  final normal = Offset(-direction.dy, direction.dx);
  final headLength = math.min(strokeWidth * 4.5, distance);
  final headHalfWidth = headLength * (2.2 / 4.5);
  final headBase = end - direction * headLength;

  canvas.drawLine(
    start,
    headBase,
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true,
  );

  final headPath = Path()
    ..moveTo(end.dx, end.dy)
    ..lineTo(
      headBase.dx + normal.dx * headHalfWidth,
      headBase.dy + normal.dy * headHalfWidth,
    )
    ..lineTo(
      headBase.dx - normal.dx * headHalfWidth,
      headBase.dy - normal.dy * headHalfWidth,
    )
    ..close();
  canvas.drawPath(
    headPath,
    Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true,
  );
}

void _paintText(
  Canvas canvas,
  Offset offset,
  OverlayAnnotation annotation,
  double scale, {
  Size? selectionSizePhysical,
}) {
  final maxWidth = selectionSizePhysical == null
      ? double.infinity
      : overlayTextWrapWidthPhysical(
          annotation,
          selectionWidthPhysical: selectionSizePhysical.width,
        );
  final fontSize = effectiveTextFontSize(annotation) * scale;
  final haloColor = annotation.color.computeLuminance() > 0.45
      ? Colors.black
      : Colors.white;
  final strokeHalo = TextPainter(
    text: TextSpan(
      text: annotation.text,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
        height: kTextLineHeight,
        foreground: Paint()
          ..color = haloColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.5, fontSize * 0.12)
          ..strokeJoin = StrokeJoin.round,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  try {
    strokeHalo.paint(canvas, offset);
  } finally {
    strokeHalo.dispose();
  }

  final fillText = TextPainter(
    text: TextSpan(
      text: annotation.text,
      style: TextStyle(
        color: annotation.color,
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
        height: kTextLineHeight,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  try {
    fillText.paint(canvas, offset);
  } finally {
    fillText.dispose();
  }
}
