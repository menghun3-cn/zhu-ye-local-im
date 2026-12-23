#ifndef RUNNER_SCREENSHOT_OVERLAY_KEY_H_
#define RUNNER_SCREENSHOT_OVERLAY_KEY_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter_plugin_registrar.h>

namespace screenshot_overlay_key {

// Registers "local_transfer/screenshot_overlay_key" on |messenger| and ties
// native overlay state to |registrar|'s engine lifetime.
void RegisterChannel(flutter::BinaryMessenger* messenger,
                     FlutterDesktopPluginRegistrarRef registrar);

// Inspects |msg| before TranslateMessage runs in the main thread message
// loop. Returns true if the message was consumed and forwarded directly to
// the capture overlay, so WM_CHAR/WM_SYSCHAR generation and the engine's
// delayed key session replay are both bypassed for overlay shortcuts.
bool HandleBeforeTranslate(const MSG& msg);

}  // namespace screenshot_overlay_key

#endif  // RUNNER_SCREENSHOT_OVERLAY_KEY_H_
