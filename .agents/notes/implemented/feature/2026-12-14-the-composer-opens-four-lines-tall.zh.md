# Agent Note: the composer opens four lines tall

Status: implemented

## Problem

输入框原来以一行高度打开（`minLines: 1`，上限 `maxLines: 6`）。空草稿在工具
行上方只是一行高的条子，稍长的想法很快就顶到六行上限——输入框内部开始滚动，
而底板明明还有空间多显示几行。需求是：没打字时保持四行的输入高度，内容多了
最多到十行。

## Decision

`ConversationComposer` 的 `TextField` 现在是 `minLines: 4, maxLines: 10`。
`WeChat.composerFieldHeight`（56）保留为 `ConstrainedBox` 的下限——它是参照
实测值，字段比它高时不花任何代价——但字段的实际高度由行数决定：空草稿是四行
加上下内边距，草稿超过十行后在字段内部滚动，不再把会话记录往上挤。

## Alternatives considered

- **保持参照的一行打开高度。** 微信实测的 56px 是旧默认值；四行可视空间更适
  合现在能装内联附件的草稿——chip 和缩略图都比一行文字高。56 的下限保留，
  让这个测量值仍有记录。
- **不设上限地长高（`maxLines: null`）。** 无上限的字段会让一段粘贴的长文把
  整个消息列表挤出屏幕；十行是交给滚动的界限。
- **永久加高底板。** 更高的 composer 面板在短草稿时是浪费；随内容长高的字段
  让底板在草稿挣到空间之前保持紧凑。

## Consequences

空输入框变高了（约 116px，原来 56px）——这正是本次想要的变化。
`composer_keys_test.dart` 钉住两端：空草稿量出四行，写满量出十行。
