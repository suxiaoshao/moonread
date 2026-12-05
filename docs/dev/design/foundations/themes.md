# 主题模型、结构规则与配色

状态：2026-09-27 首轮已实现。结构统一、颜色按配色定义，App 和阅读分别保存浅深槽位。现状见[样式盘点](ui-inventory.md)，调研依据见[主题参考](../../../history/theme-references.md)。

## 三个维度分开

| 维度 | 解决的问题 | 策略 |
| --- | --- | --- |
| 结构 | 元素之间多远、圆角多大、边框多粗、怎样运动 | 全 App 共用结构和动效规则，不因切换配色改变 |
| 明暗 | 当前采用浅色还是深色槽位 | App 可跟随系统/浅色/深色；阅读可跟随 App/跟随系统/浅色/深色 |
| 配色来源 | 选定明暗槽位使用谁的颜色 | App：系统/预设/自定义；阅读：跟随 App/系统/预设/自定义 |

“系统配色”指 Apple 动态语义颜色与默认控件着色，不承诺从壁纸、桌面图标着色或一个全局自选强调色读取主题。它与“跟随系统明暗”是不同选项。例如 App 可固定深色，同时使用系统深色语义色。

App 保存一份浅色配色选择和一份深色选择；阅读同样保存两个槽位，切换模式不覆盖另一个槽。可以给 App 选纸色浅色、雾紫深色，阅读则选系统浅色、薄荷深色。

## 数据契约

下列表示共享契约的逻辑结构。实际 [Rust/UniFFI 类型](../../../../crates/moonread-core/src/user/themes/mod.rs) 使用显式 appLight/appDark/readerLight/readerDark 字段保存槽位，PaletteId 指向指定明暗的完整调色板，ResolvedTheme 另携带高对比状态。

```text
Appearance = Light | Dark
AppAppearanceMode = System | Light | Dark
ReaderAppearanceMode = App | System | Light | Dark

AppPaletteSource = System | Palette(PaletteId)
ReaderPaletteSource = App | System | Palette(PaletteId)

AppearancePair<T> { light: T, dark: T }
AppThemePreferences {
    mode: AppAppearanceMode,
    palettes: AppearancePair<AppPaletteSource>
}
ReaderThemePreferences {
    mode: ReaderAppearanceMode,
    palettes: AppearancePair<ReaderPaletteSource>
}
ThemePreferences { app, reader }

PaletteDefinition {
    id, name, appearance,
    origin: Preset | Custom,
    colors: SemanticPalette,
    increasedContrastColors: SemanticPalette
}
ResolvedThemePlan { appearance, palette, contrast }
```

Rust 保存偏好、调色板与纯数据解析规则；平台输入系统明暗/对比度，核心返回解析计划。Swift 把系统角色和颜色数据映射到 `UIColor/Color`、材质与原生组件；不把字体对象、SF Symbols 名称或 UIKit traits 存入共享模型。没有引入 GPUI 依赖的必要。

自定义颜色以不透明 sRGB RGB 保存，颜色选择器禁用透明度，广色域输入转换到 sRGB。用户从完整配色复制后编辑，未编辑角色保留；对比不足在预览处显示提示，用户仍可保存并使用所选颜色。内置预设按可读性设计。系统来源保留语义角色，不永久保存某一帧的 RGB。自定义主题导入/导出不在首轮范围。

## 解析顺序与继承

1. 从未被 App 覆盖的系统环境取得 `systemAppearance` 和辅助功能状态。
2. 根据 App mode 得到 `appAppearance`，读取该槽的 App 配色来源。
3. 根据阅读 mode 得到 `readerAppearance`；`App` 取上一步明暗，`System` 取真实系统明暗，固定项直接取指定值。
4. 读取对应阅读槽。若为 `App`，使用 **App 在 readerAppearance 对应槽中的配色**；不机械复制当前另一明暗的 RGB。
5. 根据对比度解析完整角色，再交给所在界面作用域。继承是单向 `系统 → App → 阅读`，阅读不反向修改书架。

| 系统 | App 设置 | 阅读设置 | 结果 |
| --- | --- | --- | --- |
| 深色 | 跟随系统；深色=雾紫 | 明暗和配色都跟随 App | App 与阅读均为雾紫深色，使用各自 canvas/paper 角色 |
| 浅色 | 固定深色；深色=雾紫 | 明暗=系统；浅色=系统 | 书架为雾紫深色，阅读为系统浅色 |
| 深色 | 固定浅色；浅色=纸色、深色=薄荷 | 明暗=深色；深色配色=App | 阅读取 App 的薄荷深色槽；书架仍是纸色浅色 |
| 浅色 | 系统浅色 | 阅读固定深色；深色=自定义 | 系统/App 改色不覆盖这份自定义深色阅读配色 |

新增预设为纯黑夜间（`black-dark`，paper 为 `#000000`）、素白（`white-light`）和竹绿（`bean-light`）。旧六份预设和 ID 不变；派生色及高对比版本沿用生产函数。snapshot 上限为内置配色数量加 64 份自定义配色；纹理另存于本机阅读偏好，不进入配色定义。

初始 App 跟随系统明暗，浅深配色均为纸色；阅读完全继承 App。任何修改都不覆盖其他槽位，也不改变字号、行距、阅读模式和进度。

## 语义颜色

“统一”是角色与使用规则统一，不要求书架列表底色与阅读纸面逐像素相同。同一主题应有协调的 `canvas/surface/paper`，默认不再出现没有归属的第三套颜色。

| 角色组 | `ThemeSurface` 属性 | 用途 |
| --- | --- | --- |
| 表面 | `canvas`、`surface`、`raised`、`input`、`paper` | App 页面、分组/浮层、输入区、正文纸面 |
| 文字 | `ink`、`secondary` | 正文与主要文字使用 `ink`，次要说明使用 `secondary`。禁用状态沿用控件反馈 |
| 操作 | `accent`、`accentSurface`、`onAccent`、`focus`、`selected` | 按钮、焦点与选中背景。按压反馈由控件提供。导航栏与工具栏中的导航、工具与新建图标（齿轮、返回、×、…、定位、＋、新对话）由 `toolbarGlyph()` 显式使用当前主题 `ink`，作为工具栏层面的细化，根级仍为 accent；选中／当前状态、焦点与主要提交按钮保持 accent，破坏性操作保持红色 |
| 边界 | `separator`、`border` | 分隔线与需要可见边界的输入框；颜色随主题，宽度不变 |
| 阅读记录 | `annotation`、`search`、`searchCurrent`、`selection` | 分别用于标注、搜索命中、当前命中与选区，正文仍使用 `ink` |
| 状态 | `destructive`、`onDestructive`、`warning`、`success` | 保留含义，并结合文字/图标，不用主题主色替代所有状态 |
| 品牌 | `moon`、`maria` | 配色结构保留这两个角色；当前月光角色与桌面图标使用固定品牌色，阅读月光的间隙、状态角标取主题语义色 |

实心强调按钮使用原生 `.borderedProminent`，由 `ThemedProminentButtonStyle` 将 `accent` 与 `onAccent` 成对应用到背景、文字和图标。不能继承页面的普通 `ink`：浅色主题的深底需要浅字，深色主题的浅底需要深字；自定义配色同样使用自身的 `onAccent`。

系统材质使用语义策略而非“固定背景色”。选择原生 sheet、菜单、导航的材质时尊重系统，不为追求 RGB 一致覆盖整个玻璃表面。阅读面板继承阅读作用域的明暗、文字、输入和选择状态；若材质导致颜色失控或降低对比，可使用阅读 `surface` 的不透明内容区。降低透明度和提高对比度均需有可读结果。[Apple Color](https://developer.apple.com/design/human-interface-guidelines/color)、[Materials](https://developer.apple.com/design/human-interface-guidelines/materials)

结构由[当前布局和共享 token](ui-inventory.md#结构规则)持有，配色只改变颜色。

## 配色方向：明快、温软、可爱

这不是单一色相名称。明快与明度、清晰层次有关；温软通常来自克制的色度、温和的色相搭配及大面积低色度背景；可爱还来自圆润图形、适当留白和轻巧反馈。深色主题也可以温软，不需把夜间底面做亮。


提供 **纸色**（温暖、轻甜）、**薄荷**（清爽、安静）、**雾紫**（柔和、带夜色感）。每种浅深版本独立设计，避免大面积高饱和底色；新增纯黑夜间、素白、竹绿三个完整预设。下表是当前核心颜色；完整角色、高对比增强与校验位于 Rust。自定义配色增强对比若导致其他表面不可读，会保留已经校验的原色，避免破坏颜色关系。

| 预设 | canvas | surface | paper | readerInk | 次要文字 | accent |
| --- | --- | --- | --- | --- | --- | --- |
| 纸色·浅 | `#F7EFE5` | `#FFF9F2` | `#F5ECDA` | `#403833` | `#6F6057` | `#A94F3D` |
| 纸色·深 | `#201B19` | `#2B2421` | `#241F1C` | `#D6C8BA` | `#B8A69A` | `#E6A68E` |
| 薄荷·浅 | `#EDF4EF` | `#F7FCF8` | `#F4FAF5` | `#2E4138` | `#5F7368` | `#2F725E` |
| 薄荷·深 | `#17231F` | `#20312A` | `#1C2924` | `#C5D5CA` | `#9EB8A9` | `#98CDB6` |
| 雾紫·浅 | `#F1EFF8` | `#FAF8FE` | `#F8F5FC` | `#3B3649` | `#71687F` | `#71549D` |
| 雾紫·深 | `#211F2B` | `#2C2839` | `#262230` | `#D0C8DF` | `#B2A5C4` | `#C3A6E5` |
| 纯黑夜间·深 | `#000000` | `#101010` | `#000000` | `#B8B8B8` | `#939393` | `#9FBDE5` |
| 素白·浅 | `#F4F4F4` | `#FFFFFF` | `#FFFFFF` | `#303030` | `#606060` | `#315E8A` |
| 竹绿·浅 | `#DCE6D7` | `#EAF0E5` | `#DCE8D1` | `#303B2D` | `#55614E` | `#386441` |

静态配色示意见[配色草图](palette-study.svg)。它只比较颜色方向，不代表最终组件布局或月亮资产改版。

纸色·浅的纸面比其他浅色更暖、更暗（OKLCH L≈0.945、C≈0.026），作为默认的暖纸。原有三套深色正文把对比控制在 10:1 左右，尝试较柔和的深色正文，舒适度待用户试读。浅色的普通命中、当前命中与批注底色彼此保持可见差别（OKLCH ΔE 约 0.06–0.11），选区由系统按 accent 绘制。

按 sRGB 相对亮度计算，原有六组 `readerInk/paper` 对比依次为 9.77、9.96、10.28、9.87、10.75、9.61；次要文字/paper 最低 4.79。此结果不涵盖透明叠加、玻璃材质、选中/禁用/破坏性按钮或高对比版本，不等于真机视觉验收。夜间阅读舒适度仍待实读确认。[对比度参考](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)

## iOS 应用方式与稳定性

- SwiftUI 用一次注入的主题环境传递解析结果；App 与 Reader 各有作用域，UIKit 正文和编辑器显式接收相同结果，避免读取另一套全局单例。
- `.preferredColorScheme` 作用于最近 presentation（如 window/sheet），不能随意放在阅读子视图后假设只改变正文。阅读容器须有明确的原生 appearance 边界，并将同一结果传给其 sheet、菜单、键盘和原生文字视图；退出后不污染设置页。[Apple API](https://developer.apple.com/documentation/swiftui/view/preferredcolorscheme(_:))
- 真实系统明暗从覆盖范围之外获取，避免“App 固定深色后，阅读跟随系统却始终变深色”的反馈环。仅颜色角色不同且明暗一致时无需重设系统 appearance。
- 颜色切换只触发绘制和界面状态变化，不改变正文尺寸、重建页面控制器或写入阅读位置。`CGColor` 等解析快照在主题/trait 改变时更新；动态颜色、渐变、输入边框、选区 tint 一起更新。
- 自定义预览用独立 draft，“完成”原子保存，“取消”不改正式数据。预设选择即时保存。保存前校验角色、引用、明暗槽和 RGB 格式；可读性只作提示；删除弹窗明确说明受影响的 App 槽恢复纸色、阅读槽恢复跟随 App，其余槽保留，核心原子执行。
- 用户偏好与颜色业务由 Rust 管理；平台可持有可丢弃的启动显示快照以尽早画背景，不能变成第二套权威设置。初始化路径见[月亮与动效](motion-and-moon.md)。

## 配色切换的稳定性

改色保留正文行、选区、页边界、进度及设备偏好。组合、重启及辅助功能检查见[主题验证](../../../../.agents/skills/moonread-verification/references/system-ai-ui.md#模型目录消息呈现与主题)。

## 数据保存

设备的 ThemePreferences 独立保存明暗与配色选择；每份自定义 ThemePalette 独立作为用户数据保存并同步。两者不包装成完整主题快照，保存单份配色不携带设备偏好或其他配色。

ThemeSnapshot 仅用于组合当前解析输入，以及可丢弃、可重建的首帧缓存。远端删除选中的自定义配色后，设备选择回到既定默认来源；缓存不是用户数据权威来源。

## 配色专属阅读纹理（本机开关）

支持纸色浅/深（apricot-light / apricot-dark）、竹绿浅（bean-light）、薄荷浅/深、雾紫浅/深。纸色和竹绿只改显示名，原 ID 与色值不变。素白、纯黑、系统及自定义配色不绘制纹理，也不显示开关或灰色占位；自定义复制预设也不继承纹理。阅读跟随 App 时先解析最终配色 ID，再取得专属计划。App canvas 不铺阅读图案。

Rust `builtin_reader_textures` 是支持项、资源变体、参考画布、blend 与固定 opacity 的唯一正本；App/官网都消费 descriptor。纸色是上下各半、下半镜像的细纸纹；竹绿为竹竿竹叶，薄荷浅为水彩枝叶、深为专用概括笔触；雾紫为上下云雾。不提供用户可选纹理 ID、强度、上传、下载或额外开关。

本机 `Moonread.themePreferences` 原 JSON 新增 `reader_palette_textures: {version:1, enabled_by_palette:{…}}`，按最终配色 ID 独立保存。新用户（没有该 key）默认七项开；已存在的新结构缺支持 ID 时默认开，未知 ID 不获得纹理。明确保存才写入，不在读取时重写；未来版本、坏 JSON 或错误存储类型报错并阻止覆盖。首帧可丢弃快照与偏好使用同一兼容解码。

兼容基线为已发布 1.3 `d44c7df88367c5b5b0a990227c6de921c9627d88`：旧 `reader_light_texture` / `reader_dark_texture` 的无/缺失/未知值转关，有效 paper/kraft/linen/grain（含 night-v1 alias）转开；旧浅槽播种全部四项浅色、旧深槽播种全部三项深色。之后每 ID 独立，新结构优先；旧档位不改变新画稿效果。旧枚举、raw value 与两个字段只作兼容解码，运行时不再使用，不做双写权威。这次纹理偏好升级只调整设备本机的值，配色与备份沿用当时的发布格式。

阅读设置两入口共用 PalettePicker 原生 List/Section，在原纹理组位置仅对当前编辑槽的有效配色显示“显示〈配色名〉纹理”Toggle，立即保存；footer 说明仅存此设备。失败走 ThemeStore 既有回滚/错误。预览使用同一计划和合成器，配色 draft 不带纹理。

### 绘制与资源

正式资源是无正文/书名/信息栏、无 paper 底色的原始彩色 RGBA。CSS 色彩滤镜已离线烘焙，blend/opacity 保留在 descriptor；不做 ink 染色。固定 sRGB、8-bit SDR。normal/multiply/screen 使用 Core Graphics；暗纸按 [W3C soft-light](https://www.w3.org/TR/compositing-1/#blendingsoftlight) 的 sRGB 公式合成（Quartz 的 soft-light 与定稿存在可见差异），只在背景改变时通过通道表计算，不逐帧滤镜，不另调浓度。

一个背景位于 ReadingPaperView 根画布，覆盖顶部安静信息区。滚动、原生分页/双页和扉页的内层背景均透明，图案固定，不随正文/叶页移动；双页共用一张，不从页缝重启。不改变 TextKit、文字范围、正文坐标、折线/单双页决策或页手势。底部 fade 沿用纯 paper。

画稿先在各图块的固定参考像素尺寸与 paper/blend/opacity 混合，尺寸与 displayScale 不进入准备 key。原生阅读和预览都使用 ReadingPaperView 与 PreparedReadingPaper 的同一准备结果/放置计算；工厂只保留最近输入，使用方保留当前配色最多四块。容器改变仅更新 CALayer frame，不逐尺寸建 CGContext 或重跑柔光。滚动 offset / anchor / 页号不进入 key，不改文字布局。高对比与降低透明度保留用户选择。

放置描述由 Rust 内置 descriptor 发布（不是本机偏好，不涉及迁移），以实际背景容器 W/H、S=min(W,H) 计算，不用机型、姿态白名单或宽>高换稿：

- 纸色一块 cover，保持居中等比铺满；没有植物端点，可裁切。
- 雾紫上下两块贴边，宽铺满，每块高 min(referenceHeight × S/402, H×0.38)，允许云雾非等比延展；两端不重叠。
- 竹绿左右完整组贴底，薄荷四个完整组靠角；各块保持比例，scale=min(S/402, W×maxWidth/referenceWidth, H×maxHeight/referenceHeight)，anchor/最大占比由 descriptor 给出。竹各半宽/全高，薄荷各半宽/半高。短容器缩小、宽屏中间更疏，不拉长或切主枝。
- 层的颜色准备结果可不透明，但槽位不重叠，边缘先在原 RGBA 上渐隐到透明，再与相同 paper 合成，不以不透明块互相遮叶。双页只有根背景的一套，不给每个叶页重复放图。

v8 的原画稿、裁取区域及成品哈希见[纹理素材记录](../../../history/theme-references.md#v8-阅读纹理拆层记录)。

## 视觉方向与研究图

结构 token 统一，颜色分别设计；预设明快、温软，长文可读性与正文空间优先。App canvas、面板 surface 和阅读 paper 应协调，不要求完全同色。配色改变只更新绘制，不改变排版、索引和阅读坐标。月亮只承担品牌/阅读助手，不替代普通功能图标或加载反馈，详见[动效与月亮](motion-and-moon.md)。

[配色研究图](palette-study.svg)保留当时的设计方向，不是色值正本或最新预设清单。运行色值以 Rust 定义及本文契约为准。
