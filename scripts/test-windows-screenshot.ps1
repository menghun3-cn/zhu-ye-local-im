param(
    [string]$Executable = "$PSScriptRoot/../build/windows/x64/runner/Release/local_transfer.exe"
)

$ErrorActionPreference = 'Stop'
if (Get-Process local_transfer -ErrorAction SilentlyContinue) {
    throw '请先从托盘退出正在运行的竹叶局域网传输。'
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class ScreenshotDesktop {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int left, top, right, bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern IntPtr LoadCursor(IntPtr instance, IntPtr cursorName);
    [StructLayout(LayoutKind.Sequential)]
    public struct CURSORINFO { public uint cbSize; public uint flags; public IntPtr hCursor; public int x; public int y; }
    [DllImport("user32.dll")] public static extern bool GetCursorInfo(ref CURSORINFO info);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wparam, IntPtr lparam);
    [DllImport("user32.dll")] public static extern int GetWindowLongW(IntPtr window, int index);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder title, int length);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr param);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr param);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr SetFocus(IntPtr window);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    delegate bool EnumProc(IntPtr window, IntPtr param);

    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public MOUSEKEYBD union; }
    [StructLayout(LayoutKind.Explicit, Size=32)] struct MOUSEKEYBD {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT {
        public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr dwExtraInfo;
    }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT {
        public ushort wVk, wScan; public uint dwFlags, time; public UIntPtr dwExtraInfo;
    }
    [DllImport("user32.dll", SetLastError=true)] static extern uint SendInput(uint count, INPUT[] inputs, int cbSize);
    [DllImport("user32.dll")] static extern uint MapVirtualKeyW(uint code, uint mapType);

    static ScreenshotDesktop() {
        if (IntPtr.Size == 8 && Marshal.SizeOf(typeof(INPUT)) != 40)
            throw new Exception("Unexpected INPUT struct size: " + Marshal.SizeOf(typeof(INPUT)));
    }

    static string TitleOf(IntPtr window) {
        var title = new StringBuilder(256);
        GetWindowText(window, title, title.Capacity);
        return title.ToString();
    }

    public static string FindWindowTitle(uint processId, string contains) {
        string found = null;
        EnumWindows((window, param) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == processId && IsWindowVisible(window)) {
                var title = TitleOf(window);
                if (title.IndexOf(contains, StringComparison.Ordinal) >= 0) { found = title; return false; }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    static void SendInputTapCtrl() {
        var down = new INPUT { type = 1 };
        down.union.ki = new KEYBDINPUT { wVk = 0x11 };
        var up = new INPUT { type = 1 };
        up.union.ki = new KEYBDINPUT { wVk = 0x11, dwFlags = 2 };
        SendInput(2, new INPUT[] { down, up }, Marshal.SizeOf(typeof(INPUT)));
    }

    public static bool ForceFocus(IntPtr expected) {
        for (int attempt = 0; attempt < 25; attempt++) {
            if (GetForegroundWindow() == expected) return true;
            SendInputTapCtrl();
            IntPtr foreground = GetForegroundWindow();
            uint ignored;
            uint foregroundThread = GetWindowThreadProcessId(foreground, out ignored);
            uint current = GetCurrentThreadId();
            AttachThreadInput(current, foregroundThread, true);
            ShowWindow(expected, 9);
            BringWindowToTop(expected);
            SetForegroundWindow(expected);
            SetFocus(expected);
            AttachThreadInput(current, foregroundThread, false);
            Thread.Sleep(60);
        }
        return GetForegroundWindow() == expected;
    }

    public static IntPtr FindWindowByRect(uint processId, int left, int top, int right, int bottom, bool topmost) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((window, param) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == processId && IsWindowVisible(window)) {
                Rect r;
                if (GetWindowRect(window, out r) &&
                    r.left == left && r.top == top && r.right == right && r.bottom == bottom) {
                    bool isTop = (GetWindowLongW(window, -20) & 8) != 0;
                    if (isTop == topmost) { found = window; return false; }
                }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static IntPtr FindTitledWindow(uint processId, string prefix) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((window, param) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == processId && IsWindowVisible(window)) {
                var title = TitleOf(window);
                if (title.StartsWith(prefix, StringComparison.Ordinal)) { found = window; return false; }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static IntPtr FindChildByText(IntPtr parent, string text) {
        IntPtr found = IntPtr.Zero;
        EnumChildWindows(parent, (window, param) => {
            if (TitleOf(window) == text) { found = window; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static void Keys(IntPtr expected, params byte[] keys) {
        if (!ForceFocus(expected)) throw new Exception("Target window failed to take foreground focus");
        var inputs = new INPUT[keys.Length * 2];
        for (int index = 0; index < keys.Length; index++) {
            ushort scan = (ushort)MapVirtualKeyW(keys[index], 0);
            inputs[index].type = 1;
            inputs[index].union.ki = new KEYBDINPUT { wVk = keys[index], wScan = scan };
        }
        for (int index = 0; index < keys.Length; index++) {
            byte vk = keys[keys.Length - 1 - index];
            ushort scan = (ushort)MapVirtualKeyW(vk, 0);
            int slot = keys.Length + index;
            inputs[slot].type = 1;
            inputs[slot].union.ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = 2 };
        }
        if (SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT))) != (uint)inputs.Length)
            throw new Exception("SendInput keyboard injection failed");
        Thread.Sleep(100);
    }

    // 用 KEYEVENTF_UNICODE 逐 UTF-16 码元注入字符，直接产生 WM_CHAR，绕过中文输入法拼音候选拦截。
    public static void SendUnicodeText(IntPtr expected, string text) {
        if (!ForceFocus(expected)) throw new Exception("Target window failed to take foreground focus");
        Thread.Sleep(80);
        for (int i = 0; i < text.Length; i++) {
            char ch = text[i];
            var batch = new INPUT[2];
            batch[0].type = 1;
            batch[0].union.ki = new KEYBDINPUT { wVk = 0, wScan = (ushort)ch, dwFlags = 4 };
            batch[1].type = 1;
            batch[1].union.ki = new KEYBDINPUT { wVk = 0, wScan = (ushort)ch, dwFlags = 4 | 2 };
            if (SendInput(2, batch, Marshal.SizeOf(typeof(INPUT))) != 2u)
                throw new Exception("SendInput unicode injection failed");
            Thread.Sleep(18);
        }
        Thread.Sleep(80);
    }

    const uint MOUSE_MOVE = 0x0001, MOUSE_ABSOLUTE = 0x8000, MOUSE_VIRTUALDESK = 0x4000;
    const uint MOUSE_LEFTDOWN = 0x0002, MOUSE_LEFTUP = 0x0004, MOUSE_WHEEL = 0x0800;

    static INPUT MouseInput(int x, int y, uint flags) {
        int vx = GetSystemMetrics(76);
        int vy = GetSystemMetrics(77);
        int vw = GetSystemMetrics(78);
        int vh = GetSystemMetrics(79);
        int nx = (int)Math.Round((x - vx) * 65535.0 / Math.Max(1, vw - 1));
        int ny = (int)Math.Round((y - vy) * 65535.0 / Math.Max(1, vh - 1));
        var input = new INPUT { type = 0 };
        input.union.mi = new MOUSEINPUT {
            dx = nx, dy = ny,
            dwFlags = flags | MOUSE_ABSOLUTE | MOUSE_VIRTUALDESK
        };
        return input;
    }

    static void SendMouse(params INPUT[] inputs) {
        if (SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT))) != (uint)inputs.Length)
            throw new Exception("SendInput mouse injection failed");
    }

    public static void MoveTo(int x, int y) {
        SendMouse(new INPUT[] { MouseInput(x, y, MOUSE_MOVE) });
        Thread.Sleep(40);
    }

    // 光标已在目标点附近时不重复发送 MOUSE_MOVE：避免手动切层级后触发
    // 悬停查询把刚切到的父层重置回最小子组件。点击/按下本身带绝对坐标。
    public static void EnsureCursorAt(int x, int y) {
        var info = new CURSORINFO();
        info.cbSize = (uint)Marshal.SizeOf(typeof(CURSORINFO));
        if (!GetCursorInfo(ref info) || Math.Abs(info.x - x) > 1 || Math.Abs(info.y - y) > 1) {
            MoveTo(x, y);
        }
    }

    public static void WheelAt(IntPtr expected, int x, int y, int delta) {
        if (!ForceFocus(expected)) throw new Exception("Target window failed to take foreground focus");
        EnsureCursorAt(x, y);
        Thread.Sleep(40);
        var input = new INPUT { type = 0 };
        input.union.mi = new MOUSEINPUT { dwFlags = MOUSE_WHEEL, mouseData = unchecked((uint)delta) };
        SendMouse(new INPUT[] { input });
        Thread.Sleep(120);
    }

    public static long CursorHandle() {
        var info = new CURSORINFO();
        info.cbSize = (uint)Marshal.SizeOf(typeof(CURSORINFO));
        if (!GetCursorInfo(ref info)) throw new Exception("GetCursorInfo failed");
        return info.hCursor.ToInt64();
    }

    public static long ClickAtStartingAt(IntPtr expected, int x, int y) {
        if (!ForceFocus(expected)) throw new Exception("Target window failed to take foreground focus");
        EnsureCursorAt(x, y);
        Thread.Sleep(80);
        if (GetForegroundWindow() != expected) throw new Exception("Target lost focus before click");
        long startedAt = System.Diagnostics.Stopwatch.GetTimestamp();
        SendMouse(new INPUT[] { MouseInput(x, y, MOUSE_LEFTDOWN), MouseInput(x, y, MOUSE_LEFTUP) });
        return startedAt;
    }

    public static void ClickAt(IntPtr expected, int x, int y) {
        ClickAtStartingAt(expected, x, y);
        Thread.Sleep(60);
    }

    public static void DoubleClick(IntPtr expected, int x, int y) {
        if (!ForceFocus(expected)) throw new Exception("Target window failed to take foreground focus");
        EnsureCursorAt(x, y);
        Thread.Sleep(100);
        if (GetForegroundWindow() != expected) throw new Exception("Target lost focus before double click");
        SendMouse(new INPUT[] {
            MouseInput(x, y, MOUSE_LEFTDOWN), MouseInput(x, y, MOUSE_LEFTUP),
            MouseInput(x, y, MOUSE_LEFTDOWN), MouseInput(x, y, MOUSE_LEFTUP)
        });
        Thread.Sleep(150);
    }

    public static void Drag(IntPtr expected, int x, int y, int dx, int dy) {
        if (!ForceFocus(expected)) throw new Exception("Target window failed to take foreground focus");
        MoveTo(x, y);
        Thread.Sleep(140);
        if (GetForegroundWindow() != expected) throw new Exception("Target lost focus before drag");
        SendMouse(new INPUT[] { MouseInput(x, y, MOUSE_LEFTDOWN) });
        Thread.Sleep(90);
        for (int step = 1; step <= 10; step++) {
            SendMouse(new INPUT[] { MouseInput(x + dx * step / 10, y + dy * step / 10, MOUSE_MOVE) });
            Thread.Sleep(25);
        }
        Thread.Sleep(50);
        SendMouse(new INPUT[] { MouseInput(x + dx, y + dy, MOUSE_LEFTUP) });
        Thread.Sleep(150);
    }
}
'@

$script:app = $null
function Wait-For($label, [scriptblock]$ready, [int]$TimeoutSeconds = 15) {
    $timeout = [Diagnostics.Stopwatch]::StartNew()
    do {
        [Windows.Forms.Application]::DoEvents()
        if ($script:app.HasExited) { throw "主进程提前退出：$label" }
        if (& $ready) { return }
        Start-Sleep -Milliseconds 50
    } while ($timeout.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    throw "等待超时：$label"
}

function Open-Overlay {
    $targetHwnd = $script:targetHwnd
    [void][ScreenshotDesktop]::ForceFocus($targetHwnd)
    Start-Sleep -Milliseconds 120
    [ScreenshotDesktop]::Keys($targetHwnd, 0x11, 0x10, 0x41)
    $script:overlayHwnd = [IntPtr]::Zero
    Wait-For 'Ctrl+Shift+A 置顶遮罩' {
        $script:overlayHwnd = [ScreenshotDesktop]::FindWindowByRect($script:app.Id, $screen.left, $screen.top, $screen.right, $screen.bottom, $true)
        $script:overlayHwnd -ne [IntPtr]::Zero
    }
    if (![ScreenshotDesktop]::ForceFocus($script:overlayHwnd)) { throw '遮罩未能获得焦点' }
    Start-Sleep -Milliseconds 450
    return $script:overlayHwnd
}

function Close-HistoryIfOpen {
    $historyWindow = [ScreenshotDesktop]::FindTitledWindow($script:app.Id, '截图历史')
    if ($historyWindow -ne [IntPtr]::Zero) {
        [void][ScreenshotDesktop]::PostMessage($historyWindow, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
        Wait-For '历史窗口关闭' {
            $h = [ScreenshotDesktop]::FindTitledWindow($script:app.Id, '截图历史')
            $h -eq [IntPtr]::Zero -or ![ScreenshotDesktop]::IsWindowVisible($h)
        }
    }
}

function Check-TargetPixels($image, $width, $height, $label, [bool]$allowRed = $false) {
    try {
        if ($image.Width -ne $width -or $image.Height -ne $height) {
            throw "$label 尺寸错误：期望 $width×$height，实际 $($image.Width)×$($image.Height)"
        }
        $expected = [Drawing.Color]::FromArgb(42, 139, 102)
        $points = @(@(12, 12), @([int]($width - 12), 12), @([int]($width - 12), [int]($height - 12)))
        foreach ($point in $points) {
            $pixel = $image.GetPixel($point[0], $point[1])
            if ([Math]::Abs($pixel.R - $expected.R) -gt 3 -or
                [Math]::Abs($pixel.G - $expected.G) -gt 3 -or
                [Math]::Abs($pixel.B - $expected.B) -gt 3) {
                throw "$label 底色校验失败 ($($point[0]),$($point[1]))=$($pixel.R),$($pixel.G),$($pixel.B)"
            }
        }
        if ($allowRed) {
            $redCount = 0
            for ($x = 30; $x -lt ($width - 30); $x += 3) {
                for ($y = [int]($height / 2) - 20; $y -le [int]($height / 2) + 20; $y += 2) {
                    $c = $image.GetPixel($x, $y)
                    if ($c.R -gt 200 -and $c.G -lt 100 -and $c.B -lt 100) { $redCount++ }
                }
            }
            if ($redCount -lt 20) { throw "$label 未找到合成的红色箭头标注像素（仅 $redCount 个）" }
        }
    } finally { $image.Dispose() }
}

function Count-RedPixelsInBox($image, $x0, $y0, $x1, $y1) {
    $count = 0
    for ($x = [Math]::Max(0, $x0); $x -lt [Math]::Min($image.Width, $x1); $x += 1) {
        for ($y = [Math]::Max(0, $y0); $y -lt [Math]::Min($image.Height, $y1); $y += 1) {
            $c = $image.GetPixel($x, $y)
            if ($c.R -gt 200 -and $c.G -lt 110 -and $c.B -lt 110) { $count++ }
        }
    }
    return $count
}

function Assert-TextPixelPlacement($image, $width, $height, $oldBox, $newBox, $label) {
    try {
        if ($image.Width -ne $width -or $image.Height -ne $height) {
            throw "$label 尺寸错误：期望 $width×$height，实际 $($image.Width)×$($image.Height)"
        }
        $newRed = Count-RedPixelsInBox $image $newBox[0] $newBox[1] $newBox[2] $newBox[3]
        $oldRed = Count-RedPixelsInBox $image $oldBox[0] $oldBox[1] $oldBox[2] $oldBox[3]
        if ($newRed -lt 15) { throw "$label 新位置未发现足够的红色文字像素（仅 $newRed 个），文字可能未随拖动位移或未提交" }
        if ($oldRed -gt 2) { throw "$label 旧位置仍残留 $oldRed 个红色文字像素，文字拖动未移动原标注" }
    } finally { $image.Dispose() }
}

function Assert-NoRedAnnotation($image, $width, $height, $label) {
    try {
        if ($image.Width -ne $width -or $image.Height -ne $height) {
            throw "$label 尺寸错误：期望 $width×$height，实际 $($image.Width)×$($image.Height)"
        }
        $redCount = 0
        for ($x = 30; $x -lt ($width - 30); $x += 3) {
            for ($y = 30; $y -lt ($height - 30); $y += 2) {
                $c = $image.GetPixel($x, $y)
                if ($c.R -gt 200 -and $c.G -lt 100 -and $c.B -lt 100) { $redCount++ }
            }
        }
        if ($redCount -ne 0) { throw "$label 仍残留 $($redCount) 个红色标注像素，Ctrl+Z 撤销未生效" }
    } finally { $image.Dispose() }
}

function Get-LatestEntry {
    $parsed = Get-Content -Raw -LiteralPath "$data/screenshots/index.json" | ConvertFrom-Json
    if ($parsed -is [System.Array]) { return $parsed[0] }
    return $parsed
}

$script:prevHistoryId = $null
function Get-HistoryTopId {
    $file = "$data/screenshots/index.json"
    if (!(Test-Path -LiteralPath $file)) { return $null }
    try {
        return (Get-LatestEntry).id
    } catch {
        return $null
    }
}

# 完成截图后只写剪贴板与历史，不弹截图历史窗也不创建钉图；轮询至历史落盘、遮罩隐藏且无多余窗口收敛。
function Assert-CompletedWithoutPopup([string]$label) {
    # 用 Wait-For（超时约 2 秒）轮询收敛条件，消除固定 Start-Sleep 后一次性断言的时序竞态。
    # 文字标注输入框是遮罩 HWND 内非模态内联 Flutter widget，随遮罩隐藏一并撤下，无需按窗口标题查找。
    Wait-For "$label 完成落盘并隐藏遮罩" -TimeoutSeconds 2 -ready {
        $topId = Get-HistoryTopId
        $historyHwnd = [ScreenshotDesktop]::FindTitledWindow($app.Id, '截图历史')
        $pinHwnd = [ScreenshotDesktop]::FindTitledWindow($app.Id, '钉图 ')
        $null -ne $topId -and $topId -ne $script:prevHistoryId -and
            -not [ScreenshotDesktop]::IsWindowVisible($script:overlayHwnd) -and
            $historyHwnd -eq [IntPtr]::Zero -and
            $pinHwnd -eq [IntPtr]::Zero
    }
    $script:prevHistoryId = Get-HistoryTopId
}

# 读真实 Win32 光标句柄：IDC_CROSS=32515（十字准星），IDC_SIZEALL=32646（四向十字箭头）。
$script:cursorCross = [ScreenshotDesktop]::LoadCursor([IntPtr]::Zero, [IntPtr]32515).ToInt64()
$script:cursorSizeAll = [ScreenshotDesktop]::LoadCursor([IntPtr]::Zero, [IntPtr]32646).ToInt64()
function Assert-CursorAt([int]$x, [int]$y, [long]$expected, [string]$label) {
    $deadline = [DateTime]::Now.AddSeconds(3)
    $actual = 0L
    do {
        [ScreenshotDesktop]::MoveTo($x + 1, $y)
        [ScreenshotDesktop]::MoveTo($x, $y)
        Start-Sleep -Milliseconds 80
        $actual = [ScreenshotDesktop]::CursorHandle()
        if ($actual -eq $expected) { return }
    } while ([DateTime]::Now -lt $deadline)
    throw "$label 光标校验失败：期望句柄 $expected，实际 $actual"
}

$path = (Resolve-Path -LiteralPath $Executable).Path
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ("local-transfer-capture-" + [guid]::NewGuid())
$data = Join-Path $testRoot 'LocalTransfer'
$start = [Diagnostics.ProcessStartInfo]::new($path)
$start.UseShellExecute = $false
$start.WorkingDirectory = Split-Path $path
$start.EnvironmentVariables['APPDATA'] = $testRoot
$previousDpi = [ScreenshotDesktop]::SetThreadDpiAwarenessContext([IntPtr](-4))
$screen = [ScreenshotDesktop+Rect]::new()
$screen.left = [ScreenshotDesktop]::GetSystemMetrics(76)
$screen.top = [ScreenshotDesktop]::GetSystemMetrics(77)
$screen.right = $screen.left + [ScreenshotDesktop]::GetSystemMetrics(78)
$screen.bottom = $screen.top + [ScreenshotDesktop]::GetSystemMetrics(79)
$originalCursor = [Windows.Forms.Cursor]::Position

# 独立 powershell -STA 子进程运行测试目标窗口，保证独立消息循环与跨进程 UIA 响应。
$targetScript = Join-Path ([IO.Path]::GetTempPath()) ("lt-target-" + [guid]::NewGuid() + ".ps1")
$testSucceeded = $false
$targetCode = @"
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TargetDpi {
    [DllImport("user32.dll")] public static extern IntPtr SetProcessDpiAwarenessContext(IntPtr ctx);
}
'@
[void][TargetDpi]::SetProcessDpiAwarenessContext([IntPtr](-4))
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
`$form = [Windows.Forms.Form]::new()
`$form.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
`$form.FormBorderStyle = 'None'
`$form.StartPosition = 'Manual'
`$form.Bounds = [Drawing.Rectangle]::new(80, 80, 1100, 800)
`$form.BackColor = [Drawing.Color]::FromArgb(42, 139, 102)
`$form.TopMost = `$true
`$button = [Windows.Forms.Button]::new()
`$button.Bounds = [Drawing.Rectangle]::new(60, 60, 220, 80)
`$button.Text = 'AutoRegionTarget'
`$form.Controls.Add(`$button)
`$panel = [Windows.Forms.Panel]::new()
`$panel.Bounds = [Drawing.Rectangle]::new(690, 40, 370, 200)
`$panel.BackColor = [Drawing.Color]::FromArgb(52, 149, 112)
`$form.Controls.Add(`$panel)
`$group = [Windows.Forms.GroupBox]::new()
`$group.Bounds = [Drawing.Rectangle]::new(20, 20, 300, 155)
`$group.Text = 'NestedGroup'
`$panel.Controls.Add(`$group)
`$inner = [Windows.Forms.Button]::new()
`$inner.Bounds = [Drawing.Rectangle]::new(24, 38, 112, 44)
`$inner.Text = 'NestedInner'
`$group.Controls.Add(`$inner)
`$form.Add_Shown({ `$form.Activate() })
[Windows.Forms.Application]::Run(`$form)
"@
$targetProc = $null

try {
    $targetCode | Out-File -LiteralPath $targetScript -Encoding ascii
    $targetProc = Start-Process powershell -ArgumentList '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', $targetScript -PassThru
    $script:targetHwnd = [IntPtr]::Zero
    $deadline = [DateTime]::Now.AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 150
        $targetProc.Refresh()
        $script:targetHwnd = $targetProc.MainWindowHandle
    } while ($script:targetHwnd -eq [IntPtr]::Zero -and [DateTime]::Now -lt $deadline)
    if ($script:targetHwnd -eq [IntPtr]::Zero) { throw '独立测试窗口未创建成功' }
    Start-Sleep -Milliseconds 400
    $formRect = [ScreenshotDesktop+Rect]::new()
    [void][ScreenshotDesktop]::GetWindowRect($script:targetHwnd, [ref]$formRect)
    $buttonHwnd = [ScreenshotDesktop]::FindChildByText($script:targetHwnd, 'AutoRegionTarget')
    if ($buttonHwnd -eq [IntPtr]::Zero) { throw '测试目标按钮窗口未找到' }
    $buttonRect = [ScreenshotDesktop+Rect]::new()
    [void][ScreenshotDesktop]::GetWindowRect($buttonHwnd, [ref]$buttonRect)
    $childLeft = $buttonRect.left
    $childTop = $buttonRect.top
    $buttonWidth = $buttonRect.right - $buttonRect.left
    $buttonHeight = $buttonRect.bottom - $buttonRect.top
    Write-Host "测试窗口 ($($formRect.left),$($formRect.top)) $($formRect.right - $formRect.left)×$($formRect.bottom - $formRect.top)，按钮 ($childLeft,$childTop) ${buttonWidth}×${buttonHeight}"

    $innerButtonHwnd = [ScreenshotDesktop]::FindChildByText($script:targetHwnd, 'NestedInner')
    $groupHwnd = [ScreenshotDesktop]::FindChildByText($script:targetHwnd, 'NestedGroup')
    if ($innerButtonHwnd -eq [IntPtr]::Zero -or $groupHwnd -eq [IntPtr]::Zero) { throw '嵌套测试控件未找到' }
    $innerRect = [ScreenshotDesktop+Rect]::new()
    $groupRect = [ScreenshotDesktop+Rect]::new()
    [void][ScreenshotDesktop]::GetWindowRect($innerButtonHwnd, [ref]$innerRect)
    [void][ScreenshotDesktop]::GetWindowRect($groupHwnd, [ref]$groupRect)
    $innerW = $innerRect.right - $innerRect.left
    $innerH = $innerRect.bottom - $innerRect.top
    $groupW = $groupRect.right - $groupRect.left
    $groupH = $groupRect.bottom - $groupRect.top
    $innerCx = $innerRect.left + [int]($innerW / 2)
    $innerCy = $innerRect.top + [int]($innerH / 2)
    # 面板外框在屏幕上的矩形（由 Form 外框 + 面板相对偏移精确求得，避开 UIA GroupBox 文本头内缩差异）。
    $panelLeft = $formRect.left + 690
    $panelTop = $formRect.top + 40

    $app = [Diagnostics.Process]::Start($start)
    $script:app = $app
    Wait-For '主窗口' { $null -ne [ScreenshotDesktop]::FindWindowTitle($app.Id, '局域网传输') }
    Start-Sleep -Milliseconds 1300
    [void][ScreenshotDesktop]::ForceFocus($script:targetHwnd)
    Start-Sleep -Milliseconds 300

    # 场景 1：默认悬停自动识别组件边界 -> 单击锁定 -> Enter 完成，PNG 尺寸恰好是该按钮物理尺寸。
    $overlay = Open-Overlay
    $sequence = [ScreenshotDesktop]::GetClipboardSequenceNumber()
    [ScreenshotDesktop]::MoveTo($childLeft + 90, $childTop + 40)
    Start-Sleep -Milliseconds 450
    Assert-CursorAt ($childLeft + 90) ($childTop + 40) $script:cursorCross '场景1 未锁定候选框'
    [ScreenshotDesktop]::ClickAt($overlay, $childLeft + 90, $childTop + 40)
    Start-Sleep -Milliseconds 250
    Assert-CursorAt ($childLeft + 90) ($childTop + 40) $script:cursorSizeAll '场景1 锁定候选框'
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Assert-CompletedWithoutPopup '场景1 Enter 完成'
    Start-Sleep -Milliseconds 300
    $entry1 = Get-LatestEntry
    $png1 = [Drawing.Image]::FromFile("$data/screenshots/$($entry1.file)")
    try {
        if ($png1.Width -ne $buttonWidth -or $png1.Height -ne $buttonHeight) {
            throw "场景1-按钮自动识别尺寸错误：期望 ${buttonWidth}×${buttonHeight}，实际 $($png1.Width)×$($png1.Height)"
        }
    } finally { $png1.Dispose() }
    $clip1 = [Windows.Forms.Clipboard]::GetImage()
    if ($null -eq $clip1 -or $clip1.Width -ne $buttonWidth -or $clip1.Height -ne $buttonHeight) {
        throw "场景1剪贴板图片尺寸不是按钮大小 ($buttonWidth×$buttonHeight)"
    }
    $clip1.Dispose()
    if ($sequence -eq [ScreenshotDesktop]::GetClipboardSequenceNumber()) { throw '场景1剪贴板未更新' }
    Write-Host "PASS 场景1 悬停自动识别按钮组件 $($buttonWidth)×$($buttonHeight)，候选十字准星→锁定十字箭头，Enter 完成且不弹历史窗"

    # 场景 2：手动框选 320×210 -> 框内画红色箭头 -> 双击选框完成。
    $overlay = Open-Overlay
    $seq2 = [ScreenshotDesktop]::GetClipboardSequenceNumber()
    $rx = 420; $ry = 380; $rw = 320; $rh = 210
    [ScreenshotDesktop]::Drag($overlay, $rx, $ry, $rw, $rh)
    [ScreenshotDesktop]::Keys($overlay, 0x41)
    [ScreenshotDesktop]::Drag($overlay, $rx + 40, $ry + 105, 230, 0)
    Assert-CursorAt ($rx + 160) ($ry + 150) $script:cursorCross '场景2 标注工具激活'
    # 再按一次 A 退出标注工具，光标恢复四向十字箭头；双击内部完成（含标注像素）。
    [ScreenshotDesktop]::Keys($overlay, 0x41)
    Assert-CursorAt ($rx + 160) ($ry + 150) $script:cursorSizeAll '场景2 退出标注恢复'
    [ScreenshotDesktop]::DoubleClick($overlay, $rx + [int]($rw / 2), $ry + 165)
    Assert-CompletedWithoutPopup '场景2 双击完成'
    Start-Sleep -Milliseconds 300
    $entry2 = Get-LatestEntry
    Check-TargetPixels ([Drawing.Image]::FromFile("$data/screenshots/$($entry2.file)")) $rw $rh '场景2-PNG箭头标注' $true
    Check-TargetPixels ([Windows.Forms.Clipboard]::GetImage()) $rw $rh '场景2-剪贴板箭头标注' $true
    if ($seq2 -eq [ScreenshotDesktop]::GetClipboardSequenceNumber()) { throw '场景2剪贴板未更新' }
    Write-Host "PASS 场景2 画箭头后双击选框完成（${rw}×${rh} 标注合成进 PNG 与剪贴板，不弹历史窗也不弹钉图）"

    # 场景 3：手动框选 280×190 -> Ctrl+Enter 钉图 -> 原位原尺寸 + 蓝色边框 + Esc 关闭。
    $overlay = Open-Overlay
    $px = 340; $py = 300; $pw = 280; $ph = 190
    [ScreenshotDesktop]::Drag($overlay, $px, $py, $pw, $ph)
    [ScreenshotDesktop]::Keys($overlay, 0x11, 0x0D)
    $script:pinHwnd = [IntPtr]::Zero
    Wait-For 'Ctrl+Enter 创建钉图窗口' {
        $script:pinHwnd = [ScreenshotDesktop]::FindTitledWindow($app.Id, '钉图 ')
        $script:pinHwnd -ne [IntPtr]::Zero
    }
    Wait-For '钉图记录落盘' { Test-Path -LiteralPath "$data/pins/pins.json" } -TimeoutSeconds 3
    $pin = $script:pinHwnd
    if (![ScreenshotDesktop]::ForceFocus($pin)) { throw '钉图未获得焦点' }
    Start-Sleep -Milliseconds 200
    $frame = [ScreenshotDesktop+Rect]::new()
    $client = [ScreenshotDesktop+Rect]::new()
    [void][ScreenshotDesktop]::GetWindowRect($pin, [ref]$frame)
    [void][ScreenshotDesktop]::GetClientRect($pin, [ref]$client)
    if ($frame.left -ne $px -or $frame.top -ne $py -or
        $client.right -ne $pw -or $client.bottom -ne $ph) {
        throw "钉图原位原尺寸校验失败：期望 ($px,$py) ${pw}×${ph}，实际 ($($frame.left),$($frame.top)) $($client.right)×$($client.bottom)"
    }
    # GWL_EXSTYLE (-20) 的 WS_EX_TOPMOST (0x8)：验证 setBounds 后确实保留了置顶。
    if (([ScreenshotDesktop]::GetWindowLongW($pin, -20) -band 0x8) -eq 0) {
        throw '钉图缺少 WS_EX_TOPMOST 置顶标志（可能被 setBounds 的 HWND_TOP 清除）'
    }
    $bmp = [Drawing.Bitmap]::new($pw, $ph)
    try {
        $g = [Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($frame.left, $frame.top, 0, 0, $bmp.Size) } finally { $g.Dispose() }
        $midY = [int]($ph / 2)
        foreach ($pt in @(@(2, $midY), @([int]($pw / 2), 2))) {
            $c = $bmp.GetPixel($pt[0], $pt[1])
            if ($c.B -lt 180 -or ($c.B - $c.R) -lt 80) {
                throw "钉图蓝色识别边框缺失 ($($pt[0]),$($pt[1]))=$($c.R),$($c.G),$($c.B)"
            }
        }
        $inside = $bmp.GetPixel(12, [int]($ph / 2))
        if ([Math]::Abs($inside.G - 139) -gt 4) { throw "钉图内部像素不是原截图绿色：$($inside.R),$($inside.G),$($inside.B)" }
    } finally { $bmp.Dispose() }
    [ScreenshotDesktop]::Keys($pin, 0x1B)
    Wait-For 'Esc 关闭钉图窗口' { -not [ScreenshotDesktop]::IsWindow($pin) -or ![ScreenshotDesktop]::IsWindowVisible($pin) }
    Wait-For '钉图关闭后 pins.json 移除记录' {
        $pinsLeft = Get-Content -Raw -LiteralPath "$data/pins/pins.json" | ConvertFrom-Json
        @($pinsLeft).Count -eq 0
    } -TimeoutSeconds 3
    Write-Host "PASS 场景3 Ctrl+Enter 钉图原位 ${pw}×${ph} + 蓝色识别边框 + Esc 关闭"

    # 场景 4：再钉一张并用 Alt+F4 关闭，随后 Esc 取消遮罩，验证常驻遮罩多次复用与主进程稳定。
    $overlay = Open-Overlay
    [ScreenshotDesktop]::Drag($overlay, 600, 520, 200, 140)
    [ScreenshotDesktop]::Keys($overlay, 0x11, 0x0D)
    $script:pin2 = [IntPtr]::Zero
    Wait-For '第二次 Ctrl+Enter 创建钉图窗口' {
        $script:pin2 = [ScreenshotDesktop]::FindTitledWindow($app.Id, '钉图 ')
        $script:pin2 -ne [IntPtr]::Zero
    }
    $pin2 = $script:pin2
    [ScreenshotDesktop]::Keys($pin2, 0x12, 0x73)
    Wait-For 'Alt+F4 关闭钉图窗口' { -not [ScreenshotDesktop]::IsWindow($pin2) -or ![ScreenshotDesktop]::IsWindowVisible($pin2) }
    $historyParsed = Get-Content -Raw -LiteralPath "$data/screenshots/index.json" | ConvertFrom-Json
    $historyCount = @($historyParsed).Count
    if ($historyCount -lt 4) { throw "截图历史数量错误：$historyCount" }

    $overlay = Open-Overlay
    [ScreenshotDesktop]::Keys($overlay, 0x1B)
    Wait-For 'Esc 取消遮罩' { -not [ScreenshotDesktop]::IsWindowVisible($overlay) }
    if ($app.HasExited) { throw '取消截图后主进程退出' }
    Write-Host 'PASS 场景4 Alt+F4 关闭钉图、Esc 取消遮罩、常驻遮罩多次复用且主进程存活'

    # 场景 5：连续 8 次「唤起 → 框选 → Ctrl+Enter 钉图 → Esc 关闭」压力循环，
    # 回归验证子引擎冷启动探活竞态、钉图标题及时设置、常驻遮罩复用稳定性。
    for ($iter = 1; $iter -le 8; $iter++) {
        $overlay = Open-Overlay
        $lx = 360 + $iter * 8; $ly = 310
        [ScreenshotDesktop]::Drag($overlay, $lx, $ly, 180, 120)
        [ScreenshotDesktop]::Keys($overlay, 0x11, 0x0D)
        $script:loopPin = [IntPtr]::Zero
        Wait-For "压力循环第 $iter 次 Ctrl+Enter 创建钉图" {
            $script:loopPin = [ScreenshotDesktop]::FindTitledWindow($app.Id, '钉图 ')
            $script:loopPin -ne [IntPtr]::Zero
        }
        $pinHwndLoop = $script:loopPin
        Start-Sleep -Milliseconds 250
        $lf = [ScreenshotDesktop+Rect]::new()
        $lc = [ScreenshotDesktop+Rect]::new()
        [void][ScreenshotDesktop]::GetWindowRect($pinHwndLoop, [ref]$lf)
        [void][ScreenshotDesktop]::GetClientRect($pinHwndLoop, [ref]$lc)
        if ($lf.left -ne $lx -or $lf.top -ne $ly -or $lc.right -ne 180 -or $lc.bottom -ne 120) {
            throw "压力循环第 $iter 次钉图尺寸/位置错误：($($lf.left),$($lf.top)) $($lc.right)×$($lc.bottom)"
        }
        if (([ScreenshotDesktop]::GetWindowLongW($pinHwndLoop, -20) -band 0x8) -eq 0) {
            throw "压力循环第 $iter 次钉图丢失置顶标志"
        }
        [ScreenshotDesktop]::Keys($pinHwndLoop, 0x1B)
        Wait-For "压力循环第 $iter 次 Esc 关闭钉图" {
            -not [ScreenshotDesktop]::IsWindow($pinHwndLoop) -or ![ScreenshotDesktop]::IsWindowVisible($pinHwndLoop)
        }
        Start-Sleep -Milliseconds 200
    }
    Wait-For '压力循环后钉图记录全部移除' {
        $finalPins = Get-Content -Raw -LiteralPath "$data/pins/pins.json" | ConvertFrom-Json
        @($finalPins).Count -eq 0
    } -TimeoutSeconds 3
    if ($app.HasExited) { throw '压力循环后主进程退出' }
    Write-Host 'PASS 场景5 连续 8 次钉图原位原尺寸 + 置顶 + Esc 关闭压力循环全部成功'

    # 场景 5b：真实鼠标点击工具栏「钉图」按钮，测量从点击到原像素钉图上屏的耗时。
    # 原生 Win32 钉图直出内存像素，不等待写盘/剪贴板 PNG 编码/子引擎冷启动。
    $overlay = Open-Overlay
    $bx = 460; $by = 380; $bw = 260; $bh = 170
    [ScreenshotDesktop]::Drag($overlay, $bx, $by, $bw, $bh)
    # 以下尺寸是 Flutter 逻辑像素；坐标注入的是物理像素，按窗口 DPI 换算。
    # 锁定选框使用完整工具栏，宽约 577lp。「钉图」按钮中心相对工具栏
    # 左缘约 510lp；工具栏在选框下方 8lp 处，按钮中心距工具栏顶 20lp。
    $dpr = [ScreenshotDesktop]::GetDpiForWindow($overlay) / 96.0
    $toolbarLeftPhysical = $bx + $bw / 2.0 - 577 * $dpr / 2.0
    $clickX = [int][Math]::Round($toolbarLeftPhysical + 510 * $dpr)
    $clickY = [int][Math]::Round($by + $bh + (8 + 20) * $dpr)
    $script:buttonPin = [IntPtr]::Zero
    $clickStartedAt = [ScreenshotDesktop]::ClickAtStartingAt($overlay, $clickX, $clickY)
    Wait-For '点击钉图按钮出现原生钉图' {
        $script:buttonPin = [ScreenshotDesktop]::FindTitledWindow($app.Id, '钉图 ')
        $script:buttonPin -ne [IntPtr]::Zero
    }
    $pinElapsed = ([Diagnostics.Stopwatch]::GetTimestamp() - $clickStartedAt) *
        1000.0 / [Diagnostics.Stopwatch]::Frequency
    $buttonPinHwnd = $script:buttonPin
    $bFrame = [ScreenshotDesktop+Rect]::new()
    $bClient = [ScreenshotDesktop+Rect]::new()
    [void][ScreenshotDesktop]::GetWindowRect($buttonPinHwnd, [ref]$bFrame)
    [void][ScreenshotDesktop]::GetClientRect($buttonPinHwnd, [ref]$bClient)
    if ($bFrame.left -ne $bx -or $bFrame.top -ne $by -or
        $bClient.right -ne $bw -or $bClient.bottom -ne $bh) {
        throw "点击钉图按钮后原位原尺寸校验失败：期望 ($bx,$by) ${bw}×${bh}，实际 ($($bFrame.left),$($bFrame.top)) $($bClient.right)×$($bClient.bottom)"
    }
    if ($pinElapsed -gt 400) {
        throw "点击钉图按钮到原像素上屏耗时过长：$([Math]::Round($pinElapsed)) ms（目标毫秒级）"
    }
    Write-Host ("PASS 场景5b 点击钉图按钮到原像素上屏 {0} ms（原位 {1}×{2}）" -f [Math]::Round($pinElapsed), $bw, $bh)
    [ScreenshotDesktop]::Keys($buttonPinHwnd, 0x1B)
    Wait-For '场景5b Esc 关闭钉图' {
        -not [ScreenshotDesktop]::IsWindow($buttonPinHwnd) -or ![ScreenshotDesktop]::IsWindowVisible($buttonPinHwnd)
    }
    Wait-For '场景5b 关闭后钉图记录移除' {
        $pinsAfterButton = Get-Content -Raw -LiteralPath "$data/pins/pins.json" | ConvertFrom-Json
        @($pinsAfterButton).Count -eq 0
    } -TimeoutSeconds 3

    # 场景 6：锁定选框 → 按 A 画箭头 → 按 Ctrl+Z 撤销 → Enter 完成。
    # 验证原生拦截键表在锁定选框时立即包含 ctrl+z（修饰键在松开时序上不丢撤销），
    # 且撤销后像素中不再有任何红色箭头。
    $overlay = Open-Overlay
    $ux = 380; $uy = 320; $uw = 300; $uh = 200
    [ScreenshotDesktop]::Drag($overlay, $ux, $uy, $uw, $uh)
    [ScreenshotDesktop]::Keys($overlay, 0x41)
    [ScreenshotDesktop]::Drag($overlay, $ux + 40, $uy + 100, 210, 0)
    [ScreenshotDesktop]::Keys($overlay, 0x11, 0x5A)
    Start-Sleep -Milliseconds 250
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Assert-CompletedWithoutPopup '场景6 Ctrl+Z 撤销后完成'
    Start-Sleep -Milliseconds 300
    $entry6 = Get-LatestEntry
    Assert-NoRedAnnotation ([Drawing.Image]::FromFile("$data/screenshots/$($entry6.file)")) $uw $uh '场景6-PNG'
    Assert-NoRedAnnotation ([Windows.Forms.Clipboard]::GetImage()) $uw $uh '场景6-剪贴板'
    Write-Host 'PASS 场景6 锁定选框后 Ctrl+Z 原生撤销箭头标注并正常完成'

    # 场景 7：文字工具内联原位输入（无弹框）：
    # 1) 文字工具 T 下单击（双击的第一击）即在空白处原位打开内联输入框，T 下双击空白不会完成截图；未提交时按一次 Esc 只退出内联输入，遮罩仍可见；
    # 2) 按 Esc 退出内联后再次单击选框空白原位打开内联输入框，用 KEYEVENTF_UNICODE 输入 Unicode 文本 "qabt"（绕过中文输入法拼音拦截；双击已有文字才是原位二次编辑），
    #    Enter 提交后内联框关闭、遮罩仍可见、不写剪贴板、不弹历史窗；
    # 3) 焦点归还根节点后，再按一次 Esc 立即关闭遮罩（证明内联已提交退出，且连续 Esc 不被窗口期吞掉）。
    $overlay = Open-Overlay
    $tx = 420; $ty = 380; $tw = 320; $th = 210
    [ScreenshotDesktop]::Drag($overlay, $tx, $ty, $tw, $th)
    [ScreenshotDesktop]::Keys($overlay, 0x54)
    Start-Sleep -Milliseconds 150
    Assert-CursorAt ($tx + 120) ($ty + 90) $script:cursorCross '场景7 文字工具十字光标'
    [ScreenshotDesktop]::DoubleClick($overlay, $tx + 200, $ty + 150)
    Start-Sleep -Milliseconds 250
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) { throw '场景7 T 工具下双击空白不应关闭遮罩' }
    [ScreenshotDesktop]::Keys($overlay, 0x1B)
    Start-Sleep -Milliseconds 250
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) { throw '场景7 输入中第一次 Esc 只应退出内联输入而不关闭遮罩' }

    [ScreenshotDesktop]::ClickAt($overlay, $tx + 120, $ty + 90)
    Start-Sleep -Milliseconds 220
    $seqBeforeText = [ScreenshotDesktop]::GetClipboardSequenceNumber()
    [ScreenshotDesktop]::SendUnicodeText($overlay, 'qabt')
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Start-Sleep -Milliseconds 500
    if ([ScreenshotDesktop]::FindTitledWindow($app.Id, '截图历史') -ne [IntPtr]::Zero) {
        throw '场景7 内联文字 Enter 被遮罩误当作完成截图，弹出了历史窗口'
    }
    if ([ScreenshotDesktop]::GetClipboardSequenceNumber() -ne $seqBeforeText) {
        throw '场景7 内联文字输入触发了截图写剪贴板'
    }
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) {
        throw '场景7 内联文字输入期间遮罩提前隐藏'
    }
    [ScreenshotDesktop]::Keys($overlay, 0x1B)
    Wait-For '场景7 内联文字提交后一次 Esc 直接关闭遮罩' { -not [ScreenshotDesktop]::IsWindowVisible($overlay) }
    Write-Host 'PASS 场景7 内联原位文字输入：T 下单击（双击第一击）打开内联输入框且双击空白不完成截图、输入中首次 Esc 仅退出输入、输入 Unicode 文本 qabt 按 Enter 提交后一次 Esc 关闭遮罩'

    # 场景 8：光标悬浮层不能挡住拖拽平移；平移后选框宽高不变、正常完成。
    $overlay = Open-Overlay
    $mx = 350; $my = 300; $mw = 320; $mh = 210
    [ScreenshotDesktop]::Drag($overlay, $mx, $my, $mw, $mh)
    Assert-CursorAt ($mx + 160) ($my + 105) $script:cursorSizeAll '场景8 锁定框内'
    [ScreenshotDesktop]::Drag($overlay, $mx + 120, $my + 90, 80, 50)
    Start-Sleep -Milliseconds 200
    Assert-CursorAt ($mx + 200) ($my + 155) $script:cursorSizeAll '场景8 平移后框内'
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Assert-CompletedWithoutPopup '场景8 平移后完成'
    $entry8 = Get-LatestEntry
    if ($entry8.w -ne $mw -or $entry8.h -ne $mh) {
        throw "场景8 平移后截图尺寸改变：期望 ${mw}×${mh}，实际 $($entry8.w)×$($entry8.h)"
    }
    Write-Host 'PASS 场景8 锁定选框内十字箭头光标层不拦截拖拽平移，平移后尺寸保持且正常完成'

    # 场景 9：通过 PostMessage 投递 wParam=VK_PROCESSKEY(229)、lParam 携带扫描码 A=0x1E 的
    # WM_KEYDOWN 消息，使其经过应用原生消息循环（main.cpp 在 TranslateMessage 前调用
    # HandleBeforeTranslate）与 ImmGetCompositionStringW(GCS_COMPSTR) 组合串检查：
    # 无拼音组合串时 ResolveEffectiveVk 从扫描码还原物理键并触发标注开关；
    # 有组合串时交还输入法（本场景投递的是合成消息，不模拟真实搜狗候选框）。
    # 锁定选框内光标（四向箭头）→ 投递 VK_PROCESSKEY(A) → 箭头工具激活（十字准星）
    # → 再投递一次 → 退出箭头工具（恢复四向十字箭头）→ Esc 取消遮罩。
    $overlay = Open-Overlay
    $vx = 360; $vy = 300; $vw = 300; $vh = 200
    [ScreenshotDesktop]::Drag($overlay, $vx, $vy, $vw, $vh)
    Assert-CursorAt ($vx + 150) ($vy + 100) $script:cursorSizeAll '场景9 初始锁定框内'
    $vkProcessKey = [IntPtr]229
    $scanCodeA = [IntPtr](0x1E -shl 16)
    [void][ScreenshotDesktop]::PostMessage($overlay, 0x0100, $vkProcessKey, $scanCodeA)
    Assert-CursorAt ($vx + 150) ($vy + 100) $script:cursorCross '场景9 VK_PROCESSKEY(A) 激活箭头'
    [void][ScreenshotDesktop]::PostMessage($overlay, 0x0100, $vkProcessKey, $scanCodeA)
    Assert-CursorAt ($vx + 150) ($vy + 100) $script:cursorSizeAll '场景9 再次 VK_PROCESSKEY(A) 退出箭头'
    [ScreenshotDesktop]::Keys($overlay, 0x1B)
    Wait-For '场景9 Esc 取消遮罩' { -not [ScreenshotDesktop]::IsWindowVisible($overlay) }
    Write-Host 'PASS 场景9 投递 VK_PROCESSKEY(229) 经原生消息循环与组合串检查还原扫描码并切换标注'

    # 场景 10：内联文字二次编辑与拖动合成 + 非文字工具双击完成不弹历史窗：
    # 1) 框选 300×200 → 按 T 原位输入 'Pin' 并 Enter 确认；
    # 2) 按住文字中心拖动 (110, 60) → 双击拖动后的文字进入原位编辑（绝不触发完成）→
    #    按 Right 取消全选到末尾 → 追加 '2' → Enter 确认修改；
    # 3) 连按两次 A：第一次从文字工具 T 切到箭头工具 A，第二次退出箭头工具回到默认非文字工具态（光标恢复四向十字箭头），随后双击选框内部完成：不弹历史窗、不建钉图；
    # 4) 校验 PNG 与剪贴板尺寸 300×200、新文字位置有红色像素且旧落点无残留（证明拖动后的文字被真实合成）。
    $overlay = Open-Overlay
    $seq10 = [ScreenshotDesktop]::GetClipboardSequenceNumber()
    $qx = 400; $qy = 340; $qw = 300; $qh = 200
    [ScreenshotDesktop]::Drag($overlay, $qx, $qy, $qw, $qh)
    [ScreenshotDesktop]::Keys($overlay, 0x54)
    Assert-CursorAt ($qx + 150) ($qy + 100) $script:cursorCross '场景10 文字工具激活'
    [ScreenshotDesktop]::ClickAt($overlay, $qx + 60, $qy + 60)
    Start-Sleep -Milliseconds 220
    [ScreenshotDesktop]::SendUnicodeText($overlay, 'Pin')
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Start-Sleep -Milliseconds 350
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) { throw '场景10 确认首段文字后遮罩不应隐藏' }

    [ScreenshotDesktop]::Drag($overlay, $qx + 74, $qy + 72, 110, 60)
    Start-Sleep -Milliseconds 200
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) { throw '场景10 拖动文字后遮罩不应隐藏' }

    [ScreenshotDesktop]::DoubleClick($overlay, $qx + 184, $qy + 132)
    Start-Sleep -Milliseconds 300
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) { throw '场景10 双击已有文字进入了完成而非原位二次编辑' }
    if ([ScreenshotDesktop]::GetClipboardSequenceNumber() -ne $seq10) { throw '场景10 双击已有文字触发了写剪贴板' }
    [ScreenshotDesktop]::Keys($overlay, 0x27)
    [ScreenshotDesktop]::SendUnicodeText($overlay, '2')
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Start-Sleep -Milliseconds 400
    if (![ScreenshotDesktop]::IsWindowVisible($overlay)) { throw '场景10 二次编辑确认后遮罩不应隐藏' }

    [ScreenshotDesktop]::Keys($overlay, 0x41)
    [ScreenshotDesktop]::Keys($overlay, 0x41)
    Assert-CursorAt ($qx + 250) ($qy + 175) $script:cursorSizeAll '场景10 退出标注恢复十字箭头'
    [ScreenshotDesktop]::DoubleClick($overlay, $qx + 250, $qy + 175)
    Assert-CompletedWithoutPopup '场景10 双击完成'
    Start-Sleep -Milliseconds 300
    $entry10 = Get-LatestEntry
    Check-TargetPixels ([Windows.Forms.Clipboard]::GetImage()) $qw $qh '场景10-剪贴板'
    Assert-TextPixelPlacement `
        ([Drawing.Image]::FromFile("$data/screenshots/$($entry10.file)")) $qw $qh `
        @(56, 56, 102, 90) @(162, 112, 236, 156) '场景10-PNG'
    if ($entry10.w -ne $qw -or $entry10.h -ne $qh) {
        throw "场景10 历史索引尺寸错误：期望 ${qw}×${qh}，实际 $($entry10.w)×$($entry10.h)"
    }
    if ($seq10 -eq [ScreenshotDesktop]::GetClipboardSequenceNumber()) { throw '场景10剪贴板未更新' }
    Write-Host "PASS 场景10 原位输入文字→选中拖动→双击已有文字二次编辑追加字符→按两次 A 切到非文字工具后双击完成（新位置红像素合成、旧位置无残留、不弹历史窗）"

    # 场景 11：自动识别首响应低延迟——移动到嵌套内层按钮后不做 450ms 长等待（仅 30ms），
    # 立即单击锁定并按 Enter 完成，验证毫秒级 Win32 快路径即可识别出按钮尺寸（112×44）。
    $latencies = @()
    $matched11 = $false
    for ($attempt = 1; $attempt -le 3 -and !$matched11; $attempt++) {
        $overlay = Open-Overlay
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [ScreenshotDesktop]::MoveTo($innerCx, $innerCy)
        Start-Sleep -Milliseconds 30
        [ScreenshotDesktop]::ClickAt($overlay, $innerCx, $innerCy)
        Start-Sleep -Milliseconds 100
        [ScreenshotDesktop]::Keys($overlay, 0x0D)
        Assert-CompletedWithoutPopup "场景11 第$attempt次完成"
        $sw.Stop()
        $latencies += [int]$sw.ElapsedMilliseconds
        Start-Sleep -Milliseconds 250
        $entry11 = Get-LatestEntry
        if ($entry11.w -eq $innerW -and $entry11.h -eq $innerH) { $matched11 = $true }
    }
    if (!$matched11) {
        $last11 = Get-LatestEntry
        throw "场景11 快速悬停（30ms）后单击锁定未能识别内层按钮：期望 ${innerW}×${innerH}，实际 $($last11.w)×$($last11.h)，耗时 $($latencies -join ',') ms"
    }
    if ($latencies[0] -gt 1500) { throw "场景11 首次识别耗时过长：$($latencies[0]) ms" }
    Write-Host "PASS 场景11 快路径低延迟识别内层按钮 ${innerW}×${innerH}（无 450ms 盲等，端到端耗时 $($latencies -join ',') ms）"

    # 场景 12：父子层级切换——与候选链中间层数完全解耦的三段确定性验证。
    # 悬停 NestedInner 按钮（112×44），先等 600ms 让 Win32 候选链与 UIA 精化层级全部稳定。
    # 12a：发送 ↓（VK_DOWN 0x28，索引 +1 往父层切一层）再发送 ↑（VK_UP 0x26，索引 -1 往子层切回一层），
    #      单击锁定 + Enter，断言精确回到内层按钮 ${innerW}×${innerH}（验证方向键双向往返与原生转发不双跳）。
    # 12b：滚轮 mouseData=120（Flutter scrollDelta.dy<0，索引 -1，从按钮循环到候选链末端即顶层窗口），
    #      单击锁定 + Enter，断言截图尺寸为顶层窗口外框 ${formW}×${formH}（1100×800，无边框窗口可视外框一致）。
    # 12c：重新悬停按钮，滚轮 mouseData=-120（索引 +1 往父层切一层）再滚轮 mouseData=120（索引 -1 往子层切回一层），
    #      单击锁定 + Enter，断言精确回到内层按钮 ${innerW}×${innerH}（验证滚轮双向单步往返不漂移）。
    $formW = $formRect.right - $formRect.left
    $formH = $formRect.bottom - $formRect.top

    $overlay = Open-Overlay
    [ScreenshotDesktop]::MoveTo($innerCx, $innerCy)
    Start-Sleep -Milliseconds 600
    [ScreenshotDesktop]::Keys($overlay, 0x28)
    Start-Sleep -Milliseconds 80
    [ScreenshotDesktop]::Keys($overlay, 0x26)
    Start-Sleep -Milliseconds 80
    [ScreenshotDesktop]::ClickAt($overlay, $innerCx, $innerCy)
    Start-Sleep -Milliseconds 150
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Assert-CompletedWithoutPopup '场景12a 方向键 ↓→↑ 往返完成'
    Start-Sleep -Milliseconds 250
    $entry12a = Get-LatestEntry
    if ($entry12a.w -ne $innerW -or $entry12a.h -ne $innerH) {
        throw "场景12a ↓再↑方向键往返后尺寸未回到内层按钮 ${innerW}×${innerH}，实际 $($entry12a.w)×$($entry12a.h)"
    }

    $overlay = Open-Overlay
    [ScreenshotDesktop]::MoveTo($innerCx, $innerCy)
    Start-Sleep -Milliseconds 600
    [ScreenshotDesktop]::WheelAt($overlay, $innerCx, $innerCy, 120)
    Start-Sleep -Milliseconds 80
    [ScreenshotDesktop]::ClickAt($overlay, $innerCx, $innerCy)
    Start-Sleep -Milliseconds 150
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Assert-CompletedWithoutPopup '场景12b 滚轮循环切到顶层窗口完成'
    Start-Sleep -Milliseconds 250
    $entry12b = Get-LatestEntry
    if ($entry12b.w -ne $formW -or $entry12b.h -ne $formH) {
        throw "场景12b 滚轮索引 -1 循环切层级期望顶层窗口 ${formW}×${formH}，实际 $($entry12b.w)×$($entry12b.h)"
    }

    $overlay = Open-Overlay
    [ScreenshotDesktop]::MoveTo($innerCx, $innerCy)
    Start-Sleep -Milliseconds 600
    [ScreenshotDesktop]::WheelAt($overlay, $innerCx, $innerCy, -120)
    Start-Sleep -Milliseconds 80
    [ScreenshotDesktop]::WheelAt($overlay, $innerCx, $innerCy, 120)
    Start-Sleep -Milliseconds 80
    [ScreenshotDesktop]::ClickAt($overlay, $innerCx, $innerCy)
    Start-Sleep -Milliseconds 150
    [ScreenshotDesktop]::Keys($overlay, 0x0D)
    Assert-CompletedWithoutPopup '场景12c 滚轮双向单步往返完成'
    Start-Sleep -Milliseconds 250
    $entry12c = Get-LatestEntry
    if ($entry12c.w -ne $innerW -or $entry12c.h -ne $innerH) {
        throw "场景12c 滚轮往父层再往回切后尺寸未回到内层按钮 ${innerW}×${innerH}，实际 $($entry12c.w)×$($entry12c.h)"
    }
    Write-Host "PASS 场景12 ↓再↑方向键单步往返回到内层按钮 ${innerW}×${innerH}、滚轮循环切到顶层窗口 ${formW}×${formH}、滚轮往父层再往回单步切回内层按钮 ${innerW}×${innerH} 均精确完成"
    $testSucceeded = $true
} finally {
    if ($null -ne $targetProc -and !$targetProc.HasExited) {
        $targetProc.Kill()
        [void]$targetProc.WaitForExit(5000)
    }
    [Windows.Forms.Cursor]::Position = $originalCursor
    [void][ScreenshotDesktop]::SetThreadDpiAwarenessContext($previousDpi)
    if ($app -and !$app.HasExited) {
        $app.Kill()
        [void]$app.WaitForExit(5000)
    }
    if ($app) { $app.Dispose() }
    try {
        if (Test-Path -LiteralPath $targetScript) {
            [System.IO.File]::Delete($targetScript)
        }
        if ($testSucceeded -and (Test-Path -LiteralPath $testRoot)) {
            [System.IO.Directory]::Delete($testRoot, $true)
        } elseif (Test-Path -LiteralPath $testRoot) {
            Write-Warning "测试失败，已保留现场目录：$testRoot"
        }
    } catch {
        Write-Warning "清理测试临时文件失败：$($_.Exception.Message)"
    }
}
