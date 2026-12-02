import 'dart:convert';
import 'dart:io';

import 'package:local_transfer/core/core.dart';
import 'package:test/test.dart';

void main() {
  group('xmlFormat', () {
    test('indents nested elements and keeps text inline', () {
      final out = xmlFormat('<root><a x="1">hi</a><b><c>deep</c></b></root>');
      expect(
        out,
        '<root>\n'
        '  <a x="1">hi</a>\n'
        '  <b>\n'
        '    <c>deep</c>\n'
        '  </b>\n'
        '</root>',
      );
    });

    test('drops whitespace-only text nodes', () {
      final out = xmlFormat('<r>\n  <a/>\n  <b/>\n</r>');
      expect(out, '<r>\n  <a/>\n  <b/>\n</r>');
    });

    test('keeps mixed content compact', () {
      final out = xmlFormat('<p>Hello <b>world</b>!</p>');
      expect(out, '<p>Hello <b>world</b>!</p>');
    });

    test('rejects malformed XML', () {
      expect(() => xmlFormat('<a><b></a>'), throwsFormatException);
    });

    test('rejects nesting deeper than the parser can survive', () {
      // XmlDocument.parse recurses per level; a few thousand nested
      // elements overflow the stack before our printer's own cap matters.
      final deep = '${'<a>' * (maxXmlDepth + 1)}x${'</a>' * (maxXmlDepth + 1)}';
      expect(() => xmlFormat(deep), throwsFormatException);
      expect(() => xmlMinify(deep), throwsFormatException);
    });

    test('depth counting ignores comments, CDATA and attributes', () {
      final tricky =
          '<r><!-- <a><a> --><![CDATA[<a>]]>'
          '<b attr="1 > 0"><a/></b></r>';
      expect(() => xmlFormat(tricky), returnsNormally);
    });

    test('a legal DOCTYPE does not confuse the depth gate', () {
      // The old hand-rolled lexer cut a `<!` declaration at its first `>`,
      // ignoring quotes and the internal subset — an entity value holding
      // `</a>` drove the count negative and a 33 KB legal document reached
      // the recursive serializer. The gate now measures the parsed tree.
      final dtd =
          '<!DOCTYPE r [<!ENTITY x "</a><a>">]>'
          '<r>&x;<a>text</a></r>';
      expect(() => xmlFormat(dtd), returnsNormally);
      expect(() => xmlMinify(dtd), returnsNormally);
    });

    test('deep nesting is a too-complex error, not "not XML"', () {
      final deep = '${'<a>' * (maxXmlDepth + 1)}x${'</a>' * (maxXmlDepth + 1)}';
      expect(
        () => xmlFormat(deep),
        throwsA(isA<DevtoolsTooComplexException>()),
      );
    });
  });

  group('xmlMinify', () {
    test('round-trips through the parser', () {
      expect(xmlMinify('<a> <b>x</b> </a>'), '<a> <b>x</b> </a>');
    });
  });

  group('CronSchedule', () {
    test('rejects wrong field counts and bad values', () {
      expect(() => CronSchedule.parse('* * * *'), throwsFormatException);
      expect(() => CronSchedule.parse('61 * * * *'), throwsFormatException);
      expect(() => CronSchedule.parse('*/0 * * * *'), throwsFormatException);
      expect(() => CronSchedule.parse('5-1 * * * *'), throwsFormatException);
    });

    test('accepts names, lists, ranges and steps', () {
      final schedule = CronSchedule.parse('*/15 9-17 * JAN-MAR MON-FRI');
      expect(schedule.minutes, {0, 15, 30, 45});
      expect(schedule.hours, {9, 10, 11, 12, 13, 14, 15, 16, 17});
      expect(schedule.months, {1, 2, 3});
      expect(schedule.daysOfWeek, {1, 2, 3, 4, 5});
    });

    test('7 folds onto Sunday', () {
      final schedule = CronSchedule.parse('0 0 * * 7');
      expect(schedule.daysOfWeek, {0});
    });

    test('nextRuns finds the next matching minute', () {
      final schedule = CronSchedule.parse('30 14 * * *');
      final runs = schedule.nextRuns(DateTime.utc(2026, 3, 1, 10, 0));
      expect(runs.first, DateTime.utc(2026, 3, 1, 14, 30));
      expect(runs.length, 5);
      // Strictly increasing, one day apart.
      expect(runs[1], DateTime.utc(2026, 3, 2, 14, 30));
    });

    test('cron day rule: restricted dom OR dow', () {
      // 13th of the month OR a Friday — 2026-03-13 is a Friday, and the
      // next match after Mar 1 is Mar 6 (Friday), not Mar 13.
      final schedule = CronSchedule.parse('0 0 13 * FRI');
      final runs = schedule.nextRuns(DateTime.utc(2026, 3, 1));
      expect(runs.first, DateTime.utc(2026, 3, 6));
    });

    test('a step covering the whole domain counts as unrestricted', () {
      // `*/1` matches every day — treating it as "restricted" would trip
      // the either-match OR rule and fire daily instead of Mondays only.
      final schedule = CronSchedule.parse('0 0 */1 * MON');
      final runs = schedule.nextRuns(DateTime.utc(2026, 12, 2));
      expect(runs.take(3), [
        DateTime.utc(2026, 12, 7),
        DateTime.utc(2026, 12, 14),
        DateTime.utc(2026, 12, 21),
      ]);
    });

    test('a partial step stays restricted under the OR rule', () {
      // `*/2` covers only odd days-of-month — still restricted, so the
      // either-match rule applies: odd doms OR Mondays.
      final schedule = CronSchedule.parse('0 0 */2 * MON');
      final runs = schedule.nextRuns(DateTime.utc(2026, 12, 2));
      // Dec 3 is the 3rd (odd) — before the next Monday on the 7th.
      expect(runs.first, DateTime.utc(2026, 12, 3));
      expect(runs[1], DateTime.utc(2026, 12, 5));
      expect(runs[2], DateTime.utc(2026, 12, 7));
    });

    test('leap-day schedule still answers', () {
      final schedule = CronSchedule.parse('0 0 29 2 *');
      final runs = schedule.nextRuns(DateTime.utc(2026, 3, 1));
      expect(runs.first, DateTime.utc(2028, 2, 29));
    });

    test('the horizon grows with the requested count', () {
      // Five leap days span eighteen years — a fixed ten-year window used
      // to return only three of the five asked for.
      final schedule = CronSchedule.parse('0 0 29 2 *');
      final runs = schedule.nextRuns(DateTime.utc(2026, 3, 1), count: 5);
      expect(runs.length, 5);
      expect(runs.last, DateTime.utc(2044, 2, 29));
    });

    test('a schedule that can never fire returns empty, quickly', () {
      // February has no 31st — without a search horizon this walked
      // day-by-day forever.
      final schedule = CronSchedule.parse('0 0 31 2 *');
      final runs = schedule.nextRuns(DateTime.utc(2026, 3, 1));
      expect(runs, isEmpty);
    });
  });

  group('diffLines', () {
    test('marks same, removed and added lines', () {
      final diff = diffLines('a\nb\nc', 'a\nx\nc');
      expect(diff.map((l) => l.kind), [
        DiffKind.same,
        DiffKind.removed,
        DiffKind.added,
        DiffKind.same,
      ]);
      expect(diff[1].text, 'b');
      expect(diff[2].text, 'x');
    });

    test('handles empty sides and CRLF', () {
      expect(diffLines('', 'x').single.kind, DiffKind.added);
      expect(
        diffLines('a\r\nb', 'a\r\nb').every((l) => l.kind == DiffKind.same),
        isTrue,
      );
    });

    test('refuses oversized inputs', () {
      final big = List.filled(maxLinesPerSide + 1, 'x').join('\n');
      expect(() => diffLines(big, ''), throwsA(isA<DiffTooLargeException>()));
    });
  });

  group('httpRequest', () {
    test('rejects non-http(s) URLs before touching the network', () {
      expect(
        () => httpRequest(method: 'GET', url: 'ftp://x'),
        throwsArgumentError,
      );
      expect(
        () => httpRequest(method: 'GET', url: 'not a url'),
        throwsArgumentError,
      );
      expect(
        () => httpRequest(method: '', url: 'http://x'),
        throwsArgumentError,
      );
    });

    test('sends the body as UTF-8 bytes, not Latin-1', () async {
      // dart:io's request.write defaults to Latin-1; the tester must send
      // what the doc comment promises.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final received = <int>[];
      final subscription = server.listen((request) async {
        await for (final chunk in request) {
          received.addAll(chunk);
        }
        request.response
          ..statusCode = 200
          ..close();
      });
      try {
        final result = await httpRequest(
          method: 'POST',
          url: 'http://127.0.0.1:${server.port}/',
          body: '中文 🚀',
        );
        expect(result.statusCode, 200);
        expect(utf8.decode(received), '中文 🚀');
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    });

    test('honours a declared latin-1 charset instead of lying UTF-8', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final received = <int>[];
      final subscription = server.listen((request) async {
        await for (final chunk in request) {
          received.addAll(chunk);
        }
        request.response
          ..statusCode = 200
          ..close();
      });
      try {
        await httpRequest(
          method: 'POST',
          url: 'http://127.0.0.1:${server.port}/',
          headers: const {'Content-Type': 'text/plain; charset=iso-8859-1'},
          body: 'héllo',
        );
        // latin1: é is one byte 0xE9; UTF-8 would have sent two.
        expect(received, [0x68, 0xE9, 0x6C, 0x6C, 0x6F]);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    });

    test('refuses a charset it cannot encode rather than mislabel bytes', () {
      expectLater(
        httpRequest(
          method: 'POST',
          url: 'http://127.0.0.1:1/',
          headers: const {'Content-Type': 'text/plain; charset=gbk'},
          body: 'x',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('decodes the response body under its declared charset', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType(
            'text',
            'plain',
            charset: 'iso-8859-1',
          )
          ..add([0x68, 0xE9, 0x6C, 0x6C, 0x6F]) // "héllo" in latin1
          ..close();
      });
      try {
        final result = await httpRequest(
          method: 'GET',
          url: 'http://127.0.0.1:${server.port}/',
        );
        expect(result.body, 'héllo');
        expect(result.charsetHonored, isTrue);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    });

    test('an undecodable charset falls back and admits it', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType('text', 'plain', charset: 'gbk')
          ..add([0xC4, 0xE3, 0xBA, 0xC3]) // "你好" in GBK
          ..close();
      });
      try {
        final result = await httpRequest(
          method: 'GET',
          url: 'http://127.0.0.1:${server.port}/',
        );
        // The bytes are not valid UTF-8 — the body is mojibake, and
        // charsetHonored=false is what lets the UI say so.
        expect(result.charsetHonored, isFalse);
        expect(result.body, isNot('你好'));
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    });

    test('cancel aborts an in-flight request', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      // Accept the connection but never answer — only a cancel (or the
      // 30 s timeout) ends this exchange.
      final subscription = server.listen((request) {});
      try {
        final token = HttpCancelToken();
        final pending = httpRequest(
          method: 'GET',
          url: 'http://127.0.0.1:${server.port}/',
          timeout: const Duration(seconds: 30),
          cancel: token,
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));
        token.cancel();
        await expectLater(pending, throwsA(anything));
        expect(token.isCancelled, isTrue);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    });

    test('caps runaway response headers and says so', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) {
        for (var i = 0; i < 5005; i++) {
          request.response.headers.add('x-flood-$i', 'v');
        }
        request.response
          ..statusCode = 200
          ..close();
      });
      try {
        final result = await httpRequest(
          method: 'GET',
          url: 'http://127.0.0.1:${server.port}/',
        );
        expect(result.headers.length, maxResponseHeaders);
        expect(result.headersTruncated, isTrue);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    });
  });
}
