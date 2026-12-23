# Agent Note: 快捷键可读显示与裸 F 键呼出

Status: implemented

[English](2026-11-06-screenshot-hotkey-display-and-fkey-summon.md) | 中文

## Problem

「我的 → 截图」页的快捷键行同时暴露两个缺陷：

* 该行渲染的是 hotkey_manager 的 `HotKeyRecorder`，其内置
  `HotKeyVirtualView` 通过 `PhysicalKeyboardKey.keyLabel` 取键名——
  该 getter 落到包自带的符号表，产出 `⌃`、`⇧`、`⊞`。于是
  `ctrl+shift+a` 显示成三个键帽：「^」、一个向上的箭头和「A」。
  绑定本身能用，只是读不出来。
* `isScreenshotHotkey` 强制要求至少一个修饰键，用户真正想要的唯一
  无和弦绑定——裸按 `F1`——在设置页被拒绝，尽管 Windows 允许单独注册功能键。

## Decision

**页面自己录键、自己标键。** `screenshot_page.dart` 里的
`_HotkeyEditor` 改为 `StatefulWidget`，像被替换的录制器一样通过
`HardwareKeyboard.instance` 监听，与被替换的录制器一样——但要先点
击该行才进入监听：所有行共用同一个物理键盘，常开监听会让一次按键
录进全部七行，静态 `_armed` 槽位保证同一时刻只有一行在听。纯修饰
键按下被忽略（它们是和弦的前半段而非绑定），其余 `KeyDownEvent`
由 `captureKeyName` 加实时修饰键状态翻译成 profile 的
`modifier+key` 字符串，过 `normalizeCaptureHotkey` 后由该行的
`accepts` 文法过滤；在拒绝 `escape` 的行上，裸 `escape` 解除武装，
充当取消手势。若按下的组合文法可解析但被安全文法或保留键规则拒绝，
录入行解除武装并提示「该组合键不可用于截图快捷键」，不静默卡住。显示用 `captureHotkeyLabel`，于是行内读作
`Ctrl+Shift+A`，与遮罩工具栏提示的拼写一致。Windows 宿主负责全局注册，
并把冲突反馈给设置页。参见[Windows 截图快捷键注册与钉图](2026-12-23-windows-screenshot-runtime-and-shortcut.zh.md)。

**裸 `f1`–`f24` 成为合法的呼出快捷键。** `isScreenshotHotkey` 接受
单独的功能键，或 `shift+f1` 这类带 Shift 的功能键。字母、数字必须带
`Ctrl` 或 `Alt`（`Ctrl+Shift+...` 亦可），以免裸 `Shift+字母/数字` 在日常
输入中触发；`win` 修饰符、含 `alt+f4` 的组合与重复修饰符一律拒绝（由
`isScreenshotHotkey` 与原生 `SetScreenshotHotkey` 双重把关）。`enter` 等
命名键只用于遮罩；遮罩内另由 `isAllowedOverlayHotkey` 禁止 `win+...`、
`alt+f4`、`alt+tab`、`alt+space`、`alt+escape` 及标注/撤销保留键。
两套快捷键文法都把功能键限定在宿主可映射为 Windows 虚拟键码的 `f1`–`f24`，
实际可用性由 Windows 决定。

## Consequences

* 页面上每一行快捷键——呼出键与全部六个遮罩绑定——都显示可读的键
  名，不再是修饰键符号。
* 设置页接受不带修饰键的 `f1` 到 `f24`，保存前会提示注册失败。
* 全局呼出键仍拒绝裸字母、数字与命名键，另拒绝 Win 组合、Alt+F4 和裸
  Shift+字母/数字；遮罩内绑定仍允许普通裸键，但拒绝系统组合与保留键。
* 手改的 profile 若带 `f25` 及以上或 `f0` 的绑定，现在会回退到默认
  值，而不是注册一个不存在的键。

## Alternatives considered

**保留 `HotKeyRecorder`，在外围改样式。** 否决：它的显示是内部 widget
`HotKeyVirtualView`，没有键名或主题钩子——符号输出无法从外部改变；
为了一个标签去 fork 录制器，比页面本就需要的二十行
`HardwareKeyboard` 处理还要多代码。

**全局允许任意裸键。** 否决：裸字母、数字或 `enter` 会在用户向其他
应用输入时触发——热键会弄坏它本该服务的机器。功能键是唯一没人用
来打字的键，因此例外到此为止。

**用 Flutter 按键事件呼出遮罩。** 只有窗口获得焦点时，Flutter 才能收到这些事件。
系统级注册能让用户在使用其他应用时也能呼出遮罩。
