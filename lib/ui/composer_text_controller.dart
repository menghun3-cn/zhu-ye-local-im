import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app/views.dart';
import '../core/composer/composer_draft.dart';
import 'l10n/generated/app_localizations.dart';
import 'open_file.dart';
import 'system_reveal.dart';
import 'top_toast.dart';
import 'wechat/image_bubble.dart';
import 'wechat/theme.dart';

/// The composer's text field, with staged attachments living *inside* it.
///
/// A plain [TextEditingController] holds only characters; this one holds the
/// draft — text runs and attachment sentinels interleaved in the order they
/// were typed, dropped or pasted. The sentinels are what
/// [ComposerAttachmentBook] resolves back into [StagedAttachment]s, and what
/// [buildTextSpan] replaces with the chip or thumbnail the user actually
/// sees. Everything a text field already does — caret, selection, backspace,
/// line breaks, the IME — keeps working, because to it a sentinel is just
/// one more character.
///
/// The reconciliation is the whole contract: whatever sentinels the text
/// carries is what the draft holds. A sentinel deleted by backspace, by a
/// selection, or by `clear()` releases its attachment here — including the
/// temporary file an app-owned paste wrote — so the two can never disagree
/// about what is staged.
class ComposerTextController extends TextEditingController {
  /// A controller whose draft starts as [text] — which must not contain
  /// sentinel characters; drafts are built through [insertAttachments].
  ComposerTextController({super.text}) {
    addListener(_reconcile);
  }

  /// The attachments the draft's sentinels name, by registry slot.
  final ComposerAttachmentBook attachments = ComposerAttachmentBook();

  bool _reconciling = false;

  /// Whether the draft holds anything worth sending: staged attachments, or
  /// text that is not blank once the sentinels are set aside.
  bool get hasDraftContent =>
      attachments.isNotEmpty ||
      stripComposerObjectChars(text).trim().isNotEmpty;

  /// The draft as plain text — every sentinel removed.
  ///
  /// What the AI polish is allowed to see: a model asked to rewrite a draft
  /// containing object characters would either mangle them or invent new
  /// ones, and neither is a rewrite of what the user wrote.
  String get plainText => stripComposerObjectChars(text);

  @override
  void dispose() {
    // Whatever is still staged goes with the composer: an app-owned paste is
    // this app's temp file and must not be left behind.
    for (final attachment in attachments.clear()) {
      if (attachment.appOwned && !attachment.consumed) {
        _deleteAppOwnedFile(attachment.path);
      }
    }
    super.dispose();
  }

  /// Puts [text] where the caret is, replacing any selection — the rule
  /// [TextField] itself follows, written out because the callers that need
  /// it (paste, Shift+Enter, the emoji picker, attachment insertion) are the
  /// ones that stopped the field from doing it.
  void insertTextAtCaret(String text) {
    final value = this.value;
    final selection = value.selection;
    if (!selection.isValid) {
      // Never focused, so there is no caret to insert at: the text goes on
      // the end, which is what the field does with a caret it does not have.
      this.value = TextEditingValue(
        text: value.text + text,
        selection: TextSelection.collapsed(
          offset: value.text.length + text.length,
        ),
      );
      return;
    }
    this.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, text),
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  /// Stages each of [items] as an attachment sentinel at the caret, in
  /// order, and answers how many actually went in — zero when the registry
  /// is full, which no real draft reaches.
  ///
  /// One call is one drop, one paste or one picker answer: the sentinels are
  /// written together so the attachments land as a block where the caret is,
  /// and the caret finishes after the last of them.
  int insertAttachments(List<StagedAttachment> items) {
    if (items.isEmpty) return 0;
    final chars = StringBuffer();
    var staged = 0;
    for (final item in items) {
      final slot = attachments.stage(item);
      if (slot == null) break;
      chars.writeCharCode(composerSentinelCodeUnit(slot));
      staged++;
    }
    if (staged == 0) return 0;
    insertTextAtCaret(chars.toString());
    return staged;
  }

  /// Deletes the attachment sentinel at [offset], if there is one — what the
  /// chip's own × does. The release itself happens in [_reconcile] when the
  /// text change lands, same as a backspace over the sentinel would.
  void removeAttachmentAt(int offset) {
    final text = this.text;
    if (offset < 0 || offset >= text.length) return;
    if (composerSentinelSlot(text.codeUnitAt(offset)) == null) return;
    final selection = this.selection;
    final cleaned = text.replaceRange(offset, offset + 1, '');
    value = TextEditingValue(
      text: cleaned,
      selection: selection.isValid
          ? TextSelection.collapsed(
              offset:
                  (selection.extentOffset > offset
                          ? selection.extentOffset - 1
                          : selection.extentOffset)
                      .clamp(0, cleaned.length),
            )
          : selection,
    );
  }

  /// Deletes the sentinel naming registry [slot], wherever it sits — what a
  /// chip's × actually calls.
  ///
  /// By slot rather than by the offset the chip was built at: an edit that
  /// moved the chip between the build and the tap would otherwise make the ×
  /// delete whatever character now sits at that stale offset.
  void removeAttachmentForSlot(int slot) {
    final text = this.text;
    for (var i = 0; i < text.length; i++) {
      if (composerSentinelSlot(text.codeUnitAt(i)) == slot) {
        removeAttachmentAt(i);
        return;
      }
    }
  }

  /// Deletes the occurrence of [segment] nearest [near] — what sending a
  /// text segment does with it afterwards — and answers how many UTF-16 code
  /// units went, so the caller can keep its own bearings on where the draft
  /// now sits.
  ///
  /// The segment's own text is tried first, then its trimmed form, so an edit
  /// that only touched the edges still finds its segment. [near] is where the
  /// segment sat when the send began: identical runs on either side of it
  /// make "first occurrence" a coin flip, and the one nearest where it was is
  /// the one that went out. A segment the user rewrote while the send ran is
  /// *not* found and stays: what remains is no longer the text that went
  /// out, and deleting it would delete their edit.
  int removeDraftText(String segment, {int? near}) {
    if (segment.isEmpty) return 0;
    final draft = text;
    var at = _nearestOccurrence(draft, segment, near);
    var length = segment.length;
    if (at < 0) {
      final trimmed = segment.trim();
      if (trimmed.isEmpty || trimmed == segment) return 0;
      at = _nearestOccurrence(draft, trimmed, near);
      length = trimmed.length;
      if (at < 0) return 0;
    }
    final cleaned = draft.replaceRange(at, at + length, '');

    int adjust(int offset) {
      if (offset <= at) return offset.clamp(0, cleaned.length);
      if (offset >= at + length) {
        return (offset - length).clamp(0, cleaned.length);
      }
      return at.clamp(0, cleaned.length);
    }

    final selection = this.selection;
    value = TextEditingValue(
      text: cleaned,
      selection: selection.isValid
          ? TextSelection(
              baseOffset: adjust(selection.baseOffset),
              extentOffset: adjust(selection.extentOffset),
              affinity: selection.affinity,
              isDirectional: selection.isDirectional,
            )
          : selection,
    );
    return length;
  }

  /// The index of the occurrence of [needle] in [haystack] nearest [near],
  /// or the first one when [near] is null.
  static int _nearestOccurrence(String haystack, String needle, int? near) {
    var best = -1;
    var at = haystack.indexOf(needle);
    while (at >= 0) {
      if (best < 0 ||
          (near != null && (at - near).abs() < (best - near).abs())) {
        best = at;
      }
      at = haystack.indexOf(needle, at + 1);
    }
    return best;
  }

  /// Keeps the registry and the text in step, in both directions.
  ///
  /// Sentinels the text still carries are marked live; everything else is
  /// released — and an app-owned attachment's temp file deleted with it,
  /// unless the draft already handed it to a message ([StagedAttachment
  /// .consumed]), whose record owns the file from then on.
  /// Sentinels the registry cannot name (they can only arrive from outside,
  /// since every insertion goes through [insertAttachments]) are stripped
  /// from the text, so the invariant "every sentinel names an attachment"
  /// holds for whatever reads the draft next. A slot legitimately appears at
  /// most once — each insertion writes its sentinel a single time — so a
  /// second occurrence of a live slot can only be foreign text that happens
  /// to carry the same private-use character, and it is orphaned too.
  void _reconcile() {
    if (_reconciling) return;
    final text = this.text;
    final referenced = <int>{};
    final orphans = <int>[];
    for (var i = 0; i < text.length; i++) {
      final codeUnit = text.codeUnitAt(i);
      // The foreign object-replacement character is an orphan wherever it
      // appears: no draft of ours writes it, and an IME's own paste can carry
      // it straight past [stripComposerObjectChars].
      if (codeUnit == composerObjectReplacementChar) {
        orphans.add(i);
        continue;
      }
      final slot = composerSentinelSlot(codeUnit);
      if (slot == null) continue;
      if (attachments.contains(slot) && referenced.add(slot)) {
        continue;
      }
      orphans.add(i);
    }
    for (final attachment in attachments.releaseUnreferenced(referenced)) {
      if (attachment.appOwned && !attachment.consumed) {
        _deleteAppOwnedFile(attachment.path);
      }
    }
    if (orphans.isEmpty) return;

    _reconciling = true;
    try {
      final orphanSet = orphans.toSet();
      final buffer = StringBuffer();
      for (var i = 0; i < text.length; i++) {
        if (!orphanSet.contains(i)) buffer.writeCharCode(text.codeUnitAt(i));
      }
      final cleaned = buffer.toString();
      int adjust(int offset) {
        var shift = 0;
        for (final orphan in orphans) {
          if (orphan < offset) {
            shift++;
          } else {
            break;
          }
        }
        return (offset - shift).clamp(0, cleaned.length);
      }

      final selection = this.selection;
      value = TextEditingValue(
        text: cleaned,
        selection: selection.isValid
            ? TextSelection(
                baseOffset: adjust(selection.baseOffset),
                extentOffset: adjust(selection.extentOffset),
                affinity: selection.affinity,
                isDirectional: selection.isDirectional,
              )
            : selection,
      );
    } finally {
      _reconciling = false;
    }
  }

  /// Deletes the temp file of an app-owned attachment a send took ownership
  /// of and then failed to hand to a message — the one case reconciliation
  /// cannot cover, because it already released the attachment while the send
  /// still owned the file.
  void discardAppOwnedFile(StagedAttachment attachment) {
    if (attachment.appOwned) _deleteAppOwnedFile(attachment.path);
  }

  /// Deletes one temporary file this application created.
  static void _deleteAppOwnedFile(String path) {
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } on Object {
      // Best effort; a temp file that will not delete is not worth turning an
      // attachment removal into a failure.
    }
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = this.text;
    var hasSentinel = false;
    for (var i = 0; i < text.length; i++) {
      if (composerSentinelSlot(text.codeUnitAt(i)) != null) {
        hasSentinel = true;
        break;
      }
    }
    if (!hasSentinel) {
      // The ordinary draft: whatever the framework would have drawn, sentinels
      // or not — including the IME's composing underline.
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    // The same composing rule the base implementation applies: an invalid or
    // out-of-range composing region is ignored rather than painted, so the
    // tree stays whole on platforms that report one late.
    int? composingStart;
    int? composingEnd;
    if (withComposing &&
        value.composing.isValid &&
        value.isComposingRangeValid) {
      composingStart = value.composing.start;
      composingEnd = value.composing.end;
    }
    final composingStyle =
        style?.merge(const TextStyle(decoration: TextDecoration.underline)) ??
        const TextStyle(decoration: TextDecoration.underline);

    // Walk the text in pieces bounded by every sentinel and by the composing
    // range's edges, so each piece is either one whole sentinel or a run of
    // plain text that is either entirely inside or entirely outside the
    // composing region.
    final bounds = <int>{0, text.length};
    final sentinelAt = <int, int>{};
    for (var i = 0; i < text.length; i++) {
      final slot = composerSentinelSlot(text.codeUnitAt(i));
      if (slot == null) continue;
      sentinelAt[i] = slot;
      bounds.add(i);
      bounds.add(i + 1);
    }
    if (composingStart != null) {
      bounds.add(composingStart);
      bounds.add(composingEnd!);
    }
    final points = bounds.toList()..sort();

    final children = <InlineSpan>[];
    for (var k = 0; k + 1 < points.length; k++) {
      final start = points[k];
      final end = points[k + 1];
      if (end <= start) continue;
      final slot = sentinelAt[start];
      if (slot != null && end == start + 1) {
        final attachment = attachments[slot];
        // An orphan sentinel renders as nothing — it is already on its way
        // out via [_reconcile], and a gap is a better answer than a chip
        // naming an attachment that is not there.
        if (attachment != null) {
          children.add(_attachmentSpan(context, attachment, slot));
        }
        continue;
      }
      final composing =
          composingStart != null &&
          start >= composingStart &&
          end <= composingEnd!;
      children.add(
        TextSpan(
          text: text.substring(start, end),
          style: composing ? composingStyle : null,
        ),
      );
    }
    return TextSpan(style: style, children: children);
  }

  /// The inline widget one sentinel draws: a thumbnail for a picture, a
  /// name-and-size chip for anything else.
  InlineSpan _attachmentSpan(
    BuildContext context,
    StagedAttachment attachment,
    int slot,
  ) {
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: attachment.isImage
          ? _InlineImageThumb(
              attachment: attachment,
              onRemove: () => removeAttachmentForSlot(slot),
            )
          : _InlineFileChip(
              attachment: attachment,
              onRemove: () => removeAttachmentForSlot(slot),
              onOpen: () => unawaited(_openStaged(context, attachment)),
            ),
    );
  }

  /// Opens what a staged file or folder points at, the way the conversation
  /// opens a received one: pictures preview, files open with their handler,
  /// folders reveal themselves in the file manager.
  Future<void> _openStaged(
    BuildContext context,
    StagedAttachment attachment,
  ) async {
    if (attachment.isImage) {
      unawaited(
        showImagePreview(context, path: attachment.path, name: attachment.name),
      );
      return;
    }
    final l10n = AppLocalizations.of(context);
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final opened = attachment.isFolder
        ? await RevealResolution.revealer.reveal(attachment.path)
        : await OpenResolution.opener.open(attachment.path);
    if (opened || overlay == null) return;
    await TopToast.showIn(
      overlay,
      attachment.isFolder ? l10n.cannotOpenFolder : l10n.cannotOpenFile,
    );
  }
}

/// The side of a staged picture's thumbnail inside the text line — smaller
/// than the tray's 64, because it shares a line with the words.
const double _inlineThumbSide = 40;

/// A staged **picture** inside the draft: a small preview of its own bytes,
/// the way the composer shows it.
///
/// A picture is previewed by itself rather than by its name — the name is on
/// the thumbnail's tooltip, and a tap opens the same lightbox a sent picture
/// does. The × badge is the same remove affordance every attachment has.
class _InlineImageThumb extends StatelessWidget {
  const _InlineImageThumb({required this.attachment, required this.onRemove});

  final StagedAttachment attachment;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = WeChatColors.of(context);
    final l10n = AppLocalizations.of(context);
    return Stack(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(WeChat.attachmentThumbRadius),
          child: Tooltip(
            message: attachment.name,
            child: GestureDetector(
              onTap: () => unawaited(
                showImagePreview(
                  context,
                  path: attachment.path,
                  name: attachment.name,
                ),
              ),
              child: Container(
                width: _inlineThumbSide,
                height: _inlineThumbSide,
                // The grey a hole in the composer is drawn in — the same
                // choice the tray's thumbnail made, for the same reason.
                color: colors.pageBackground,
                alignment: Alignment.center,
                child: Image(
                  // Decoded at the size it is drawn — a draft of five
                  // screenshots is five small decodes, not five full-size
                  // ones sitting in the image cache.
                  image: ResizeImage(
                    FileImage(File(attachment.path)),
                    width:
                        (MediaQuery.devicePixelRatioOf(context) *
                                _inlineThumbSide)
                            .round(),
                    allowUpscaling: false,
                  ),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Icon(
                    Icons.broken_image_outlined,
                    size: 20,
                    color: colors.secondaryText,
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: IconButton(
            onPressed: onRemove,
            tooltip: l10n.removeAttachment,
            icon: const Icon(Icons.close, size: 12),
            color: Colors.white,
            disabledColor: Colors.white38,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(
              width: WeChat.attachmentThumbBadge,
              height: WeChat.attachmentThumbBadge,
            ),
            style: IconButton.styleFrom(backgroundColor: colors.scrim),
          ),
        ),
      ],
    );
  }
}

/// One staged **file or folder** inside the draft: icon, name, size, and the
/// × that takes it back out — the chip the tray used to draw, now sitting in
/// the line of text where the file was dropped.
class _InlineFileChip extends StatelessWidget {
  const _InlineFileChip({
    required this.attachment,
    required this.onRemove,
    required this.onOpen,
  });

  final StagedAttachment attachment;
  final VoidCallback onRemove;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = WeChatColors.of(context);
    final l10n = AppLocalizations.of(context);
    final size = attachment.sizeBytes;
    return GestureDetector(
      onTap: onOpen,
      child: Container(
        padding: const EdgeInsets.only(left: 6, right: 2, top: 2, bottom: 2),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: colors.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              attachment.isFolder ? Icons.folder_outlined : Icons.attach_file,
              size: 16,
              color: colors.secondaryText,
            ),
            const SizedBox(width: 4),
            // Bounded so one long name cannot push 发送 off the row; the
            // tooltip keeps the whole of it reachable.
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Tooltip(
                message: attachment.name,
                child: Text(
                  attachment.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: WeChat.composerFontSize,
                    color: colors.bubbleText,
                  ),
                ),
              ),
            ),
            if (size != null) ...[
              const SizedBox(width: 4),
              Text(
                formatBytes(size),
                style: TextStyle(
                  fontSize: WeChat.fontSizePreview,
                  color: colors.secondaryText,
                ),
              ),
            ],
            IconButton(
              onPressed: onRemove,
              tooltip: l10n.removeAttachment,
              icon: const Icon(Icons.close, size: 14),
              color: colors.secondaryText,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 24, height: 24),
            ),
          ],
        ),
      ),
    );
  }
}
