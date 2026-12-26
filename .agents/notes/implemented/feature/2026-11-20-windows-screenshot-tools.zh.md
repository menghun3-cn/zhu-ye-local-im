# Agent Note: 仅 Windows 的 Snipaste 式截图工具集

Status: implemented

[English](2026-11-20-windows-screenshot-tools.md) | 中文

## Problem

文件与剪贴板传输应用的用户经常需要截取屏幕上的内容——一个错误对话框、一张图表、一条想贴到别处的消息。Snipaste 是参照行为：全局快捷键唤出全屏暗色遮罩，拖动框选区域（或选窗口、或全屏），图片进入剪贴板，可以钉在其他窗口之上或添加标注。此前应用里完全没有这些能力；剪贴板只有文本、文件和已配对设备间的镜像条目。

需求刻意按 Snipaste 的形状提出，而不是「加一个截图按钮」：钉图窗口要跨重启持久存在、要有悬浮历史、要有标注编辑器、要有可自定义的全局快捷键，并且全部由一个开关把守。开关最初**默认关闭**——因为能截屏的全局快捷键是这个应用能做的最具侵入性的事——并于 2026-11-06 翻转为「新设备默认开启」；该变更以及遮罩自身的按键绑定见 [2026-11-06-screenshot-on-by-default-and-overlay-keys](2026-11-06-screenshot-on-by-default-and-overlay-keys.zh.md)，本笔记早于它们。

## Decision

该功能仅限 Windows，由四个部分组成，每个部分在 `desktop_multi_window` 的独立 Flutter 引擎中运行：

* **截图遮罩**——一个覆盖虚拟屏幕（`GetSystemMetrics(SM_*VIRTUALSCREEN)`）的窗口，始终置顶并常驻内存复用。默认区域模式下实时悬停自动识别鼠标下的组件或窗口边界（经原生 `local_transfer/screenshot_uia` 通道），单击候选框锁定，已锁定选框内部拖动平移选框、选框外拖动自由框选，拖动超过阈值即重画。光标规则：未锁定候选框、选框外空白处、激活标注工具及窗口/全屏模式为十字准星（`SystemMouseCursors.precise`）；锁定普通区域选框内且无激活标注工具时为四向移动光标（`SystemMouseCursors.move`，提示按住可平移，光标层 `HitTestBehavior.translucent` 不吞事件）。窗口模式（`EnumWindows` 查找遮罩下的目标窗口，`PrintWindow` 截取该窗口）和全屏模式，可在工具栏或可配置遮罩内按键（默认 `Q`/`W`/`E`）中切换。选框内直接标注箭头（`A`）、矩形（`R`）、椭圆（`O`）、画笔（`B`）、文字（`T`）与撤销（`Ctrl+Z`），锁定选框后的工具栏按选框下方 → 上方 → 选框内底部 → 选框内顶部顺序放置（尺寸用 `GlobalKey` 实测）。双击选框（含窗口模式选中窗口、以及箭头/画笔等非文字标注工具下原地短击形成的双击；或 `Enter` /「完成」按钮）把 PNG 以 `CF_DIB` 写入剪贴板（PNG 解码与 DIB 打包在 `Isolate.run`，Win32 剪贴板调用在主线程，因为 Flutter 的 `Clipboard` 只带文本）并追加进历史，**不弹出截图历史窗口、绝不创建钉图**；已打开的历史窗口通过 `historyChanged` 静默刷新缩略图（不 `show`、不抢焦点）。文字输入与文字工具双击语义此后已被 Snipaste 式原位内联文字方案取代：`T` 下单击立即在点击处打开内联 `TextField`（不再有模态 `showDialog`、不等双击间隔），已提交文字可拖动位置、选中改样式/删除或双击原位二次编辑，`T` 下双击空白也不再直接完成截图；详见[原位内联文字标注与快速层级自动识别](2026-12-24-screenshot-inline-text-and-auto-region.zh.md)。「钉图」按钮或 `Ctrl+Enter` 才执行原位原尺寸钉图。完成与钉图都会把框内标注按物理像素 1:1 合成进 PNG；钉图在子窗口首帧 `show()` 确认（`pinShown`）前保持选框外 42% 暗色蒙层与原图 1:1（`FilterQuality.none`）定格过渡及同规格蓝框，钉图显示后只撤周围蒙层，避免画面闪烁。
* **历史**——`ScreenshotLibrary`（索引 JSON + 每条目一个 PNG，上限 20 条），在悬浮网格窗口中展示，可从遮罩、「我的 → 截图」卡片和既有原生 `HostShell` 新增的托盘菜单项进入。
* **钉图**——`PinStore` 保存 `PinRecord`（物理位置、物理宽高、置顶、鼠标穿透），启动时恢复为无边框置顶窗口（`setAsFrameless` + 原生去 `WS_THICKFRAME` 等样式实现不可缩放，不调 `setResizable(false)`），旧记录宽高为零时从 PNG 原始像素恢复；旧版无 `v: 2` 的逻辑像素坐标经 `PinStore.pins(devicePixelRatio:)` 一次性迁移后，用原生 `SetWindowPos` 按物理像素外框校准并维持置顶。钉图内侧用 `_PinBorderPainter`（`CustomPaint` 物理像素描边）画内 2/dpr 蓝色（`#2B7FFF`）+ 外 1/dpr 深色识别边框，不铺容器底色。所有钉图共享同一进程 ID，每张钉图通过 `windowManager.getId()` 获取自己的 HWND，设置鼠标穿透（`WS_EX_TRANSPARENT | WS_EX_LAYERED`）。关闭钉图可按 Esc、悬停点右上角 ×、右键「关闭」、`Alt+F4` 或托盘「关闭所有钉图」，均只移除该钉图并保留截图历史。
* **标注编辑器**——历史条目或钉图双击打开的独立编辑器支持箭头、矩形、自由画笔、文字和序号标记，点「完成」时把笔画经 `ui.PictureRecorder` 重放并把 PNG 原地重写；框选阶段的快速标注直接在遮罩选框内完成并合成进本次输出 PNG。

开关和快捷键存在 `DeviceProfile`（`screenshotEnabled`、`screenshotHotkey`，默认 `ctrl+shift+a`——刻意避开 QQ 和微信已在全局占用的 `Ctrl+Alt` 系组合）。主引擎里的 `ScreenshotService` 请 Windows 宿主通过 `local_transfer/screenshot_hotkey`（Runner `RegisterHotKey`/`check` 试注册）注册全局快捷键，并经既有宿主通道更新托盘菜单；子引擎由 Runner 直接注册 `window_manager`、`file_selector_windows`、`screen_retriever` 以及自有通道 `screenshot_uia`、`screenshot_overlay_key`（原生按键快照拦截在 `TranslateMessage` 前解决 `Ctrl+Enter` 修饰键延迟问题）。关闭截图即注销快捷键、隐藏入口，保留钉图和历史。配置中的 `captureKeys` 保存遮罩内的按键绑定。参见[Windows 截图快捷键注册与钉图](../bug-fix/2026-12-23-windows-screenshot-runtime-and-shortcut.zh.md)。

组件与窗口边界自动识别通过 Windows Runner 内的 `screenshot_uia.cpp` 实现，不引入额外 Dart 插件。
原先的单阶段 `regionAt` 路径（后台线程 UIA 遍历、32ms 悬停节流、160ms 超时回退 `EnumWindows`
窗口边界，目前仅为注入旧 `regionAt` 的兼容测试保留）在生产环境已被两段式管线取代：先用
Win32 `candidatesAt` 立即给出 HWND 与可视外框候选，再用常驻 MTA Worker 池异步执行 UIA
`refineAt`（`ElementFromHandleBuildCache` + 单路径交互优先 `FindAllBuildCache` 下钻返回
`preferredIndex`，在未锁定且未手动切层时自动收敛到交互控件整体；按单个窗口句柄 HWND 隔离、
僵尸槽位退休补员与累计创建线程硬上限），并支持滚轮 / `↑` / `↓` 切换父子层级——手动切层、
锁定或平移后的选框不会被迟到精化抢动；详见[原位内联文字标注与快速层级自动识别](2026-12-24-screenshot-inline-text-and-auto-region.zh.md)。

## Consequences

* 该功能使用 `desktop_multi_window`、`window_manager`、`win32`、`image`、`ffi` 和少量手写 Win32。GDI 与剪贴板代码是最可能在特殊环境下需要关注的部分——多显示器负原点已处理，混合 DPI 以遮罩窗口自身的 DPI 近似。
* 钉图在功能开启时每次启动都会恢复；想去掉的用户逐个关闭钉图即可，关闭会删除其记录。
* 快捷键字符串是 profile 数据，因此旧版本读取新版本写下的 profile 时会回退到默认值——宽容解析是刻意的。
* Android 完全不受影响：「我的」卡片和截图服务都位于 `DevicePlatform.windows` 判断之后；Windows 原生托盘中「截图历史」入口仅在截图开关开启时显示，「关闭所有钉图」常驻以便在关闭开关或鼠标穿透后仍可清理钉图，Android 无该原生托盘外壳。

## Alternatives considered

**用 `screen_capturer` / `flutter_screen_capture` 取像素。** 核心路径否决：它们自带遮罩或基于文件的流程，无法驱动 Snipaste 式交互（同一遮罩内切换模式、窗口跟随高亮、被遮挡窗口的 `PrintWindow`）。`win_desktop.dart` 里的 GDI 路径约 150 行，恰好够用。

**用 `tray_manager` 做历史入口。** 否决：应用已有原生通知区图标（`host_shell.cpp`）和手写菜单；第二个托盘图标是重复。只加一个菜单项和一个通道方法（`setScreenshotEnabled`、`screenshotHistory`）扩展了既有外壳。

**`window_manager` 0.6.x / `hotkey_manager` 0.3.x。** 选型时两个版本刚发布几天，因此采用了插件示例使用的版本。当前使用 `window_manager` 0.5.2，省去 0.6.x 引入的 `nativeapi` 迁移。Windows 宿主直接负责快捷键注册。

**在引擎间传字节传图片。** 否决：每个窗口从其 `WindowConfiguration` 参数里指明的库/钉图目录自行读取 PNG——这也让钉图恢复和编辑器重开走同一条路径，并把大位图完全挡在参数通道之外。

**用 UIA `ElementFromPoint` 做屏幕点命中测试找组件。** 否决：截图遮罩本身是全屏置顶窗口，`ElementFromPoint` 只会命中遮罩自己，排除本进程后永远返回空。改为先按 `EnumWindows` Z-order 找到目标窗口句柄，再用 `ElementFromHandle` 进入该窗口的 UIA 子树做按点空间剪枝遍历，并用 `ChildWindowFromPointEx` 逐级下钻原生子窗口兜底。

**在 Flutter 平台线程同步执行跨进程 UIA。** 否决：目标进程无响应（消息泵卡死）时 UIA 跨进程调用会无限期阻塞平台线程，导致遮罩连 `Esc` 都无法响应。放到有并发上限的后台工作线程执行，并在 Dart 侧加超时回退。
