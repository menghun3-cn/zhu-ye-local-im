import 'dart:async';
import 'dart:convert';

import 'package:local_transfer/core/core.dart';
import 'package:test/test.dart';

void main() {
  group('base64', () {
    test('round-trips UTF-8 text including non-ASCII', () {
      const text = 'hello 世界 🌱';
      expect(base64DecodeText(base64EncodeText(text)), text);
    });

    test('decode rejects malformed input', () {
      expect(() => base64DecodeText('!!!not-base64!!!'), throwsFormatException);
    });

    test('decode rejects valid Base64 that is not UTF-8', () {
      // 0xFF 0xFE is legal Base64 but not valid UTF-8.
      expect(() => base64DecodeText('/v4='), throwsFormatException);
    });
  });

  group('url codec', () {
    test('component encoding escapes reserved characters', () {
      expect(urlEncodeComponent('a=b&c=d'), 'a%3Db%26c%3Dd');
      expect(urlEncodeComponent(' '), '%20');
    });

    test('component decoding round-trips', () {
      const text = 'q=hello world&x=1';
      expect(urlDecodeComponent(urlEncodeComponent(text)), text);
    });

    test('decode rejects a lone percent', () {
      expect(() => urlDecodeComponent('100%'), throwsArgumentError);
    });

    test('decode rejects truncated UTF-8', () {
      // %E4%B8 is half of a three-byte sequence — Uri.decodeComponent
      // throws FormatException here, not ArgumentError.
      expect(() => urlDecodeComponent('%E4%B8'), throwsFormatException);
    });
  });

  group('json', () {
    test('formats with two-space indent', () {
      expect(jsonFormat('{"a":1}'), '{\n  "a": 1\n}');
    });

    test('format throws on non-JSON', () {
      expect(() => jsonFormat('{'), throwsFormatException);
    });

    test('minify compacts and throws on non-JSON', () {
      expect(jsonMinify('{"a": 1}'), '{"a":1}');
      expect(() => jsonMinify('{'), throwsFormatException);
    });
  });

  group('hash', () {
    test('known digests', () {
      expect(hashText('MD5', ''), 'd41d8cd98f00b204e9800998ecf8427e');
      expect(
        hashText('SHA-256', 'abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('hashAll covers every algorithm', () {
      final all = hashAll('x');
      expect(all.keys, hashAlgorithms.keys);
      for (final digest in all.values) {
        expect(digest, matches(RegExp(r'^[0-9a-f]+$')));
      }
    });

    test('unknown algorithm throws', () {
      expect(() => hashText('SHA-3', 'x'), throwsArgumentError);
    });
  });

  group('uuid', () {
    test('format and version/variant bits', () {
      final uuid = uuidV4();
      expect(
        uuid,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    });

    test('two calls differ', () {
      expect(uuidV4(), isNot(uuidV4()));
    });
  });

  group('timestamp', () {
    test('10 digits read as seconds', () {
      final moment = parseTimestamp('1700000000');
      expect(moment, DateTime.utc(2023, 11, 14, 22, 13, 20));
    });

    test('13 digits read as milliseconds', () {
      final moment = parseTimestamp('1700000000000');
      expect(moment, DateTime.utc(2023, 11, 14, 22, 13, 20));
    });

    test('16 digits read as microseconds', () {
      final moment = parseTimestamp('1700000000000000');
      expect(moment, DateTime.utc(2023, 11, 14, 22, 13, 20));
    });

    test('leading zeros do not change the unit', () {
      expect(parseTimestamp('00000000001700000000'), isNotNull);
      // Still seconds: 11 digits with leading zeros is not milliseconds.
      expect(
        parseTimestamp('00000000001700000000'),
        parseTimestamp('1700000000'),
      );
    });

    test('ISO 8601 parses', () {
      expect(
        parseTimestamp('2023-11-14T22:13:20Z'),
        DateTime.utc(2023, 11, 14, 22, 13, 20),
      );
    });

    test('garbage and empty return null', () {
      expect(parseTimestamp(''), isNull);
      expect(parseTimestamp('not a date'), isNull);
      expect(parseTimestamp('2026-'), isNull);
    });

    test('conversion exposes all renderings', () {
      final conversion = TimestampConversion(
        DateTime.utc(2023, 11, 14, 22, 13, 20),
      );
      expect(conversion.unixSeconds, 1700000000);
      expect(conversion.unixMillis, 1700000000000);
      expect(conversion.isoUtc, '2023-11-14T22:13:20.000Z');
      expect(conversion.isoLocal, isNotEmpty);
    });
  });

  group('color', () {
    test('parses #rgb and #rrggbb', () {
      expect(parseColor('#f00'), const RgbColor(255, 0, 0));
      expect(parseColor('#FF8000'), const RgbColor(255, 128, 0));
      expect(parseColor('ff8000'), const RgbColor(255, 128, 0));
    });

    test('parses rgb() and rgba()', () {
      expect(parseColor('rgb(255, 128, 0)'), const RgbColor(255, 128, 0));
      expect(parseColor('rgba(255, 128, 0, 1)'), const RgbColor(255, 128, 0));
    });

    test('parses hsl() and hsla()', () {
      expect(parseColor('hsl(30, 100%, 50%)'), const RgbColor(255, 128, 0));
      expect(parseColor('hsl(240, 100%, 50%)'), const RgbColor(0, 0, 255));
      expect(parseColor('hsla(0, 100%, 50%, 1)'), const RgbColor(255, 0, 0));
    });

    test('rejects alpha below 1 instead of dropping it', () {
      expect(parseColor('rgba(255, 0, 0, 0.5)'), isNull);
      expect(parseColor('hsla(0, 100%, 50%, 0.5)'), isNull);
      expect(parseColor('rgba(255, 0, 0, banana)'), isNull);
    });

    test('rejects out-of-range and malformed', () {
      expect(parseColor('rgb(256, 0, 0)'), isNull);
      expect(parseColor('#ff'), isNull);
      expect(parseColor('red'), isNull);
      expect(parseColor(''), isNull);
    });

    test('conversions round-trip', () {
      const color = RgbColor(255, 128, 0);
      expect(colorToHex(color), '#ff8000');
      expect(colorToRgb(color), 'rgb(255, 128, 0)');
      expect(colorToHsl(color), 'hsl(30, 100.0%, 50.0%)');
      // The tool's own HSL output must parse back to the same colour.
      expect(parseColor(colorToHsl(color)), color);
    });

    test('greys have zero saturation', () {
      expect(colorToHsl(const RgbColor(128, 128, 128)), 'hsl(0, 0.0%, 50.2%)');
    });
  });

  group('text stats', () {
    test('counts characters, words, lines and bytes', () {
      final stats = analyzeText('hello world\n第二行');
      expect(stats.characters, 'hello world\n第二行'.length);
      expect(stats.words, 3);
      expect(stats.lines, 2);
      expect(stats.bytes, utf8.encode('hello world\n第二行').length);
      expect(stats.charactersNoWhitespace, greaterThan(0));
    });

    test('empty text has zero lines and words', () {
      final stats = analyzeText('');
      expect(stats.lines, 0);
      expect(stats.words, 0);
      expect(stats.bytes, 0);
    });

    test('a trailing newline does not add a line', () {
      expect(analyzeText('a\n').lines, 1);
    });
  });

  group('password', () {
    test('length and charset are honoured', () {
      final password = generatePassword(
        length: 20,
        upper: false,
        lower: false,
        digits: true,
        symbols: false,
      );
      expect(password, hasLength(20));
      expect(password, matches(RegExp(r'^[0-9]+$')));
    });

    test('every enabled set contributes at least one character', () {
      for (var i = 0; i < 50; i++) {
        final password = generatePassword(length: 8);
        expect(password, matches(RegExp(r'[A-Z]')));
        expect(password, matches(RegExp(r'[a-z]')));
        expect(password, matches(RegExp(r'[0-9]')));
      }
    });

    test('no sets and too-short length throw', () {
      expect(
        () => generatePassword(upper: false, lower: false, digits: false),
        throwsArgumentError,
      );
      expect(
        () => generatePassword(length: 2, symbols: true),
        throwsArgumentError,
      );
    });
  });

  group('regex', () {
    test('finds all matches with groups', () {
      final matches = regexMatches(r'(\d+)-(\d+)', '1-2 and 33-44');
      expect(matches, hasLength(2));
      expect(matches.first.text, '1-2');
      expect(matches.first.groups, ['1', '2']);
    });

    test('case sensitivity is a parameter', () {
      expect(regexMatches('abc', 'ABC abc').length, 1);
      expect(regexMatches('abc', 'ABC abc', caseSensitive: false).length, 2);
    });

    test('a malformed pattern throws', () {
      expect(() => regexMatches('(', 'x'), throwsFormatException);
    });
  });

  group('regexScan', () {
    test('finds matches with groups on the isolate', () async {
      final scan = await regexScan(r'(\d+)-(\d+)', '1-2 and 33-44');
      expect(scan.total, 2);
      expect(scan.truncated, isFalse);
      expect(scan.matches.first.text, '1-2');
      expect(scan.matches.first.groups, ['1', '2']);
    });

    test('counts every match but keeps only maxKeep', () async {
      final scan = await regexScan('a', 'a' * 20, maxKeep: 5);
      expect(scan.total, 20);
      expect(scan.matches, hasLength(5));
      expect(scan.truncated, isTrue);
    });

    test('a malformed pattern reports FormatException', () async {
      await expectLater(() => regexScan('(', 'x'), throwsFormatException);
    });

    test('flags reach the isolate', () async {
      // Without multiLine, ^b cannot match the second line; without dotAll,
      // . cannot cross the newline.
      const text = 'a\nb';
      expect((await regexScan('^b', text)).total, 0);
      expect((await regexScan('^b', text, multiLine: true)).total, 1);
      expect((await regexScan('a.b', text)).total, 0);
      expect((await regexScan('a.b', text, dotAll: true)).total, 1);
      expect(
        (await regexScan('A', 'a', caseSensitive: false, unicode: true)).total,
        1,
      );
    });

    test('a catastrophic pattern is killed at the timeout', () async {
      // (a+)+$ on 30 a's and a bang is the classic ReDoS input: without the
      // isolate this would hang the test runner itself.
      await expectLater(
        () => regexScan(
          '(a+)+\$',
          'a' * 30 + '!',
          timeout: const Duration(milliseconds: 500),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });
  });
}
