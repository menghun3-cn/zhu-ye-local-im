# Agent Note: 工具箱第二批——XML、Cron、差异对比与 HTTP 测试

Status: implemented

[English](2026-12-01-developer-toolbox-batch2.md) | 中文

## Problem

开发者工具箱第一批交付了框架和只需 Dart SDK 与既有依赖的工具，还剩四个：XML 格式化、Cron 解析、文本差异对比和 HTTP 请求测试。每一个都自带一个小决策——用哪个 XML 解析器、Cron 方言接受到什么程度、二次复杂度的 diff 如何设限、局域网工具可以访问什么——趁现在记录比日后从代码里反推便宜得多。

## Decision

四个工具落在 `lib/core/devtools/` 各自独立的文件里，沿用第一批的规则：所有变换都是纯 Dart、经 `core.dart` 导出、`dart test` 不需要 widget 树就能覆盖。

**XML** 把 `xml` 包从传递依赖（`flutter_svg`）提升为直接依赖。解析用包的；美化打印器是我们自己写的，因为该包只做紧凑序列化、不提供缩进。它唯一的判断是：有效子节点全是文本的元素保持单行，有元素子节点的元素拆行，而混合内容保持紧凑形式——因为它的空白是内容而非排版。元素之间的纯空白文本节点被丢弃——它们正是被替换掉的排版。

**Cron** 实现标准五字段方言——列表、区间、步长、JAN–DEC / SUN–SAT 名称——并保留 Cron 自己的日期规则：当日号与星期都受限时，满足任一即匹配，所以两个字段一路保持分离而不是合并成一个日期集合。`nextRuns` 按字段跳转而非逐分钟扫描，`0 0 29 2 *` 毫秒级返回。永远不可能触发的表达式——`0 0 31 2 *`，二月三十一日——有两道界：搜索视界加原始迭代护栏；越界就返回已找到的结果，对不可能的表达式即空列表，界面显示「未来 10 年内没有运行时间」。视界是 `max(10, count × 8)` 年而非固定十年：两次运行之间最长的合法间隔是八年（2096→2104 闰年跳变），五条闰日调度的请求横跨十八年，固定窗口只返回三条。

**Diff** 是经典的动态规划 LCS（按行）。它是二次复杂度，所以 `maxLinesPerSide`（1500）对超限输入抛 `DiffTooLargeException` 而不是硬算——表上限约 4.5 MB `Uint16`。按 `\n` 拆行并剥掉 `\r`，CRLF 文件与 LF 文件对比结果一致。

**HTTP** 是一次用户显式发起的请求，走 `dart:io` 的 `HttpClient`——与应用链路传输代码已信任的同一客户端家族。没有代理发现、没有 cookie 罐、没有重试：一个悄悄重放的测试工具测的就不是用户发出的东西。安全姿态沿用产品既有立场——这是用户自己运行的局域网工具，只能访问 RFC-1918 地址的 HTTP 测试工具会在它存在的意义上失效（开发时调公共 API）。工具只发送表单里看得见的：方法、URL、请求头、请求体、一个按钮。URL 限定 http(s)，其余在打开 socket 之前就被拒绝。请求体在连接之前编码——`HttpClientRequest.write` 会用请求的 Latin-1 默认编码，非 ASCII 会被悄悄损坏——并遵守调用方在 Content-Type 里声明的 charset：未提供时按 UTF-8（正是自动补的 `text/plain; charset=utf-8` 所声称的），声明 latin-1 时按 latin-1，`dart:convert` 无法编码的 charset 则抛 `FormatException`——`charset=gbk` 下发 UTF-8 字节等于请求对自己的编码说谎。响应体按 UTF-8 解码、畸形序列替换，二进制响应显示为乱码而不是让整个请求失败；保留的响应体上限 5 MB，请求大文件不会让内存无界增长。屏幕上响应体走 `DevToolOutput`，与其他工具结果一致：同样的 4000 字符渲染预算（`devToolDisplayText`）、同样能取走全文的复制按钮——裸 `SelectableText` 曾让截断后的剩余部分无路可取——5 MB 线路截断单独提示，因为复制也变不回没收到的字节。

XML 深度护栏量的是*解析后的树*而非源码文本。`XmlDocument.parse` 是迭代的，能扛住任何递归遍历都会死掉的深度；而 `toXmlString`——两个工具共同的终点序列化器——按层递归，栈真正耗尽的地方在它。手写词法器在两层意义上都是错的：它会被合法标记骗过（DOCTYPE 里带引号的 `>` 与实体值把计数打成负数，33 KB 合法 XML 一路走到序列化器），也会拒绝解析器接受的文档。闸门现在是 `_elementDepth`：对解析出的 `XmlElement` 用显式栈遍历，上限 `maxXmlDepth` = 500，抛 `DevtoolsTooComplexException`，让界面说「XML 格式有效，但嵌套层级超出范围」而非「不是合法的 XML」。美化打印器的 `maxFormatDepth` = 200 只决定*缩进*递归多深——更深的子树按紧凑形式序列化。

工具网格是带 `mainAxisExtent` 的 `GridView`，不是宽高比也不是定宽卡片的 `Wrap`：`childAspectRatio` 由宽度反推高度，每个窄列都溢出；定宽 `Wrap` 在 376 px 以下退化成单列、行尾留白近半。`SliverGridDelegateWithMaxCrossAxisExtent` 让列数随宽度自适应，`mainAxisExtent` 随字号缩放，让格高在任何字号下都诚实。系统返回键由第一批笔记所述「我的」页的 `PopScope` 覆盖：本批工具继承它，而不是在 `IndexedStack` 里再加一个作用域。

## Alternatives considered

**AES/DES/3DES 用 `encrypt`/`pointycastle`——仍然推迟。** `cryptography` 只覆盖 AES-GCM；DES 和 3DES 在当前依赖树里无处可寻。`pointycastle` 是常规答案，但对一个工具箱功能来说是个又大又老的依赖，为加解密功能单独引入对称加密面值得独立决策，而不是搭在 UI 批次的便车上。AES/DES/3DES 继续留在推迟清单。

**把 Cron 的日号和星期合并成一个日期集合。** 否决：这会悄悄改变语义。Cron 的「任一匹配」规则虽令人意外，但它是所有 Cron 实现的行为，开发者拿这个工具校验表达式时期待的就是标准答案。

**Diff 用 Myers 算法或行哈希方案。** 暂不采用：LCS 显然正确，1500 行上限约束了二次代价，而开发者粘贴的输入是片段而非文件。若上限在实践中被证明碍事，可以在不改变 `diffLines` 契约的前提下换算法。

**把 HTTP 测试限制在私网/局域网地址。** 否决：那会让工具失去用途——最常见的用法是开发时调公共 API 或文档端点。请求是显式、用户发起的，与应用自身传输服务器的信任级别相同。

## Consequences

工具箱现在覆盖十九个需求中的十五个；AES/DES/3DES 是唯一剩余项，仍因
加密依赖决策待定而推迟。`xml` 成为直接依赖——它此前已通过 `flutter_svg`
在锁文件里，提升只改 `pubspec.yaml`，不改解析后的依赖树。HTTP 工具是
工具箱唯一的网络面，其余全部保持离线。新增 UI 文案与应用其余部分一样
双语，新的 core 文件为 `dart test` 增加了十九个测试。
