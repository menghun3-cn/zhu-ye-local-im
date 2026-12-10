# Agent Note: 群聊：Owner Group 的命名子集

Status: implemented

## Problem

应用此前只有一种会话形态：两台 Device 之间的 Session。用户需要群聊——多台 Device 在同一个会话里说话，支持 @提醒，以及在消息发出时部分成员不在线也能送达。设计的核心问题是信任边界：本应用唯一的信任边界是 Owner Group（在局域网或 tailnet 上配对的设备），不存在跨 Owner 的邀请机制。"群组"要么定义在这个边界之内，要么就不存在。

## Decision

群组是 **Owner Group 花名册的一个命名子集**。不引入新的信任机制：每个成员本来就能与其他每个成员建立 Session，因此群消息就是一次扇出——对每个可达成员各发一个普通 Transfer——每个 Transfer 在 `PayloadKind.group` 的载荷里携带一个 `GroupChatEnvelope`（群 id、发送方生成的消息 id、内层 `PayloadKind`、内联正文、@提及列表）。管理操作（创建、改名、加人、移除、解散）以 `PayloadKind.groupCtl` Transfer 传输，正文是 `GroupOp`：一份带创建者递增 `seq` 的完整结果快照，每个成员只应用更新的快照即可收敛。两种 kind 都由 handshake 能力位门控（`PeerHandshake.groups`，wire 键 `gc`），与 `keepAlive` 同一模式，旧版本不会误解码。该位同时被密封：`SessionConfirmMessage` 携带 `keepAlive`/`groups`，`_confirm`/`_awaitConfirm` 在密封位与对端在 Hello 中通告的位不一致时判握手失败——中间人无法把 `gc` 静默降级为 false。太旧而不发送能力位的对端仍被接受，保持升级单向兼容。

**管理操作仅限创建者。** 创建、改名、加人、移除、解散都只有创建者能做；普通成员只能聊天和 @。规则执行两道：管理 API 拒绝非创建者，`_applyGroupOp` 也会丢弃 actor 不是记录中创建者的操作——且创建者的操作还必须通过 `_groupOpInvariantsHold`：actor 必须位于其通告的花名册内（创建者不能离开自己的群），且每个成员都必须属于 Owner Group——群聊是其命名子集。唯一的例外是 `leaveGroup`：任何非创建者成员都可以通告自己的离开，接收端只在操作 actor 等于已认证 peer、名称与 dissolved 标志与现有记录一致、且 seq 为下一个序号或并发离开刚占用的序号时才接受（`_isMemberLeaveOp`）。离开的结果花名册由接收端自行计算——现有花名册减去 actor——绝不信任 wire 上的声明，因此同一 tick 内两名成员同时离开也能收敛，而不是第二个被当作陈旧操作丢弃。

**wire 上的成员边界。** 入站群消息只在发送者仍在花名册内且接收者也是成员时被接受；`mentions` 按正文验证——通过下述 `att` token 对，或对旧 envelope 按本机名字重新解析正文——再与花名册取交集，`groupId` 必须是本版本生成的 32 位 hex，花名册、envelope 与待发条目超过 `kMaxGroupMembers`（64）即拒绝。操作 actor 与 Session 已认证 peer 交叉校验，成员无法伪造创建者。

**收养规则。** 本机从未见过的群会被任何指名它的非 leave 操作收养——无论以成员身份还是以被移除/变更的对象——因为 Device 看到的第一条操作可能是 add 或 remove，就像 create 一样；只接受 `create` 会让被加进群的成员永久锁在门外。所有路径的 seq 都以 `kMaxGroupSeq`（4096）为上界，任何操作都无法种下让诚实更新永远无法超越的序号。`_maxGroups`（64）上限在拒绝前会先逐出本机不在其中的最旧记录——这些墓碑只为乱序排序而存在——因此伪造群 id 的对端无法把合法群挤出。

**历史与标识。** 群消息作为普通 `MessageRecord` 持久化，键为 `groupMessageHandle(group, author, messageId)`；群消息的 `TransferView.peer` 是*作者*，`TransferView.group` 标识所属会话。未读数、已读水位、最后会话、清空/删除全部改为按字符串会话键（`peer.hex` 或 `g:<groupId>`，见 `groupConversationKey`）。

**离线待发队列。** 每个成员副本在 Offer 发出*之前*就先进入待发队列——无论在线与否——因此进程在 Offer 与 Transfer 结算之间死亡时消息仍有记录；结局只决定这笔债是否已偿（`TransferCompleted` 与 `TransferRejected` 都让条目退场，其余结果留给下一次刷写）。Session 建立时 `_flushGroupOutbox` 投递欠下的条目，2 秒重连扫描还会重试刷写，因此一次瞬时发送失败不必等可能永远不来的重连。`TransferRejected` 是终态，不重排。上限：每群 100 条不同消息、7 天 TTL、10 次刷写尝试；溢出或耗尽的发送会在群会话里留下一条 `sys:` 系统提示，排队中的视图用 `groupOwed` 报告仍未送达的成员副本数，部分扇出失败保持可见。新成员只能看到入群之后的消息；解散的群保留只读历史；被移除的成员也能得知自己被移除，因为 `_broadcastGroupOp` 同时通知*旧*花名册，且 `groupCtl` 待发条目不受会把更正本身静默掉的成员/解散裁剪规则约束。清空群会话只删除聊天条目——待发的 `groupCtl` 更正得以保留。

**@提醒** 在输入框里以 `@alias` 形式键入，由 `mentionsInGroupText` 按各成员通告的名字解析；envelope 携带解析出的 Fingerprint 以及 `att` 对——记录每条提及实际写成的 token——接收端在正文中确实存在该 token 时才承认这条提及。这正是发送方本地备注也能验证的原因：接收端永远无法复现发送方的本地名字映射，但它可以检查正文里有没有那个 token。不带 `att` 的旧 envelope 回退为按接收端自己的名字重新解析正文。匹配是整词的：`isMentionNameChar`/`mentionTokenRanges` 把 ASCII 词字符以及 CJK 汉字、假名、谚文视为名字字符，因此 `@小明。` 与 `@Alice` 能匹配，而 `mail@alice` 与 `@小明你好` 不能——输入框解析与气泡高亮共用同一组函数。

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

- `test/group/group_codec_test.dart`：envelope/op/待发消息的编解码往返与畸形输入拒绝（非法群 id、超限花名册、离开事件、畸形 `att` 对）、拉丁文与 CJK 混排的 @词边界用例、会话键助手。
- `test/app/app_controller_test.dart` 的 `group chat` 组：三 Device 收敛、带 @标记的扇出与发送方单条折叠副本、创建者专属执行、建群后加人收敛、同 tick 双人离开收敛、成员离开收敛，以及经真实 loopback Session 的离线排队→重连投递路径。
