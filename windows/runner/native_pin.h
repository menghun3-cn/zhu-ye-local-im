#ifndef RUNNER_NATIVE_PIN_H_
#define RUNNER_NATIVE_PIN_H_

#include <flutter/binary_messenger.h>
#include <flutter_windows.h>

namespace native_pin {

// Registers "local_transfer/native_pin" on |messenger| and removes the channel
// entry when the engine identified by |registrar| is destroyed. All handlers
// run on the Win32 main thread (T0), which owns the process message loop.
void RegisterChannel(flutter::BinaryMessenger* messenger,
                     FlutterDesktopPluginRegistrarRef registrar);

// Registers the channel on the main engine and marks it as the single target
// for native-to-Dart pin events (close/state/edit requests).
void RegisterHostChannel(flutter::BinaryMessenger* messenger,
                         FlutterDesktopPluginRegistrarRef registrar);

// Destroys all native pin windows without emitting close callbacks, used when
// the main engine is shutting down so pins are persisted for next launch.
void Shutdown();

}  // namespace native_pin

#endif  // RUNNER_NATIVE_PIN_H_
