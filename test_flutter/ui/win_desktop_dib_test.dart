// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_transfer/ui/screenshot/native/win_desktop.dart';

void main() {
  test(
    'encodeDibForClipboard 输出 40 字节 BITMAPINFOHEADER 与 bottom-up BGRA 像素',
    () {
      final source = img.Image(width: 2, height: 2);
      source.setPixel(0, 0, img.ColorRgba8(0xFF, 0, 0, 0xFF));
      source.setPixel(1, 0, img.ColorRgba8(0, 0xFF, 0, 0xFF));
      source.setPixel(0, 1, img.ColorRgba8(0, 0, 0xFF, 0xFF));
      source.setPixel(1, 1, img.ColorRgba8(0xFF, 0xFF, 0xFF, 0xFF));
      final png = img.encodePng(source);

      final dib = encodeDibForClipboard(png);
      expect(dib, isNotNull);
      expect(dib, hasLength(56));

      final view = ByteData.sublistView(dib!);
      expect(view.getUint32(0, Endian.little), 40);
      expect(view.getInt32(4, Endian.little), 2);
      expect(view.getInt32(8, Endian.little), 2);
      expect(view.getUint16(12, Endian.little), 1);
      expect(view.getUint16(14, Endian.little), 32);
      expect(view.getUint32(16, Endian.little), 0);
      expect(view.getUint32(20, Endian.little), 16);

      // 下排（y=1：蓝、白）在前，上排（y=0：红、绿）在后；每像素 B,G,R,A。
      expect(dib.sublist(40, 48), [
        0xFF, 0, 0, 0xFF, // 蓝
        0xFF, 0xFF, 0xFF, 0xFF, // 白
      ]);
      expect(dib.sublist(48, 56), [
        0, 0, 0xFF, 0xFF, // 红
        0, 0xFF, 0, 0xFF, // 绿
      ]);
    },
  );

  test('encodeDibForClipboard 非法 PNG 返回 null，透明通道在 DIB 中强制不透明', () {
    expect(encodeDibForClipboard(const [1, 2, 3]), isNull);

    final source = img.Image(width: 1, height: 1, numChannels: 3);
    source.setPixelRgb(0, 0, 0x12, 0x34, 0x56);
    final dib = encodeDibForClipboard(img.encodePng(source));
    expect(dib, hasLength(44));
    expect(dib!.sublist(40, 44), [0x56, 0x34, 0x12, 0xFF]);
  });
}
