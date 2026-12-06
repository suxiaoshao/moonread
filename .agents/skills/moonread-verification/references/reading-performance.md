# 开书、正文、工具与性能回归

## 验证方法

按当轮受影响范围完成必要构建、关键回归和授权范围内的启动或安装，再交付试用。正文空间、翻页选字、窗口衔接、工具与键盘动画、定位返回需要查看真实画面，不能只检查数据库或按钮存在。

1. **核心连续阅读**：使用原创合成文本，约 5/30/100 MiB 各往返定位 200 次，记录窗口字节上限、读取中位数和 p95。该测量不包含文件提供方和平台首屏布局。
2. **原生窗口与排版**：连续前后替换有限窗口，核对实际渲染文本和原句位置；覆盖长段 Unicode、标题、不同字体、横竖尺寸与续段，确认页边界无重叠或遗漏，复制不含排版后文。
3. **交互与位置**：覆盖设置即时变化/重启、前后章/百分比/历史、纠错重建、返回取消/完成、搜索/目录互换；纸色、高亮或面板高度改变应只影响绘制与覆盖层。
4. **真机长时使用**：在对应授权任务中检查锁屏/控制中心亮度、热状态、内存趋势与耗电。不因本页列出场景而自动操作手机或采集 trace。
5. **根据问题定位**：只有出现稳定内存增长、卡顿或实际缺陷时才进一步用 Instruments 等工具分析，按证据调整预取、布局任务或页面回收；不无依据扩大常驻正文或更换排版引擎。



## 以实际阅读验证

- 从正在读的段落跳到另一章、一个搜索命中或书签后，能准确回到原处；操作面板本身不移动正文。
- 临时浏览中滚动、翻页、切后台或退出后，原续读记录保留；选择“从这里继续读”后才开始保存新的阅读位置。
- 选中章节标题可添加私人批注，并从笔记列表回到该标题；批注不意外高亮整章，也不因章节分组重复保存。
- 一万章级目录一次读取轻量元数据并惰性呈现；大量书签/搜索结果仍采用有界查询，正文继续使用有限窗口，打开面板不冻结阅读。
- 导入中打开目录、搜索和添加记录；暂停、恢复及完成去重后，记录与位置仍一致，部分内容不会被伪装成完整结果。
- 标注跨缓存块，改字号/旋转/切换模式后范围不变；评论仍对应原句；搜索高亮退出后不破坏永久标注。
- 浅色/深色、简中/英文、较大字号和 VoiceOver 下检查正文与工具，不仅验证数据库行或按钮是否存在。

## 采样与对照

`ReaderOpenDiagnostics` 由显式 `READER_OPEN_DIAGNOSTICS` 编译条件控制，正常 Release 关闭。诊断包若用于用户日常试用，不带 benchmark 或人为延迟参数；记录提交、工作区、编译条件、入口、书是否下载/命中缓存、热状态、字体/模式。日志/trace 可能含用户路径与数据，只保留本机忽略的 build 目录，不提交正文或凭据。

用同一单调时钟和 attempt ID 对齐 tap、fileReadable、routeRequested、push 完成、lease/worker、hash、reuseReady、snapshotRequested/Completed、windowPublished、layout、bodyDisplayOpportunity。现在首次 snapshot 区间已含 frame；后续 refresh 才有单独 frameRequested。`actorOpeningBegin`、`actorProjectionReady`、`actorFrameBegin/End`、`mainActorOpeningResumed` 分别定位入队、投影、窗口执行与主线程恢复。必要时细分 GRDB 读取、结果解码、字体构建/属性文本/TextKit ensureLayout、协调排队/进入 accessor。

display-link、onAppear、layout completion 都是程序代理，不能声称光学首像素或完整不透明。录屏逐帧另记准备扉页、正式封面、正文首像素、淡入结束；变帧率使用 PTS。Instruments 包含等待线程并对齐 signpost；inclusive 样本不可相加当 wall time，等待权重不可当 CPU。

日常交付优先在获准的测试来源中选小书与 20MB 以上长书各少量立即重开、等一会重开的对照，A→B→A 位置、翻页选字、冷首页立即开书和后台恢复。若仍复现，取已有 JSONL 的失败/成功各 2–3 次，先定位再考虑一次短 trace；不自动追加长真机循环。命中缓存的小阶段反复超过约 100ms、或相较稍等重开差约 100ms 可作定位线索，不是 SLA；少量样本不报告 P95。

专门性能实验需另按授权执行：同包交错消融、小/长书、首次/续读、热缓存/进程冷启、静止/云刷新、真实库/隔离库分组，每条件足量采样再报中位数、P95、最大值。重启进程不等于清空 OS 缓存。状态机用可取消延迟 gate 测 299/301、799/801ms、ready 与 timer 同轮、取消/旧 worker、push 中返回/取消 pop、无回调 watchdog、后台和错误；不修改原书、不延长协调访问、不拿测试延迟算性能。

首页内部测量尚需 `rootTaskStart/themeReady/localPrepareStart-End/shelvesReady/recentsReady/coverRequest-Ready/homeSnapshotCommitted/launchCoverFadeStart-End/scanStart-End/reloadChanged`，区分封面 memory/disk/generated/missing。先前录屏的视觉暴露窗口不能代替本地查询用时。超时、缺图/云端附件、无最近、初装欢迎书计数、真实增删、重复云通知、大字号/减弱动态和滚动锚点按受影响范围验证；证据集中记[验证历史](../../../../docs/history/verification-history.md#阅读界面与性能)。

最近阅读的共享排名在同一库快照中物化有效文件关系，再按书键匹配。查询性能分别记录首页十项的首取、翻页保存提交内的重取及其占窗口比例、完整列表取值；同时核对首页、完整列表与系统书目的顺序。翻页样本记录实际移动和完成提交数，查询耗时与整笔 writer 占用分开计。观察的可见性和写入竞争另行验证。

## 隔离开书诊断
- Release 测量用显式的 `READER_OPEN_DIAGNOSTICS` 编译条件。测量页使用正式开书路径，等待变更唤醒，按既有门槛显示准备页并过渡到阅读，统计异步启动。测量页按小书、长书计数，日志记录测量模式与样本类型。诊断构建启动时使用 `--reader-open-benchmark --reader-open-session <有效 UUID>`（可另加 `--reader-open-mode resume/first/import` 等测量选项），不要添加 `--ui-testing` 或任何 `--ui-test-*` 参数。缺失/非法 session 会显示错误，不使用正式书库作为回退。
- `LaunchEnvironment` 的开书测量参数解析、benchmark 界面及独立 AppDataService 的创建只在 `READER_OPEN_DIAGNOSTICS` 下编译；隔离正文缓存、用户库阅读数据、source defaults 和临时小说根，同一 UUID 重启复用隔离数据，新 UUID 开新测量。普通 Release 不识别 UI 测试参数，也不含这些诊断启动开关；带诊断条件的专用构建不可用于 TestFlight 上传。
- 示例（固定已有模拟器，无需新建）：用 `-configuration Release 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) READER_OPEN_DIAGNOSTICS'` 编译并安装后，`xcrun simctl launch FFA6F448-E09C-4885-B59C-53C5E07185F5 dev.moonread.Moonread --reader-open-benchmark --reader-open-session "$(uuidgen)" --reader-open-mode resume`。进入“开书测量”且“小书／长书”出现，说明已走过“准备隔离快开缓存”；只看到该提示不能算准备成功。

## 针对待优化路径的采样

| 场景 | 对照条件与观察 |
| --- | --- |
| **P1-2 AI 启动与会话列表** | 1/100/500 会话，消息 0.8/20KB，分开测普通冷启动与首次进入 AI 的可交互时间、actor／主线程等待及 RSS。会话数量与历史消息大小单独控制 |
| **统计与章节事实** | 在同一数据规模与日期范围下测固定查询耗时、内存和废弃请求数 |
| **P1-4 AI 长会话内存与长帧** | 缓存项/RSS、流结束/队列换 turn/胶囊消失/拖动结束复合时序。保留历史坏样本，未复现不算修复 |
| **P2-5 搜索规模** | 高频单字/无命中/regex/1MiB 长行/连续改词，首批、全搜、取消、结果数与 RSS。分批等待的估计不当实测 |
| **P2-6 云刷新与其他文件操作** | 393 本含未下载占位、后台变更/下载叠加开书，通知/扫描次数与入队等待；不为摘要/封面下载原书 |
| **P2-7 翻页选字与窗口交接** | 连续阅读、边缘选区拖动、数千批注、调字号/转屏/导入完成；P95/P99/最大帧、CPU、块数/RSS和录屏位置联合判断 |
| **P3-8 封面与首次长书冷态** | 393 本冷缩略图命中/解码栈/峰值字节；20MB+/100MB 冷页、下载、热降频下首块/EOF/RSS/取消与耗电趋势，热 SHA 不覆盖这些 |
| **MainActor 调度恢复** | 再复现时同时采主线程栈、视图失效和动画事件；先收窄等值发布/重复更新，不仅调 Task 优先级。旧约 337ms 的证据边界见[验证历史](../../../../docs/history/verification-history.md#阅读界面与性能) |
| **首页/目录结构更新** | 原 393 本目录列表/网格实际入口、冷揭幕后立即点书、真实更新时滚动；无动画不能代替锚点保护，不承诺所有结构变化零位移 |

单书读取分别记数据库等待、固定查询执行与窗口排版，TEMP 不再是当前测量项。

## 编码与正文身份

升级识别或解码依赖时，从 `crates/moonread-core/tests/fixtures/encodings/corpus.json` 的原创样本生成原始字节，经直接与渐进导入两条路径对照编码、规范正文和 SHA。保留旧简体 GB18030 固定 SHA 回归。
