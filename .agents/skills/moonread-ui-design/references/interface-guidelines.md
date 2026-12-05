# 界面设计方法

已采用的布局、组件和语义色见[界面样式与归属](../../../../docs/dev/design/foundations/ui-inventory.md)。交互原型与宽窄屏评审从[界面设计入口](../SKILL.md)开始。

## 选系统组件

先查同位置的原生容器、控件、导航、搜索与状态组件。使用系统 SF Symbols，图标保持简单。完成、空与错误状态可用 `ContentUnavailableView` 等系统样式。只有系统无等价能力时才自绘，例如正文分页、双页和纸张纹理。

在共享组件内改进样式，比较它在其他调用页面的表现。导航栏、标签栏和工具栏先确认 owner，把页面变化限制在当前呈现范围。可左滑的主题圆角分组页沿用共享 `ThemedGroupedList`，用系统红色呈现破坏性操作。具体实现见[现有列表样式](../../../../docs/dev/design/foundations/ui-inventory.md#颜色从哪里来)。

## 菜单、确认与状态

- 一件具体且不可撤销的操作使用系统居中 `.alert`。标题直接说明对象，有额外后果时才加说明。破坏性按钮采用具体动词和 destructive 角色，提供取消。
- 用 `Menu` 提供同一按钮下的多个动作。确实需要确认且有多个业务选项时才用 `confirmationDialog`，挂在触发按钮上。取消独立于业务选项。
- 已有真实撤销或可从最近删除恢复的操作可以直接执行。不可恢复的左滑操作须确认。文件删除以实际移到最近删除成功为准，失败的确认及数据后果见[书架删除](../../../../docs/dev/design/library/library.md#操作入口)。[备份导出与缓存清理](../../../../docs/dev/design/settings/settings.md#数据管理与存储空间)使用各自的现有规则。
- 配置和钻取用 List/Form。主要操作用按钮，进度用进度视图，错误与警告用独立状态或局部摘要，说明用相关 footer。按任务组合，破坏性操作放独立区域并说明作用范围。每个任务区突出一个主要操作。等待的反馈沿用[真实任务和加载样式](../../../../docs/dev/design/foundations/motion-and-moon.md#加载与真实进度)。

## 新增设置项

- 先确认用户需要持续修改什么。持续偏好有一个归属页，就近入口复用同一个 model、默认值和保存流程。导入、导出、清除是操作，同步中和失败是状态。分组按用户任务，现有归属从[首页分组与顺序](../../../../docs/dev/design/settings/settings.md#首页分组与顺序)找。
- 首页用一行摘要帮助定位任务，细项在任务页，同类对象用列表。先判断能否归入现有任务，是否只需就近动作或说明。独立且可理解的任务领域才增加一级入口。
- 描述默认值、适用对象、本机或同步范围，以及已有数据的影响。设置、动作、范围和错误直接面向用户说明。默认开启的已有能力沿用真实的发送、账户切换、覆盖和删除确认边界。未实现的功能不占位。
- 系统 Widget 偏好由系统配置持有。新增来源、服务或同步数据时，先检查现有任务页能否容纳。单书恢复在对象旁完成，新增同步事实先更新 iCloud 范围说明，AI 服务沿用连接分组和默认用途。按[系统入口](../../../../docs/dev/design/settings/settings.md#系统与宽屏能力的入口)和[宽窄共用状态](../../../../docs/dev/design/settings/settings.md#设置导航与任务呈现)复核。原型和评审完成后，把获准的行为写入对应产品页。按需使用[协作](../../moonread-collaboration/SKILL.md)和[验证](../../moonread-verification/SKILL.md)。

## 系统能力与回退

查工程锁定的 SDK 及 API availability，按[最低系统与实现边界](../../../../docs/dev/engineering/ios-support.md#moonread-的工程基线)确定可用性。优先使用新系统标准组件，回退集中在平台边界，旧系统沿用自己的原生控件和材质。按相同任务对照，正文保持稳定纸面和清晰文字。评估提高系统下限时核对真实设备、依赖与维护成本。

## 自定义尺寸与配色

自定义布局按共同间距和圆角建立层级。下列是设计参考，已采用的值见[结构规则](../../../../docs/dev/design/foundations/ui-inventory.md#结构规则)。系统组件管理自身的内部尺寸。

| 类型 | 建议统一值/规则 |
| --- | --- |
| 间距尺度 | 4、8、12、16、20、24、32pt；2pt 仅作图形细部调整，不用于随机填补页面 |
| 页面/表单 | 自定义页面标准内容边距 20；紧凑工具/输入内部 12–16；相关项目间 8–12；章节间 24–32。实际按语义选择 |
| 圆角 | 小状态块 8、输入与普通表面 16、独立浮层 20、pill 全圆；系统 sheet 的外轮廓由系统优先决定 |
| 边框 | 自定义输入描边 1pt；纯分隔线用原生 Divider 或按显示比例取 1px；聚焦只改绘制不挤压内容 |
| 操作触区 | 常规图标按钮至少 44×44pt；图形本身可更小；大字时允许内容撑高 |
| 字体层次 | App 用系统 text style 和 Dynamic Type；阅读排版独立保存，不作为主题的一部分 |
| 阴影 | 普通书架行和正文不用阴影；浮层优先系统材质，自绘阴影仅建立层级时使用 |
| 特殊阅读参数 | 正文 16pt 边距、22pt 信息栏、底部渐变、104pt 编辑器最小高度等按真实用途管理，不强行四舍五入到通用间距尺度 |

用 OKLCH 的感知明度、色度和色相试配，浅深两槽独立设计。转换为 sRGB 后检查实际对比。普通文字可参考 4.5:1，正文争取 7:1 以上，再用夜间长文确认舒适度。降低正文亮度时同时查看批注、普通搜索命中及当前命中，另测材质叠加、禁用、选中、破坏性操作和高对比度。现行色值和实测范围见[配色方向](../../../../docs/dev/design/foundations/themes.md#配色方向明快温软可爱)及[界面验证](../../moonread-verification/references/system-ai-ui.md#模型目录消息呈现与主题)。[W3C OKLCH](https://www.w3.org/TR/css-color-4/#ok-lab) · [WCAG 对比度](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)

原型对推入、弹层和交互取消确认 appearance 作用域。新文案用语义方向并允许换行，在长英文、大字号与从右到左的布局中预留空间。当前三语与原文约定见[本地化](../../../../docs/dev/design/foundations/localization.md)。

## 图标与纹理制作

改夜读母版时重新派生默认、深色和单色三套矢量层，共用完整画布和几何。在 Icon Composer 设置高光、阴影和材质，从系统结果导出小尺寸及各外观预览，核辨识度。复核 26、27 两代外观，透明图标考虑壁纸。源图保留平面分层，不预画材质和平台遮罩。[当前母版与图层](../../../../docs/dev/design/foundations/app-icon.md#icon-composer-组合稿) · [Apple App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons) · [Apple Icon Composer 制作流程](https://developer.apple.com/videos/play/wwdc2025/361/)

制作配色纹理时保留原 RGBA 与完整枝叶轮廓，从自然透明区或弱 alpha 走廊拆层。必要时在原有透明边缘羽化。分别检查参考画布、短容器和宽屏，不拉伸植物或在双页页缝重复铺图。现有的混合和尺寸参数由 [Rust descriptor](../../../../docs/dev/design/foundations/themes.md#绘制与资源)持有。新 SVG 按[本机构建参考](../../moonread-dev-env/references/local-build.md#图片资源)核对资源编译。
