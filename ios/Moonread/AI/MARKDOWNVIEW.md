# MarkdownView 验证依赖

UIKit 文本块使用 [MarkdownView](https://github.com/Lakr233/MarkdownView)。[MoonreadAI](../../Packages/MoonreadAI/Package.swift) 固定直接依赖，Litext 通过 workspace mirror 使用补齐隐私清单的修订。各包版本与源码提交见[工程锁文件](../../Moonread.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)，许可见 [MarkdownView MIT 原文](../../Packages/MoonreadAI/Sources/MoonreadAI/Resources/MARKDOWNVIEW-LICENSE.txt)与[第三方声明](../../../THIRD_PARTY_NOTICES.md#swift-包)。

仅使用 MIT 库 API。FlowDown 为 AGPL，仅阅读缓存、测量和保留视图的设计思路，没有复制其源码。ListViewKit 属于尚待用户决定的第二步，当前未接入。

应用层通过公开的 `applyDocument`、解析节点、Litext 附件及绘制接口恢复三级标题字号、普通列表编号并去除强调下划线；不访问库内私有视图或修改依赖。代码块行号按本轮设计保留为已知差异，当前公开 API 没有关闭选项。
