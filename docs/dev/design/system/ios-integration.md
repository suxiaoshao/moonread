# iOS 系统集成

更新：2026-10-26 确认 1.3 的系统展示默认值。月读通过系统搜索、续读、快捷指令和小组件帮助读者找到并继续同一本书，复用 App 的开书、恢复位置和统计行为。[设置归属](../settings/settings.md#系统与宽屏能力的入口) · [运行合同](../../engineering/system-integration.md)

## 系统搜索（1.3）

各入口的本机展示范围与系统发布条件见[系统续读技术合同](../../engineering/system-integration.md)。

设置 → 阅读 → 系统集成提供默认开启的「在系统搜索中显示小说」和本机书架排除。同正文任一已知来源被排除，就不自动索引或提供续读建议。用户仍可在 App、小组件配置和快捷指令中显式选择。搜索展示已识别书目的书名、作者、标签及允许展示的封面、章节和进度。索引库不含正文、简介、批注、路径或精确时间。

系统使用完整书名查找的行为已有验收，中文部分匹配受 iOS 限制。App Entity 继续支持部分书名及拼音。设置页分别显示准备、提交中与已提交的书目数量。iOS 决定搜索结果何时出现。[索引范围与失效](../../engineering/system-integration.md#各消费者的范围)

## 书架索引后台任务

全量索引共用串行 worker；正文准备和阅读租约共用前台闸门，索引先查询有无可处理的下一本，没有就结束；有候选才与最近阅读恢复一样等待前台占用释放，提示「等待当前操作完成」（不只包含阅读）。索引实际等待后重新查询 inventory，不沿用可能已过期的候选；开书失败或取消也释放闸门并自动继续，不依赖页面或前后台切换唤醒。阅读准备优先，低电量或 serious／critical 热状态暂停。iOS 26+ 用户点按发起的索引用 `BGContinuedProcessingTask` 显示系统进度和取消；自动索引、iOS 18–25 前台运行，退后台保存暂停状态，由充电时的 `BGProcessingTask` 续跑，实际时间由系统决定。处理过期不丢已完成身份，未完成文件下次重算。

未获得系统后台调度资格时仍可在前台完成。任务标识、注册和回调归属见[后台接线](../../engineering/system-integration.md#系统索引与后台任务接线)。

## 小说信息导入后台任务

数据管理的小说信息区固定提供「导入信息」「导出信息」两个系统按钮；未结束任务存在时暂不可新建导入，从按钮下方独立任务区域查看阶段和进度。完成后保留轻量结果摘要及「查看结果」，更多菜单可移除记录，经确认仅清任务记录和临时资料包，不撤销已导入资料。新导入替换上一份已完成任务。关闭页面或完成详情的「完成」只离开页面，逐书比较与字段选择布局沿用现有实现。图标使用 SF Symbols，菜单、确认、进度分别使用系统 Menu、alert 与 ProgressView；不以页面自绘控件替代。

主 App 持有一条导入任务，页面可关闭再返回；接收和准备预览、确认后保存和改名分别是两段系统执行。iOS 26 及以上申请 [Continued Processing](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados)；系统拒绝时仍可前台执行，未获得后台资格而离开前台则暂停。较早系统使用有限的 UIKit 后台执行时间。待确认释放资格；停止或系统到期不会自动再申请。进程终止后重新预览和确认，不重放旧保存或改名。真实设备的锁屏、后台调度、系统停止和云同步仍待验收。

## 小说信息清除后台任务

明确确认后才申请系统执行。iOS 26 及以上使用独立的持续处理标识，较早系统使用有限的 UIKit 后台时间。前台没有获得资格仍可执行。整批只提交一次，应用内仅显示不定进度。进入后台无资格或到期时请求停止，提交前中断可以手动重试，已经提交仍显示成功。收起任务不会取消操作，换户或重启应用不接续旧请求。

## 系统能力与状态

| 状态 | 系统能力 | 月读用途与边界 |
| --- | --- | --- |
| 1.3 已接线 | 主屏幕/锁屏小组件（WidgetKit） | 桌面、锁屏、待机默认显示书名与进度，首版文字封面；用户自行添加。共享轻量快照，允许短暂陈旧，不依赖秒级刷新；不做默认隐藏/显示详情开关，重启首次解锁前等平台限制如实降级 |
| 1.3 已接线 | App Intents / App Shortcuts | 继续阅读、打开指定书、查看统计；Siri 可说书名、直接回答今天/本周时长，允许未排除的已读书续读 donation。只进入正文还不能立即算一次有效阅读；需复用实际正文计时与正式续读规则 |
| 1.3 已接线 | 控制中心、锁屏按钮、操作按钮（Controls） | 复用“继续阅读”动作，供用户配置系统入口；避免与小组件创建不同的续读规则 |
| 1.3 已接线 | Spotlight 书籍检索 | 以书名、作者、标签找到书并打开；使用设备私有索引。默认开启，设置提供开关与书架排除，无 onboarding 选择；未识别正文 SHA 的书先不公开，首版不索引小说全文或私人批注；删除/改名/来源失效要同步处理 |
| 已接线 | 听书与系统媒体控制 | 听书使用 Now Playing、锁屏及耳机控制，支持后台音频。普通文本阅读不申请音频驻留。[听书行为](../../reader/tools.md#听书) |

阅读会话的实时活动、灵动岛和 Handoff 见[系统候选](../../../roadmap.md#ios-系统集成候选)。

当前代码已有原生文件选择/文档打开、分享导出、TXT 分享接收扩展、选字系统查询与翻译等基础集成。分享接收用 App Group 原字节暂存，由主 App 自动导入固定根目录，复用同名确认；不在扩展执行全文解析，详见[分享接收](../../data/README.md#txt-分享与默认打开)。1.3 已接入 WidgetKit、App Intents 与 Core Spotlight；ActivityKit 和 Handoff 仍是提案，不属于当前能力。无独立 Watch App、CarPlay 或通知提醒需求，不因系统支持就增加。

首次解锁前，受保护数据按系统限制显示占位。画廊显示合成书名；用户添加后默认展示允许的书名与进度。系统集成不调用月读 AI 或上传正文。

## 小组件（1.3）

桌面与锁屏小组件提供继续阅读、最近阅读和统计。V7 的续读小／中为 A，最近双本中号为 A，四行大号为 B，统计中号为 B，锁屏圆形／矩形／行内及待机为 A。可以选最近一本或指定书；指定书不可用时不会换成另一本。查看全部进入最近阅读，统计进入总览。使用已有封面和共享回退样式；未知进度不画 0%，未知统计不显示 0 分钟。画廊使用合成数据，色彩随 App 主题与系统染色，背景可移除，由系统绘制待机时钟与低光。

控制中心、锁屏按钮、操作按钮共用「继续阅读」。五项 Siri 与快捷指令为继续阅读、我的书架、搜索小说（可选关键词）、阅读统计、打开小说，支持三语。我的书架打开内置根，搜索进入 App 搜索页，系统「打开月读」的统计目标打开统计总览。Siri 可直接回答今天／本周已结算时长，读取失败如实提示。另有两个只在快捷指令 App 中可用的阅读数据备份动作。[系统消费者与路由](../../engineering/system-integration.md#各消费者的范围)

小组件用主 App 发布的本机派生快照。最近阅读与统计各自更新；跨午夜、时区或周设置变化后，过期统计提示更新。小组件的 kind、版本、数据源与权限见[技术合同](../../engineering/system-integration.md)。V7 的最初兼容基线为 1.2 (10) `6ceef33`。Siri 识别、系统 Widget／Control 可见性、锁屏、进程归属、iOS 18 实机及真实 iCloud 交付由设备试用确认。

## 离线与空间管理的含义

- **保持下载**：#25 已决定不做 App 独立的主动离线管理，使用系统“文件”的“保持下载”。当前开书时仍按需下载并准备正文；入口可用性与长期保留能力由 iCloud／文件提供方决定，不保证永久驻留。
- **移除本机下载**：只回收云文件的本机副本，保留已确认存在的云端原件，下次阅读需要重新下载。iCloud 有 `evictUbiquitousItem(at:)`；外部提供方不能假定支持相同操作。
- **清理缓存**：回收派生正文和封面缓存；当前阅读页先保存并退出，导入和待续做任务持有的正文继续保留。再次阅读需要原文件。用户封面、批注、阅读位置、统计与源文件不归入缓存。
- 仅本地存在的小说不能用“释放空间”直接删除；真正删除小说仍是独立文件操作。未完成上传或无法确认云端原件时不回收唯一副本。

界面分别提供「移除下载」和「清理缓存」，对应本机副本与可重建缓存。[Apple 磁盘空间管理](https://developer.apple.com/documentation/xcode/reducing-your-app-s-disk-usage)

## 运行与验证边界

系统入口读取失败时回到可恢复页面，不静默打开另一部同名书。小组件刷新和系统入口可见性由系统调度。1.3 在同一批次接入 App Intents、Spotlight 与小组件。权限、共享快照、开书路由和失效见[技术合同](../../engineering/system-integration.md)，运行核对见[系统验证](../../../../.agents/skills/moonread-verification/references/system-ai-ui.md#系统入口与-ai)。

## 官方依据

- [WidgetKit](https://developer.apple.com/documentation/widgetkit)：小组件、实时活动界面与系统控件。
- [App Intents](https://developer.apple.com/documentation/appintents)：将动作与实体提供给系统体验。
- [Controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system)：控制中心、锁屏和操作按钮。
- [Core Spotlight](https://developer.apple.com/documentation/corespotlight)：设备上的私有内容索引。
- [NSUserActivity](https://developer.apple.com/documentation/foundation/nsuseractivity)：活动状态与 Handoff。
- [系统入口深链](https://developer.apple.com/documentation/widgetkit/linking-to-specific-app-scenes-from-your-widget-or-live-activity)：点按后进入对应内容。

以上依据于 2026-10-01 查阅。实际 API 范围见[iOS 支持策略](../../engineering/ios-support.md)。

## 技术合同与状态

已接入的索引后台任务仍按当前实现；1.3 App Entity、Spotlight、Controls 和 Widget 的共同数据源、失效、路由与平台边界见[系统集成技术合同](../../engineering/system-integration.md)，本节设计默认不表示已经实现。Live Activities/Handoff 仍是后续候选，不随小组件范围自动进入1.3。
