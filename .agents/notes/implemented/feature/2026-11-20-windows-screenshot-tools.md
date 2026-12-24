# Agent Note: A Snipaste-style screenshot toolkit, Windows only

Status: implemented

English | [中文](2026-11-20-windows-screenshot-tools.zh.md)

## Problem

Users of a file-and-clipboard transfer app regularly need to grab what's on
screen — an error dialog, a chart, a message they want to paste elsewhere.
Snipaste is the reference behaviour: a global hotkey summons a fullscreen
dimmed overlay, you drag a region (or pick a window, or take the whole
screen), the image lands on the clipboard, and it can be pinned above other
windows or annotated. None of that existed here; the only clipboard story was
text, files and mirrored entries between paired Devices.

The ask was deliberately Snipaste-shaped rather than "add a screenshot
button": pin windows that persist across restarts, a floating history, an
annotation editor, and a customizable global hotkey, gated behind a
switch. The switch originally defaulted **off** — a global hotkey that
captures the screen is the most invasive thing this app can do — and was
flipped to on-for-new-Devices on 2026-11-06; see
[2026-11-06-screenshot-on-by-default-and-overlay-keys](2026-11-06-screenshot-on-by-default-and-overlay-keys.md)
for that change and for the overlay's own key bindings, which this note
predates.

## Decision

The feature is Windows-only and built from four pieces, each in its own
Flutter engine via `desktop_multi_window`:

* **Capture overlay** — one window covering the virtual screen
  (`GetSystemMetrics(SM_*VIRTUALSCREEN)`), always-on-top and
  click-through-free, kept resident in memory and reused via `hide()` and
  `activate`. Default region mode live-highlights the control or window
  under the cursor through the native `local_transfer/screenshot_uia`
  channel; a click locks the candidate, dragging inside a locked
  selection moves it, and dragging outside (or inside an unlocked
  candidate) draws a fresh rectangle. Cursor rules: unlocked candidates,
  blank areas outside the selection, active annotation tools and window or
  full-screen mode use the crosshair (`SystemMouseCursors.precise`); inside
  a locked plain region selection with no active annotation tool the cursor
  is the four-way move arrow (`SystemMouseCursors.move`, indicating
  drag-to-pan, on a `HitTestBehavior.translucent` layer that never swallows
  events). Window mode (`EnumWindows` finds the target beneath the overlay
  and `PrintWindow` captures it) and full-screen mode switch via the
  toolbar or configurable overlay keys (default `Q`/`W`/`E`). Locked
  selections support inline annotation — arrow (`A`), rectangle (`R`),
  ellipse (`O`), brush (`B`), text (`T`) and `Ctrl+Z` undo — with the
  toolbar placed in `below → above → insideBottom → insideTop` order using a
  `GlobalKey`-measured size. Double-clicking the selection — including a
  selected window in window mode or an in-place double-tap under non-text
  arrow/brush tools — (or pressing `Enter` /
  完成) writes the PNG to the clipboard as `CF_DIB` (PNG decoding and DIB
  packing in `Isolate.run`, Win32 clipboard calls on the main thread,
  because Flutter's `Clipboard` carries text only) and appends it to
  history, **without opening the history window and never creating a pin**;
  an already-open history window silently refreshes via `historyChanged`
  without `show()` or focus stealing. Text input and text-tool double-click
  behavior have since been superseded by Snipaste-style inline text editing:
  under the text tool a single click immediately opens an inline `TextField`
  at the clicked point (no modal `showDialog`, no double-click delay),
  committed text can be dragged, selected for restyle/delete or
  double-clicked to re-edit in place, and double-clicking blank space under
  `T` no longer finishes the capture. See
  [Inline text annotation and fast hierarchical auto-region](2026-12-24-screenshot-inline-text-and-auto-region.md).
  Pinning happens via the 钉图 button or `Ctrl+Enter`, at the
  selection's original physical origin and size. Both paths composite
  inline annotations into the PNG at 1:1 physical pixels. Before the pin
  child window confirms `pinShown` after its first-frame `show()`, pinning
  keeps the 42% dark mask outside the selection, the 1:1 unresampled
  (`FilterQuality.none`) frozen image and an identical-spec blue border,
  then removes only the surrounding mask once the pin is shown so nothing
  flickers.
* **History** — a `ScreenshotLibrary` (index JSON + one PNG per entry,
  capped at 20) shown in a floating grid window, reachable from the overlay,
  a "我的 → 截图" card, and a new tray menu entry in the existing native
  `HostShell`.
* **Pins** — a `PinStore` of `PinRecord`s (geometry, always-on-top,
  click-through) restored on startup as borderless always-on-top windows.
  Records store physical geometry; legacy zero-size records fall back to
  the PNG's pixel dimensions. Legacy records without `v: 2` are migrated once
  from logical to physical pixels via `PinStore.pins(devicePixelRatio:)` and
  calibrated with native `SetWindowPos` so the frame keeps the original
  physical size and topmost state. Non-resizable frameless style comes from
  `setAsFrameless()` plus native removal of `WS_THICKFRAME` etc., not
  `windowManager.setResizable(false)` (which breaks hit-testing in
  `window_manager` 0.5.2). Each pin draws an inner 2/dpr blue (`#2B7FFF`) plus
  outer 1/dpr dark border via `_PinBorderPainter` (`CustomPaint` solid strokes)
  with no background fill so the image stays unoccluded. Each pin gets its
  own HWND from `windowManager.getId()` for click-through
  (`WS_EX_TRANSPARENT | WS_EX_LAYERED`). All pins share one process ID.
  Closing a pin via `Esc`, hover ×, right-click 关闭, `Alt+F4` or the tray's
  关闭所有钉图 removes only that pin record and keeps screenshot history.
* **Annotation editor** — arrows, rectangles, freehand brush, text and
  numbered markers in a separate editor for history entries or pins; on 完成 the strokes are replayed
  through `ui.PictureRecorder` and the PNG is rewritten in place, so the
  history entry or pin stays the same file. Quick selection-time annotations
  live in the overlay instead and are composited into that capture's PNG.

The enable switch and hotkey live in `DeviceProfile`
(`screenshotEnabled`, `screenshotHotkey`, default `ctrl+shift+a` — chosen
over the `Ctrl+Alt` family QQ and WeChat already own globally). A
`ScreenshotService` in the main engine asks the Windows runner to register
the hotkey over `local_transfer/screenshot_hotkey` (`RegisterHotKey` plus
non-destructive `check`) and updates the tray menu over the existing host
channel. Child engines get `window_manager`, `file_selector_windows`,
`screen_retriever` and our `screenshot_uia` and `screenshot_overlay_key`
channels directly from the runner (the latter intercepts key snapshots before
`TranslateMessage` so `Ctrl+Enter` cannot lose `Ctrl` to delayed dispatch).
Disabling capture unregisters the hotkey and hides the entries. Pins and
history survive. The profile stores the overlay's own bindings in `captureKeys`.
See [Windows screenshot registration and pinning](../bug-fix/2026-12-23-windows-screenshot-runtime-and-shortcut.md).

Control and window auto-snapping is implemented in the Windows runner's
`screenshot_uia.cpp` with no extra Dart plugin. The original single-stage
`regionAt` path (UIA traversal on background threads, 32ms hover throttle,
160ms fallback to `EnumWindows` window bounds, kept for legacy injected
`regionAt` tests) has been superseded in production by a two-stage pipeline:
an immediate Win32 `candidatesAt` HWND/bounds fast path followed by async
UIA `refineAt` on a bounded resident MTA worker pool (`ElementFromHandleBuildCache`
plus single-path `FindAllBuildCache` interactive-first descent returning
`preferredIndex` for automatic convergence to the interactive control while
unlocked and untouched by manual stepping, per-HWND quarantine and zombie
worker slot retirement with bounded lifetime thread creation), plus wheel /
`↑` / `↓` parent-child hierarchy switching that never overrides manual
stepping, locked or panned selections. See
[Inline text annotation and fast hierarchical auto-region](2026-12-24-screenshot-inline-text-and-auto-region.md).


## Consequences

* The feature uses `desktop_multi_window`, `window_manager`, `win32`,
  `image`, `ffi` and a small amount of hand-rolled Win32. The GDI and clipboard
  code is the part most likely to need attention on unusual setups —
  multi-monitor negative origins are handled, mixed-DPI is approximated by
  the overlay window's own DPI.
* Pins restore on every launch while the feature is enabled; a user who
  wants them gone closes each pin, which deletes its record.
* The hotkey string is profile data, so an older build reading a profile
  written by a newer one simply falls back to the default — the tolerant
  parse is deliberate.
* Android is untouched: the "我的" card and screenshot service sit behind
  `DevicePlatform.windows`. In the Windows native tray, the "截图历史" item
  appears only while the screenshot switch is on, whereas "关闭所有钉图" is
  always offered so pins remain cleanable after turning capture off or
  enabling click-through; Android has no such native tray shell.

## Alternatives considered

**`screen_capturer` / `flutter_screen_capture` for pixels.** Rejected for
the core path: they bring their own overlay or file-based flows and cannot
drive the Snipaste interaction (mode switching inside one overlay,
window-under-cursor highlight, occluded-window `PrintWindow`). The GDI path
in `win_desktop.dart` is ~150 lines and does exactly what is needed.

**`tray_manager` for the history entry.** Rejected: the app already owns a
native notification-area icon in `host_shell.cpp` with a hand-built menu;
a second tray icon would be a duplicate. One menu item and one channel
method (`setScreenshotEnabled`, `screenshotHistory`) extended the existing
shell instead.

**`window_manager` 0.6.x / `hotkey_manager` 0.3.x.** Both releases were
days old when we chose the versions in the plugin examples. The app uses
`window_manager` 0.5.2 to avoid the 0.6.x migration to `nativeapi`. The
Windows runner now owns hotkey registration directly.

**Passing images between engines as bytes.** Rejected: every window reads
its PNG from the library/pins directory named in its `WindowConfiguration`
arguments, which also makes pin restore and editor-reopen identical paths —
and keeps large bitmaps out of the argument channel entirely.

**UIA `ElementFromPoint` screen-point hit testing for controls.** Rejected:
the capture overlay itself is a fullscreen topmost window, so `ElementFromPoint`
hits the overlay and filtering out our process returns nothing. Instead we
resolve the target top-level HWND by `EnumWindows` Z-order, enter its UIA
subtree with `ElementFromHandle` for spatial-pruned traversal, and walk native
child windows with `ChildWindowFromPointEx` as a fallback.

**Synchronous cross-process UIA on Flutter's platform thread.** Rejected:
when a target application stops pumping messages, cross-process UIA calls can
block indefinitely and freeze even the overlay's `Esc` key. Queries run on
bounded background worker threads with a Dart-side timeout fallback.
