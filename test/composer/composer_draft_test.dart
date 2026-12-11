import 'package:local_transfer/core/core.dart';
import 'package:test/test.dart';

/// The composer draft's sentinel model.
///
/// The draft is text with private-use characters standing in for staged
/// attachments; these tests pin the three facts the whole feature rests on:
/// a sentinel names *its* attachment even when a later drop lands before it,
/// deleting the character is the only way an attachment leaves, and text
/// from outside can never smuggle a sentinel in.
void main() {
  StagedAttachment attachment(String name) => StagedAttachment(
    path: 'C:/tmp/$name',
    name: name,
    kind: StagedAttachmentKind.file,
  );

  group('the sentinel alphabet', () {
    test('a slot round-trips through its code unit', () {
      for (final slot in [0, 1, 42, 6399]) {
        final codeUnit = composerSentinelCodeUnit(slot);
        expect(composerSentinelSlot(codeUnit), slot);
      }
    });

    test('ordinary text is never a sentinel', () {
      for (final text in ['hello', '你好😀', 'áéí', ' ']) {
        for (var i = 0; i < text.length; i++) {
          expect(
            composerSentinelSlot(text.codeUnitAt(i)),
            isNull,
            reason: '$text contains a sentinel at $i',
          );
        }
      }
    });

    test('the edges of the private-use block are sentinels, the edges of it are not', () {
      expect(composerSentinelSlot(0xE000), 0);
      expect(composerSentinelSlot(0xF8FF), 6399);
      expect(composerSentinelSlot(0xDFFF), isNull);
      expect(composerSentinelSlot(0xF900), isNull);
    });
  });

  group('the attachment book', () {
    test('staging hands out distinct slots and answers what it registered', () {
      final book = ComposerAttachmentBook();
      final first = book.stage(attachment('a.txt'))!;
      final second = book.stage(attachment('b.txt'))!;
      expect(first, isNot(second));
      expect(book[first]!.name, 'a.txt');
      expect(book[second]!.name, 'b.txt');
      expect(book.liveCount, 2);
    });

    test('a released slot is reused only after its sentinel is gone', () {
      final book = ComposerAttachmentBook();
      final first = book.stage(attachment('a.txt'))!;
      book.stage(attachment('b.txt'));
      // Only `first` is still referenced — `second`'s sentinel left the text.
      final kept = book.releaseUnreferenced({first});
      expect(kept.map((a) => a.name), ['b.txt']);
      // The freed slot is handed out again rather than growing forever.
      final reused = book.stage(attachment('c.txt'))!;
      expect(book[reused]!.name, 'c.txt');
      expect(book[first]!.name, 'a.txt');
    });

    test('clear releases everything and resets the slots', () {
      final book = ComposerAttachmentBook();
      book.stage(attachment('a.txt'));
      book.stage(attachment('b.txt'));
      expect(book.clear(), hasLength(2));
      expect(book.isEmpty, isTrue);
      expect(book.stage(attachment('c.txt')), 0);
    });
  });

  group('parsing the draft', () {
    test('text alone is one run', () {
      final segments = parseComposerDraft('hello');
      expect(segments, hasLength(1));
      expect(segments.single.isAttachment, isFalse);
    });

    test('an empty draft parses to nothing', () {
      expect(parseComposerDraft(''), isEmpty);
    });

    test('attachments and text keep their composed order', () {
      final book = ComposerAttachmentBook();
      String sentinel(StagedAttachment a) =>
          String.fromCharCode(composerSentinelCodeUnit(book.stage(a)!));
      // file + text + file is the order the user composed, and the parse is
      // the order the send walks.
      final draft =
          '${sentinel(attachment('one.bin'))}hello ${sentinel(attachment('two.bin'))}';
      final segments = parseComposerDraft(draft);
      expect(segments, hasLength(3));
      expect(segments[0].isAttachment, isTrue);
      expect(draft.substring(segments[1].start, segments[1].end), 'hello ');
      expect(segments[2].isAttachment, isTrue);
      expect(
        book[segments[0].attachmentSlot!]!.name,
        'one.bin',
        reason:
            'the first sentinel still names the first file even though '
            'the second was staged after it',
      );
      expect(book[segments[2].attachmentSlot!]!.name, 'two.bin');
    });

    test(
      'a file dropped before the caret lands before the words typed earlier',
      () {
        // "ab" with the caret between the letters, a file inserted there:
        // the parse must read file-in-the-middle, not appended at the end.
        final book = ComposerAttachmentBook();
        final slot = book.stage(attachment('mid.bin'))!;
        final draft =
            'a${String.fromCharCode(composerSentinelCodeUnit(slot))}b';
        final segments = parseComposerDraft(draft);
        expect(segments.map((s) => s.isAttachment), [false, true, false]);
        expect(draft.substring(segments[0].start, segments[0].end), 'a');
        expect(draft.substring(segments[2].start, segments[2].end), 'b');
      },
    );

    test('back-to-back attachments have no empty text between them', () {
      final book = ComposerAttachmentBook();
      String sentinel(String name) => String.fromCharCode(
        composerSentinelCodeUnit(book.stage(attachment(name))!),
      );
      final segments = parseComposerDraft('${sentinel('x')} ${sentinel('y')}');
      // The space between them is a text run; two sentinels alone are not.
      final adjacent = parseComposerDraft('${sentinel('p')}${sentinel('q')}');
      expect(adjacent, hasLength(2));
      expect(adjacent.every((s) => s.isAttachment), isTrue);
      expect(segments, hasLength(3));
    });

    test(
      'whitespace-only runs still parse — the send decides they are blank',
      () {
        final book = ComposerAttachmentBook();
        final slot = book.stage(attachment('f'))!;
        final draft =
            ' ${String.fromCharCode(composerSentinelCodeUnit(slot))}   ';
        final segments = parseComposerDraft(draft);
        expect(segments, hasLength(3));
        expect(draft.substring(segments[0].start, segments[0].end), ' ');
        expect(draft.substring(segments[2].start, segments[2].end), '   ');
      },
    );
  });

  group('stripping object characters', () {
    test('sentinels and the foreign object character come out', () {
      final book = ComposerAttachmentBook();
      final slot = book.stage(attachment('f'))!;
      final draft = 'a${String.fromCharCode(composerSentinelCodeUnit(slot))}b';
      expect(stripComposerObjectChars(draft), 'ab');
      expect(stripComposerObjectChars('x\u{FFFC}y'), 'xy');
    });

    test('ordinary text — emoji included — survives untouched', () {
      const text = '你好 😀 🎉 áéí \n\t';
      expect(stripComposerObjectChars(text), text);
    });
  });
}
