---
name: moonread-ui-design
description: 在月读中提出、评审或调整原生界面、导航、设置入口和宽屏方案时使用，包含交互 HTML 原型的准备与对照。
---

# 月读界面设计

- 先说明用户任务和提出它的依据。新增入口、选项或状态逐项对应用户需求；还在讨论的做法标为候选。行为改动先写最简单的规则，阈值和例外需要设计、源码或实测依据。
- 使用[界面原则](../../../docs/dev/design/principles.md)，先查同位置的原生控件、容器和默认间距。替换旧元素时查真实用途和已接受的同类页面取舍，按用户任务决定是否需要替代入口。疑似平台限制时与同场景系统 App 对照，选能完成任务的最短退路。
- 新增或重做视觉方案先做可交互 HTML 原型。标出每个主要元素对应的系统组件、所在位置和可操作状态，用可切换状态呈现差异。原型按系统真实外观画，避免拿静态尺寸截图矩阵代替操作。预览服务按[开发环境](../moonread-dev-env/SKILL.md)的版本约定运行。
- 宽屏方案明确要对照的手机基线，检查正文、设置、导航及返回时的影响。对照[样式归属](../../../docs/dev/design/ui-inventory.md)、[设置分组](../../../docs/dev/design/settings-information-architecture.md)和[系统兼容策略](../../../docs/dev/engineering/ios-support.md)。写或审 SwiftUI 时使用[SwiftUI 专项技能](../swiftui-expert-skill/SKILL.md)。
- 用户配色、宽屏选中项、导入默认根、系统可见范围和店面行为以产品规则为准，分别查[配色](../../../docs/dev/design/themes.md)、[设置](../../../docs/dev/design/settings.md)、[数据与来源](../../../docs/dev/data/README.md)、[系统集成](../../../docs/dev/engineering/system-integration.md)与[AI 设计](../../../docs/dev/design/ai.md)。新增设置时说明任务、归属页、适用范围、默认值、本机或同步、旧数据兼容和就近入口。同一共享界面受影响时先说明涉及的页面，再按影响复核。已批准的新行为写回相应专题。
