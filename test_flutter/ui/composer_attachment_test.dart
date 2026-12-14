import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/app.dart';
import 'package:local_transfer/ui/conversation_view.dart';
import 'package:local_transfer/ui/l10n/generated/app_localizations.dart';
import 'package:local_transfer/ui/wechat/theme.dart';

import '../support/ui_harness.dart';

/// The composer's inline attachments.
///
/// A staged attachment is not a tray above the field any more — it is a
/// sentinel *inside* the text, drawn as a chip or a thumbnail right where it
/// was dropped. These tests pin what the sentinel draws, that its × takes it
/// back out, and that the keyboard's own delete reaches it the same way.
void main() {
  /// Pumps the composer over [message].
  Future<void> pumpComposer(
    WidgetTester tester,
    ComposerTextController message,
  ) {
    return tester.pumpWidget(
      MaterialApp(
        theme: WeChat.theme(WeChatColors.light),
        locale: appLocale,
        supportedLocales: appLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ConversationComposer(
            message: message,
            onSend: () {},
            onPaste: () async => false,
            onAttach: () {},
            onEmoji: (_) {},
          ),
        ),
      ),
    );
  }

  /// Writes [bytes] to a temp file that goes away when the test does.
  ///
  /// The chip reads the bytes off disk — a path that does not exist would
  /// make every test below a test of the error path by accident.
  File pngFixture(String name, Uint8List bytes) {
    final home = tempDirectory('composer-inline-');
    final file = File('${home.path}${Platform.pathSeparator}$name');
    file.writeAsBytesSync(bytes);
    return file;
  }

  /// Whether the thumbnail has answered — with pixels or with the
  /// broken-picture glyph. Two shapes, because the widget takes two: a decode
  /// that succeeds leaves a [RawImage] holding an image, and one that fails is
  /// handed to `errorBuilder` — which *replaces* the [RawImage] with the
  /// glyph.
  bool thumbnailAnswered(WidgetTester tester) {
    if (find.byIcon(Icons.broken_image_outlined).evaluate().isNotEmpty) {
      return true;
    }
    final raw = find.descendant(
      of: find.byType(Image),
      matching: find.byType(RawImage),
    );
    return raw.evaluate().isNotEmpty &&
        tester.widget<RawImage>(raw).image != null;
  }

  /// Waits for the thumbnail's decode to finish — either way. A widget test's
  /// clock is fake and a codec runs on real time.
  Future<void> letDecodeSettle(WidgetTester tester) async {
    if (find.byType(Image).evaluate().isEmpty) return;
    await pumpUntil(
      tester,
      () => thumbnailAnswered(tester),
      description: 'the thumbnail’s decode to answer, one way or the other',
    );
  }

  group('the composer’s inline attachments', () {
    testWidgets('a staged picture is a thumbnail of its own bytes', (
      tester,
    ) async {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      final png = pngFixture('inline-shot.png', onePixelPng);
      message.insertAttachments([
        StagedAttachment(
          path: png.path,
          name: 'shot.png',
          kind: StagedAttachmentKind.image,
        ),
      ]);
      await pumpComposer(tester, message);
      await tester.pump();
      await letDecodeSettle(tester);

      expect(
        find.text('shot.png'),
        findsNothing,
        reason: 'a picture is previewed by itself, not by its name',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is Image && w.image is ResizeImage,
          description: 'the thumbnail image',
        ),
        findsOneWidget,
      );
      expect(
        find.byTooltip('shot.png'),
        findsOneWidget,
        reason: 'the name is gone from the face but not from the widget',
      );
      expect(
        find.byTooltip(l10n.removeAttachment),
        findsOneWidget,
        reason: 'the badge on the corner is the remove affordance',
      );
      expect(
        find.byIcon(Icons.broken_image_outlined),
        findsNothing,
        reason: 'a real PNG decodes',
      );
    });

    testWidgets('a line holding a thumbnail grows to fit it', (tester) async {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      final png = pngFixture('inline-tall.png', onePixelPng);
      message.insertAttachments([
        StagedAttachment(
          path: png.path,
          name: 'tall.png',
          kind: StagedAttachmentKind.image,
        ),
      ]);
      message.insertTextAtCaret('\nhello');
      await pumpComposer(tester, message);
      await tester.pump();
      await letDecodeSettle(tester);

      // The editable's default strut forces every line to the text style's
      // height; a 40px thumbnail then paints over the lines around it. With
      // the strut disabled the sentinel's own line grows to hold it.
      RenderEditable? editable;
      void visit(Element e) {
        if (editable != null) return;
        if (e is RenderObjectElement && e.renderObject is RenderEditable) {
          editable = e.renderObject as RenderEditable;
          return;
        }
        e.visitChildren(visit);
      }

      visit(tester.element(find.byType(EditableText).first));
      final field = editable;
      if (field == null) fail('no RenderEditable found');

      // Draft is [sentinel]\nhello: offset 0 is the thumbnail's line,
      // offset 2 the first letter of the line under it.
      final thumbLine = field
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
          )
          .first
          .toRect();
      final textLine = field
          .getBoxesForSelection(
            const TextSelection(baseOffset: 2, extentOffset: 3),
          )
          .first
          .toRect();
      expect(
        thumbLine.height,
        greaterThanOrEqualTo(40),
        reason: 'the thumbnail line is as tall as the thumbnail',
      );
      expect(
        textLine.top,
        greaterThanOrEqualTo(thumbLine.bottom - 0.5),
        reason: 'the next line starts below the thumbnail, not under it',
      );
    });

    testWidgets('a staged file is a chip of icon, name and size', (
      tester,
    ) async {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      final file = pngFixture('inline-notes.txt', Uint8List.fromList([1]));
      message.insertAttachments([
        StagedAttachment(
          path: file.path,
          name: 'notes.txt',
          kind: StagedAttachmentKind.file,
          sizeBytes: 1024,
        ),
      ]);
      await pumpComposer(tester, message);
      await tester.pump();

      expect(find.text('notes.txt'), findsOneWidget);
      expect(find.text('1.0 KiB'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Image),
        findsNothing,
        reason: 'a file gets no image decode at all',
      );
      expect(find.byTooltip(l10n.removeAttachment), findsOneWidget);
    });

    testWidgets('a picture whose bytes cannot be decoded keeps its badge', (
      tester,
    ) async {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      final bad = pngFixture(
        'inline-broken.png',
        Uint8List.fromList([1, 2, 3]),
      );
      message.insertAttachments([
        StagedAttachment(
          path: bad.path,
          name: 'broken.png',
          kind: StagedAttachmentKind.image,
        ),
      ]);
      await pumpComposer(tester, message);
      await tester.pump();
      await letDecodeSettle(tester);

      expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
      expect(find.byTooltip(l10n.removeAttachment), findsOneWidget);
      expect(
        find.byTooltip('broken.png'),
        findsOneWidget,
        reason: 'the name is still on the tooltip when the pixels are not',
      );
    });

    testWidgets('the × takes the attachment back out of the draft', (
      tester,
    ) async {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      final file = pngFixture('inline-gone.txt', Uint8List.fromList([1]));
      message.insertAttachments([
        StagedAttachment(
          path: file.path,
          name: 'gone.txt',
          kind: StagedAttachmentKind.file,
        ),
      ]);
      await pumpComposer(tester, message);
      await tester.pump();
      expect(find.text('gone.txt'), findsOneWidget);

      await tester.tap(find.byTooltip(l10n.removeAttachment));
      await tester.pump();

      expect(find.text('gone.txt'), findsNothing);
      expect(
        message.attachments.isEmpty,
        isTrue,
        reason: 'the sentinel leaving the text released the attachment',
      );
      expect(message.hasDraftContent, isFalse);
    });

    testWidgets('backspace over the sentinel deletes the attachment too', (
      tester,
    ) async {
      final message = ComposerTextController(text: 'ab');
      addTearDown(message.dispose);
      final file = pngFixture('inline-bs.txt', Uint8List.fromList([1]));
      // Caret between the letters, then a file dropped there: "a<sentinel>b".
      message.selection = const TextSelection.collapsed(offset: 1);
      message.insertAttachments([
        StagedAttachment(
          path: file.path,
          name: 'bs.txt',
          kind: StagedAttachmentKind.file,
        ),
      ]);
      await pumpComposer(tester, message);
      await tester.pump();
      expect(find.text('bs.txt'), findsOneWidget);

      // Caret right after the sentinel, then backspace — the same delete the
      // × performs, reached by keyboard. The field has to hold focus for a
      // key event to reach it.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      message.selection = const TextSelection.collapsed(offset: 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();

      expect(find.text('bs.txt'), findsNothing);
      expect(message.attachments.isEmpty, isTrue);
      expect(message.text, 'ab');
    });

    testWidgets('attachments and words interleave in the draft order', (
      tester,
    ) async {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      final one = pngFixture('inline-one.txt', Uint8List.fromList([1]));
      final two = pngFixture('inline-two.txt', Uint8List.fromList([2]));
      message.insertAttachments([
        StagedAttachment(
          path: one.path,
          name: 'one.txt',
          kind: StagedAttachmentKind.file,
        ),
      ]);
      message.insertTextAtCaret(' between ');
      message.insertAttachments([
        StagedAttachment(
          path: two.path,
          name: 'two.txt',
          kind: StagedAttachmentKind.file,
        ),
      ]);
      await pumpComposer(tester, message);
      await tester.pump();

      // file + words + file, in the order they were composed — the parse the
      // send walks.
      final segments = parseComposerDraft(message.text);
      expect(segments.map((s) => s.isAttachment), [true, false, true]);
      expect(message.attachments[segments[0].attachmentSlot!]!.name, 'one.txt');
      expect(message.attachments[segments[2].attachmentSlot!]!.name, 'two.txt');
      expect(find.text('one.txt'), findsOneWidget);
      expect(find.text('two.txt'), findsOneWidget);
    });

    test(
      'an app-owned temp file dies with the draft, not with a sent copy',
      () {
        final dir = tempDirectory('composer-owned-');
        final owned = File('${dir.path}${Platform.pathSeparator}owned.png');
        owned.writeAsBytesSync(onePixelPng);
        final message = ComposerTextController();
        addTearDown(message.dispose);

        StagedAttachment stage() {
          final attachment = StagedAttachment(
            path: owned.path,
            name: 'owned.png',
            kind: StagedAttachmentKind.image,
            appOwned: true,
          );
          message.insertAttachments([attachment]);
          return attachment;
        }

        int slotOf() => parseComposerDraft(message.text).single.attachmentSlot!;

        // Taken back out before it ever left: the draft owned the temp file,
        // so the file goes with it.
        stage();
        message.removeAttachmentForSlot(slotOf());
        expect(
          owned.existsSync(),
          isFalse,
          reason: 'an unstaged app-owned paste deletes its temp file',
        );

        // Handed to a message — sent or queued — the record owns the file from
        // then on, and the draft's release must leave it alone.
        owned.writeAsBytesSync(onePixelPng);
        final sent = stage()..consumed = true;
        message.removeAttachmentForSlot(slotOf());
        expect(
          owned.existsSync(),
          isTrue,
          reason: 'a consumed attachment’s file belongs to its message now',
        );
        expect(sent.consumed, isTrue);
      },
    );

    test('a sent text run leaves the draft wherever it now sits', () {
      final message = ComposerTextController(text: 'say hi there');
      addTearDown(message.dispose);

      // The segment's own span goes, edges and all.
      expect(message.removeDraftText('say hi '), 7);
      expect(message.text, 'there');

      // An edit that only touched the edges still finds its segment through
      // the trimmed form.
      message.text = 'well hello now';
      message.removeDraftText(' hello ');
      expect(message.text, 'wellnow');

      // A run the user rewrote mid-send is no longer what went out — it
      // stays rather than taking their edit down with it.
      message.text = 'heXllo';
      message.removeDraftText('hello');
      expect(message.text, 'heXllo');
    });

    test('of two identical runs the one nearest where it sat goes', () {
      final message = ComposerTextController(text: 'hi there hi');
      addTearDown(message.dispose);

      // The second 'hi' is the segment that went out — `near` is where it
      // sat in the draft the send began from, so the first 'hi' (text the
      // user added while the send ran) is the one that stays.
      message.removeDraftText('hi', near: 9);
      expect(message.text, 'hi there ');

      // Without a hint the first occurrence goes, as before.
      message.removeDraftText('hi');
      expect(message.text, ' there ');
    });

    test('a failed send discards only the app-owned temp file', () {
      final dir = tempDirectory('composer-discard-');
      final owned = File('${dir.path}${Platform.pathSeparator}o.png');
      owned.writeAsBytesSync(onePixelPng);
      final theirs = File('${dir.path}${Platform.pathSeparator}t.png');
      theirs.writeAsBytesSync(onePixelPng);
      final message = ComposerTextController();
      addTearDown(message.dispose);

      // The send took ownership and failed after the draft had let go:
      // the app's own temp file goes, a file that was never ours stays.
      message.discardAppOwnedFile(
        StagedAttachment(
          path: owned.path,
          name: 'o.png',
          kind: StagedAttachmentKind.image,
          appOwned: true,
        ),
      );
      expect(owned.existsSync(), isFalse);
      message.discardAppOwnedFile(
        StagedAttachment(
          path: theirs.path,
          name: 't.png',
          kind: StagedAttachmentKind.image,
        ),
      );
      expect(theirs.existsSync(), isTrue);
    });

    test('a second copy of a live sentinel is foreign and stripped', () {
      final message = ComposerTextController();
      addTearDown(message.dispose);
      message.insertAttachments([
        StagedAttachment(
          path: 'nowhere.txt',
          name: 'nowhere.txt',
          kind: StagedAttachmentKind.file,
        ),
      ]);
      final slot = parseComposerDraft(message.text).single.attachmentSlot!;
      final sentinel = String.fromCharCode(composerSentinelCodeUnit(slot));

      // A legitimate draft writes each slot once; a second occurrence can
      // only be text from outside that happens to carry the same
      // private-use character, so reconciliation keeps the first and
      // strips the rest.
      message.text = '$sentinel$sentinel';
      expect(message.text, sentinel);
      expect(message.attachments.isNotEmpty, isTrue);
    });
  });
}
