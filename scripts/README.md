# 项目脚本

本目录存放开发流程与门禁脚本，全部面向 Windows/PowerShell 与 Flutter/Dart/git，不依赖 Node 或 pnpm。

## 校验脚本

| 脚本 | 用途 |
| --- | --- |
| `verify-agent-notes.ps1` | 校验 Agent Notes 目录结构、文件格式、归档三件套与 `manifest.json` 封存；`-ArchiveWrite` 追加封存新归档笔记 |
| `verify-translation-pairs.ps1` | 校验 `.md` / `.zh.md` 双语配对的 `.i18n.yaml` 一致性记录；确认一致后可用 `-Write` 重写记录 |
| `fetch-sources.ps1` | 按 `data/pins/*.json` 下载并校验数据源缓存，哈希不一致即失败 |
| `pack-windows-portable.ps1` | 把 Windows release 构建打成绿色免安装 zip，并验证产物确实含当前代码；`-Smoke` 追加启动冒烟 |
| `test-windows-screenshot.ps1` | Windows 桌面截图 E2E（共 12 个场景，需先从托盘退出正在运行的应用）：在独立 `APPDATA` 与独立 DPI 感知目标进程下验证快捷键呼出、组件识别与光标、双击/Enter 完成不弹历史窗、钉图与关闭方式、撤销、原位内联文字输入/拖动/二次编辑、IME `VK_PROCESSKEY` 消息拦截边界、快路径低延迟识别及滚轮/方向键层级切换 |
| `publish-latest.ps1` | 把一个带版本号的产物发布成固定名（latest）别名，并写 `.sha256` 侧车；由两个打包脚本在收尾时调用 |

## 打 Windows 绿色包

每一次要给别人试的包都必须重新打：

```powershell
# 完整流程：构建 → 组包 → 压 zip → 验证 → （可选）冒烟
.\scripts\pack-windows-portable.ps1 -Smoke

# 只改了说明文件，不重新编译
.\scripts\pack-windows-portable.ps1 -SkipBuild
```

两个必须知道的事实：

- **`build/dist/*.zip` 不会自己更新。** `flutter test` 通过只说明源码对，zip 里装的是上一次构建的 `app.so`。本项目出过一次「测试全绿、包还是旧的」——用户报「为什么别人打开是灰色的」，根因就是对方装的包里没有那个修复。
- **`flutter build windows` 不会带上 VC++ 运行库。** `local_transfer.exe` 动态导入 `MSVCP140.dll` / `VCRUNTIME140.dll` / `VCRUNTIME140_1.dll`，开发机上 `System32` 里有所以测不出来，干净机器上会直接报「找不到 VCRUNTIME140.dll」。脚本从 VS 的 `VC\Redist\MSVC\<ver>\x64\Microsoft.VC143.CRT` 取来补齐。

说明文件的维护位置：**`packaging/使用说明.txt`**（在版本库里，别人 clone 后就有完整版）。脚本每次把它复制进包，并把「构建日期」和「代码版本」两行改写成实际值——这两行随每次打包变化，写死在模板里必然过时。找不到该文件时依次退回 `build/dist/使用说明.txt`，再没有就生成一份最小的兜底。

每次打包还会在同一目录里留一份**固定名**的别名（`LocalTransfer-latest-windows-x64-portable.zip`，旁边一个同名 `.sha256`），给局域网里按固定地址拉包的脚本用——带版本号的名字没法写死在脚本里。别名由 `publish-latest.ps1` 统一发布，并且**只在全部检查通过之后**才更新，所以它一出现就意味着「有一个通过了全部检查的包」。

这两个别名同时会**跟着 Release 一起发**（`release.yml` 里连 `.sha256` 一起逐条列出），外网的机器因此也能按固定地址拉包：`releases/latest/download/LocalTransfer-latest-windows-x64-setup.exe`。发出前那一步会用 `sha256sum -c` 验侧车、用 `cmp` 确认别名与本版产物逐字节相同。

## 常用命令

```powershell
# 提交前门禁：Agent Notes 结构与格式
.\scripts\verify-agent-notes.ps1

# 提交前门禁：中英双语配对一致性
.\scripts\verify-translation-pairs.ps1

# 提交前门禁：Dart 静态分析与格式
flutter analyze
dart format --set-exit-if-changed .

# 提交前门禁：测试
flutter test

# 截图与钉图 Windows 桌面端到端验收（需先构建 release，运行时会占用前台键鼠约 30 秒）
pwsh -NoProfile -STA -ExecutionPolicy Bypass -File scripts/test-windows-screenshot.ps1

# 发布前检查（版本号一致性与 CHANGELOG 格式）
.\agents\skills\git-publish\scripts\pre-publish-check.ps1 `
  -VersionFile pubspec.yaml `
  -VersionPattern '^\s*version:\s*' `
  -ExpectedVersion <目标版本>
```

## Windows 截图桌面 E2E 场景（共 12 个）

`scripts/test-windows-screenshot.ps1` 会结束或要求退出已有 `local_transfer` 实例，使用独立临时 `APPDATA` 启动 Release 构建，通过 `SendInput` 注入真实全局 `Ctrl+Shift+A` 呼出遮罩，并抢占前台鼠标、键盘与剪贴板（运行前请保存手头工作，不要在日常桌面并发操作鼠标键盘）。脚本结束时关闭测试目标窗口与被测进程并清理自建临时目录。共 12 个场景，全部通过时逐个输出 `PASS 场景1` 至 `PASS 场景12`：

1. **场景 1（组件自动识别与 Enter 完成）**：默认区域模式悬停自动识别独立 WinForms 目标窗口内的按钮组件边界，校验未锁定候选框为 `IDC_CROSS` 十字准星、单击锁定后为 `IDC_SIZEALL` 四向十字箭头；按 `Enter` 完成，校验落盘 PNG 与剪贴板图片尺寸恰好等于按钮物理像素尺寸、剪贴板序列号更新，且不弹截图历史窗、不建钉图。
2. **场景 2（箭头标注与双击完成）**：手动框选 `320×210`，按 `A` 画红色箭头并校验工具激活时为十字准星，再按 `A` 退出工具恢复四向十字箭头，双击选框内部完成；校验 PNG 与剪贴板尺寸为 `320×210` 且含合成后的红色箭头像素，不弹历史窗、不建钉图。
3. **场景 3（钉图原位原尺寸与 Esc 关闭）**：手动框选 `280×190` 后按 `Ctrl+Enter` 钉图，校验钉图外框原点、客户区物理尺寸、客户区 `WS_EX_TOPMOST` 置顶标志、蓝色识别边框像素与内部原截图颜色，再按 `Esc` 关闭并确认 `pins.json` 记录清空。
4. **场景 4（Alt+F4 关闭钉图与 Esc 取消遮罩）**：再次钉图后用 `Alt+F4` 关闭钉图（截图历史保留），随后重新呼出遮罩按 `Esc` 取消，验证常驻遮罩多次复用与主进程存活。
5. **场景 5（连续 8 次钉图-关闭压力循环）**：连续 8 次「呼出 → 框选 → `Ctrl+Enter` 钉图 → 校验原位尺寸与置顶 → `Esc` 关闭」，回归子引擎冷启动探活竞态、钉图标题及时设置与常驻遮罩复用稳定性，循环后无残留钉图记录且主进程存活。
6. **场景 6（Ctrl+Z 原生撤销）**：锁定选框后按 `A` 画箭头，再按 `Ctrl+Z` 撤销并按 `Enter` 完成，校验落盘 PNG 与剪贴板均无残留红色标注像素。
7. **场景 7（原位内联文字输入与 Esc 分段语义）**：框选后按 `T` 激活文字工具，单击（或双击的第一击）选框空白处即在原位打开内联输入框，`T` 下双击空白不会完成截图（双击已有文字才是原位二次编辑）；未提交时按一次 `Esc` 只退出内联输入而遮罩仍在。再次单击选框空白处在点击处打开内联输入框（非模态路由、无 `showDialog` 弹窗），用 `SendInput` `KEYEVENTF_UNICODE` 输入 Unicode 文本 `qabt` 后按 `Enter` 提交；用 `FindTitledWindow` 返回句柄确认未弹出「截图历史」窗口、剪贴板未变、遮罩仍可见，随后一次 `Esc` 关闭遮罩。
8. **场景 8（框内拖拽平移不丢尺寸）**：锁定选框后确认框内为四向十字箭头且光标层不吞事件，按住选框内部拖动平移后仍为四向十字箭头，按 `Enter` 完成并校验历史索引宽高保持原框选尺寸。
9. **场景 9（`VK_PROCESSKEY` 原生消息循环与组合串检查）**：通过 `PostMessage` 向遮罩投递 `wParam=VK_PROCESSKEY(229)`、`lParam` 携带物理扫描码 `A`（`0x1E << 16`）的 `WM_KEYDOWN` 消息，让消息经过应用原生消息循环（`TranslateMessage` 前的 `HandleBeforeTranslate`）以及 `ImmGetCompositionStringW(GCS_COMPSTR)` 组合串检查：无拼音组合串时按扫描码还原物理按键并切换标注工具，光标由四向箭头变十字准星、再次投递恢复四向箭头，最后 `Esc` 取消遮罩。该场景验证的是合成消息下的原生按键拦截边界，**不模拟真实搜狗输入法候选框**。
10. **场景 10（文字输入→拖动→双击二次编辑→完成）**：手动框选 `300×200` 后按 `T` 激活文字工具，单击输入 `Pin` 并 `Enter` 提交；拖动文字到新位置，双击该文字进入原位二次编辑（断言不触发完成、不写剪贴板），按 `Right` 取消全选移到末尾后追加 `2` 并按 `Enter` 提交；连按两次 `A`（第一次由文字工具切到箭头工具，第二次退出箭头工具回到默认非文字工具态）切到非文字工具后，双击选框内部完成（`T` 下双击空白不会完成截图）。校验历史落盘且遮罩隐藏、不弹「截图历史」窗口、不建钉图，落盘 PNG 新位置区域有红色文字像素且原位置无残留，尺寸为 `300×200` 且剪贴板已更新。
11. **场景 11（自动识别快路径低延迟）**：在内嵌多层容器（`Panel` → `GroupBox` → `Button`）的内层按钮中心，鼠标移入后仅等 30ms 立即单击锁定并按 `Enter` 完成（最多重试 3 次）。断言首次端到端耗时不超过 1500ms（不经历旧的 160ms/450ms UIA 等待），落盘 PNG 宽高精确等于内层按钮 `112×44` 物理像素。
12. **场景 12（方向键与滚轮层级切换，与中间层数解耦）**：候选链按面积从小到大严格嵌套排列，`WheelAt` 的 `delta` 是 Windows `WM_MOUSEWHEEL` 的 `mouseData`，映射到 Flutter `scrollDelta.dy` 符号相反：`delta=-120` 对应 `scrollDelta.dy>0`（候选索引 `+1`，往更大父层切），`delta=120` 对应 `scrollDelta.dy<0`（候选索引 `-1`，往子层切、到边界循环）；`↓`（`VK_DOWN`，`0x28`）对应 `down`（索引 `+1` 往父层切），`↑`（`VK_UP`，`0x26`）对应 `up`（索引 `-1` 往子层切）。12a 悬停内层按钮 600ms 后发送 `↓`（`0x28`）再发送 `↑`（`0x26`），单击锁定 + `Enter` 断言精确回到内层按钮 `${innerW}×${innerH}`（`112×44`）；12b 重新悬停 600ms 后发送滚轮 `delta=120`（索引 `-1`，从索引 0 循环到候选链末端即顶层窗口），单击锁定 + `Enter` 断言尺寸为顶层窗口外框 `${formW}×${formH}`（`1100×800`）；12c 重新悬停 600ms 后先发送滚轮 `delta=-120`（索引 `+1` 往父层切一层）再发送滚轮 `delta=120`（索引 `-1` 往子层切回一层），单击锁定 + `Enter` 断言回到 `${innerW}×${innerH}`。三段断言均只依赖「单步 ±1」与「索引 -1 循环到链尾」，不假设中间容器层数固定（具体依赖目标 WinForms Button 无子 HWND 且作为交互控件位于链首索引 0；若更换测试目标控件需同步确认该前提）。

脚本中的 `Assert-CompletedWithoutPopup` 统一通过 `Wait-For`（超时约 2 秒）轮询等待历史索引首条 ID 更新、遮罩隐藏、无可见「截图历史」与「钉图 」窗口同时成立，避免固定 `Start-Sleep` 后的瞬时断言竞态。

## 归档 Agent Note

```powershell
# 先把三件套移到 archived/{class}/ 并补 Archived: 行，再追加封存哈希
.\scripts\verify-agent-notes.ps1 -ArchiveWrite
```

## 数据源缓存

```powershell
# 首次运行回填 sha256/size/fetched_at 到 pin JSON（随后以哈希锁定版本）
.\scripts\fetch-sources.ps1 -WritePins

# 只输出预期动作，不下载不写文件
.\scripts\fetch-sources.ps1 -DryRun
```

完整规范见仓库根 [AGENTS.md](../AGENTS.md) 与 [.agents/notes/README.md](../.agents/notes/README.md)。
