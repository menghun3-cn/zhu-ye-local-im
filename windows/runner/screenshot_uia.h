#ifndef RUNNER_SCREENSHOT_UIA_H_
#define RUNNER_SCREENSHOT_UIA_H_

#include <flutter/binary_messenger.h>

namespace screenshot_uia {

// Registers "local_transfer/screenshot_uia" on |messenger|. The registered
// handler is owned by the messenger and captures no window-owned state, so
// it remains safe for the whole lifetime of the engine (including child
// engines created by desktop_multi_window).
void RegisterChannel(flutter::BinaryMessenger* messenger);

}  // namespace screenshot_uia

#endif  // RUNNER_SCREENSHOT_UIA_H_
