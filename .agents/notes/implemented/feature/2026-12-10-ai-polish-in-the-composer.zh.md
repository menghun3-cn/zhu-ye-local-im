# Agent Note: AI polish in the composer, on a configurable default model

Status: implemented

[English](2026-12-10-ai-polish-in-the-composer.md) | 中文

## Problem

AI 栈——供应商、路由组、本地网关——在应用内部没有任何消费者：它只通过
`/v1/chat/completions` 服务外部 OpenAI 兼容工具。第一个应用内用途是发送前
美化消息草稿，而有两个决定必须做。哪个模型来回答——网关暴露所有已启用的
`provider/model` 加全部 `group/<id>`，而每条消息挑一次模型是把配置伪装成
写作？以及答案怎么处理——静默替换的改写，等于让用户靠重打来撤销。

## Decision

composer 工具行在文件夹图标右边新增一个 `ComposerTool`（`auto_awesome`
图标，与 AI 页签一致）。整个流程由 `ConversationView` 持有：
`AiRuntime.polishText(source)` 以非流式把草稿发给 `AiRouter.chat`，使用一段
要求模型只输出美化文本的 system prompt——内置的 `aiPolishSystemPrompt`，
除非 `AiConfig.polishPrompt` 存了自定义提示词（在同一个「设置」页签里编辑）；
回复先在 `AlertDialog` 里以
可选中文本展示，只有「替换」才把它写回消息控制器并把光标放到末尾。任何
失败都是顶部 toast——`AiNoModelException`（没有可用模型）与
`AiRequestException` 用不同的文案——草稿保持不动。从点击到预览对话框
关闭，composer 全程冻结：工具置灰、输入框转只读（被占用的粘贴与换行
快捷键检查同一个标志，因为只读的 `TextField` 拦不住它们直接写控制器）、
发送休眠（发送会清空输入框，而「替换」正要往里填）、拖放也被拒绝。
输入框为空时工具直接禁用——改写会替换整段草稿，等待期间的编辑会被
静默覆盖。草稿里带已暂存附件时同样禁用（自
[附件住在输入框的文字里](2026-12-11-attachments-sit-inside-the-composer-text.md)
起）：改写没有诚实的办法说清一个文件在文字里的位置，所以工具歇着、
`_polishDraft` 直接拒绝。回复在用户切走 tab 或会话被路由覆盖后才到达时，结果连同
toast 一起丢弃，而不是弹在错误的页面上（用的是 `DropTarget` 已有的
`Visibility.of`/`isCurrentOf` 组合）；写回前还会复核输入框仍是当初
美化的那份快照。

用哪个模型存在 `AiConfig.defaultModel`——`provider/model` 或
`group/<id>` 引用，缺省即自动——在 `AiPage` 新增的第五个标签「设置」里
用下拉框编辑，选项是 `exposedModelRefs()` 加「自动」。`aiPolishModelRef`
负责解析：配置的引用在仍可解析时优先（模型被禁用或删除后回退自动，而不是
让每次美化都失败）；自动模式优先第一个 `group/`——路由组本身就是配置给
出的故障转移答案——其次第一个可用供应商模型，再其次为 null。
`AiRuntime` 通过显式参数透传到达 composer（`HomeShell` →
`ConversationsPage`/`MyPage` → `ConversationView`、`ConversationPage`），
与 `defaultIncomingDirectory` 走的是同一条路。

## Alternatives considered

**直接替换草稿、不做预览。** 被需求方否决：模型的改写是一个提案，未经
确认的编辑只能靠重打撤销。对话框还让美化结果在确认前可以复制。

**每条消息的模型选择器。** 否决：哪个模型服务某个功能是配置，不是写作；
持久化的默认值加自动回退已经回答了这个问题。

**逐个尝试所有暴露引用直到成功。** 否决：慢，且每次失败的尝试仍可能计费；
路由组已经承载了用户配置好的故障转移，这正是自动模式优先的原因。

**用 `InheritedWidget` 给 `AiRuntime` 做作用域。** 否决：本仓库显式透传
seam，而且 shell 上方的作用域到不了 `ConversationPage` 这类推送路由——
参数链才是诚实的路。

**AI 缺失时隐藏按钮，或置灰且无法点击。** 否决：`ComposerTool` 的禁用态
不可点击，「置灰加提示」无法同时成立；最终形态保持按钮可点，由点击以
toast 宣告缺失的配置。

## Consequences

- `providers.json` 新增可选 `defaultModel` 与 `polishPrompt`；缺省或为空即
  自动 / 内置默认，失效值回退而不是让功能失败。
- `AiPage` 变为五个标签；`_settingsPane` 是第一个「消费侧」配置——它
  之前的四个标签配置的都是上游。
- 内置美化 prompt 要求保持原语言；它是功能的默认契约，由
  `test/ai/text_polish_test.dart` 钉住。自定义 `polishPrompt` 会整体替换
  它——「只输出美化文本」的保证此时属于写提示词的人。
- 应用内聊天与智能回复仍按设计缺席——本笔记只覆盖第一个消费者。

## Testing

`test/ai/text_polish_test.dart` 覆盖引用解析——路由组优先、配置默认值、
失效与无法解析的回退、空配置——以及对假 transport 的请求契约：system
prompt 与草稿的形状、裁剪后的回复、无模型与空回复错误。
`test_flutter/ui/composer_polish_test.dart` 钉住工具的各状态与冻结契约：
`inputEnabled` 为 false 时发送按钮与 Enter 都不会触发 `onSend`，输入框
为只读。
