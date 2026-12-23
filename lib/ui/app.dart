import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app.dart';
import '../core/core.dart';
import 'controller_scope.dart';
import 'feedback.dart';
import 'home_shell.dart';
import 'l10n/generated/app_localizations.dart';
import 'screenshot/capture_key_names.dart';
import 'screenshot/screenshot_service.dart';
import 'seams.dart';
import 'top_toast.dart';
import 'update_notice.dart';
import 'wechat/theme.dart';

/// The languages this application speaks, in **fallback order**.
///
/// The order is [appLocale] first so that the fallback and the default agree:
/// Flutter falls back to the *first* entry of this list when the platform asks
/// for a language that is in neither, and the generated
/// [AppLocalizations.supportedLocales] is alphabetical (en, zh) — relying on it
/// would make the fallback English.
const List<Locale> appLocales = [Locale('zh'), Locale('en')];

/// The language this build opens in.
///
/// Chinese, fixed rather than resolved from the platform. There is no language
/// setting on screen to change it with, so following the platform would make
/// the language depend on a Windows setting nobody chose for this app — and
/// English strings are kept complete and generated, so the alternative stays
/// real. Setting this to null is the one-line change that hands the decision
/// back to the platform, at which point [appLocales]' order is what decides
/// the default.
const Locale appLocale = Locale('zh');

/// The application: one controller over the platform seams, and the shell.
///
/// The controller is created here rather than in `main`, so a failure to bring
/// the layers up is a screen instead of a stack trace before the first frame.
class LocalTransferApp extends StatefulWidget {
  /// Runs [seams], which the caller has already opened.
  const LocalTransferApp({super.key, required this.seams});

  /// What this platform provides.
  final PlatformSeams seams;

  @override
  State<LocalTransferApp> createState() => _LocalTransferAppState();
}

class _LocalTransferAppState extends State<LocalTransferApp> {
  final _home = GlobalKey();
  LocalTransferController? _controller;
  Object? _failure;

  /// Whether a newer build has been published, asked as the app comes up and
  /// then on the interval the Settings surface chose.
  ///
  /// This is the single outbound request the application makes without being
  /// asked at that moment, and it is here rather than in the shell because it
  /// must outlive rebuilds: the shell is rebuilt on every controller change,
  /// and a notice created inside one would ask again each time. What it buys is
  /// the only thing that makes an update entry worth having — the rail can say
  /// a newer build exists before the user has thought to go looking for one.
  ///
  /// The About card's own button still asks on demand; see [UpdateNotice] for
  /// why the two share one checker, and the About text for how the promise
  /// this application makes about the network is worded now that this exists.
  ///
  /// After the controller has started the notice is handed it — see
  /// [UpdateNotice.attach] — which is what lets the scheduled questions follow
  /// the interval the user picked on the Settings surface.
  final UpdateNotice _update = UpdateNotice();

  /// The screenshot feature's service, on the one platform that has it.
  ScreenshotService? _screenshots;

  /// The local AI stack — store, router and gateway — when this Device has
  /// somewhere durable to keep it.
  ///
  /// Opened after the controller rather than inside it: AI providers have
  /// nothing to do with peer sessions, and keeping the stack out of
  /// [LocalTransferController] keeps `lib/app` free of a second kind of
  /// network listener. It is stopped with the app like every other
  /// seam-adjacent resource, and handed to the shell so the settings
  /// surface can edit what it serves.
  AiRuntime? _ai;
  StreamSubscription<void>? _screenshotChanges;
  StreamSubscription<void>? _screenshotTray;
  bool _nativeHotkeyKnown = false;
  String? _nativeHotkeyRegistered;
  bool _screenshotSyncRunning = false;
  bool _screenshotSyncForcePending = false;
  bool _screenshotSyncWakeupPending = false;
  VoidCallback? _applyingHotkeyListener;
  ScreenshotService? _applyingHotkeyService;

  @override
  void initState() {
    super.initState();
    // Deliberately not awaited, and deliberately not inside [_open]: the answer
    // is about this build rather than about the controller, and a window that
    // took an extra round trip to appear would be paying for a decoration. The
    // notice starts out empty and the shell simply has no update entry until an
    // answer lands.
    unawaited(_update.check());
    unawaited(_open());
  }

  Future<void> _open() async {
    final seams = widget.seams;
    final controller = LocalTransferController(
      store: seams.store,
      beaconTransport: seams.beacon,
      clipboard: seams.clipboard,
      // A brand-new identity starts with the operating system's name for the
      // machine. The profile layer migrates the old placeholder once, and
      // never replaces a name the user chose.
      alias: seams.localHostname,
      platform: seams.platform,
      // Where a Transfer the controller answers on its own lands when the
      // profile names no folder of its own. Passed in because only the platform
      // layer knows it — and because the pages resolve the same fallback for
      // the accept dialog, so "where do received things go" has one answer.
      defaultIncomingDirectory: seams.defaultIncomingDirectory,
      // Where the conversation is kept between runs. A Device with nowhere to
      // write passes an in-memory store, which behaves the same way and simply
      // forgets everything on exit.
      messageStore: seams.messageStore,
      // Where copies of user-picked bubble-skin pictures are kept — the same
      // nowhere-to-write rule as the profile: no durable directory, no image
      // skins, and the picker says so rather than storing a path that dies.
      bubbleSkinDirectory: seams.bubbleSkinDirectory,
      // What the window and the system start-up entry are told to do, on the
      // one platform that has them. The controller pushes the close button's
      // setting and reads the start-up one as it starts; a platform without a
      // window simply never hears about either.
      hostShell: seams.hostShell,
    );
    try {
      await controller.start();
    } on Object catch (error) {
      // A profile that cannot be read or minted leaves nothing to run on. The
      // controller is closed rather than leaked and the reason is shown: the
      // one thing that must not happen is a window that looks like it works.
      await controller.close();
      if (mounted) setState(() => _failure = error);
      return;
    }
    if (!mounted) {
      await controller.close();
      return;
    }
    // The interval the user picked lives in the profile, so the timer cannot
    // be armed until the controller has brought that profile up.
    _update.attach(controller);
    setState(() => _controller = controller);
    unawaited(_openScreenshots(controller));
    unawaited(_openAiGateway());
  }

  /// Opens the AI stack and binds the gateway when `providers.json` asks.
  ///
  /// The whole stack is assembled here rather than in `openPlatformSeams`
  /// because seams carry platform *facts*, not running services — and a
  /// test that opens seams must not bind a port as a side effect. A Device
  /// with nowhere durable to write gets no stack: its providers would be
  /// gone at the next launch anyway. The stack is opened even while the
  /// gateway flag is off — the settings surface needs somewhere to write the
  /// flag *to*.
  Future<void> _openAiGateway() async {
    final directory = widget.seams.aiDirectory;
    if (directory == null) return;
    try {
      final runtime = await AiRuntime.open(directory);
      await runtime.start();
      if (!mounted) {
        await runtime.dispose();
        return;
      }
      // The shell may already be drawn — it goes up with the controller,
      // before this stack finishes opening — so the new field has to be
      // announced the same way the controller was.
      setState(() => _ai = runtime);
    } on Object {
      // A stack that cannot open must not take the app down with it:
      // messaging works without it, and the settings surface can say the
      // configuration could not be read.
    }
  }

  /// Brings the screenshot feature up on Windows: the service that owns the
  /// global hotkey, the tray entry, and the pins a restart should restore.
  ///
  /// Everything here is best-effort by design — a platform that cannot host
  /// the feature simply never gets a service, and the settings surface hides
  /// itself the same way it hides the window-only options.
  Future<void> _openScreenshots(LocalTransferController controller) async {
    final seams = widget.seams;
    if (seams.platform != DevicePlatform.windows) return;
    final service = await ScreenshotService.open(
      libraryPath: seams.screenshotLibraryPath,
      pinPath: seams.pinPath,
    );
    if (service == null) return;
    if (!mounted) {
      await service.dispose();
      return;
    }
    // 若重复进入打开流程，先退掉旧 service，避免旧实例未 dispose 时继续接收通知。
    final previous = _screenshots;
    if (previous != null && !identical(previous, service)) {
      await _screenshotChanges?.cancel();
      _screenshotChanges = null;
      _detachApplyingListener();
      await previous.dispose();
      if (!mounted) {
        await service.dispose();
        return;
      }
    }
    screenshotService = service;
    setState(() => _screenshots = service);
    _screenshotChanges = controller.changes.listen((_) {
      unawaited(_syncScreenshots(controller));
    });
    _applyingHotkeyService = service;
    _applyingHotkeyListener = () {
      if (!service.applyingHotkeyChange.value && mounted) {
        unawaited(_syncScreenshots(controller));
      }
    };
    service.applyingHotkeyChange.addListener(_applyingHotkeyListener!);
    _screenshotTray = seams.hostShell.screenshotHistoryRequests.listen((_) {
      unawaited(service.openHistory());
    });
    await _syncScreenshots(controller, force: true);
    if (mounted && controller.screenshotEnabled) {
      unawaited(service.restorePins());
    }
  }

  void _detachApplyingListener() {
    final listener = _applyingHotkeyListener;
    final service = _applyingHotkeyService;
    if (listener != null && service != null) {
      service.applyingHotkeyChange.removeListener(listener);
    }
    _applyingHotkeyListener = null;
    _applyingHotkeyService = null;
  }

  /// Pushes the profile's screenshot settings to the hotkey registration and
  /// the tray menu. [force] bypasses the change-detection cache, which is
  /// what startup needs because nothing has been seen yet.
  ///
  /// 串行 drain：任一时刻最多只有一个循环在跑。缓存记录的是「原生当前实际
  /// 注册的键 [_nativeHotkeyRegistered]（null 表示未注册）」，每轮完成后按
  /// 本次调用的 `enabled` 更新该缓存，再与最新控制器目标 `enabled ? hotkey : null`
  /// 比对；不一致就继续下一轮收敛，直到原生绑定与控制器目标一致。
  ///
  /// 因此即使慢注销 `set(null)` 在途时用户又打开开关，`set(null)` 返回成功后
  /// 缓存如实记为 `null`，下一轮会立刻补注册 `A`，绝不会因 `seen` 恰好等于
  /// 目标值而漏掉补偿同步。
  ///
  /// 改键页执行「落盘 → 正式 set → 回滚」期间（[ScreenshotService.applyingHotkeyChange]
  /// 为 true）只同步托盘开关，不并发发 `set`、不弹自动失败 Toast，改键结束后
  /// 由监听回调再触发一次对齐。
  Future<void> _syncScreenshots(
    LocalTransferController controller, {
    bool force = false,
  }) async {
    if (force) _screenshotSyncForcePending = true;
    if (_screenshotSyncRunning) {
      _screenshotSyncWakeupPending = true;
      return;
    }
    _screenshotSyncRunning = true;
    try {
      while (mounted) {
        final service = _screenshots;
        if (service == null || service.isDisposed) return;
        // 把运行期间累积的唤醒请求消费掉：只要本轮已重读最新状态，就无需空转。
        _screenshotSyncWakeupPending = false;
        final keys = Map<String, String>.of(
          controller.screenshotCaptureKeyWire,
        );
        service.captureKeys = keys;
        final forceThisRound = _screenshotSyncForcePending;
        _screenshotSyncForcePending = false;
        if (service.applyingHotkeyChange.value) {
          final enabled = controller.screenshotEnabled;
          if (mounted) {
            await widget.seams.hostShell.setScreenshotEnabled(enabled);
          }
          return;
        }
        final enabled = controller.screenshotEnabled;
        final hotkey = controller.screenshotHotkey;
        final desiredNative = enabled ? hotkey : null;
        if (!forceThisRound &&
            _nativeHotkeyKnown &&
            desiredNative == _nativeHotkeyRegistered) {
          return;
        }
        final status = await service.syncHotkeyDetailed(
          enabled: enabled,
          accelerator: hotkey,
        );
        // 只要主窗口仍在，托盘开关始终按最新 controller.screenshotEnabled 同步：
        // 不受 superseded、旧 enabled 快照或改键路径未走 _syncScreenshots 影响；
        // 若主窗口已销毁（!mounted），严格保持不碰托盘（窗口关闭后不复活菜单项）。
        if (!mounted) return;
        await widget.seams.hostShell.setScreenshotEnabled(
          controller.screenshotEnabled,
        );
        if (status == HotkeySyncStatus.accepted) {
          _nativeHotkeyKnown = true;
          _nativeHotkeyRegistered = desiredNative;
          // 若同步过程中目标又变了，继续下一轮收敛到最新目标。
          continue;
        }
        if (status == HotkeySyncStatus.superseded) {
          if (_screenshotSyncWakeupPending) continue;
          return;
        }
        if (controller.screenshotEnabled != enabled ||
            _screenshotSyncWakeupPending) {
          continue;
        }
        if (enabled) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final context = _home.currentContext;
            if (!mounted) return;
            if (context != null &&
                !service.applyingHotkeyChange.value &&
                service.hotkeyUnavailable.value &&
                controller.screenshotEnabled &&
                controller.screenshotHotkey == hotkey) {
              unawaited(
                TopToast.show(
                  context,
                  '截图快捷键 ${captureHotkeyLabel(hotkey)} 不可用，请在「我的 → 截图」中更改',
                ),
              );
            }
          });
          WidgetsBinding.instance.ensureVisualUpdate();
        }
        return;
      }
    } finally {
      _screenshotSyncRunning = false;
      // 循环退出瞬间若恰好落下新的同步/force 请求，补跑一次，不丢请求。
      if ((_screenshotSyncForcePending || _screenshotSyncWakeupPending) &&
          mounted) {
        _screenshotSyncForcePending = false;
        _screenshotSyncWakeupPending = false;
        unawaited(_syncScreenshots(controller, force: true));
      }
    }
  }

  @override
  void dispose() {
    // The seams are not closed with it: this widget was handed them and does
    // not own them.
    _detachApplyingListener();
    unawaited(_controller?.close());
    unawaited(_screenshots?.dispose());
    unawaited(_ai?.dispose());
    unawaited(_screenshotChanges?.cancel());
    unawaited(_screenshotTray?.cancel());
    screenshotService = null;
    _update.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final app = MaterialApp(
      // The window and task-switcher title is a string like any other, so it is
      // read from the localizations rather than fixed here.
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      locale: appLocale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: appLocales,
      // Both pages, and the platform's own answer for which to show. Neither
      // theme is seeded from a colour: a seeded scheme invents its own greens,
      // and these surfaces are held to this design's specific `#07C160`.
      //
      // The palette travels on each [ThemeData], so `WeChatColors.of(context)`
      // anywhere below this point resolves to whichever is in force — and
      // resolves *again* when it changes, which is what follows a user who
      // flips the system setting with the window open. `ThemeMode.system` is
      // Material's own default; it is written out because "we follow the
      // operating system" is a decision, and a default is not a decision
      // anybody can read.
      theme: WeChat.theme(WeChatColors.light),
      darkTheme: WeChat.theme(WeChatColors.dark),
      themeMode: ThemeMode.system,
      // A `Builder`, because this widget's own context sits *above* the
      // MaterialApp and therefore above the localizations it installs:
      // everything below reads its strings off this inner context instead.
      home: Builder(builder: (context) => _screenFor(context)),
    );

    // The scope wraps the whole `MaterialApp`, not just the shell inside
    // `home`.
    //
    // A pushed route does not build below `home`: it builds in the root
    // navigator's overlay, which is a *sibling* of `home` rather than a
    // descendant of it. A scope around the shell alone therefore does not
    // reach the conversation — `ControllerScope.of` throws
    // `no ControllerScope above this widget`, and a release build draws that
    // as a grey window. Wrapping the `MaterialApp` puts the scope above the
    // navigator and so above `home` and every route pushed on top of it.
    //
    // Above rather than inside via `MaterialApp.builder` because the
    // navigator is created by the `MaterialApp` itself and cannot be handed
    // in: `builder` only decorates the navigator it made, so a scope there
    // wraps a child that is not the routes. `home` also has to stay the shell
    // — replacing it with a placeholder leaves the navigator with no route at
    // all, which renders as an empty window.
    //
    // The scope is only installed once there is a controller to put in it.
    // Before that (and after a failure) there is nothing below that could read
    // one: the tree is the startup screen, which reads only its own strings.
    return controller == null
        ? app
        : ControllerScope(controller: controller, child: app);
  }

  /// The screen under the navigator: the shell, a startup failure, or a wait.
  ///
  /// The controller arrives asynchronously and can fail, so all three states
  /// live here rather than this widget's `build` — `home` is the only place a
  /// route can come from.
  Widget _screenFor(BuildContext context) {
    final controller = _controller;
    if (controller != null) {
      return HomeShell(
        key: _home,
        seams: widget.seams,
        update: _update,
        ai: _ai,
      );
    }
    final failure = _failure;
    if (failure != null) {
      final l10n = AppLocalizations.of(context);
      return StartupFailureScreen(
        title: l10n.startupFailureTitle,
        message: describeFailure(failure, l10n),
      );
    }
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}

/// What the user sees when the app cannot even open its seams.
///
/// Losing the discovery socket is the case this exists for — a second copy of
/// the app on one host binds nothing — and a window that silently lists no
/// Devices would be a worse answer than one that says why.
class StartupFailureApp extends StatelessWidget {
  /// Shows [message] instead of the application.
  const StartupFailureApp({super.key, required this.message});

  /// What went wrong, as a sentence. Already text rather than an exception:
  /// this screen is built from `main`, which has no localized context to read
  /// a refusal off, and the failure it reports is a platform channel's own.
  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      locale: appLocale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: appLocales,
      // The same themes as the running app: a failure screen drawn in a
      // different scheme would look like a different program, and the moment a
      // user most needs to trust what they are reading is the moment it broke.
      theme: WeChat.theme(WeChatColors.light),
      darkTheme: WeChat.theme(WeChatColors.dark),
      themeMode: ThemeMode.system,
      home: Builder(
        builder: (context) => StartupFailureScreen(
          title: AppLocalizations.of(context).startupFailureTitle,
          message: message,
        ),
      ),
    );
  }
}

/// A failure that happened before there was any application to show it in.
class StartupFailureScreen extends StatelessWidget {
  /// Shows [title] and [message].
  const StartupFailureScreen({
    super.key,
    required this.title,
    required this.message,
  });

  /// The headline.
  final String title;

  /// The detail.
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 40,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 16),
                Text(title, style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                SelectableText(message, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
