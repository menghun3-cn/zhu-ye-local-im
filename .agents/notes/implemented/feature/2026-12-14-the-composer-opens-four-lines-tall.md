# Agent Note: the composer opens four lines tall

Status: implemented

## Problem

The composer field opened at one line of height (`minLines: 1`, capped at
`maxLines: 6`). An empty draft looked like a single line of chrome above the
tool row, and a longer thought hit the six-line ceiling quickly — scrolling
inside the field while the board still had room to show more of it. The
request was a field that keeps four lines of room before anything is typed
and stops growing at ten.

## Decision

`ConversationComposer`'s `TextField` now runs `minLines: 4, maxLines: 10`.
`WeChat.composerFieldHeight` (56) stays as the `ConstrainedBox` floor — it is
the reference's measurement and costs nothing once the field is taller — but
the field's real height comes from its line counts: four lines plus the
vertical padding when empty, ten lines where the draft starts scrolling
instead of pushing the conversation up.

## Alternatives considered

- **Keep the reference's single-line opening.** WeChat's measured 56px was
  the old default; four lines of visible room better suits drafts that now
  carry inline attachments, whose chips and thumbnails are taller than a
  text line. The 56 floor remains so the measurement is still on record.
- **Grow without a ceiling (`maxLines: null`).** An unbounded field would let
  a pasted essay push the whole message list off screen; ten lines is where
  scrolling takes over.
- **Enlarge the board permanently.** A taller composer panel would waste
  space on short drafts; a field that grows with its content keeps the board
  compact until the draft earns the room.

## Consequences

The empty composer is taller (about 116px instead of 56px) — that is the
intended change. `composer_keys_test.dart` pins both ends: the field
measures four lines empty and ten lines saturated.
