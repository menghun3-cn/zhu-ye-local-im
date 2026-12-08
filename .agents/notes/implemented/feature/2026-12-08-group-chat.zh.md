# Agent Note: 群聊：Owner Group 的命名子集

Status: implemented

## Problem

应用此前只有一种会话形态：两台 Device 之间的 Session。用户需要群聊——多台 Device 在同一个会话里说话，支持 @提醒，以及在消息发出时部分成员不在线也能送达。设计的核心问题是信任边界：本应用唯一的信任边界是 Owner Group（在局域网或 tailnet 上配对的设备），不存在跨 Owner 的邀请机制。"群组"要么定义在这个边界之内，要么就不存在。

## Decision

群组是 **Owner Group 花名册的一个命名子集**。不引入新的信任机制：每个成员本来就能与其他每个成员建立 Session，因此群消息就是一次扇出——对每个可达成员各发一个普通 Transfer——每个 Transfer 在 `PayloadKind.group` 的载荷里携带一个 `GroupChatEnvelope`（群 id、发送方生成的消息 id、内层 `PayloadKind`、内联正文、@提及列表）。管理操作（创建、改名、加人、移除、解散）以 `PayloadKind.groupCtl` Transfer 传输，正文是 `GroupOp`：一份带创建者递增 `seq` 的完整结果快照，每个成员只应用更新的快照即可收敛。两种 kind 都由 handshake 能力位门控（`PeerHandshake.groups`，wire 键 `gc`），与 `keepAlive` 同一模式，旧版本不会误解码。

**管理操作仅限创建者。** 创建、改名、加人、移除、解散都只有创建者能做；普通成员只能聊天和 @。规则执行两道：管理 API 拒绝非创建者，`_applyGroupOp` 也会丢弃 actor 不是记录中创建者的操作。

**历史与标识。** 群消息作为普通 `MessageRecord` 持久化，键为 `groupMessageHandle(group, author, messageId)`；群消息的 `TransferView.peer` 是*作者*，`TransferView.group` 标识所属会话。未读数、已读水位、最后会话、清空/删除全部改为按字符串会话键（`peer.hex` 或 `g:<groupId>`，见 `groupConversationKey`）。

**离线待发队列。** 没有可用 Session 的成员会得到一条 `GroupPendingMessage` 而不是 Transfer；Session 建立时 `_flushGroupOutbox` 投递欠下的条目，2 秒重连扫描还会重试刷写，因此一次瞬时发送失败不必等可能永远不来的重连。上限：每群 100 条不同消息、7 天 TTL、10 次刷写尝试；溢出或耗尽的发送会在群会话里留下一条 `sys:` 系统提示。新成员只能看到入群之后的消息；解散的群保留只读历史；被移除的成员也能得知自己被移除，因为 `_broadcastGroupOp` 同时通知*旧*花名册，且 `groupCtl` 待发条目不受会把更正本身静默掉的成员/解散裁剪规则约束。

**@提醒** 在输入框里以 `@alias` 形式键入，由 `mentionsInGroupText` 按各成员通告的名字解析；envelope 携带解析出的 Fingerprint，接收端标记 `mentionsMe`。

## Alternatives considered

- **专用中继/组播传输。** 由一台 Device 把群消息转发给其他成员。否决：引入单点故障和转发语义，而本应用的 Session 本就廉价；在既有 Session 上扇出可原样复用 offer/accept/verified/digest 全流程。
- **跨 Owner 群组与邀请/准入协议。** v1 否决：应用根本没有跨 Owner 信任——配对*就是* Owner Group 成员资格——陌生设备无法建立 Session。邀请、准入、踢出是一套新的信任协议，而不是一个功能。
- **伪群聊（多选发送）。** 否决：接收端看到的仍是私聊，没有共享历史、成员关系和管理语义。
- **按成员维护的可变名单日志。** 否决，改用 `GroupOp` 完整快照：版本化日志需要并发编辑的合并规则；seq 门控的快照靠替换收敛，不可能产生分歧。
- **人人可管理。** 设计中途考虑过，用户否决：管理权集中于创建者，与 Owner Group 处理自己花名册的方式一致。

## Consequences

- 群消息的成本是每成员每消息一个 Transfer；文件/图片扇出为每个成员各开一个源（每个 engine 一个 `ChunkedFileByteSource`），大文件发大群是 N 倍带宽——局域网可接受，留作后续工作。
- 被移除或解散成员的更正依赖 `groupCtl` 待发条目的豁免规则；编解码与收敛测试锁定了该行为。
- wire 兼容是单向的：新版本能理解 `group`/`groupCtl`，由 `PeerHandshake.groups`（`gc`）门控。运行旧版本的成员不声明该能力，发送方将其视为不可达——其副本进入待发队列，最终按 `sys:` 提示丢弃，而不是被误解码。因此混合版本群组只向有能力的成员投递。
- `MessageRecord`、`StoredConversation` 与待发队列新增了 `group`/`mentions` 字段；存储格式是扩展而非迁移——旧版本安装读取时这些字段缺省即可。

## Testing

- `test/group/group_codec_test.dart`：envelope/op/待发消息的编解码往返与畸形输入拒绝、会话键助手。
- `test/app/app_controller_test.dart` 的 `group chat` 组：三 Device 收敛、带 @标记的扇出与发送方单条折叠副本、经改名/移除/解散的创建者专属执行，以及经真实 loopback Session 的离线排队→重连投递路径。
