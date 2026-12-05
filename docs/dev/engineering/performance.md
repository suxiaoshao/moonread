# 性能设计与待优化

开书与目录链路核对：2026-11-11。本文维护已采用的性能边界、诊断方法与未实施候选；实际测量、用户反馈、构建和安装证据只记在[验证历史](verification-history.md#阅读界面与性能)。候选由 [roadmap](../roadmap.md#性能待优化) 索引，不构成自动开始开发的授权。

## 开书关键路径

`LibraryModel.open` 点按 → `OpeningRequest`/系统 push → `ReaderSession` 在页内获取文件并报告进度 → 原件协调读与原始 SHA → 快开 reuse 或渐进导入/lease → 单书 snapshot/frame → window/settings/anchor 安装 → UIKit/TextKit 布局 → 可见正文。导航提交不等待文件准备；原生转场与准备可重叠，不把动画、SHA 和排版各段机械相加。失败、重试及返回取消的生命周期见[开书流程](../reader/import.md#流式管线与并行)。

- 内容身份始终是规范正文 SHA-256；每次打开完整验证原始字节，快开键包含解码策略。`sha2 0.11` 使用可用的硬件 SHA 后端，摘要仍为 64 位小写十六进制。首次未命中仍需解码一遍并校验期望 raw SHA，不恢复路径/mtime 快开，也不预哈希全书库。详见[文件身份](../data/README.md#文件定位与-sha-关联)。
- 就绪通知以带代次的 waiter 唤醒；先读代次、查询、再登记等待，消除完成与订阅之间的漏信号。worker token、attempt、monitor、leave 共同过滤迟到返回，超时仅作兜底。完整生命周期见[开书流程](../reader/import.md#就绪通知与生命周期)。
- settings 从验证后的内存副本读取。lease 发布后监测不等待统计启动；统计启动任务带 attempt token，离页取消并 stop，防迟到 clock/timer。只有正文可读才累计，晚启动不回填此前时间；释放阅读 lease 不等于取消独立 worker。
- 正文就绪且准备扉页未显示时直接显示，允许在 push 中出现。仅 push 完成且 routeRequested 满 300ms 后显示慢准备扉页，800ms 才显示原生进度和暂停；确实显示过扉页后才做局部 200ms 淡入，减弱动态直接替换。首次正式书籍封面单独处理，不能为测快强制跳过。
- Swift 原生 TextKit 负责字体和有限窗口分页，Rust 不承担 iOS 字体度量。已有页边界复用、交互期间推迟窗口替换和有界块预算，不能把整本文件大小直接等同当前排版量。

## 单书查询与保存

1.7 按正文 SHA 或 pending key 读取位置、资料和有效章节。首页和目录通过固定查询组织各自需要的行，目录封面只加载入选条目。1.6 的 ReaderQuery 建连与 TEMP 投影耗时只用于解读历史测量。

封面 ready 缓存与订阅分离，资源 actor 有界缓存 32MiB/64 项、视图完成呈现缓存 24MiB/64 项；尺寸按固定档位复用，首页预热与实际小封面使用相同档位。同书新图就绪前保留旧成功图，明确删除立即转预设；主 App 的小组件/Spotlight 也经过同一资源读取路径，纯进度更新不重绘同输入缩略图。

位置压缩移到该 key 写入，读路径不写库；CloudKit 导入失效缓存，已知 keys 可按书处理，否则下次该书写入再压缩。缓存要覆盖本机写入、远端导入、pending→SHA、统计开关/清理代次、最近隐藏和首选文件变化；查询版本一致，不能缓存混合代次结果。

pending 恢复与全局 reclaim 在本地首页建立后一次启动；读路径仍含 pending 数据，完成/释放只回收当前已转正且无 lease 的 draft，exportPending 按 key 读取。返回首页只更新刚退出的一本。现有 `savePosition`/`StatisticsWriter.drain` 最终保存契约保留，不增加读取优先票据、维护 actor、固定延迟的全局压缩或同书等待层。

进入后台时同步申请系统 background task assertion，等待 `ThemeStore.flushPreferences`；阅读页后台保存等待 `ReaderSession.flush`。结束或到期释放 assertion。保护已接受的保存，不用取消写入换开书速度，也不承诺系统到期后仍无限运行。

## 共享 actor 与文件协调

actor 串行隔离不等于工作短，也不等于新读取能抢占旧同步调用。将一个 Task 标为 utility/detached，若最终仍在相同 actor 中同步 fetch、解码或协调 I/O，读取仍会排队。必须分别看 enqueue→begin、同步执行和 await 返回恢复。

云交接已采用完成态快速返回，只为真实待交接工作调度，协调、枚举和校验在专用串行通道执行。actor 只接收准备好的结果并重验账户、根和来源；协调访问保持到原子发布，receipt 落盘后才清理源。详见[同步执行与恢复](../data/sync.md#云交接的执行与恢复)。排查已接入 `BlockingWork` 的工作时，用 `Queued` 和 `Executing` signpost 分开看排队与执行时间，通道标签在区间详情中。

经验：先 profile 用户真实入口和实际构建开关。测试夹具、模拟器、benchmark 关闭的云路径不能验证生产竞争；旧 await 的半秒跨度不能直接归因于投影 CPU。后台扫描、统计、AI 和封面工作均应有界、可合并，并避免在共享执行器上追加长同步工作；其余路径是否需要拆分由真实数据决定。

## 首页稳定

主题与本地 `HomeSnapshot` 共同决定揭幕，封面共享订阅预热子预算 150ms、根等待上限 1s；不设最短停留。扫描、iCloud/CloudKit 新数据、AI 不加入遮罩条件。快照原子发布、等值不发布、稳定 ID、固定封面尺寸、被动更新无隐式动画、自动刷新静默。热恢复保留已有画面，超时不把未知当空库。产品规则见[首页](../design/library.md#本地首屏与后台刷新)，启动外观见[动效](../design/motion-and-moon.md#启动和白屏分层处理)。

## 诊断与测量方法

`ReaderOpenDiagnostics` 由显式 `READER_OPEN_DIAGNOSTICS` 编译条件控制，正常 Release 关闭。诊断包若用于用户日常试用，不带 benchmark 或人为延迟参数；记录提交、工作区、编译条件、入口、书是否下载/命中缓存、热状态、字体/模式。日志/trace 可能含用户路径与数据，只保留本机忽略的 build 目录，不提交正文或凭据。

用同一单调时钟和 attempt ID 对齐 tap、fileReadable、routeRequested、push 完成、lease/worker、hash、reuseReady、snapshotRequested/Completed、windowPublished、layout、bodyDisplayOpportunity。现在首次 snapshot 区间已含 frame；后续 refresh 才有单独 frameRequested。`actorOpeningBegin`、`actorProjectionReady`、`actorFrameBegin/End`、`mainActorOpeningResumed` 分别定位入队、投影、窗口执行与主线程恢复。必要时细分 GRDB 读取、结果解码、字体构建/属性文本/TextKit ensureLayout、协调排队/进入 accessor。

display-link、onAppear、layout completion 都是程序代理，不能声称光学首像素或完整不透明。录屏逐帧另记准备扉页、正式封面、正文首像素、淡入结束；变帧率使用 PTS。Instruments 包含等待线程并对齐 signpost；inclusive 样本不可相加当 wall time，等待权重不可当 CPU。

日常交付优先用用户原目录中的小书/20MB+ 长书各少量立即重开、等一会重开的对照，A→B→A 位置、翻页选字、冷首页立即开书和后台恢复。若仍复现，取已有 JSONL 的失败/成功各 2–3 次，先定位再考虑一次短 trace；不自动追加长真机循环。命中缓存的小阶段反复超过约 100ms、或相较稍等重开差约 100ms 可作定位线索，不是 SLA；少量样本不报告 P95。

专门性能实验需另按授权执行：同包交错消融、小/长书、首次/续读、热缓存/进程冷启、静止/云刷新、真实库/隔离库分组，每条件足量采样再报中位数、P95、最大值。重启进程不等于清空 OS 缓存。状态机用可取消延迟 gate 测 299/301、799/801ms、ready 与 timer 同轮、取消/旧 worker、push 中返回/取消 pop、无回调 watchdog、后台和错误；不修改原书、不延长协调访问、不拿测试延迟算性能。

首页内部测量尚需 `rootTaskStart/themeReady/localPrepareStart-End/shelvesReady/recentsReady/coverRequest-Ready/homeSnapshotCommitted/launchCoverFadeStart-End/scanStart-End/reloadChanged`，区分封面 memory/disk/generated/missing。先前录屏的视觉暴露窗口不能代替本地查询用时。超时、缺图/云端附件、无最近、初装欢迎书计数、真实增删、重复云通知、大字号/减弱动态和滚动锚点按受影响范围验证；证据集中记[验证历史](verification-history.md#阅读界面与性能)。

最近阅读的共享排名在同一库快照中物化有效文件关系，再按书键匹配。查询性能分别记录首页十项的首取、翻页保存提交内的重取及其占窗口比例、完整列表取值；同时核对首页、完整列表与系统书目的顺序。翻页样本记录实际移动和完成提交数，查询耗时与整笔 writer 占用分开计。观察的可见性和写入竞争另行验证。

## 待优化

以下保留原评审编号便于定位。代码入口用于复核，旧行号不当作永久证据；当前无专项规模数据的项均属推断。开书 P1-1 的单书投影、设置内存副本、首页稳定与云交接阻塞已经实施，不重复列成待做；分期验收见[验证历史](verification-history.md#阅读界面与性能)，仍未覆盖环境见[验证边界](verification.md#待完成的验证)。

| 项目与证据入口 | 剩余风险及建议 | 重新启动的测量条件 |
| --- | --- | --- |
| **P1-2 AI 启动与会话列表**：`AIService.load/connect`、`AIRepository.sessions` | 普通 App 冷启动不创建 AIService。首次读取会话历史时，`AIService.load` 读取列表并逐个 `connect` 会话，每个会话加载最近一页。待评估先加载摘要、打开会话时再读历史，并保留运行、确认与队列恢复语义。消息已有分页，会话列表仍未分页 | 1/100/500 会话，消息 0.8/20KB，分开测普通冷启动与首次进入 AI 的可交互时间、actor／主线程等待及 RSS。会话数量与历史消息大小单独控制 |
| **统计与章节事实** | 1.7 读取用户库的事实、书×日时长与章节覆盖。1.6 全量 TEMP 投影不再是当前测量项 | 在同一数据规模与日期范围下测固定查询耗时、内存和废弃请求数 |
| **P1-4 AI 长会话内存与长帧**：[AINativeMarkdownCache.swift](../../../ios/Packages/MoonreadAI/Sources/MoonreadAI/UI/AINativeMarkdownCache.swift)、`AIConversation` | sizing pool 有界，但 parsed/retained views、高度和用户已加载历史仍可能累计；先测 1000 条及多会话，再决定各缓存 cost 上限、近邻逐出。不能全清缓存导致空白重建 | 缓存项/RSS、流结束/队列换 turn/胶囊消失/拖动结束复合时序。保留历史坏样本，未复现不算修复 |
| **P2-5 搜索规模**：`MoonreadReader/UI/Tools/ReaderTools.swift`、Rust [search_compute.rs](../../../crates/moonread-core/src/library/tools/search_compute.rs)、Swift 数据层的[搜索分批读取](../../../ios/Packages/MoonreadData/Sources/MoonreadData/IndexTasks.swift)和[书库搜索查询](../../../ios/Packages/MoonreadData/Sources/MoonreadData/LibrarySearchQuery.swift)、`AIRepository` | 单批有界但 UI hits 持续累计；扫描 sleep 与 UI 节流耦合。跨会话先全 fetch 再筛允许会话，书架搜索全取排序。考虑分页显示/内存窗口、存储范围下推与扫描发布解耦，不静默截断既有全结果 | 高频单字/无命中/regex/1MiB 长行/连续改词，首批、全搜、取消、结果数与 RSS。分批等待的估计不当实测 |
| **P2-6 云刷新与其他文件操作**：[ShelfSourceCoordinator](../../../ios/Moonread/Library/Sources/ShelfSourceCoordinator.swift)、`LibraryModel` | 云交接主因已修。移动、复制与导出的文件协调已进入专用通道。剩余 metadata 全量映射、通知扫描和文件任务入队等待仍待实测；按真实变化合并 dirty 代次、保留 single-flight 与原子发布，不因每个等待者补跑一轮 | 393 本含未下载占位、后台变更/下载叠加开书，通知/扫描次数与入队等待；不为摘要/封面下载原书 |
| **P2-7 翻页选字与窗口交接**：`MoonreadReader/Rendering/ReadingView.swift`、`ReaderSession`、批注查询 | 已有有限窗口、页边界/coordinates 复用；TextKit、字号/方向变化、选区坐标和大量批注装饰仍在主线程。按窗口修订缓存必要范围，交互中保护当前行/页与选区；实测排版占主导时再考虑当前页及邻页优先、完整排版键缓存、仅实际阅读字体的空闲预热，不无条件预热所有字体或先重写 renderer | 连续阅读、边缘选区拖动、数千批注、调字号/转屏/导入完成；P95/P99/最大帧、CPU、块数/RSS和录屏位置联合判断 |
| **P3-8 封面与首次长书冷态**：`BookMetadata`、`SourceImportWork`、Swift 数据层的[导入与恢复重放](../../../ios/Packages/MoonreadData/Sources/MoonreadData/IndexImport.swift) | 已有 1600px 下采样、目标像素磁盘缩略图、共享订阅；冷滚动和释放后回看可能重复解码/争用 service。测后再加 cost 有界缓存或独立图像队列。首次 raw hash+解码、恢复重放是正确性成本，保留完整校验 | 393 本冷缩略图命中/解码栈/峰值字节；20MB+/100MB 冷页、下载、热降频下首块/EOF/RSS/取消与耗电趋势，热 SHA 不覆盖这些 |
| **MainActor 调度恢复**：`ThemeStore` 偏好保存及开书返回 | 偏好 queued→invoke 的旧成功样本存在长间隔，但没有 CPU 栈证明具体视图重建。后台保存保护已加，不把同类现象都归为此原因 | 再复现时同时采主线程栈、视图失效和动画事件；先收窄等值发布/重复更新，不仅调 Task 优先级。旧约 337ms 的证据边界见[验证历史](verification-history.md#阅读界面与性能) |
| **首页/目录结构更新**：`LibraryCollection`、`HomeSnapshot` | 等值首页稳定不等于目录 grid hosting cell 无重配；真实增删/远端最近项改变仍可能移动。测 opening 状态影响范围，再按行更新；交互期间结构更新延后或恢复 anchor/offset。初装欢迎书 0→1 是否还会暴露、超时兜底与持久首屏缓存必要性待数据 | 原 393 本目录列表/网格实际入口、冷揭幕后立即点书、真实更新时滚动；无动画不能代替锚点保护，不承诺所有结构变化零位移 |

### 开书暂缓项

收益都是条件估计，不能相加，也不是修复后的真机承诺。具体历史阶段数值与限制见[验证历史](verification-history.md#阅读界面与性能)。

| 项目 | 预期剩余价值、代价与决定 |
| --- | --- |
| 继续前移 worker/SHA | #269 已让导航先于文件准备，文件获取与失败反馈在阅读页，由同一会话持有请求和取消；不再把这一改动列为待做。其后 lease/worker 是否仍有可消除的迟启，须有新分段证据再决定，不能沿用旧重叠收益估计；保留协调、授权、预期身份和完整字节校验 |
| SHA 期间预排版 | 小书几乎无收益，长书假设硬件 SHA 剩 10–20ms 时理论重叠约 0–20ms；可能被 push 遮住或反抢主线程。身份、真实 viewport、安全区、字体、取消及副作用隔离成本高。**暂缓**，仅仍有可重叠空档且纯布局可复用时重启；必须遵守下节候选契约 |
| 后台排版 | 可释放部分主线程 TextKit 预算，端到端可能只省几帧甚至不减；window→layout 包含调度不能全搬走。**等数据再定**：先查重复 rebuild/字体，再拆纯值输入、独占布局对象、generation/viewport/settings 校验、主线程安装；保持选字、翻页和位置 |
| XXH3-128 raw key | 小书接近零，长书硬件 SHA 后可能仅个位到约 10ms，仍须读文件；误命中可复用错误正文，canonical SHA 名字不能补救。**不做**，除非新证据显示哈希仍是主要瓶颈且足够收益值得正确性成本；正文身份仍 SHA-256，不做旧缓存兼容 |
| “会话 50ms 拆分” | 已由单书投影、组合 frame、内存 settings 和移出读路径 recovery 覆盖，**已归并完成**，不得再算“另省 50ms”。仅针对实际残余 lease/draft、hop、建连或重复 apply 定位；保留不可变快照 |

### 预排版候选的必要契约

尚未决定实施。只有测得真实空档才重新设计：独立候选不写位置/统计/会话，确认身份、来源、实际 viewport、设置与代次后原子安装；失败降级到正常路径，不保留第二套正文或兼容缓存。详细旧方案留 Git 历史，不作为已排期任务。

### AI 列表第二步与显示候选

用户认可 UITableView + 原生 Markdown 第一步手感，**ListViewKit 全面原生化暂缓**。如果再出现跳动/卡顿：先复现分页追加、自适应 hosting cell、拖动结束同时流完成/队列换 turn；不能因历史一次最坏长帧就宣称容器已定因。候选为 ListViewKit 的 apply/append/update、显式行高和按条目保留 view，其余用户气泡、过程/工具、等待、确认/结果/图片/错误/操作栏逐步 UIKit；少量固定卡片可留 hosting。宽度/字号变后可考虑每帧约 4ms 分片预排版，遵守跟随、分页、搜索、键盘和非跟随锚点 ≤2pt 的原规则。参考 FlowDown（AGPL，仅参考不复制）、MarkdownView/ListViewKit（MIT），不因调研提前添加依赖。

流式显示缓冲和平滑跟随已经实施；**逐词淡入仍可选暂缓**。MarkdownView 一次绘制 attributed string，需改绘制层；只有真机观感仍不足时再评估 Litext 公开 API，不 fork/访问私有类型。Markdown 代码行号是用户接受的差异，公开配置出现后才考虑调整；非文本行、缓存回收和 VoiceOver 真实朗读按现有验证边界推进。

### 单书路径的剩余小项

单书查询已按正式与 pending 身份、位置/资料/目录/facts 领域版本复用；未知云导入保守全局失效。目录显示仅断 visit 并 enqueue，不等整个统计写入队列，也不预读笔记；目标正文与章节标题由同一不可变查询返回，旧正文保持到新结果就绪。临时浏览的原点/视口留在会话内存，已接受的正式保存沿原 saveTask 路径完成；继续阅读与离页最终保存等待它，不能靠取消旧写入换速度。首次空目录复用 300ms 反馈延迟，跳转沿用原有延迟，不叠加。

统计事实和 clear 由 UserDataStore 同版本取 Sendable 值、合并准备兼容性与可见候选；相关历史冷读仍要一次解析，未增加日期持久索引或 CloudKit 字段。范围请求在准备结果上按事实的 local_day 选择，再把统计所需的最小 exposure（活动跳转的原起点）送给 Rust，目录覆盖仍用完整 exposure。资料仅取该范围事实涉及的键；日期详情、小组件与 Siri 复用同一事实准备 owner，连续日/历史状态保留完整历史输入。纯读取不 drain writer；同范围旧内容静默更新，清除与未知导入不保留不可信旧数。单书所选范围先显示，资料/章节独立加载，累计按书/事实版本复用、时段随后补齐，版本不一致不得拼装。

重测 1.7 时，分别记录数据库等待、固定查询执行与窗口排版耗时。旧版 TEMP 建连及填充阶段已移除。

## 隔离开书诊断

- Release 测量用显式的 `READER_OPEN_DIAGNOSTICS` 编译条件。测量页使用正式开书路径，等待变更唤醒，按既有门槛显示准备页并过渡到阅读，统计异步启动。测量页按小书、长书计数，日志记录测量模式与样本类型。诊断构建启动时使用 `--reader-open-benchmark --reader-open-session <有效 UUID>`（可另加 `--reader-open-mode resume/first/import` 等测量选项），不要添加 `--ui-testing` 或任何 `--ui-test-*` 参数。缺失/非法 session 会显示错误，不使用正式书库作为回退。
- `LaunchEnvironment` 的开书测量参数解析、benchmark 界面及独立 AppDataService 的创建只在 `READER_OPEN_DIAGNOSTICS` 下编译；隔离正文缓存、用户库阅读数据、source defaults 和临时小说根，同一 UUID 重启复用隔离数据，新 UUID 开新测量。普通 Release 不识别 UI 测试参数，也不含这些诊断启动开关；带诊断条件的专用构建不可用于 TestFlight 上传。
- 示例（固定已有模拟器，无需新建）：用 `-configuration Release 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) READER_OPEN_DIAGNOSTICS'` 编译并安装后，`xcrun simctl launch FFA6F448-E09C-4885-B59C-53C5E07185F5 dev.moonread.Moonread --reader-open-benchmark --reader-open-session "$(uuidgen)" --reader-open-mode resume`。进入“开书测量”且“小书／长书”出现，说明已走过“准备隔离快开缓存”；只看到该提示不能算准备成功。



300ms 沿用局部反馈防闪烁的体验门槛；800ms 区分短准备与需要进度/暂停的长等待，均非系统规定或性能承诺。准备期间仍持续工作，不设最短展示时长。诊断方法与后续优化见[性能设计](../engineering/performance.md)。
