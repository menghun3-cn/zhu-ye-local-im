import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_controller.dart';
import '../../core/core.dart';
import '../controller_scope.dart';
import '../l10n/generated/app_localizations.dart';
import '../screenshot/capture_key_names.dart';
import '../screenshot/screenshot_service.dart';
import '../top_toast.dart';

/// The "截图" sub-page under 我的: the feature's on/off switch, the global
/// hotkey that summons the capture overlay, and every key binding that
/// works inside it.
///
/// The switch is the only gate — pins and history already on disk are the
/// user's pictures and stay either way, and turning the feature back on
/// restores the hotkey without a restart because the app re-syncs the
/// registration on every profile change.
class ScreenshotPage extends StatefulWidget {
  const ScreenshotPage({super.key});

  @override
  State<ScreenshotPage> createState() => _ScreenshotPageState();

  /// 仅供测试重置静态提交锁与代次计数（避免前一个测试在未完成的
  /// `saveLocalProfile` 中退出 FakeAsync zone 后卡住后续改键用例）。
  @visibleForTesting
  static void resetApplyLockForTesting() {
    _ScreenshotPageState._applyGeneration++;
    // 不替换 _applyLock 实例，避免旧锁上尚未退出的任务与新测试并发执行。
  }
}

class _ScreenshotPageState extends State<ScreenshotPage> {
  static int _applyGeneration = 0;
  static final AsyncMutex _applyLock = AsyncMutex();

  Future<void> _applyEnabled(
    BuildContext context,
    LocalTransferController controller,
    bool value,
  ) async {
    try {
      await controller.setScreenshotEnabled(value);
    } on Object {
      if (context.mounted) {
        await TopToast.show(context, '保存配置失败，未更改截图开关');
      }
    }
  }

  Future<void> _applyGlobal(
    BuildContext context,
    LocalTransferController controller,
    String accelerator,
  ) async {
    final generation = ++_applyGeneration;
    final service = screenshotService;
    final normalized = normalizeCaptureHotkey(accelerator);
    // 试注册不放进串行队列：慢响应的旧候选不能阻塞后输入的新候选。
    // ScreenshotService 内部用 _syncSeq 让旧 check 结果返回 superseded。
    var checked = HotkeySyncStatus.invalid;
    if (normalized != null &&
        isScreenshotHotkey(normalized) &&
        service != null) {
      checked = await service.checkHotkeyAvailability(
        enabled: controller.screenshotEnabled,
        accelerator: normalized,
      );
    }
    if (generation != _applyGeneration) return;
    if (checked == HotkeySyncStatus.superseded) return;
    if (checked == HotkeySyncStatus.invalid) {
      // 参数文法错误或未启用服务走 _commitGlobal 统一给出准确文案。
    } else if (checked != HotkeySyncStatus.accepted) {
      if (context.mounted) {
        await TopToast.show(
          context,
          AppLocalizations.of(context).screenshotHotkeyUnavailable,
        );
      }
      return;
    }

    // 「落盘 → 正式 set → 失败回滚」在互斥锁保护下串行提交，杜绝并发回滚
    // 相互覆盖。用 AsyncMutex 而非共享 Future 链：保证任务闭包在发起调用的
    // Zone 内直接启动，避免跨 Zone Future 链在测试 FakeAsync 下死锁。
    await _applyLock.run(() async {
      if (!context.mounted || generation != _applyGeneration) {
        return;
      }
      if (identical(screenshotService, service)) {
        await _runApplyGlobal(
          context,
          controller,
          accelerator,
          generation,
          prechecked: checked == HotkeySyncStatus.accepted,
        );
      }
    });
  }

  Future<void> _runApplyGlobal(
    BuildContext pageContext,
    LocalTransferController controller,
    String accelerator,
    int generation, {
    bool prechecked = false,
  }) async {
    final service = screenshotService;
    final normalized = normalizeCaptureHotkey(accelerator);
    if (normalized == null || !isScreenshotHotkey(normalized)) {
      if (pageContext.mounted) {
        await TopToast.show(pageContext, '该组合键不可用于截图快捷键');
      }
      return;
    }
    final conflict = controller.screenshotCaptureKeyWire.containsValue(
      normalized,
    );
    if (conflict || service == null) {
      if (pageContext.mounted) {
        await TopToast.show(
          pageContext,
          AppLocalizations.of(pageContext).screenshotHotkeyUnavailable,
        );
      }
      return;
    }
    // 1. 先在系统里试注册（立即释放），确认没被其他程序占用，不提前动旧绑定。
    if (!prechecked) {
      final checked = await service.checkHotkeyAvailability(
        enabled: controller.screenshotEnabled,
        accelerator: normalized,
      );
      if (!pageContext.mounted || generation != _applyGeneration) return;
      if (checked == HotkeySyncStatus.superseded) return;
      if (checked != HotkeySyncStatus.accepted) {
        await TopToast.show(
          pageContext,
          AppLocalizations.of(pageContext).screenshotHotkeyUnavailable,
        );
        return;
      }
    }
    final rollbackAccelerator = controller.screenshotHotkey;
    if (rollbackAccelerator == normalized) {
      return;
    }
    service.applyingHotkeyChange.value = true;
    try {
      // 2. 先持久化配置；若写盘失败 controller 已回滚内存，这里不写原生绑定。
      try {
        await controller.setScreenshotHotkey(normalized);
      } on Object {
        if (pageContext.mounted && generation == _applyGeneration) {
          await TopToast.show(pageContext, '保存配置失败，未更改截图快捷键');
        }
        return;
      }
      // 3. 持久化成功后必须完成本次「正式注册或回滚」闭环，绝不能用 generation
      //    直接跳过：否则落盘成功、set 尚未返回时用户又试了一个因冲突被拒绝的
      //    候选 C（C 递增了 generation 但从不进入本锁），B 一旦 set 失败就会
      //    出现「内存/磁盘是 B、原生系统键仍是 A」的永久撕裂。
      //    只有当更新的请求确实已把内存配置推进成新值时，才交出收尾责任。
      if (controller.screenshotHotkey != normalized) {
        return;
      }
      final usedEnabled = controller.screenshotEnabled;
      var committed = await service.syncHotkeyDetailed(
        enabled: usedEnabled,
        accelerator: normalized,
      );
      if (controller.screenshotHotkey != normalized) {
        return;
      }
      // 正式 set 在途期间用户切换了总开关：绝不能把旧 enabled 快照的结果当作终态，
      // 立即按最新开关状态补一次原生同步（关闭则注销、重新开启则注册）。
      if (controller.screenshotEnabled != usedEnabled) {
        committed = await service.syncHotkeyDetailed(
          enabled: controller.screenshotEnabled,
          accelerator: normalized,
        );
        if (controller.screenshotHotkey != normalized) {
          return;
        }
      }
      if (committed == HotkeySyncStatus.accepted) {
        return;
      }
      // committed 失败且内存/磁盘仍是本次写入的 normalized 时，回滚收敛到旧键 A，
      // 绝不留「内存/磁盘是 B、原生留在旧键 A」的撕裂状态。
      var rolledBack = false;
      try {
        await controller.setScreenshotHotkey(rollbackAccelerator);
        rolledBack = controller.screenshotHotkey == rollbackAccelerator;
      } on Object {
        // setScreenshotHotkey 写盘失败会把内存退回 B；在统一保存锁内把内存改回 A
        // 并重试一次写盘，尽量让磁盘也回到 A，避免重启后磁盘上的 B 复活。
        try {
          await controller.restoreInMemoryScreenshotHotkey(rollbackAccelerator);
          rolledBack = controller.screenshotHotkey == rollbackAccelerator;
        } on Object {
          rolledBack = false;
        }
      }
      var nativeRestored = false;
      if (controller.screenshotHotkey == rollbackAccelerator) {
        nativeRestored = await service.syncHotkey(
          enabled: controller.screenshotEnabled,
          accelerator: rollbackAccelerator,
        );
      }
      if (pageContext.mounted && generation == _applyGeneration) {
        final label = captureHotkeyLabel(rollbackAccelerator);
        final String message;
        if (rolledBack && nativeRestored) {
          message = AppLocalizations.of(pageContext)
              .screenshotHotkeyUnavailable;
        } else if (!rolledBack && nativeRestored) {
          message = '新快捷键不可用，已恢复原快捷键 $label，但配置写回磁盘失败，重启后可能恢复为原保存值';
        } else {
          message = '新快捷键不可用，且恢复原快捷键 $label 失败，请手动重新设置截图快捷键';
        }
        await TopToast.show(pageContext, message);
      }
    } finally {
      if (!service.isDisposed && service.applyingHotkeyChange.value) {
        service.applyingHotkeyChange.value = false;
      }
    }
  }

  // 被其他程序注册的组合键不会送达录入框，允许逐字输入后试注册。
  Future<void> _typeGlobal(
    BuildContext context,
    LocalTransferController controller,
  ) async {
    _HotkeyEditorState._armed?._disarm();
    String? value;
    final result = await showDialog<String>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, invalidate) => AlertDialog(
            title: const Text('设置截图快捷键'),
            content: TextField(
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '例如 Ctrl+Shift+A 或 F8',
              ),
              onChanged: (text) {
                final key = normalizeCaptureHotkey(
                  text
                      .toLowerCase()
                      .replaceAll('＋', '+')
                      .replaceAll(RegExp(r'\s+'), ''),
                );
                final valid = key != null && isScreenshotHotkey(key);
                invalidate(() => value = valid ? key : null);
              },
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: value == null
                    ? null
                    : () => Navigator.pop(context, value),
                child: const Text('应用'),
              ),
            ],
          ),
        );
      },
    );
    if (context.mounted && result != null) {
      await _applyGlobal(context, controller, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ControllerScope.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.screenshot_monitor_outlined),
            title: const Text('截图工具'),
            subtitle: const Text('框选、窗口与全屏截图，钉图与标注'),
            value: controller.screenshotEnabled,
            onChanged: (value) =>
                unawaited(_applyEnabled(context, controller, value)),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '全局快捷键',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _typeGlobal(context, controller),
                      child: const Text('手动输入'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '点击下方按键，再按组合键或 F1 至 F24。录入无响应时可手动输入。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                Text(
                  '为避免劫持系统或正常打字，全局快捷键不支持 Win 组合、Alt+F4 或单独的 Shift+字母/数字。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                _HotkeyEditor(
                  accelerator: controller.screenshotHotkey,
                  onChanged: (value) =>
                      _applyGlobal(context, controller, value),
                  onReset: () => _applyGlobal(
                    context,
                    controller,
                    defaultScreenshotHotkey,
                  ),
                ),
                if (controller.screenshotEnabled && screenshotService != null)
                  ValueListenableBuilder(
                    valueListenable: screenshotService!.hotkeyUnavailable,
                    builder: (context, unavailable, _) => unavailable
                        ? Text(
                            AppLocalizations.of(context)
                                .screenshotHotkeyUnavailable,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '截图内快捷键',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  '截图遮罩打开时生效；可以只按一个键，不必带修饰键；点击按键后按下新组合键即可更改。A/R/O/B/T 与 Ctrl+Z 为标注和撤销保留键不能改绑，Win 组合、Alt+F4、Alt+Tab、Alt+Space、Alt+Esc 也不可绑定',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                for (final action in CaptureAction.values)
                  _OverlayKeyRow(action: action, controller: controller),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: ListTile(
            leading: const Icon(Icons.history),
            title: const Text('截图历史'),
            subtitle: const Text('打开悬浮历史窗口'),
            onTap: () => screenshotService?.openHistory(),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Text(
            '默认自动识别鼠标下的组件或窗口边界（未锁定候选框内为十字准星），单击锁定选框（锁定后框内显示四向十字箭头，按住可平移），拖动空白处自由框选。双击选框、按 Enter 或点「完成」只复制到剪贴板并保存历史，不弹出历史窗口（上方「完成（复制）」可改绑）；按 Ctrl+Enter 或点「钉图」原位原尺寸钉图（上方「钉图」可改绑）。锁定后工具栏优先显示在选框下方，下方不足依次放上方、选框内底部或顶部，可直接在选框内画箭头、矩形、椭圆、画笔和文字，标注会合成进截图。钉图带蓝色边框：按 Esc、悬停右上角点 ×、右键「关闭」或 Alt+F4 关闭当前钉图，点托盘菜单「关闭所有钉图」一次关闭全部钉图（均保留截图历史，关闭截图开关后也可从托盘清理穿透钉图）；拖动移动位置，双击进入标注编辑。',
          ),
        ),
      ],
    );
  }
}

/// One overlay binding: what the action does, the recorder for its key,
/// and a way back to the default.
class _OverlayKeyRow extends StatelessWidget {
  const _OverlayKeyRow({required this.action, required this.controller});

  final CaptureAction action;
  final LocalTransferController controller;

  String get _label => switch (action) {
    CaptureAction.region => '框选区域',
    CaptureAction.window => '窗口截图',
    CaptureAction.full => '全屏截图',
    CaptureAction.copy => '完成（复制）',
    CaptureAction.pin => '钉图',
    CaptureAction.cancel => '取消',
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Text(_label, style: const TextStyle(fontSize: 14)),
          ),
          Expanded(
            child: _HotkeyEditor(
              accelerator:
                  controller.screenshotCaptureKeys[action] ??
                  defaultCaptureKey(action),
              accepts: (key) =>
                  isCaptureHotkey(key) && isAllowedOverlayHotkey(key),
              onChanged: (accelerator) =>
                  unawaited(_apply(context, accelerator)),
              onReset: () =>
                  unawaited(_apply(context, defaultCaptureKey(action))),
            ),
          ),
        ],
      ),
    );
  }

  /// Applies a recorded binding, telling the user when the profile refuses
  /// it — a collision or the summon chord is only visible as a rejected
  /// future, so it has to be caught here to become a sentence.
  Future<void> _apply(BuildContext context, String accelerator) async {
    try {
      await controller.setScreenshotCaptureKey(action, accelerator);
    } on ArgumentError {
      if (context.mounted) {
        await TopToast.show(
          context,
          AppLocalizations.of(context).screenshotHotkeyUnavailable,
        );
      }
    } on Object {
      if (context.mounted) {
        await TopToast.show(context, '保存配置失败，未更改截图快捷键');
      }
    }
  }
}

/// The hotkey editor row: shows the current binding and records a new one
/// on tap.
///
/// The row only listens while armed — every row on the
/// page shares the same physical keyboard, so an always-on listener would
/// record every key press into every row at once. The recorded chord is
/// translated into the profile's `ctrl+shift+a` string form — the same
/// form the validators check and [captureHotkeyLabel] renders — so what
/// the row shows is exactly what gets stored.
class _HotkeyEditor extends StatefulWidget {
  const _HotkeyEditor({
    required this.accelerator,
    required this.onChanged,
    this.accepts = isScreenshotHotkey,
    this.onReset,
  });

  /// The binding currently in effect, in `modifier+key` form.
  final String accelerator;

  /// Called with the normalized binding the recorder produced.
  final FutureOr<void> Function(String accelerator) onChanged;

  /// The grammar this row accepts — the global hotkey demands a modifier
  /// (or a bare function key), the in-overlay bindings do not.
  final bool Function(String accelerator) accepts;

  /// Returns the binding to its default, when the row offers that.
  final VoidCallback? onReset;

  @override
  State<_HotkeyEditor> createState() => _HotkeyEditorState();
}

class _HotkeyEditorState extends State<_HotkeyEditor> {
  /// The one row currently listening for a chord. Rows share the physical
  /// keyboard, so arming one must silence the rest — otherwise a single
  /// key press would be recorded into every row on the page.
  static _HotkeyEditorState? _armed;

  bool _recording = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    if (_armed == this) _armed = null;
    super.dispose();
  }

  void _arm() {
    final previous = _armed;
    if (previous != null && previous != this) previous._disarm();
    _armed = this;
    setState(() => _recording = true);
  }

  void _disarm() {
    if (_armed == this) _armed = null;
    if (mounted) setState(() => _recording = false);
  }

  /// Turns a key press into an accelerator candidate while armed.
  ///
  /// Modifier-only presses return false — they are the first half of a
  /// chord, not a binding — and so does any key [captureKeyName] cannot
  /// spell. A bare `escape` disarms instead of recording on rows whose
  /// grammar refuses it, which is the cancel gesture; on rows that accept
  /// `escape` it records like any other key. The candidate is normalized
  /// and then filtered by [widget.accepts]; a refused binding leaves the
  /// display on the effective one rather than showing a promise that was
  /// not kept.
  bool _handleKeyEvent(KeyEvent event) {
    if (!_recording || event is! KeyDownEvent) return false;
    final name = captureKeyName(event.logicalKey);
    if (name == null) return false;
    final keyboard = HardwareKeyboard.instance;
    final recorded = [
      if (keyboard.isControlPressed) 'ctrl',
      if (keyboard.isShiftPressed) 'shift',
      if (keyboard.isAltPressed) 'alt',
      if (keyboard.isMetaPressed) 'win',
      name,
    ].join('+');
    if (recorded == 'escape' && !widget.accepts('escape')) {
      _disarm();
      return true;
    }
    final rawNormalized = normalizeCaptureHotkey(recorded);
    // 统一保留规范化结果，由下方 widget.accepts 分支判定是否拒绝：
    // 若这里先因 isScreenshotHotkey 失败把值置 null，Win+D / Alt+F4 等会被
    // 静默吞掉并一直停在「按下组合键…」，无法给出保留键提示。
    final normalized = rawNormalized;
    if (normalized != null && widget.accepts(normalized)) {
      _disarm();
      widget.onChanged(normalized);
    } else if (normalized != null) {
      // 文法可解析但被安全规则/保留键拒绝（如 Win+D、Alt+F4、Ctrl+Q 等）：
      // 给出明确提示并退出录制，不能静默停在「按下组合键…」让用户以为没录上。
      _disarm();
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay != null) {
        unawaited(TopToast.showIn(overlay, '该组合键不可用于截图快捷键'));
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: _recording ? _disarm : _arm,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _recording
                      ? Theme.of(context).colorScheme.primaryContainer
                      : Theme.of(context).canvasColor,
                  border: Border.all(color: Theme.of(context).dividerColor),
                  borderRadius: BorderRadius.circular(3),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: Text(
                  _recording
                      ? '按下组合键…'
                      : captureHotkeyLabel(widget.accelerator),
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyMedium?.color,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (widget.onReset != null)
          TextButton(
            onPressed: () {
              _armed?._disarm();
              widget.onReset!();
            },
            child: const Text('恢复默认'),
          ),
      ],
    );
  }
}
