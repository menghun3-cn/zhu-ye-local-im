# Agent Note: 一张已暂存的图片，用它自己来预览

Status: implemented

## Problem

往输入框里粘贴一张截图，它此前被暂存成**文件**的样子：一枚 chip，画着图标、文件名和一个 ×。
对截图来说，文件名是最坏的标签 —— 名字是剪贴板写的，所以它读作
`pasted-179162029439184….png`，用时间戳而不是用内容来标识这次粘贴。连贴两张截图的人没法
把它们分开（除非逐个点开），只贴一张的人得读一个路径，才能确认一件自己刚在屏幕上看过的事。

微信把已暂存的图片预览成**图片本身**：一小块它自己的字节，角上带一个 ×。名字 chip 是微信给
**文件**用的 —— 文件没有别的东西可拿来预览。输入框此前只有一种形状，而它需要两种。

## Decision

输入框按每个附件**是什么**来画它 —— 自
[附件住在输入框的文字里](2026-12-11-attachments-sit-inside-the-composer-text.md)
之后，画它的是 `composer_text_controller.dart` 里的
`_InlineImageThumb`/`_InlineFileChip`，作为 `WidgetSpan` 落在哨兵所在的位置；
在此之前是托盘里的 `_AttachmentTile`：

**图片画成缩略图。** 固定正方形 —— 托盘里 64，内联后 40，因为它现在要和文字
同处一行 —— `BoxFit.cover`，圆角 `attachmentThumbRadius`（4）。正方形是刻意的，也是
「输入框里的预览」与「会话里的图片」唯一分歧的地方：收到的图片要保持原图构图
（`ImageBubble` 按解码出的宽高比定盒子），因为一条消息**就是**那张图；
而输入框是一份暂存清单，对齐的方格比各自为政的构图更好扫读 —— 这也正是微信
自己的选择。

**解码按绘制尺寸来。** 图片经
`ResizeImage(FileImage(...), width: 边长 × devicePixelRatio, allowUpscaling: false)` 解析，
于是草稿里五张已暂存的截图在图片缓存里是五次小解码，而不是五次全尺寸的。`errorBuilder` 在灰底上画
破损图片的字形，× 保留 —— 把一次失败的暂存拿回去，不应该取决于那张图有没有渲染出来。点按打开
与已发送图片同一个 `showImagePreview` 灯箱：输入框预览和消息预览预览的是同一批字节。

**× 是角上的半透明角标，不是 chip 的后缀。** 一个 18px 的 `IconButton`（真实的焦点环、键盘
激活，和既有的 `removeAttachment` tooltip），底色用调色板的 `scrim`，字形用白色，放在缩略图
右上角。白字压在 55% 黑的圆上，用户贴得出来的任何图、两个主题下，都读得清。

**文件保持 chip。** 文件这边什么都没变 —— 名字仍然是它唯一的预览。内联 chip 在名字旁边
多了文件大小（`StagedAttachment.sizeBytes`），托盘时代的 chip 从没显示过它。

缩略图上名字并没有丢：它在缩略图的 tooltip 里。而且名字完全不再参与排版，一个再长的名字也
推不动任何东西 —— chip 的名字同样限宽加省略号，理由相同。

## Alternatives considered

**解码出宽高比，把会话里「保形缩略图」的规则也搬进托盘。** 否决：那会让托盘忠实于一条其理由
（消息的构图就是消息本身）并不适用于暂存列表的规则，而且需要 `ImageBubble` 那一套为了给盒子
定尺寸才存在的 `ImageStream` 簿记。固定方格一样都不需要，且与设计稿一致。

**保留 chip，只把图标换成缩略图。** 否决：一枚塞进 64px 图片的 chip，是一张没有说出方格之外
任何内容的卡片，还保留着名字的排版分量 —— 而让 `pasted-…png` 成为一行之主的恰恰是那个分量。

**解码失败时回退成 chip。** 考虑过，砍掉了：回退会在用户最不期待文件隐喻的那个场景里，重新
渲染出一个 `pasted-…png` 标签；而「破损字形 + 仍然可用的 × 和 tooltip」说的是「这个没渲染
出来，拿回去或照样发」，不替任何东西改名。

## Consequences

- `WeChat` 的尺寸令牌：`attachmentThumbRadius`（4）和 `attachmentThumbBadge`（18）
  保留；`attachmentThumbSide` 随托盘一起没了 —— 内联缩略图的 40 住在它的渲染器旁边。
  没有新颜色 —— 角标用的是 `scrim`。
- 当时线路、协议、暂存模型都不变：`StagedAttachment` 原样；变的只是 `isImage` 上的
  画法分支。暂存模型本身后来搬进了草稿文字 —— 见
  [附件住在输入框的文字里](2026-12-11-attachments-sit-inside-the-composer-text.md)。
- 原先靠**名字文本**等暂存图片出现的 widget 测试改为等它的 tooltip（`pages_test.dart`）；
  新增的聚焦套件（`test_flutter/ui/composer_attachment_test.dart`）钉死两种形状：图片 →
  缩略图 + 角标，文件 → chip，解不开的字节 → 破损字形且角标仍在。
