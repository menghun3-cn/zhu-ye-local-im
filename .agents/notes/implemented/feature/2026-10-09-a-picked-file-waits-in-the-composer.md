# Agent Note: a picked file waits in the composer until it is sent

Status: implemented

## Problem

Choosing a file sent it. The paperclip, the image button and Ctrl+V each ended
in the same place: `_pickAndSend`/`_pickAndSendImage` opened the operating
system's own dialog and put whatever came back on the wire in the same breath.
There was no moment in between. No way to write the sentence the file was
about, no way to take back the wrong one, and nothing on screen afterwards to
say what had just gone — the only record was the message that had already
arrived on the other machine. Pasting had been given exactly the same shape a
round earlier, which made it a pattern rather than an accident: three ways into
the composer, three immediate sends. Requested as "选择文件、选择图片，点击发送
之后再发".

## Decision

**The composer holds a draft.** Staging used to be a `List<StagedAttachment>
_staged` beside the field; since
[attachments sit inside the composer text](2026-12-11-attachments-sit-inside-the-composer-text.md)
the draft *is* the text — each staged attachment is a sentinel character in it,
registered in `ComposerAttachmentBook` with its path, name, kind and size — and
all three ways in still **stage**: `_pickFiles`, `_pickFolder` and
`_pasteIntoComposer` each end in `_stagePaths`, which classifies the paths and
inserts them at the caret in the order they were chosen.

**发送 is what releases it.** `_sendMessage` parses the draft into ordered
segments and sends each in turn — text runs as messages, sentinels as their
file, picture or folder, one message each, in the order they were composed
rather than "all text, then all files". Each segment leaves the draft as it
succeeds, so a send that fails partway keeps exactly what did not go out, and a
peer that is unreachable queues the segment as an unsent message exactly as
before.

**What is staged is visible, and can be taken back.** Each sentinel draws where
it sits: a file or folder is an icon-name-size chip, a picture a thumbnail —
see [a staged picture is previewed by itself](2026-10-10-a-staged-picture-is-previewed-by-itself.md)
for that half. The chip's × is a real `IconButton` keeping its focus ring,
keyboard activation and semantic label, and backspace over the sentinel deletes
the attachment the same way — the tray's positional-index removal is gone with
the tray.

**`classifyPaths` is the primitive every road in shares.** The draft has to keep
the files in the order they were chosen, which the old two-list
`({images, files})` split threw away. One existence check and one
`looksLikeImage` call live in `classifyPaths`; the `classifyDrop` grouping
built on it is gone — the drop path classifies through `classifyPaths` like
everything else
([a drop stages in the composer](2026-11-11-a-drop-stages-in-the-composer.md)).

**A dropped file stages too.** The drop used to be the one exception — let go
and it was sent — but that was reversed on 2026-11-11: the `DropTarget` now
covers the history *and* the composer, `onDragDone` ends in `_stagePaths`, and
the overlay reads 松手加入输入框. See
[a drop stages in the composer](2026-11-11-a-drop-stages-in-the-composer.md)
for the decision and what it replaced.

## Alternatives considered

**Keep sending on pick, and add an undo.** The request is the opposite, and an
undo after the other machine has already been asked to accept the file is not an
undo.

**Put the staged files in the message queue as unsent messages.** A conversation
is a list of things that happened; a message that has not been offered yet
belongs in the composer, not in the history.

**A confirmation dialog when 发送 is pressed.** A second question where the
first answer was already given, and it still gives nowhere to type the sentence
the file is about.

**A bottom sheet or a route for the tray.** It would cover the field it is
supposed to sit beside, and it needs somewhere to navigate back from.

**Change the drop path to stage as well.** Defensible — it would make "nothing
leaves until 发送" a single rule — but at the time the drop overlay promised
immediate send in so many words, and the request named the two picker buttons.
Left as it was then; taken later, see
[a drop stages in the composer](2026-11-11-a-drop-stages-in-the-composer.md).

**Disable 发送 when there is nothing to send.** It would remove a no-op button,
and it would also make the button appear and disappear as the user types and
pastes, moving the click target under the pointer.

## Consequences

**The draft grows the composer.** With many files the text lines wrap and the
history shrinks — `maxLines: 10` scrolls the field rather than pushing the
history, which is the bound the tray's "never hide the eleventh file" argument
wanted anyway.

**A file deleted between staging and sending fails at send.** The engine opens
the path when the offer is built, so a path that has gone away surfaces as the
guarded error the composer already reports. The staged item stays in the draft,
which is the useful half: the user can see which one it was.

**A draft belongs to one conversation.** The shell keys `ConversationView` by
peer, so switching conversations already rebuilds the state;
`didUpdateWidget` clears the draft anyway, so "a draft never crosses into
somebody else's conversation" is a property of the widget rather than of how its
callers happen to key it.

**Pasting a file now takes two actions rather than one.** Ctrl+V puts it in the
box and then it has to be sent. That is the requested behaviour and it is what
makes the same Ctrl+V able to be followed by a sentence, but it is a change in
what the chord *achieves*, and it is the part most likely to read as a
regression to somebody who had learned the old one.

**The composer's callers pass the draft through.** `ConversationComposer` takes
the `ComposerTextController` that owns the draft — the `attachments` and
`onRemoveAttachment` parameters the tray needed are gone, because what is
staged is part of the text, not a list beside it.

## Testing

`test_flutter/ui/pages_test.dart`'s "choosing a file for the composer" group: a
picked file appears in the composer and **no Transfer exists** until 发送 is
pressed; a picked image travels as `PayloadKind.image` when it goes; and a
staged file can be taken back out, after which 发送 sends nothing.
`test_flutter/ui/composer_attachment_test.dart` pins the inline half — the chip
and thumbnail draw where the sentinel sits, × and backspace both delete, and
attachments and words keep their composed order.

`test_flutter/e2e/two_window_e2e_test.dart`'s end-to-end file transfer now taps
发送 between choosing the file and the offer reaching the other window, which is
what a person does; everything after that tap is unchanged.
