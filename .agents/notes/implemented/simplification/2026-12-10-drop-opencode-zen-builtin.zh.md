# Agent Note: 移除 OpenCode Zen 内置播种

Status: implemented

[English](2026-12-10-drop-opencode-zen-builtin.md) | 中文

## Problem

首启时播种两个公共供应商——OpenCode Zen 与 Kilo——让全新安装零配置
即可用上模型。Zen 的匿名免费层在上线后退化：请求开始以上游 429/403
失败，零配置路径大多只是在路由页上画出红色节点。Kilo 覆盖了同样的
「无需注册、共享凭据」角色且仍能应答，第二个播种条目除了一个稳定
失败的默认项之外什么也没买到。

## Decision

`aiBuiltinProviders`（`lib/core/ai/builtin_providers.dart`）不再收录
`opencode-zen`；Kilo 是唯一的播种供应商。其余不变：
`AiConfig.builtinsSeeded` 仍保证只播种一次，已有安装保留
`providers.json` 里的全部内容——没有迁移去删除用户的供应商副本、
端点覆盖或密钥。Zen 形状的目录解析仍保留在协议 codec 里：用户仍可
手动添加 `https://opencode.ai/zen` 作为自定义供应商，其返回的目录
照常解码。

扩展[路由页笔记](../feature/2026-11-24-ai-routing-visual.zh.md)——
播种机制由那篇笔记持有，本篇只收窄它的清单。

## Consequences

- 全新安装只播种一个供应商（`kilo`）；供应商编辑器、路由画布与
  网关均不变。
- 升级保留已有的 `opencode-zen` 条目——播种标记早已翻转，「只播种
  一次」仍意味着被删除或改过的条目永不复活、永不被覆盖。想去掉
  Zen 的用户像删任何供应商一样删掉它。
- Zen 的 codec 特例（`limit.context`、`cost.text.*.price`、其不带
  价格信息的 Anthropic 形状目录）仍是为手工添加的供应商保留的代码
  路径；它们不再被任何播种默认项触发。

## Alternatives considered

- **继续播种 Zen，让路由页如实显示它的失败。** 否决：诚实呈现失败
  的理由足以保留一个不稳定的上游可见，但一个*默认*就稳定失败的
  条目会让新用户以为功能坏了。想要 Zen 的用户仍可自行添加。
- **迁移时从 `providers.json` 删除 `opencode-zen`。** 否决：该条目
  可能带有用户改动——重指的端点、个人密钥、停用的模型。删除会静默
  破坏「只播种一次」契约承诺不动的配置。
- **顺带移除 codec 里的 Zen 形状解析。** 否决：codec 服务于用户手输
  的任何 OpenAI/Anthropic 兼容端点，Zen 的目录形状是这些 API 的
  真实变体。播种是产品决策，codec 支持是协议覆盖。
