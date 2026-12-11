# Agent Note: 群成员列表标记群主并显示地址

Status: implemented

## Problem

群成员对话框此前只按名字列出成员。读者自然想知道的两件事缺失：哪一位是创建群的成员（群主，只有它能改名、调整成员或解散），以及每位成员在局域网里的可达地址——与该设备直聊会用的地址。

## Decision

`GroupView` 新增 `creator` 字段，由 controller 的 `groups` getter 从
`GroupRecord.creator` 填充，成员对话框无需重读记录即可把每个成员与群主比对。
成员行在既有「本机」标记旁追加本地化的 `groupMemberCreator` 文案
（"Owner" / "群主"），并新增副标题显示成员地址：其他成员取 `PeerView.address`
（最近联系的地址），本机没有 PeerView，改用平台上报的 `localAddresses`。
地址列表经 `PlatformSeams` → `HomeShell` → `ConversationsPage` → `_PaneHeader`
→ `GroupConversationMenuButton` → `showGroupMembersDialog` 逐层传入。

## Alternatives considered

**单独的群主徽标组件。** 否决：该行本来就把「本机」拼进标题文本，为一个词
引入第二种徽标样式不划算，而副标题位置正好空着给地址。

**在对话框内直接读 `GroupRecord` 求群主。** 否决：对话框只持有 `GroupView`；
绕过 `groups` getter 直接取记录会重复它已经完成的映射。

**列出成员出现过的所有地址。** 否决：`PeerView` 已把发现结果收敛为 Session
实际使用的单个 `address`；为边际收益新增视图字段列历史地址不值得。

## Consequences

- 名单自描述：群主、本机、可达地址一目了然，中英文案均已覆盖。
- 本机从未联系过或 `PeerView` 无地址的成员不显示副标题，而不是占位符。
- `localAddresses` 在每一跳都默认空列表，未接线的调用方（测试、其他界面）
  只会少显示本机地址，不影响其他成员。
