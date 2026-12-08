# 界面样式与归属

下面记录当前角色和尺寸来源；完整配色与继承规则见[主题模型](themes.md)，验证范围见[验证记录](../../engineering/verification.md)。

## 颜色从哪里来

颜色由 Rust 的 [themes](../../../../crates/moonread-core/src/user/themes/mod.rs) 定义和解析，经 Swift 的 [Theme.swift](../../../../ios/Moonread/Shared/Theme/Theme.swift) 映射为原生颜色。已删除旧 ReaderPalette 和根级 tint(.primary)。系统来源保留原生语义颜色；预设和自定义使用完整 sRGB 角色。

| 界面 | 使用角色 | 平台处理 |
| --- | --- | --- |
| 书架、设置 | canvas、surface、ink、secondary、accent | 原生 List/Form/Tab，内容背景和列表行接入主题；系统拥有控件内部间距 |
| 书架管理 | canvas、surface、ink、secondary、accent、separator、destructive、moon/maria | 标准居中导航标题，右上角原生 `＋`；原生 insetGrouped 列表使用独立紧凑 Label 行，默认 24pt 图标，行内边距由原生列表决定，名称与来源双行对齐；动态字号自然撑高，不使用首页的大图标行或悬浮标题 |
| 书架小说与找书 | accentSurface/accent、ink、secondary、input、search、separator、moon/maria | 预设装帧与文件夹封面共用绘制。主题色用于书目和目录、名称索引、文件获取状态与操作，搜索命中使用 search。集合布局、行尺寸和来源文字见[首页与书架](../library/library.md) |
| 正文与信息栏 | paper、ink、secondary | UIKit 与 SwiftUI 接收同一阅读作用域；动态 UIColor 只更新绘制，正文存储不重写 |
| 正文底部渐变 | paper → 透明 | 更新 CGColor，不改变渐变位置和高度 |
| 目录、书签、标注与批注 | surface、ink、accent、secondary、separator、destructive | 当前章标题与字数都用 accent，其他章字数用 secondary；章节输入区同样采用 input 与 border/focus；删除保留文字与图标 |
| 搜索 | surface、input、ink、secondary、border/focus、separator、accent/accentSurface、selected | 摘要使用原生 SwiftUI AttributedString 显式设置 ink；普通命中用 search，选中命中与正文都用 searchCurrent；当前行底色用 selected，标注用独立 annotation |
| 批注 | surface、raised、input、ink、secondary、border/focus、selection | 原生控制器显式设置主题与键盘明暗；输入和摘录圆角统一为 16 |
| AI 对话与列表 | canvas/surface、raised、input、accentSurface、ink、secondary、accent/onAccent、border/focus、selected、destructive、success、moon/maria | 对话列表为 plain List：标题＋右侧时间或运行状态，下一行为最新可见消息摘要，关联书名用小字；对话页用户气泡 accentSurface 靠右，回复无底框；输入框 1pt border/focus，发送与停止为 accent 实心圆；阅读弹窗沿用阅读作用域的 surface；阅读月亮使用固定品牌色和纸色间隙，状态角标颜色按主题语义。细则见 [AI 阅读助手](../ai/conversation.md) 与[对话错误与单次操作确认](../../ai/rendering.md) |
| 空态、关于 | moon、maria、secondary、paper | 月亮使用矢量路径、固定品牌色和静止姿态；对话列表与书架的整页空态使用系统 `ContentUnavailableView` |
| 阅读封面／扉页 | paper、ink、secondary、accent；品牌固定色 | 书名与封面居中、细分隔线和小字号落款；封面与书架共用用户图片／预设／文字兜底，页面其余部分使用阅读主题。正文准备阶段复用这一画面，较慢任务在底部显示原生加载进度 |
| 启动页 | 系统启动背景、App 主题 canvas、LaunchSeal（桌面图标渲染） | 系统静态图与 App 首帧使用同一张 120pt 桌面图标；主题与本地首页快照就绪或错误后（根等待上限1s、封面子预算150ms），底色和图标一起250ms原地淡出，减弱动态缩短至 120ms；首页同步可用，回前台不重播 |

应用自绘内容的文字层级显式读取 ink/secondary，包括书架文件名与路径、目录与笔记摘要、搜索标题/结果数量/摘要、空态和准备状态。不能用通用 `.primary/.secondary` 代替配色中的独立角色。自绘分隔线使用 separator；自定义返回、撤销、准备与加载浮层在预设/自定义配色下使用 raised，选择系统配色时保留系统材质。

带左滑操作的圆角分组页（字体、配色、阅读数据、书架管理、筛选条件与排序）由原生 `UICollectionViewListCell` 承载，`UIBackgroundConfiguration.listCell().updated(for:)` 接收主题 surface，系统负责分组与左滑时的形状。字体页保留原生文字配置，其余四页通过 `ThemedGroupedList` / `UIHostingConfiguration` 复用 SwiftUI 行内容；不使用替换背景视图、固定圆角、全局 appearance 或私有视图遍历。删除／移除的左滑 action 和编辑删除控件用系统红色，不继承 accent；确认和实际修改仍由各页负责。普通 plain 列表和没有左滑的页面不因此更换容器。

搜索 List 的行背景、分隔线和间距修饰放在几何观察器外层，使列表能读取到行样式；列表自身也显式设置 surface。深浅截图验证普通结果行与面板同底色，选中行使用 selected，防止只改文字后仍残留系统黑/白色列表。

原生导航、菜单、键盘、控件内部和玻璃仍由系统绘制。搜索 Tab 的入口、输入框、token 和取消按钮由系统 `searchable` 绘制，不使用阅读搜索面板的自定义输入样式；结果文字和命中继续使用主题角色。`ThemeSurface` 内的系统语义色是“系统配色”的映射；透明绘制层/遮罩不是独立色板；主题编辑器中的色块展示被编辑配色的值。桌面图标是静态平台资产。不能把系统材质某一帧的 RGB 当作固定色。

iOS 26 起，共用书籍集合、独立配色／字体／筛选／书架管理列表和 AI 消息的滚动视口延伸到导航栏，首项位置和滚动边缘由系统处理。完整最近阅读显示顶部重试时，列表从提示下方开始；阅读设置与阅读数据的列表也从各自固定控件下方开始。AI 全页沿用 canvas，面板沿用 surface，阅读器展开工具时继续使用纸色导航栏，批注编辑沿用表单边界。此前的系统版本沿用原有外观。[系统导航栏与滚动边缘](https://developer.apple.com/videos/play/wwdc2025/284/?time=627)。

阅读数据页的“全部 / 不在书架上”是主题色筛选胶囊，选中用 selected/accent、未选用 surface/secondary；搜索仍为原生 searchable。选择态保留返回和完成，暂隐藏 Tab，原位置显示 raised 悬浮胶囊操作栏；完成或离开页面恢复 Tab。普通内容行用 surface/separator，页内确认区用 canvas，需要处理摘要用 surface，处理中浮层复用 floatingBackground；不额外重绘系统导航或标签胶囊。

## 弹层工具栏

纯浏览弹层在右上提供「关闭」，编辑弹层在左上取消、右上确认。使用 `SystemToolbarButton` 表达关闭、取消和确认语义，显示交给当前系统。搜索工具的收起和关闭各有入口。

## 结构规则

[LayoutTokens](../../../../ios/Moonread/Shared/Theme/Theme.swift) 管理 8/12/16/20/24 间距角色、44pt 操作触区、16pt 输入圆角、20pt 浮层圆角和 1pt 边框。主题不能覆盖结构。

| 部位 | 当前值/约束 |
| --- | --- |
| 书目行 | 标题/状态 8，行上下 8；来源两行间 4 |
| 正文 | 上 16、左右 16、下 4；紧凑信息栏 22；字号/行距由阅读设置管理 |
| 工具覆盖层 | 操作触区 44；顶部使用原生导航返回、居中书名和纸色导航背景，显隐不重排正文；底部沿用原生工具 sheet；显示工具不改变正文区域 |
| 搜索 | 输入圆角 16、描边 1、选项圆角 8；sheet 圆角 32；紧凑档按药丸与工具实际内容测量，详情用原生大档，展开期间保留起始高度 |
| 批注 | 外边距和块间距 20，摘录内边距 16，输入最小高度 104；聚焦只改边框色 |
| 标注底纹 | 按字身绘制，圆角 min(2, 字身高度 × 0.1)，不包含额外行距 |

实现时按[原型说明中的组件对照表](../../../../.agents/skills/moonread-ui-design/SKILL.md)使用指定的系统或项目共享组件。原型外观与系统表现冲突时，保留组件的系统外观，在交付报告中写明涉及的元素和实际差异。不按原型像素自绘替代控件，也不为此修改控件内部尺寸、底色或圆角。

正文、普通列表不增加装饰阴影。渐变距离、文字装饰和编辑器最小高度属于各自场景，不机械替换成通用间距。

全文搜索和配色名称使用各自页面内的点击规则。点击输入区域外释放 `FocusState`，收起键盘并恢复普通边框，外部按钮仍执行其原操作。输入区域包括清除等自身附件，框内光标和选字不收键盘。列表和表单保留原生拖动收键盘，切换章节、书签、笔记页签也结束编辑。规则只作用于当前页面，不向全 App 广播 `endEditing`。章节搜索使用系统 searchable 和交互式收键盘，见[阅读工具](../../reader/tools.md)。批注继续由原生编辑表单处理输入边界和键盘，不重复叠加手势。

## 动效归属

`MotionTokens` 与实际等待组件见[动效与真实进度](motion-and-moon.md#共同动效参数)。原生导航、sheet、分页和键盘由相应系统控件计时。

## 系统组件与共享状态

月读用 SF Symbols、系统导航与搜索、原生菜单、居中状态与原生进度控件。正文分页、双页和纸张纹理使用专有绘制。设置和目录使用原生 List/Form，进度和失败显示在对应任务处。编辑与选择页复用 `SystemToolbarButton`，iOS 26+ 使用系统角色，旧系统保留原生 ×／✓ 与无障碍名称。

导航状态归场景的根 Tab 和导航栈持有。局部页面只控制自己的呈现边界，见[设置与顶层结构](../settings/settings.md#顶层结构)和[阅读工具呈现](../reader/panels.md#呈现状态与动效)。

书架文件、书架移除和筛选条件组的确认见[书架操作](../library/library.md#操作入口)，缓存清理和备份见[数据管理](../settings/settings.md#数据管理与存储空间)。
