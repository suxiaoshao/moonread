# 开发文档

月读以舒服、连续的本地小说阅读为目标。产品介绍见[项目 README](../../README.md)，开发起步见[CONTRIBUTING](../../CONTRIBUTING.md)，取舍见[产品方向](product.md)，工作规则见[AGENTS.md](../../AGENTS.md)。`main` 对应线上 [1.13](https://github.com/suxiaoshao/moonread/releases/tag/v1.13)，当前开发分支为 [`release/1.14`](https://github.com/suxiaoshao/moonread/tree/release/1.14)。已实现行为以专题与源码为准，已确认但未实现的范围见[后续安排](../roadmap.md)。发布不等于所有设备、云端和长时场景已验收，具体证据见[验证记录](engineering/verification.md)。

## 按任务开始

| 要做的事 | 操作指南 |
| --- | --- |
| 讨论 Issue、提交 PR 或处理评审 | [协作](../../.agents/skills/moonread-collaboration/SKILL.md) |
| 全面升级依赖、工具链和执行环境 | [范围与验收标准](engineering/repository.md#全面升级) |
| 构建、选设备或预览设计稿 | [开发环境](../../.agents/skills/moonread-dev-env/SKILL.md) |
| 选定向回归、查性能或验证真机 | [验证](../../.agents/skills/moonread-verification/SKILL.md) |
| 提出界面方案、做交互原型或适配宽屏 | [界面设计](../../.agents/skills/moonread-ui-design/SKILL.md) |
| 编写、修改或审阅 SwiftUI | [SwiftUI Expert](../../.agents/skills/swiftui-expert-skill/SKILL.md) |
| 准备发布材料、截图或 TestFlight | [发布](../../.agents/skills/moonread-release/SKILL.md) |

## 工程与发布机制

- [系统集成技术合同](engineering/system-integration.md)。
- [架构与规则归属](engineering/architecture.md)：Rust/Swift 单一 owner、正文身份、坐标与持久化演进。
- [Nix、Xcode 与运行环境](engineering/development.md)、[仓库与持续集成](engineering/repository.md)、[iOS 支持策略](engineering/ios-support.md)。
- [性能设计与待优化](engineering/performance.md)、[验证覆盖与证据边界](engineering/verification.md)、[验证历史](../history/verification-history.md)。
- [CloudKit 生产发布边界](data/cloudkit-release-checklist.md)、[TestFlight 工作流与分发状态](engineering/release.md)。

## 数据与同步

- [存储、文件书架与正文身份](data/README.md)。
- [同步、冲突与删除](data/sync.md)、[备份与缓存清理](data/backup-and-cleanup.md)、[最近阅读恢复](data/recent-reading-restoration.md)。

## 正文与阅读技术

- [正文准备与编码](reader/import.md)、[排版与阅读交互](reader/reading.md)、[目录、搜索、批注与导航](reader/tools.md)。

## 界面设计现状

### 视觉基础

- [界面样式与组件归属](design/foundations/ui-inventory.md)、[主题与纹理](design/foundations/themes.md)、[配色研究图](design/foundations/palette-study.svg)。
- [动效与月亮](design/foundations/motion-and-moon.md)、[应用图标](design/foundations/app-icon.md)、[本地化](design/foundations/localization.md)。

### 用户任务

- **书架**：[首页与文件夹书架](design/library/library.md)、[小说详情](design/library/book-details.md)、[首次使用与引导](design/library/onboarding.md)。
- **阅读**：[阅读弹层与工具](design/reader/panels.md)。
- **统计**：[阅读统计](design/statistics/overview.md)。
- **设置**：[首页分组与导航](design/settings/settings.md)、[支持月读](design/settings/tip-jar.md)。
- **AI**：[对话、入口与许可](design/ai/conversation.md)、[任务与结果复核](design/ai/tasks.md)、[连接与模型](design/ai/connections.md)。
- **系统**：[搜索、快捷指令、小组件及后台任务](design/system/ios-integration.md)。

## AI 技术合同

- [内部分层与存储](ai/architecture.md)。
- [Agent 执行](ai/agent.md)、[工具契约](ai/tools.md)、[原生搜索与生图](ai/native-tools.md)、[封面提取](ai/cover-fetch.md)。
- [消息呈现](ai/rendering.md)、[工具展示映射](ai/tool-presentation.md)。
- [供应商与身份](ai/providers.md)、[模型目录](ai/model-catalog.md)。
- [历史选型与 Pi 调研](../history/ai-integration-history.md)：固定证据不作为当前运行规范。

## 未决事项与历史依据

- [后续安排](../roadmap.md)：已定稿待实施、候选和暂缓范围的索引。
- [CloudKit 同步测试研究](../history/cloudkit-sync-testing.md)：模拟器、真机、schema 与私有库证据边界。
- 历史调研：[CI 缓存与测量边界](../history/ci-cache-history.md)、[元数据交换格式取舍](../history/metadata-exchange-history.md)；旧建议不构成当前实施承诺。
- 固定版本研究：[开源阅读器](../history/readers.md)、[主题参考](../history/theme-references.md)。
