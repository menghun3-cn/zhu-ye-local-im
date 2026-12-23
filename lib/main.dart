import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'core/core.dart';
import 'ui/app.dart';
import 'ui/android_package_installer.dart';
import 'ui/screenshot/screenshot_service.dart';
import 'ui/screenshot/screenshot_window.dart';
import 'ui/seams.dart';
import 'ui/update_install.dart';

/// Starts the application.
///
/// The seams are opened before the first frame because discovery binds a
/// well-known UDP port: a second copy of the app on one host cannot have it,
/// and a window that silently lists no Devices would be a worse answer than
/// one that says why. Everything else the app does is a screen.
///
/// A build started with [applyUpdateFlag] is not the application at all: see
/// `update_install.dart` for why an update needs a second process. It opens no
/// seams, binds no port and asks the platform for nothing — which is the point,
/// because the build it is replacing still holds the discovery port. It
/// replaces the folder and starts the updated build, without drawing a window.
Future<void> main(List<String> arguments) async {
  // The platform channels are asked for a directory before any widget exists,
  // so the binding has to be up first.
  WidgetsFlutterBinding.ensureInitialized();

  final handoff = UpdateHandoff.parse(arguments);
  if (handoff != null) {
    exit(await handoff.run());
  }

  // The screenshot feature's extra windows are separate Flutter engines
  // launched by the same executable; the window arguments are the only thing
  // telling this process apart from the main one. They run before the seams
  // are opened because they need none of them — each reads its own files.
  // Only Windows can spawn them: the plugin behind the question has no
  // Android implementation, so asking it there throws
  // MissingPluginException before the first frame — a blank window, not the
  // app. The comparison is written out for the same reason controlsWindow is:
  // adding a platform is a decision somebody has to make here.
  ScreenshotWindowArgs? windowArgs;
  if (currentPlatform() == DevicePlatform.windows) {
    try {
      windowArgs = await ScreenshotWindowArgs.current();
    } on Object {
      // ScreenshotWindowArgs.current 内部已对本子窗口发出 WM_CLOSE 关闭原生句柄；
      // 直接返回即可，避免未捕获异常或留下不可见的僵尸子引擎窗口。
      return;
    }
  }
  if (windowArgs != null) {
    if (windowArgs.kind == ScreenshotWindowKind.editor ||
        windowArgs.kind == ScreenshotWindowKind.pin) {
      registerScreenshotWindowPing(
        pinShownReady: windowArgs.kind == ScreenshotWindowKind.pin
            ? () => isPinWindowShownReadyInCurrentEngine
            : null,
      );
    }
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: screenshotWindowRoot(windowArgs),
      ),
    );
    return;
  }

  // What earlier hand-overs left in the temporary directory, and the package
  // of an update that has been applied. Started rather than awaited — it is
  // housekeeping, and the first frame must not wait behind a folder holding
  // the previous build.
  unawaited(Future<void>(clearStaleUpdateStages));

  try {
    final seams = await openPlatformSeams();
    if (seams.platform == DevicePlatform.android) {
      UpdateInstallResolution.installer = PlatformUpdateInstaller(
        platform: UpdateInstallPlatform.android,
        application: seams.appDataDirectory,
        androidInstall: installAndroidPackage,
      );
    }
    unawaited(
      Future<void>(() => clearFetchedUpdate(root: seams.appDataDirectory)),
    );
    runApp(LocalTransferApp(seams: seams));
  } on Object catch (error) {
    runApp(StartupFailureApp(message: '$error'));
  }
}
