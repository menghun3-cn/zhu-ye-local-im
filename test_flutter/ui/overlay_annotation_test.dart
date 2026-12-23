import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_transfer/ui/screenshot/overlay_annotation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OverlayAnnotation.updatedWith', () {
    test('arrow 替换末点、brush 追加轨迹点', () {
      const arrow = OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Colors.red,
        points: [Offset(10, 20), Offset(30, 40)],
      );
      final movedArrow = arrow.updatedWith(const Offset(80, 90));
      expect(movedArrow.points, [const Offset(10, 20), const Offset(80, 90)]);
      expect(movedArrow.color, Colors.red);
      expect(arrow.points, [const Offset(10, 20), const Offset(30, 40)]);

      const brush = OverlayAnnotation(
        tool: OverlayAnnotationTool.brush,
        color: Colors.blue,
        points: [Offset(1, 2)],
      );
      final extendedBrush = brush.updatedWith(const Offset(3, 4));
      expect(extendedBrush.points, [const Offset(1, 2), const Offset(3, 4)]);

      const emptyRect = OverlayAnnotation(
        tool: OverlayAnnotationTool.rect,
        color: Colors.green,
        points: [],
      );
      expect(emptyRect.updatedWith(const Offset(5, 6)).points, [
        const Offset(5, 6),
      ]);
    });
  });

  test('paintOverlayAnnotations 对各类标注与边界输入不抛异常', () {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    expect(() => paintOverlayAnnotations(canvas, const []), returnsNormally);

    final tools = OverlayAnnotationTool.values;
    final annotations = <OverlayAnnotation>[
      for (final tool in tools)
        OverlayAnnotation(
          tool: tool,
          color: Colors.red,
          points: const [Offset(10, 20), Offset(90, 70)],
          text: tool == OverlayAnnotationTool.text ? '测试文字' : '',
        ),
      for (final tool in tools)
        OverlayAnnotation(
          tool: tool,
          color: Colors.yellow,
          points: const [Offset(15, 25)],
          text: tool == OverlayAnnotationTool.text ? '单点' : '',
        ),
      for (final tool in tools)
        OverlayAnnotation(
          tool: tool,
          color: Colors.blue,
          points: const [],
          text: tool == OverlayAnnotationTool.text ? '空点' : '',
        ),
      const OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Colors.black,
        points: [Offset(40, 40), Offset(40, 40)],
      ),
      const OverlayAnnotation(
        tool: OverlayAnnotationTool.ellipse,
        color: Colors.green,
        points: [Offset(60, 50), Offset(20, 10)],
      ),
    ];

    expect(
      () => paintOverlayAnnotations(canvas, annotations, scale: 0.5),
      returnsNormally,
    );
    expect(
      () => paintOverlayAnnotations(canvas, annotations, scale: 2),
      returnsNormally,
    );

    final picture = recorder.endRecording();
    picture.dispose();
  });

  testWidgets('renderAnnotatedPng 1:1 合成标注且空标注原样返回', (tester) async {
    final solid = img.Image(width: 100, height: 80);
    img.fill(solid, color: img.ColorRgb8(32, 180, 64));
    final png = Uint8List.fromList(img.encodePng(solid));

    const annotations = [
      OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Color(0xFFFF0000),
        strokeWidth: 6,
        points: [Offset(10, 60), Offset(75, 20)],
      ),
      OverlayAnnotation(
        tool: OverlayAnnotationTool.rect,
        color: Color(0xFFFF0000),
        strokeWidth: 4,
        points: [Offset(8, 8), Offset(92, 72)],
      ),
      OverlayAnnotation(
        tool: OverlayAnnotationTool.text,
        color: Color(0xFFFFFF00),
        points: [Offset(20, 30)],
        text: '标',
      ),
    ];

    final rendered = await tester.runAsync(
      () => renderAnnotatedPng(png, annotations),
    );
    expect(rendered, isNotNull);
    expect(identical(rendered, png), isFalse);

    final decoded = img.decodePng(rendered!)!;
    expect(decoded.width, 100);
    expect(decoded.height, 80);

    var redPixels = 0;
    for (final pixel in decoded) {
      if (pixel.r > 200 && pixel.g < 60 && pixel.b < 60) {
        redPixels++;
      }
    }
    expect(redPixels, greaterThan(50));

    final untouched = await renderAnnotatedPng(png, const []);
    expect(identical(untouched, png), isTrue);

    final invalid = await tester.runAsync(
      () => renderAnnotatedPng(Uint8List.fromList([1, 2, 3, 4]), annotations),
    );
    expect(invalid, isNull);
  });

  test('OverlayAnnotationPainter.shouldRepaint 判断条件变化', () {
    const annotations = [
      OverlayAnnotation(
        tool: OverlayAnnotationTool.rect,
        color: Colors.red,
        points: [Offset(0, 0), Offset(10, 10)],
      ),
    ];
    const draft = OverlayAnnotation(
      tool: OverlayAnnotationTool.arrow,
      color: Colors.blue,
      points: [Offset(1, 1), Offset(8, 8)],
    );
    const base = OverlayAnnotationPainter(
      annotations: annotations,
      pixelRatio: 2,
      draft: draft,
    );

    expect(
      base.shouldRepaint(
        const OverlayAnnotationPainter(
          annotations: annotations,
          pixelRatio: 2,
          draft: draft,
        ),
      ),
      isFalse,
    );
    expect(
      base.shouldRepaint(
        const OverlayAnnotationPainter(
          annotations: [
            OverlayAnnotation(
              tool: OverlayAnnotationTool.rect,
              color: Colors.red,
              points: [Offset(0, 0), Offset(20, 20)],
            ),
          ],
          pixelRatio: 2,
          draft: draft,
        ),
      ),
      isTrue,
    );
    expect(
      base.shouldRepaint(
        const OverlayAnnotationPainter(
          annotations: annotations,
          pixelRatio: 1,
          draft: draft,
        ),
      ),
      isTrue,
    );
    expect(
      base.shouldRepaint(
        const OverlayAnnotationPainter(
          annotations: annotations,
          pixelRatio: 2,
          draft: null,
        ),
      ),
      isTrue,
    );
    expect(
      base.shouldRepaint(
        const OverlayAnnotationPainter(
          annotations: annotations,
          pixelRatio: 2,
          draft: OverlayAnnotation(
            tool: OverlayAnnotationTool.arrow,
            color: Colors.blue,
            points: [Offset(1, 1), Offset(9, 9)],
          ),
        ),
      ),
      isTrue,
    );
  });

  test(
    'OverlayAnnotationPainter.shouldRepaint 对同长度不同内容返回 true、相同内容返回 false',
    () {
      const itemA = OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Colors.red,
        points: [Offset(0, 0), Offset(10, 10)],
      );
      const itemA2 = OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Colors.red,
        points: [Offset(0, 0), Offset(10, 10)],
      );
      const itemBDifferentColor = OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Colors.yellow,
        points: [Offset(0, 0), Offset(10, 10)],
      );
      const itemBDifferentPoints = OverlayAnnotation(
        tool: OverlayAnnotationTool.arrow,
        color: Colors.red,
        points: [Offset(0, 0), Offset(20, 20)],
      );

      const oldPainter = OverlayAnnotationPainter(
        annotations: [itemA],
        pixelRatio: 1,
      );
      expect(
        oldPainter.shouldRepaint(
          const OverlayAnnotationPainter(annotations: [itemA2], pixelRatio: 1),
        ),
        isFalse,
      );
      expect(
        const OverlayAnnotationPainter(
          annotations: [itemBDifferentColor],
          pixelRatio: 1,
        ).shouldRepaint(oldPainter),
        isTrue,
      );
      expect(
        const OverlayAnnotationPainter(
          annotations: [itemBDifferentPoints],
          pixelRatio: 1,
        ).shouldRepaint(oldPainter),
        isTrue,
      );
    },
  );
}
