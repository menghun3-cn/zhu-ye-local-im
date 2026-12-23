# Agent Note: Readable hotkey bindings and a bare-F-key summon hotkey

Status: implemented

English | [中文](2026-11-06-screenshot-hotkey-display-and-fkey-summon.zh.md)

## Problem

Two defects showed up together on the "我的 → 截图" page's hotkey rows:

* The row rendered hotkey_manager's `HotKeyRecorder`, whose built-in
  `HotKeyVirtualView` labels keys through `PhysicalKeyboardKey.keyLabel`.
  That getter resolves to the package's own symbol table — `⌃`, `⇧`,
  `⊞` — so `ctrl+shift+a` displayed as three chips reading "^", an
  upward arrow and "A". The binding worked; it just could not be read.
* `isScreenshotHotkey` required at least one modifier, so the one
  chord-free binding users actually ask for — a bare `F1` — was refused
  at the settings screen even though Windows accepts bare function keys.

## Decision

**The page records keys itself and labels them itself.** `_HotkeyEditor`
in `screenshot_page.dart` is now a `StatefulWidget` that listens through
`HardwareKeyboard.instance` exactly like the recorder it replaced —
but only after the row is tapped: every row shares the same physical
keyboard, so an always-on listener would record one key press into all
seven rows at once, and a static `_armed` slot keeps exactly one row
listening. Modifier-only presses are ignored (they are the first half
of a chord), every other `KeyDownEvent` is translated by
`captureKeyName` plus the live modifier state into the profile's
`modifier+key` string, run through `normalizeCaptureHotkey`, and
filtered by the row's `accepts` grammar; a bare `escape` disarms on
rows whose grammar refuses it, which is the cancel gesture. A grammatically
parseable chord refused by safety or reserved-key rules also disarms the row
with a "该组合键不可用于截图快捷键" toast instead of staying stuck in recording. The
display is `captureHotkeyLabel`, so the row reads
`Ctrl+Shift+A` — the same spelling the overlay toolbar hints already
use. The Windows runner handles global registration and reports conflicts
to the page. See [Windows screenshot registration and pinning](2026-12-23-windows-screenshot-runtime-and-shortcut.md).

**A bare `f1`–`f24` is now a legal summon hotkey.** `isScreenshotHotkey`
accepts a single function key or a `Shift+F1` chord. Letters and digits require
`Ctrl` or `Alt` (`Ctrl+Shift+...` included) so bare `Shift+letter/digit` never
fires during ordinary typing. `win`, any `alt+f4` variant and repeated modifiers
are refused by both `isScreenshotHotkey` and native `SetScreenshotHotkey`.
Named keys such as `enter` belong to the overlay, where `isAllowedOverlayHotkey`
additionally forbids `win+...`, `alt+f4`, `alt+tab`, `alt+space`, `alt+escape`
and reserved annotation/undo keys. Both grammars limit function keys to
`f1`–`f24`, the range the runner maps to Windows virtual keys. Windows decides
availability.

## Consequences

* Every hotkey row on the page — the summon hotkey and all six overlay
  bindings — now shows readable labels instead of modifier glyphs.
* The settings page accepts `f1` through `f24` without a modifier and
  reports any registration failure before saving.
* Bare letters, digits and named keys remain refused for the global hotkey,
  along with Win chords, Alt+F4 and bare Shift+letter/digit; overlay bindings
  still allow ordinary bare keys but refuse system chords and reserved keys.
* A hand-edited profile carrying `f25`-or-later or `f0` bindings now
  falls back to defaults instead of registering nothing.

## Alternatives considered

**Keep `HotKeyRecorder` and restyle around it.** Rejected: its display
is `HotKeyVirtualView`, an internal widget with no label or theme hook —
the glyph output cannot be changed from outside, and forking the
recorder to fix a label is more code than the twenty lines of
`HardwareKeyboard` handling the page already needed for translation.

**Allow any bare key globally.** Rejected: a bare letter, digit or
`enter` fires while the user types in other applications — the hotkey
would break the machine it is meant to serve. Function keys are the
only keys nobody types on, which is why the exception stops there.

**Use Flutter key events to summon the overlay.** Flutter receives these
events while its window has focus. A system registration also works while
the user is in another application.
