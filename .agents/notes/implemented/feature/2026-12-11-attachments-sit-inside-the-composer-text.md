# Agent Note: attachments sit inside the composer text

Status: implemented

## Problem

The composer had two layers that could not see each other. Typed words lived in
the `TextField`; files, pictures and folders waited in `_AttachmentTray`, a `Wrap`
of chips drawn *above* it. Three consequences followed from that split.

**The order a message was composed in was lost.** A file dropped, then a
sentence, then another file produced "all the text, then all the files" — the
tray had no position relative to the caret, so the draft's own sequence never
existed to send. WeChat's composer interleaves them: file, words, file, in the
order they were dropped or typed.

**Backspace could not reach an attachment.** The only way to take a staged file
back out was its × — a different gesture for the same intent, and one the
keyboard could not perform at all.

**The tray was a second layout to keep honest.** It needed its own padding
rules, its own empty-state collapse, its own tests, and it grew the composer
over the history every time it wrapped.

## Decision

**The draft is the text.** `ComposerTextController` (in `lib/ui/`) subclasses
`TextEditingController`: every staged attachment is one **private-use sentinel
character** (`U+E000`–`U+F8FF`, one code unit each) sitting in the text exactly
where it was dropped, pasted or picked. `buildTextSpan` is overridden to draw
each sentinel as a `WidgetSpan` — a 40px thumbnail for a picture, an
icon-name-size chip for a file or folder — so caret, selection, line breaking,
the IME and backspace are all the text field's own behaviour. This is the same
model WeChat's and Telegram's desktop clients use (Qt's `QTextDocument` embeds
objects as `U+FFFC` object-replacement characters); the sentinel alphabet is
private-use rather than `U+FFFC` itself so that every attachment carries its
own identity — inserting a second file *before* the first cannot swap their
meanings.

**`ComposerAttachmentBook` is the registry the sentinels name.**
`lib/core/composer/composer_draft.dart` holds the pure-Dart half: the sentinel
codec, `parseComposerDraft` (text → ordered text-run/attachment segments),
`stripComposerObjectChars`, and the book — an append-only slot table with free
-slot reuse. A slot is only recycled after its sentinel has left the text, so a
sentinel always names the attachment it was born with.

**Reconciliation keeps the two in step, in both directions.** The controller
listens to itself: a sentinel the text lost (backspace, Delete, a selection, a
paste over it) releases its attachment — deleting an app-owned temp file unless
the send already consumed it; a sentinel the registry cannot name is an
orphan and is stripped from the text. A slot legitimately appears at most
once — each insertion writes its sentinel a single time — so a *second*
occurrence of a live slot is foreign text that happens to carry the same
private-use character, and it is orphaned too. Text arriving from outside —
Ctrl+V text, and on mobile the IME's own paste which never passes through
`_pasteText` — is stripped of object characters first, and `U+FFFC` itself is
treated as an orphan everywhere, so a sentinel copied out of one draft cannot
resolve against another's registry.

**Sending walks the segments, removing each as it goes.** `_sendMessage`
parses the draft and sends each segment in order — a trimmed non-blank text
run as a message (with group mentions parsed per run), each sentinel as its
file, picture or folder — so file, words, file arrives as three messages in
the order they were composed. Each segment leaves the draft the moment it is
sent or queued, found again by what identifies it rather than by where it sat
when the send began: an attachment's sentinel by its slot
(`removeAttachmentForSlot`), a text run by its own text (`removeDraftText`,
trimmed fallback, the occurrence nearest where it sat — identical runs either
side of it make "first occurrence" a coin flip). That is what lets the user
keep typing — or deleting — while a slow send walks the box: an edit
elsewhere cannot strand a sent
segment, and a segment the user already removed has nothing left to remove.
A text run the user *rewrote* mid-send is the one case that stays: what
remains is no longer the text that went out, and deleting it would delete
their edit. `_sending` refuses a second send while one is in flight — a
folder send makes that window seconds wide — and the conversation the send
belongs to is captured up front, so a peer switch mid-send cannot redirect
the segments still queued behind it.

**A sent attachment's file is not the draft's to delete.** `StagedAttachment`
gains `consumed`: set the moment a send *takes* the attachment — before the
first byte is read, because a deletion landing mid-send must not take an
app-owned temp file out from under a queue that is about to name it — and it
stays set once the Transfer exists, sent or queued for an unreachable peer,
because from then on the message record owns the file (an app-owned paste's
temp file dies with the *message*, per `LocalTransferController.deleteMessage`).
A send that fails hands the file back: `consumed` is cleared when the sentinel
is still in the draft, and when the user already deleted it mid-send the
release left the file for a send that never happened, so the view deletes it
itself. Releasing a consumed attachment is silent; only an attachment the
user actually took back out gets its temp file deleted. Without this, a
queued image's `localPath` pointed at a file the draft had just deleted, and
its resend could only fail.

**The × deletes by slot, not by offset.** `removeAttachmentForSlot` finds the
sentinel naming the registry slot wherever it sits now — an edit between the
chip's build and the tap cannot make the × delete a neighbouring character.

**Staging hands the caret back.** Every road that stages — a drop, a pick, a
pasted file — ends in `_stagePaths`, which asks the view-owned focus node for
the field once something landed: a drop or the OS's file dialog leaves focus
wherever it was, and the point of staging is that the user keeps writing
beside what arrived.

**The field's strut is off.** `EditableText` defaults to a forced strut —
every line exactly the text style's height — and a 40px thumbnail cannot grow
its line under it, so the image painted over the lines around it. The composer
passes `StrutStyle.disabled`: each line now takes the height of what sits on
it, while plain text keeps its own `height` multiplier and looks the same.

**AI polish rests while attachments are staged.** A rewrite replaces the whole
draft and has no honest way to say where a file sat inside it, so the tool is
disabled and `_polishDraft` refuses outright. The check lives in the button's
own `ListenableBuilder`, not only in the view's `onPolish` argument: staging an
attachment does not rebuild the view, so the argument can be a stale non-null.

`StagedAttachment` moved to `lib/core/composer/` and gained `kind`
(`StagedAttachmentKind.file`/`image`/`folder`) — a closed set a voice note can
join later — plus `sizeBytes`, shown on the chip. `conversation_view.dart`
re-exports the two names its callers already used. The tray
(`_AttachmentTray`, `_AttachmentTile`, `_AttachmentChip`) is gone, and the
`attachments`/`onRemoveAttachment` parameters of `ConversationComposer` with
it: the composer needs only its `ComposerTextController`.

## Alternatives considered

**A rich-text editor package (flutter_quill, extended_text_field).** Rejected:
a new dependency for one composer, a Delta/document model to map onto "text
runs + attachments" anyway, and every existing seam — the shortcut table, the
borderless style, paste interception, @-mention parsing, the polish freeze —
re-plumbed onto an editor whose IME behaviour would need re-verifying on
Android. The sentinel model needs no dependency and keeps all of them.

**Bare `U+FFFC` object-replacement characters.** Rejected: every attachment
would share one identity, so "which attachment does this character name" has
no answer when two sit adjacent or a new one is inserted before an old one.
Private-use code points give each slot its own character.

**Keep the tray and make it sortable.** Rejected by the request itself:
attachments must live *in* the text, interleaved with it, deletable by
backspace — none of which a tray beside the field can express.

**Polish with attachments by re-inserting sentinels afterwards.** Rejected for
now: mapping a rewritten text back onto attachment positions is guesswork, and
a wrong guess silently moves a file to a different sentence. The tool rests
instead; a future note can revisit it if the need proves real.

## Consequences

- `test/composer/composer_draft_test.dart` (pure Dart, `dart test`) pins the
  sentinel alphabet, the book's slot lifecycle, draft parsing and object-char
  stripping; `test_flutter/ui/composer_attachment_test.dart` and
  `composer_folder_test.dart` pin the inline rendering, the ×, backspace
  deletion, draft order, per-segment removal of sent text, foreign-sentinel
  stripping and the app-owned-file lifecycle.
- Sent text can no longer contain object characters: they are stripped on the
  way in and reconciled out of anything that arrives anyway. A draft copied to
  the clipboard carries its sentinels as invisible private-use characters —
  paste strips them, other applications see at worst an empty glyph.
- The tray's `Wrap` is gone, so many staged attachments now grow the *text*
  lines instead — `maxLines: 10` scrolls rather than pushing the history, which
  is the behaviour the tray's "never hide the eleventh file" argument wanted
  anyway.
- Sending is per-segment: a group message's mentions are parsed per text run,
  and a folder staged into a group is still skipped (groups carry no folders),
  unchanged from the tray era.
- [a picked file waits in the composer](2026-10-09-a-picked-file-waits-in-the-composer.md),
  [a staged picture is previewed by itself](2026-10-10-a-staged-picture-is-previewed-by-itself.md),
  [a drop stages in the composer](2026-11-11-a-drop-stages-in-the-composer.md)
  and [AI polish in the composer](2026-12-10-ai-polish-in-the-composer.md)
  keep their decisions; their facts now point here.
