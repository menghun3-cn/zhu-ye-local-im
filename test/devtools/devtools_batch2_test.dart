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

    test('leap-day schedule still answers', () {
      final schedule = CronSchedule.parse('0 0 29 2 *');
      final runs = schedule.nextRuns(DateTime.utc(2026, 3, 1));
      expect(runs.first, DateTime.utc(2028, 2, 29));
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
  });
}
