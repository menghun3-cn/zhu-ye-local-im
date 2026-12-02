# Agent Note: revealing a file selects it

Status: implemented

[English](2026-12-02-revealing-a-file-selects-it.md) | 中文

部分取代 [图片自动落盘，且已落盘的文件可以显示在其所在目录](../feature/2026-10-09-images-arrive-on-their-own-and-a-file-can-be-shown-in-its-folder.zh.md)
中「打开目录而非文件」的那一半，以及
[斜杠拼错的目录打开成了 Documents](../bug-fix/2026-10-10-a-folder-spelled-with-the-wrong-slash-opened-documents.zh.md)
中记录的 `/select,` 否决。那两篇笔记决定的其余部分——右键菜单、`localPath`
契约、斜杠转换、Android 通道——都没有变化，仍然有效。

## Problem

「打开所在目录」过去的回答是打开那个目录，然后让用户自己在里面找文件——而
这个目录里可能躺着一堆名字相近的文件，就在一次传输刚刚送达某个特定文件之
后。路径其实一直握在手里（`TransferView.localPath`），只是交给外壳的参数没
有用上它。

## Decision

Windows 上，revealer 现在让 Explorer 选中文件本身：
`Process.run('explorer', [explorerSelectArgument(path)])`，其中
`explorerSelectArgument` 是 `/select,` 加上 `explorerArgument(path)`——同
一套斜杠转换，但作用在路径上、*先于*前缀拼接，因此开关自己那个 `/` 永远
不会被转换成 `\select,`。

此前对 `/select,` 的否决建立在一个经不起推敲的 quoting 担忧上：开关与它的
参数是**同一个** token（`/select,C:\a b\c.png`），所以给含空格参数加引号的
启动器会把这一对整体包起来，`CommandLineToArgvW` 原样把这一对交给
Explorer。根本不存在两个参数让 quoting 去拆开——经由 `Process.run` 的调用
连 `cmd` 都不经过，那种失效方式不可能发生。

`folderOf` 保留它仍然成立的职责：在询问任何平台之前拒绝裸文件名（它的「目
录」是进程的工作目录），并且在 Android 上它的答案仍然是文件管理器唯一能接
收的东西。

Android 不变：`openFolder` 对一个 `resource/folder` 的 `content://` URI 发
`ACTION_VIEW`，而没有标准 intent 能让文件管理器在目录里选中某一个文件。菜
单项在那里依然只承诺目录，它交付的也正是目录。

## Alternatives considered

**继续只打开目录。** 被需求本身否决：目录本来就是答案，而抱怨的正是它还不
够。

**在 Android 上也选中，借助某个文件管理器专属的 extra。** 否决：并不存在
「打开这个目录并选中其中某一项」的标准 extra；少数认这个 extra 的文件管理
器不是本应用能指望一定装着的那几个。`content://` URI 指名的是文件或目录，
永远不是目录里的某个选中项。

**用 `Process.start` 加 `runInShell`，或套一层 `cmd /c`。** 否决，理由与斜杠
笔记否决它的理由相同：那是拿 `cmd` 自己的 quoting 风险去换 Explorer 的解
析器，而这条路径还间接受对端文件名影响。

**把 `/select,` 和路径作为两个参数传。** 否决：Explorer 从同一个 token 里读
开关与参数；单独一个 `/select,` 不是它认得的开关。

## Consequences

- Windows 上的「打开所在目录」现在打开文件所在目录并选中文件本身——这是
  「它去哪了」的通常答案。
- 提示文案（`openContainingFolder`）依然如实描述这个动作：目录确实会打
  开，选中只是平台允许的额外部分。
- `explorerArgument` 没有变化，仍然守护每一个交给 Explorer 的参数，包括
  `/select,` 里面的那个路径——前缀在转换之后才拼上，绝不在之前。
- `test/ui/reveal_test.dart` 端到端钉住新参数：一条 `/` 拼的接收路径变成
  `/select,` 加反斜杠路径，含空格的路径保持在同一个 token 里，开关本身永
  远不会被斜杠转换。
- Android 行为、`Revealer` 接缝以及所有 widget 测试替身都没动：
  `ScriptedRevealer` 依然记录它被要求打开的路径。
