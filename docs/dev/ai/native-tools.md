# 原生搜索与图片生成

当前接口、工具及默认用途契约。产品入口见[AI 设计](../design/ai/connections.md#连接与默认使用13)，实际服务与协议测试证据见[验证记录](../engineering/verification.md)。

## 默认用途与选择

AI 设置的“默认使用”分组提供“对话”“联网搜索”和“图片生成”。打开工具用途后，可以在同一列表跨连接搜索模型。同一服务的多个账户各自成组，不可用项在行内说明原因。工具用途只支持下表所列的官方连接与型号，兼容地址和同名订阅套餐不继承资格。点选可用模型后立即保存该用途，选择“不使用”清空该用途。

- 对话：沿用连接、模型与有效思考配置。
- 搜索：保存连接与执行原生搜索的模型；不另加摘要模型设置。
- 生图：保存连接、模型及适配器确定的执行方式（直接图片接口或模型原生生图工具）。ChatGPT 账户不进入图片生成用途选择器，也不能发 image_generation 请求。
- 未设置时显示“未设置”；不默认使用任何连接，不静默挑选另一个账户。现有对话模型切换不修改搜索、生图默认值。
- 每次工具开始时固定此次执行配置；设置变化只影响之后的调用。移除连接清空对应默认项，并取消使用该连接的请求。
- 能力由连接、认证通道、模型及适配器共同决定。models.dev 的 tool_call、图片输入/输出不能代替原生搜索或编辑能力；自定义兼容地址不自动继承官方端点能力。

## Providers 接口

Swift 层提供独立于页面的 AIWebSearchInput、AIGenerateImageInput 与 AINativeResult；执行上下文传入任务标识、已解析配置及取消信号。认证仍使用月读自己的连接服务与 Keychain。

| 接口 | 输入 | 结果 |
| --- | --- | --- |
| 搜索 | query、可选 language，选定连接/模型 | answer、sources（sourceRef/title/url）、可选 citedSourceRefs、实际连接/模型、可用 usage |
| 生图/编辑 | prompt、可选 referenceAttachmentRefs，选定连接/模型 | 图片附件引用、实际尺寸/格式、执行连接/模型；后端明确返回时才记录实际绘图模型 |

搜索结果允许有供应商生成的回答，不能统一伪装成网页原文或原始搜索排名。引用从真实返回中解析，不由应用编造。先提供各通道都能兑现的最小参数，不暴露不能保证执行的域名过滤、结果数量或分页参数。

图片使用应用附件存储，工具结果引用资源，不将 base64 同时复制到工具 JSON 和多个内存状态中。参考图必须解析为本任务可访问的图片；适配器不支持编辑时明确返回 unsupported，不忽略参考图重新生成。原图完成下载后以 ImageIO 解码判断可用性，按实际 MIME 和尺寸保存；没有通用后缀、MIME 或字节数拒绝门槛。search_cover 的尺寸筛选单独适用。图片未完成首次引用的原子持久保存不得报告成功。

### 适配边界

搜索按用途另发独立请求，只包含搜索指令、查询和可选语言，不带原对话、附件、月读函数、续接 ID 或定位。查询本身可能含书名和摘句。首次许可显示实际收件方、查询和结果去向。同一连接、协议、端点、账户代次与范围可复用许可，拒绝不请求，协议变化须另验。优先从“连接”刷新模型目录。服务端允许的地区、组织权限与计费以账户为准。

下列新增通道只接入 web_search，不自动开放抓取封面或生图。均使用官方按量 API Key。

| 搜索连接 | 允许条件与发送方式 | 结果依据 |
| --- | --- | --- |
| [Anthropic](https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-search-tool) | 目录明确返回 `capabilities.server_tools.web_search.supported`。SDK Messages SSE 仅启用 `web_search_20250305`，限制一次 | 要有对应服务端工具结果和 end_turn。区分搜索条目和文本引用，pause_turn 不自动续费 |
| [DeepSeek](https://api-docs.deepseek.com/guides/web_tools/) | `deepseek-flash`，既有 /v1/chat/completions，关闭深度思考，只声明 deepseek_web_search | 核验 server_tool_calls 的完成状态，合并来源和 annotations，不将纯回答算作执行 |
| [小米 MiMo](https://mimo.mi.com/docs/zh-CN/quick-start/usage-guide/text-generation/tool-calling/web-search) | v2.6 Flash、Pro、Pro Ultraspeed，Chat 使用 web_search，要求开通插件，force_search 为真，max_keyword 为 1 | annotations 仅表示检索结果，未报告引用关系时不标作引文 |
| Kimi [中国](https://platform.kimi.com/docs/api/responses)与[国际](https://platform.kimi.ai/docs/api/responses) | K3、K3.1 Pro 和 Pro Highspeed。普通聊天仍用 Chat，搜索在原区单独授权 Responses，显式请求 web_search_call.action.sources | 须有完成的 web_search_call 和有效来源。不转区、不接 Kimi Code 或独立检索 API |

后三条走完整 JSON，主对话仍显示过程并可停止。四条原通道继续沿用各自的搜索、找封面及图片能力。

- OpenAI API：复用 SDK 原生搜索工具与图片生成/编辑能力。
- ChatGPT：官方 SIWC token 只调用公共 Responses，每次 `store=false/stream=true`；允许搜索仍受型号及账户策略约束，不提供图片生成。旧 Codex backend 通道已删除；真实账户验收与合成协议证据分别记录。
- xAI API：Responses web_search，Images generations/edits；单参考图使用 image，多图使用 images 与 aspect_ratio。
- Google：SDK googleSearch grounding、Imagen 图片接口及 Gemini 文本/图片内容接口；参考图按模型输入能力校验。

未通过的路径是明确交付限制，不能把合成协议测试写成真实订阅可用。也不为此追加无关供应商或重新验收所有聊天适配。

## Agent 工具

`discover` 加载 `media` 主题后，下一步只提供已配置且支持的用途。发现工具不会发起搜索或授予权限。工具参数、结果与预算见[业务提案与原生内容工具](tools.md#业务提案与原生内容工具)。连接、凭证和模型由用户的用途配置和任务覆盖决定，运行期间配置失效时返回工具错误。

主 Agent 取得搜索答案与来源后继续用当前对话模型回答。独立执行器只接收工具所需的输入，不默认转发整段聊天历史，也不能递归调用自身。供应商内部浏览不保证能取得任意网页全文。只有 `search_cover` 可从搜索来源页面提取一层显式声明的图片，封面仍须用户预览并应用。

## 来源和历史

- 回复汇总本轮已提交的网页来源，按精确 URL 去重。引用页面与其他命中分组，显示域名和标题，点选才打开。旧记录缺少引用字段时不推断引用关系。过程详情另列实际搜索模型和仍存在的连接。
- 图片作为附件预览，删除历史按资源所有权清理，不影响已应用的封面。关闭对话页不取消任务，显式停止须传到正在执行的请求和图片获取。失败后由用户决定是否继续，不自动改用其他连接或计费方式。

[OpenAI 生图工具](https://developers.openai.com/api/docs/guides/tools-image-generation)和 [xAI 生图工具](https://docs.x.ai/developers/tools/image-generation)的官方 API 能力与订阅通道分别核对。早期取舍见[接入调研](../../history/ai-integration-history.md)。
