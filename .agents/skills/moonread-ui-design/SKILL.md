---
name: moonread-ui-design
description: 在月读中提出、评审或调整原生界面、导航、设置入口和宽屏方案时使用，包含交互 HTML 原型的准备与对照。
---

# 月读界面设计

- 先说明用户任务和提出它的依据。新增入口、选项或状态逐项对应用户需求；还在讨论的做法标为候选。行为改动先写最简单的规则，阈值和例外需要设计、源码或实测依据。
- 使用[界面设计方法](references/interface-guidelines.md)，先查同位置的原生控件、容器和默认间距。替换旧元素时查真实用途和已接受的同类页面取舍，按用户任务决定是否需要替代入口。疑似平台限制时与同场景系统 App 对照，选能完成任务的最短退路。
- 新增或重做视觉方案先做可交互 HTML 原型。在原型说明中附「元素（位置）｜系统组件或项目共享组件｜可操作状态」对照表，逐项写明每个主要元素的组件名。方案文档引用同一张表。原型中仅作示意的外观就地标注，用可切换状态呈现差异。原型按系统真实外观画，避免拿静态尺寸截图矩阵代替操作。预览服务按[开发环境](../moonread-dev-env/SKILL.md)的版本约定运行。
- 实现时按原型说明中的组件对照表使用指定的系统或项目共享组件。原型外观与系统表现冲突时，保留组件的系统外观，在交付报告中写明涉及的元素和实际差异。不按原型像素自绘替代控件，也不为此修改控件内部尺寸、底色或圆角。
- 宽屏方案明确要对照的手机基线，检查正文、设置、导航及返回时的影响。对照[样式归属](../../../docs/dev/design/foundations/ui-inventory.md)、[设置分组](../../../docs/dev/design/settings/settings.md)和[最低系统](../../../docs/dev/engineering/ios-support.md#moonread-的工程基线)。写或审 SwiftUI 时使用[SwiftUI 专项技能](../swiftui-expert-skill/SKILL.md)。
- 用户配色、宽屏选中项、导入默认根、系统可见范围和店面行为以产品规则为准，分别查[配色](../../../docs/dev/design/foundations/themes.md)、[设置](../../../docs/dev/design/settings/settings.md)、[TXT 分享与默认打开](../../../docs/dev/data/README.md#txt-分享与默认打开)、[系统集成](../../../docs/dev/engineering/system-integration.md)与[AI 设计](../../../docs/dev/design/ai/conversation.md)。新增设置时说明任务、归属页、适用范围、默认值、本机或同步、旧数据兼容和就近入口。同一共享界面受影响时先说明涉及的页面，再按影响复核。已批准的新行为写回相应专题，引导变化也同步更新[现有提示表](../../../docs/dev/design/library/onboarding.md#使用指南与一次性提示)。
