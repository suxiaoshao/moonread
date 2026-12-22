# AI 内部分层与内容任务技术设计

本页描述 AI 运行、存储、快捷任务与业务应用的边界。未完成范围见[AI 计划](../../roadmap.md#ai-扩展候选)，真实供应商与真机验证见[验证记录](../engineering/verification.md)。

## 当前实现

AI 通过本地 Swift 包 `ios/Packages/MoonreadAI` 常规链接。主 App 启动只建立可用性策略。第一次进入功能后，才创建 AI 服务与供应商状态。Swift AI SDK 继续负责协议与工具循环。

| 目录 | 当前职责 |
| --- | --- |
| `MoonreadAI/Agent` | 唯一地区和开关策略、会话协调器、运行器、取消、审批、队列和上下文预算 |
| `MoonreadAI/Providers` | 连接、认证、凭据、模型目录、余额、传输、原生搜索/生图和封面获取 |
| `MoonreadAI/Data` | 本机 GRDB 仓储、资产、共享许可、跨会话持久值。`Data/Legacy` 持有一次性只读迁入 |
| `MoonreadAI/Tools` 与 `MoonreadAI/UI` | 读取工具契约与注册、原生工具、Markdown 缓存、工具展示和复用同一主题色值的呈现组件 |
| `ios/Moonread/AI` | 注入授权书架和正文服务的读取适配、提案复核与写入、App 导航下的会话/任务页面和界面投影 |

AI 包对宿主暴露有类型的阅读工具操作。App 的 `AppDataService` 装配 `aiReadingAccess` 与 `aiProposalHost`。读取闭包按职责调用 `ScopedReads`、`ReaderDataCoordinator`、`BookMetadataCoordinator` 与 `AIPreparationCoordinator`。协调器按会话合并读取、原生及提案工具。包接收封面提取纯函数，平台 C ABI 与 Rust 正文绑定分别链接。解析器处理网页候选，URL 授权和图片下载仍归封面执行器。

## 状态归属

`AIConnectionService` 唯一管理连接列表、默认连接、认证状态和模型目录。`AIService` 持有它并管理会话元数据、输入草稿及只读 UI 投影；`AIAgentCoordinator` 唯一持有各会话运行器，运行器拥有任务、流和队列。页面关闭不释放运行任务。没有为分层复制一份可变会话或登录状态。

连接移除由会话服务协调：先停止对应请求，再由连接服务清理凭证和配置。对话历史保留；默认连接被移除后清空，不选择其他账户。对话 Tab 和阅读弹窗共同读取 Agent 会话头与有序消息投影。首次连接和用户向前分页读取历史；成功提交的增量按 ID 追加或更新，流式活动不重查历史，已加载旧页保持。

`AIProviderRequest` 把连接、目录模型、凭证和请求参数转成 SDK 模型及选项。四种协议选择、ChatGPT 公共 Responses 流协议适配、OpenCode 会话头与思考参数都在此处；协调者按 ChatGPT 登录方式和模型工具能力提供可复用的传输入口，运行器只在同一次工具循环内传递。`AITransport` 负责 URLSession 与流取消，不管理会话；它与 auth、catalog、cover 的直接 URLSession 入口共用 `AINetworkAccess`，每次 HTTP 或 WebSocket 请求经 `AIAvailability.networkRequest` 等待启动店面结果并校验执行租约，地区判定只在 AIAvailability 实现。

### 启动与首用

`AIHost` 保留轻量 `AIAvailability`、已有开关键与店面缓存/订阅。普通启屏、开书和仅搜小说时不创建 `AIService`、连接、目录、提供商请求或 AI 会话库。首次进入对话、设置、阅读/快捷 AI 任务，或实际执行包含对话的关键词搜索时创建同一份服务。设置首页如需显示连接数量，只读取连接配置。只管理连接时不打开会话库。历史首次访问时共用一次加载，随后由仓储恢复中断会话。前台恢复只刷新此前已经激活的目录。

`AIEntry` 在 AI 页面范围注入已创建的服务。包的技术组件使用宿主解析出的主题颜色。退出页面保留运行，关闭 AI 或进入受限店面仍由原策略取消。二进制与快照资源随 App 一起交付。

## 扩展边界

新增供应商优先修改预设、品牌、目录映射和必要的认证/协议适配。界面不新增供应商特判。图标来源与处理见 [资源说明](../../../ios/Moonread/AI/PROVIDER-ICONS.md)。

运行器、确认、队列、预算及步骤保存见[Agent](agent.md)，工具输入输出见[工具契约](tools.md)。验证原则见[验证](../engineering/verification.md)。

## 持久化边界

AI 会话与附件存于 `Application Support/Moonread/ai-conversations.sqlite`，不分账户，不进 CloudKit 或阅读数据备份。GRDB 初版使用 `user_version = 1`，以 `conversation`、`head`、`entry`、`asset` 保存会话及关联数据，`import_state` 记录迁入来源、计数和完成状态。旧 `ai-conversations.store` 只在首次进入 AI 时打开并迁入。配置本机保存，API Key/access/refresh token 只进 Keychain，不随普通用户数据同步。持久历史保存应用自己的 Codable 值，不归档 SDK 运行对象；结构演进保持历史可读。删书保留对话和引用摘录，原文不可用则禁用跳转，同正文再次可用可定位。删除对话不撤销已应用的封面、批注、资料或文件操作。

## 单一数据归属

- 连接显式保存 providerID、providerName、wireProtocol、authMethod 与计费方式；预设创建完整连接，自定义连接也必须完整填写。不保留早期 Codex 默认对象、kind 分类及覆盖字段。
- 当前会话的模型选择仅存在 AgentHead.selection。`conversation` 保存标题、自动拟题资格、阅读关联和任务分类。标题写入与首轮转换由 `AIRepository` 负责。已经启动的请求保留当次选择快照，后续切换只影响下一请求。会话服务收到已提交的首轮完成事件后才发起[标题请求](providers.md#通用请求与回放边界)。
- AIContext 只保存对话与正文 SHA、书名、章节的关联。入口的 AIEntryContext 携带本次阅读附件，附件进入输入草稿并随用户消息保存；可移除的输入附件不写入会话头或固定上下文。
- 只读迁入器保留 1.9 的四个 SwiftData 实体与 1.10–1.11 新增可空拟题资格的 V2。迁入先按旧标记决定是否改写历史工具名，再整理无拟题资格字段且名称仍等于书名的旧阅读对话，用已保存首问拟临时标题，缺首问时用「新对话」。损坏历史保留原名和原始字节。孤儿行跳过，重复会话保留更新时间最新的一条，重复 head 和附件保留存储顺序中的第一条。跳过数量记入完成标记。
- 校验旧库的 SwiftData schema 后，从只读 SQLite 快照逐行取对话字段及原始更新时间，包含已提交的 WAL。保留参考日期零值和小数秒；行数、实体或时间值无法核对时终止迁入。已有 GRDB 对话的时间保留原值。
- 一次 IMMEDIATE 事务写入迁入数据及完成标记，失败回滚并保留旧源，下次进入 AI 重试。提交后切换 WAL、清理旧库及外部附件目录，再删除旧工具改名标记。完成后出现的旧库残留也按此清理。支持 1.9–1.11 向 1.12 升级。降级后创建的会话再次升级时会随旧库删除。

`AINativeExecutor` 按默认用途解析连接并复用 SDK 原生工具；`AINativeTools` 只定义应用工具参数和调度。每个工具有独立可取消传输，连接服务登记取消句柄，移除/退出连接能停止不同聊天模型委托的请求。`asset` 表保存会话资产，`AIImageStore` 只准备私有图片值并按 owner/ref 读取，工具历史只携带范围内引用，页面不拥有生成任务。

### 原生工具的服务配置

对话模型与工具用途分别保存。AI 设置通过 [AIModelPickerButton(purpose:)](../../../ios/Packages/MoonreadAI/Sources/MoonreadAI/UI/Settings/AIModelPicker.swift) 打开对应工具的模型列表，按连接分组显示该用途支持的模型，并保留当前选择供查看。`AIConnectionService.setPurpose` 在点选时校验并保存连接和模型，点“不使用”显式清空用途。执行器在调用前再次解析路由，未配置或无效配置不会自动换用其他账户。ChatGPT 不提供图片生成。OpenAI API hosted 图片生成的执行模型和实际绘图模型分开表达。

## 快捷任务与业务提案

快捷任务共用包内 Agent、SDK 和本机会话仓储。App 通过 `aiProposalHost` 按动作接入书架、资料和阅读协调器，分别复核并执行文件操作、资料及封面写入、批注及书签操作。正文计算沿用 Rust，索引与用户数据使用 GRDB。App 载入活动投影并呈现原生面板。

### 模型启用与搜索

[AIConnection](../../../ios/Packages/MoonreadAI/Sources/MoonreadAI/Providers/Connections/AIConnection.swift) 保存 `disabledModelIDs: Set<String>`，随本机连接配置保存。新连接为空，刷新不删除停用 ID，新出现模型默认启用，消失后重现保留偏好；手工添加与详情“使用此模型”显式启用。不增加自动启用设置；新增持久化字段按发布兼容规则给默认值。

停用只限制新选择。默认、对话、搜索、生图的当前值继续显示“未启用”且可用；运行和历史不变。执行器的 `model/purposeSelection` 不能加停用过滤而拒绝已有选择。修改当前模型的思考档位不视为重新选择。真正缺失或能力不匹配仍报错，不换账户。目录刷新仅在默认 modelID 为空时选第一个已启用文本模型，没有则留空。

共用模型列表采用原生 `.searchable`，可跨连接匹配名称、ID 和连接名，结果仍按连接分组。[AIModelAvailability.reason](../../../ios/Packages/MoonreadAI/Sources/MoonreadAI/UI/Settings/AIModelAvailability.swift) 为停用等不可用项提供行内原因。编辑目录即时保存开关，批量只作用于全部或当前搜索结果。`AIConnectionService` 仍是唯一配置 owner。[AIModelSelectionTarget](../../../ios/Packages/MoonreadAI/Sources/MoonreadAI/Agent/AIModelSelection.swift) 支持 defaults/conversation/session，任务与对话共读 `AIAgentHead.selection`。

### 统一持久会话

`AIService` 使用同一种 `AISessionValue`，普通聊天首次发送前仅保留内存投影，文字、附件及模型选择不落库；首次发送在一次事务中创建会话、head、首条队列和附件资产，失败保留输入。发送提交 Task 保存于会话投影，存在时禁用输入、附件、模型和发送，完成或失败后释放；模型生成期间仍允许发送新输入。快捷入口 Start 创建持久会话；`origin/kind/listed` 只表达展示归属。开始前表单不创建会话，点击时同步占用 starting，异步创建完成或失败后释放；Start 在同一次保存中创建会话、模型选择和首个含目的／补充要求／附件的队列输入。已开始的未列出任务、已提交队列和历史跨启动保留；所有未发送草稿只留内存，直到用户显式删除。普通聊天首次发送创建记录并列入列表；普通全局会话在这个首次会话／发送队列事务中用首条用户消息前40字符设标题，后续发送不覆盖，关联书籍与任务标题保持。没有 AI 命名请求。

来源 locator 用稳定 fileRef 优先于加载过程中变化的 SHA；没有文件时用 SHA。多文件集合编码排序，不持久保存 Swift hashValue。单书统计只接受当前路由 SHA 或身份匹配的已加载详情，不准备、下载或解析正文，不退回全库；打开 sheet 时固定时间与书籍范围。

“转入对话”只在 repository 一次保存 `listed=true/origin=nil`。运行器、ID、store、head、完整历史、确认 continuation、队列、草稿与资产均不改变；没有 promote、复制、资源交接或隐藏消息。同一个 sheet 始终使用 `AIChatView`，固定 sessionID；入口之后显示新的设置表单。关闭不停止运行。

### 持久化与运行顺序

`AIRepository` 是唯一会话仓储 actor，由专用串行队列执行器调度。每个公共读写方法通过同步 GRDB 事务访问同一连接。已取消的任务仍可提交终态。跨 actor 只传递不可变值。列表分类只改其拥有的字段，不覆盖陈旧整份 head；schema 不包含草稿或草稿版本列。

`AIAgentRuntime` 沿用 SDK 工具循环，用每个运行器的串行 persistence tail 串联最新 head 读取、语义修改、actor 提交及缓存发布。tail 在首个 await 前预留，不跨网络、业务写入或编辑器等待。失败回滚数据库事务，已提交缓存不变；后续命令仍可执行。成功保存后发布缓存与 committed-entry 回调，不因随后取消而跳过。

历史显示按 50 条分页；结果身份为同 owner 的 entryID/tool-call ID。原始工具 body 只保存在这份 canonical 历史；消息进入会话投影时通过同一 decoder 给卡片生成 typed 结果，按该已加载 entry ID 暂存；仅当消息 payload 改变时重解码，终态和流式更新不重解码，工具调用位于前一页也不影响结果卡片。启动不扫描每个会话全历史，不保留第二份全局结果目录，也不统计历史结果总数。

### 资产及第一次引用

`asset` 以外键随会话级联删除，保存引用 ID、实际 MIME、尺寸和最后一列的图片 BLOB。没有自建临时／持久资产目录、promotion owner 或 FileManager 回滚／扫描。列表、head、历史和附件元数据查询不读取图片 BLOB；只有预览和图片工具消费读取 bytes。

工具准备的 `AIStagedAsset` 私有暂存。第一次持久引用出现于 pendingCalls.output、历史 entry 或已提交队列时，资产行与引用在同一事务插入；失败两者都回滚。后续 entry 复用该 row。成功 pending output 的资产可用于中断恢复，尚未提交工具调用的 staging 不成为可操作卡片。

当前封面复制返回 attachment+bytes 的独立 staged 值；所有未发送图片附件在内存暂存，发送时随队列原子保存，不受工具终止清理影响。显式 Add 每次生成新的 occurrence UUID，按顺序保存；移除一个 chip 只移除该 occurrence，资产保留到会话 cascade。用户实际封面独立复制到 UserDataStore，删除会话不撤销它。

### 共同结果与用户工作

所有 propose_* 及实际 `AIFindCoverResult` 都经过 `AICommittedResultDecoder`。execute 只私下准备结果；只有成功提交的 tool HISTORY 结果能进入共同 projector 和操作 UI。assistant 参数、失败／取消调用、未转历史的 pending output 都不授权卡片。成功结果所在 turn 随后中断，已提交结果仍可显示。

每个结果卡片显示该条不可变建议。每次打开，从消息携带的 committed 结果和当前业务数据创建全新复核；关闭丢弃所有 editable draft 和 selection，不持久保存用户复核编辑、应用成功／失败、回执、未确认状态或已解决候选集合。没有 AIWorkRecord/AIWorkState、复核恢复或另一套缓存。与当前相同的字段仍可阅读；打开结果不会重放模型。

资料与封面保存期间禁用操作。业务保存成功后只即时提示并刷新当前业务值，不做第二次任务成功保存、不限制以后应用同一建议或候选。资料 Apply 捕获点击时的字段／标签选择，逐书 fresh-current 核对并保留未选数据。封面候选来自该条 immutable 结果，按资产 ID 保留，不比较图片 bytes；显式 Add 仍产生独立 occurrence。

笔记既有书签和原文可用性每次复核重新查询，保存／重叠编辑调用原有业务事务。编辑器 Done 在真正写入前进入会话 application admission，完成后只释放 admission／显示即时反馈。没有合成 saved 状态或应用回执。目录执行阶段仅在本次复核期间显示；关闭后不恢复执行进度。下次打开按原始提案和真实目录创建新预览，必须由用户再次确认数量，真实文件 no-overwrite 和版本检查照常，不能自动执行。

### 删除

listed/unlisted 会话采用同一删除入口。实际业务应用或批注 Done 已进入保存时拒绝删除并显示 busy；这段生命周期包含资产读取、真实写入。删除同步关闭新 owner 命令，等待发送提交，停止并等待运行器、工具、持久 tail 结束，再一次事务删除会话及 cascade rows。

数据库删除失败回滚，保留整个 owner、草稿及资产。会话保持停止，重新开放用户操作并显示错误。不自动恢复模型请求，不做应用文件系统清理。删除提交后尝试增量回收 SQLite 页，再执行截断 WAL 的检查点，以便存储统计当次反映回收。回收或检查点失败时，已提交的删除仍有效。物理擦除时刻不保证。

### 图片、来源与网络

原生 OpenAI/ChatGPT/Google/xAI 来源统一由 AIWebSource factory 产生 `web:SHA256(UTF8 exact URL)`，供应商 citation ID 不作应用引用。保留签名 query；相同 ref 合并时优先首个非空标题，最后才使用 host。hash 正确不代表授权：提案／UI 只解析同 owner 成功 committed 工具来源。

search_cover 的即时原生来源列表以精确 sourceRef+URL 配对授权此次下载；结果、来源、候选一起成为 canonical 成功历史后才授权其他操作。只允许授权搜索来源及从该页面本地提取的一层显式图片，不猜 URL、不递归抓取。`AIImageOrigin` 为 web/generated/currentCover/unknown；缺少实际 producer 证据保持 unknown。

下载使用普通 ephemeral URLSession/ATS／默认系统信任和 routing；不带供应商凭证、cookies 或应用 DNS/IP 策略。没有后缀、MIME 白名单、50 MiB header／stream／makeCover 输入门槛，也不在早期前缀识别失败时拒绝。完整响应下载到系统暂存文件后，以完成的 ImageIO 解码判断可用性；search_cover 对非图片来源可本地提取一层页面声明图片；完整下载不等于给模型读取网页正文。缩略图与用户封面输出下采样政策保留，工具适配使用实际资产 MIME，不猜测格式。未实施真实供应商或设备网络验收。

封面提取和 Referer、限额、解码与取消的现行规则见[封面来源页面图片提取](cover-fetch.md)。未新增通用图片 MIME、后缀或字节数门槛；search_cover 的尺寸启发式不扩展到生图。

### 组织操作

canonical 结果保存原始 scopeRef 和提案内容；本次复核读取棚架 ID／路径、原始 SHA 字节基线、目录快照并固定已确认操作；显示棚架名称从当前书架列表读取，缺失显示“书架不可用”。scope 是方案说明，不是入口权限 fence。没有入口白名单、模型能力 gate、新供应商或自动重试。

执行只接受此次确认的 node IDs；原有 no-overwrite、原始 SHA 校验及非可重放阶段保持。重开创建全新目录预览，执行仍需本次明确的数量确认，不自动续跑。实际文件操作阶段只用于当前页面的安全呈现，后续读取失败不改写已完成业务阶段。

### 验证边界

统一会话、资产与结果应用的真实运行证据集中在[验证记录](../engineering/verification.md)，不以旧架构的通过记录代替当前实现。

`search_text` 的 partial 表示覆盖不完整，已返回命中的来源仍有效；来源解析仅对 search_text 接受 partial，保留既有 owner、范围和 sourceRef 完整性校验。文本/网页来源及图片来源的历史查询按实际操作需要执行，不在启动恢复卡片。

## 阅读附件的发送快照

每条消息保存 `text` 与 `readingAttachments[]`。附件有独立 `id`、`kind`（book/position/selection/bookmark/annotation）、`origin`（入口页面）、`capturedAt`、`bookRef`/正文 SHA 和 `titleSnapshot`。位置附件另含：

- `chapterRef?`、`chapterTitleSnapshot?`；
- 当前可见原文范围 `visibleRange:{startUtf8,endUtf8}`，区间为 UTF-8 字节 `[start,end)`；
- `progress?`：0–1 的全书进度快照，未知则省略；
- `pageSnapshot?`：仅现有分页模式已提供时附带页码及其分页范围含义；不为 AI 另算页码，不作为稳定定位依据。

选区使用 `selection:{text,startUtf8,endUtf8}`；批注/书签使用稳定 `objectRef`、正文范围及已选对象内容快照。批注存在冲突时保留该状态，不伪造最终评论。每个附件自行携带书籍身份，移除位置卡不会让保留的选文丢失定位。

从阅读页唤起自动生成位置附件；有选区时另附选文；从具体批注或书签唤起再附相应对象。小说详情页附书籍身份与已有资料摘要。只提供当时选中的对象，不自动塞入全书批注、书签或正文。源文件未准备时使用已有 fileRef 和名称，不猜 SHA，不因打开对话自动下载。

发送前可以移除所有附件，得到普通文字输入；这不删除历史中已经发出的附件。发送时文字和附件原子保存为一个 user 消息，由请求投影转换为可移植结构化资料文本，标明是资料而非指令，并计入上下文预算。发送后不提供移除附件的操作，后续页面变化不改写它；模型按书籍引用和精确范围调用工具。引用的正文身份失效时明确返回失效，不把旧坐标套到新正文。

显式添加附件每次产生独立出现项，按用户添加顺序保留；同一对象可添加两次，移除只作用于所选出现项。入口初始化的草稿附件仍只注入一次。

随后打开同一草稿不重复注入，队列也保留附件。首次发送原子保存对话及消息，失败或停止保留已经发送的历史。页面入口、可见草稿及附件操作见[对话与阅读附件](../design/ai/conversation.md#阅读附件)。

## 消息投影与呈现

运行时保存有序 pendingParts 与稳定 step，UI 按块输出稳定行；会话级缓存、UITableView、原生 Markdown 和显示缓冲的现行规则见[消息呈现](rendering.md)。原生搜索/生图协议及用途配置见[原生工具](native-tools.md)，本地封面网页提取见[封面获取](cover-fetch.md)。

## 消息、持久化与分页

首次连接读取最新一页，结果卡片直接由其中的成功工具消息解码；不另行恢复全历史结果或计数。用户加载更早消息时向前插入并按稳定 ID 去重，已加载范围不会被运行更新缩回。数据库提交返回此次新增/变更的记录，运行器发布成功提交的记录与对应 head；服务按 ID 追加或替换对应记录。结束、失败、停止只更新对应历史记录的 outcome/error。流式文字、推理及工具活动仅更新当前运行投影，不读取数据库历史。分页返回不覆盖期间已收到的更新。

不能继续将整个多步轮次折叠成一条 assistant.text。按顺序保存 assistant步骤、toolCall、toolResult、来源、usage、结束原因和协议元数据。工具状态有 queued/running/waitingConfirmation/completed/failed/cancelled；结果可以先于其他调用结束，但显示和回放按步骤及callID关联。

一个callID只能写入一个最终结果；增量/preliminary结果只更新展示，不作为多个正式结果重放。终止前没有结果的调用保存取消/中断终态；下次请求修复配对或转换为文本记录，不孤立发送 toolCall。

Agent 存储提供每页最多50条的前后 keyset 查询，按会话、递增 sequence 和稳定消息身份保存。运行输入按预算加载。页面首次读取最近50条。从搜索结果打开时读取以命中消息结尾的一页及其后一页，形成历史窗口。列表朝边缘滚动时请求对应方向的一页。会话服务同一时间处理一次历史读取，切换会话或重新定位后丢弃旧窗口的结果。窗口未到最新时，运行器提交的新条目只更新已在窗口内的记录，流式输出也留在最新窗口。“回到底部”或发送新消息时换回最新一页。会话列表本身尚未分页，已加载的旧历史不自动回收，长会话内存仍需实测。

每条历史记录保存一份 `searchText`：user 消息只取 `userText`；assistant 消息没有任何 `tool-call` 部分时取文字部分与 `content.value`，不检查 finality、outcome 或 finishReason，带有工具调用时整条消息的搜索文字为空。reasoning 部分和 tool/system 消息不参与。已保存的无工具调用中断正文、被后续 steering 回答移入过程的较早正文仍可搜索；尚未消费的队列和未提交的流式投影没有搜索记录，附件上下文展开也不进入 `userText`。对话搜索通过注册的 SQLite 函数调用 Foundation `localizedStandardContains` 查询该列，只保留已列出会话中每个会话最新的命中记录；标题匹配独立处理。当前按命中 sequence 加载窗口、按整轮居中与高亮，不自动展开隐藏的命中，详见[当前语料与定位](../design/ai/conversation.md#对话搜索的当前语料与定位)。这些行为本次只记录，语料与定位调整留待后续讨论。附件独立存储、正文/工具输出按工具上限保存。UI渲染快照与SDK临时投影不成为第二份可编辑历史。发送窗口、完整历史、摘要检查点用途不同，数据库分页不能删历史。
