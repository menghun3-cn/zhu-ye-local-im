# Agent Note: Native fast pin and close transaction barrier

Status: implemented

## Problem

Clicking Pin after an area was selected still took at least one second before
the original pixels appeared. The previous path created a Flutter child engine,
encoded PNG data, wrote storage and only then showed the image. A second
correctness problem sat behind that speedup: showing a native window before its
record was persisted required a coordinated close protocol, otherwise a late
save could resurrect a closed pin. Closing all pins and immediately restoring
them reused record IDs, so a late acknowledgement from the old window could
delete the restored record or suppress its subsequent geometry saves.

## Decision

Windows pinning has a native Win32 fast path. The overlay sends its existing
RGBA capture and in-memory annotation composite through one method-channel call.
The runner creates the window, renders the pixels with GDI and writes the
clipboard DIB on the Win32 message thread. PNG encoding, screenshot history and
pin persistence remain asynchronous in Dart.

A native close hides the window, emits one close event to the single Dart host
and waits for the host to remove the record. Only that acknowledgement destroys
the HWND. `NativePinHost` serializes all pin storage writes and suppresses state
events by native window key rather than record ID. `closeAll` keeps its
method result pending until every old window has reached `WM_DESTROY`; restore
does not start until that barrier completes. Restored records reuse their
public pin ID with a new window key. Process shutdown destroys native windows
without waiting for Dart acknowledgement and drops pending method results.

The detailed native geometry and visuals build on the existing Windows
screenshot decision in
[Windows screenshot hotkey registration and pins](2026-12-23-windows-screenshot-runtime-and-shortcut.md).
This note replaces only the slow child-engine display path and the close
coordination it required.

Before the native fast path starts, the overlay makes itself exclude from
capture. Where the system supports `WDA_EXCLUDEFROMCAPTURE`, the overlay stays
visible; otherwise it is briefly hidden and desktop composition is refreshed so
its tint and toolbar cannot be pinned into the image. If the native channel is
unavailable, the Flutter fallback reuses that completed capture preparation.

The original-pixel window still appears immediately, while Dart subsequently
finishes PNG encoding, pin persistence and screenshot history. An encoding
failure closes the window just created. A persistence failure rolls back both
the window and record and reports explicitly that the screenshot is already on
the clipboard. History remains an independent result and does not cancel a pin
that has already succeeded.

One source image is limited to 32768 pixels on either side and 33554432 pixels
in total. Decoding, colour conversion and the GDI DIB hold several copies at
once, so the shared budget limits source RGBA to 128 MiB while covering 8K and
common multi-monitor arrangements. Method channels are owned by their plugin
registrar lifecycle and removed by the engine destruction callback, avoiding
reuse of a freed BinaryMessenger.

## Alternatives considered

**Keep Flutter pin windows and optimize PNG or disk work.** Moving encoding and
storage off the critical path still pays for a new Flutter child engine before
the first frame, which is a major part of the user-visible delay.

**Create one additional fixed Flutter engine for every pin.** A warm engine
would avoid cold starts but keep a heavy renderer for static pixels and add
lifecycle coordination across many engines. GDI already draws the original
pixels without scaling.

**Destroy a pin immediately and remove its record later.** This makes display
simple but allows an asynchronous save that already read the old store to
resurrect the record, and it cannot guarantee that `closeAll` finished before
restore starts.

**Wait for Dart acknowledgement in process shutdown.** During shutdown the host
engine may already be gone, so waiting can strand visible windows. Destruction
without callbacks preserves persisted pins for the next launch.

## Consequences

The pin image no longer waits for Flutter engine startup, PNG encoding or disk
IO. Native windows provide the same original-size placement, topmost state,
blue border, drag, edit, close and context-menu behaviour through one renderer.
Clipboard work remains synchronous on the Win32 thread, and Dart still owns
validation and serialized storage.

The close handshake adds state that must survive a disappearing host engine.
`Shutdown` explicitly closes that gap. The desktop acceptance script measures
click-to-pixel latency and exercises repeated create/close cycles; storage tests
cover idempotent deletion and the host uses window-key isolation for delayed
events.

`closeAll` is a no-event barrier used to clear windows before restore, while
the tray action "close all pins" keeps the ordinary close path and removes
records. Events from old windows that reach the channel queue after the barrier
are checked against native live state a second time: a delayed close removes a
record only when no live replacement with the same ID exists, and a state event
must match the live key and pin ID. Regression tests cover close and geometry
events after the barrier so an old generation cannot delete or overwrite a
restored window.
