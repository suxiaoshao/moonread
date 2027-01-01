# 开发环境、构建与试用

要求 Nix（启用 `nix-command` 和 `flakes`）及本机 Xcode 27。最低部署版本与 API 回退见[iOS 支持策略](ios-support.md)，已执行的检查和未覆盖范围见[验证记录](verification.md)。

## 进入环境

环境命令和现有模拟器操作见[开发环境技能](../../../.agents/skills/moonread-dev-env/SKILL.md)。分支、保护和持续集成见[仓库文档](repository.md#仓库设置)；分发机制见[发布工作流](release.md)，触发和取证见[分发参考](../../../.agents/skills/moonread-release/references/distribution.md)。

项目的 Rust、Cargo、Clippy、rustfmt、swift-format、nixfmt 和 iOS 标准库由 `flake.nix` 提供，输入版本固定在 `flake.lock`。新增工具的约定见[项目开发约定](../../../AGENTS.md)。

| 平台 | Rust target |
| --- | --- |
| Apple Silicon 模拟器 | `aarch64-apple-ios-sim` |
| iPhone 真机 | `aarch64-apple-ios` |

Nix 管理开发依赖；本机 Xcode 提供 Apple SDK、Clang、链接器、资源编译、签名及设备运行。macOS 使用 `mkShellNoCC`，移除 Rust overlay 隐式传播的 Nix 编译器和目标库，避免与 Xcode SDK 混用。iOS App 不宣称是完全可复现的 `nix build` 产物；Linux 环境仅供 Rust 核心开发。个人签名配置与小说不进入 Nix store。

普通构建使用已提交的锁定输入。

项目级 [SwiftUI Expert skill](../../../.agents/skills/swiftui-expert-skill/SKILL.md) 用于 SwiftUI 开发与审阅。来源为 [AvdLee/SwiftUI-Agent-Skill](https://github.com/AvdLee/SwiftUI-Agent-Skill)，固定 `5.3.1` / `5d05fea14f6a570b347ff20326a874ed8e4e5c0b`，保留上游 [MIT 许可](../../../.agents/skills/swiftui-expert-skill/LICENSE)；更新时显式选择版本。

固定查询的 SQL、Swift 结果类型和持久化事务由 `MoonreadData` 持有。查询在数据库边界解码为原生数值类型，直接读取 SQLite。主 App 的 `Data/Queries` 把固定读与观察接到当前账户、App 舞台和统计／系统呈现。

## 本地化

三语资源与格式契约见[本地化](../design/foundations/localization.md)。显示名与 iCloud 容器名来自各语言的 InfoPlist 资源，工程使用标准 `zh-Hans`、`zh-Hant` 和 `en`。

## Xcode 与 Rust 集成

应用 Swift 源码的真实目录与显式 Xcode groups 对应，见[源码目录职责](architecture.md#swift-源码目录)。工程保留显式 Sources membership，资源和签名配置有固定路径。

工程使用 Swift 6 及完整并发检查。主 App 使用 `Moonread` scheme；从 Finder 打开工程也会通过 `nix develop .#checks --no-update-lock-file` 使用锁定 Cargo。

- 构建阶段先进入 Nix devShell，再在本机按 PATH、`$HOME/.cargo/bin/mbx` 的顺序寻找 mbx；找到时用 `mbx build`，否则用 `cargo build`。CI 始终直接用 Cargo。mbx 使用 devShell 中锁定的 Cargo/Rust（含 iOS targets），不选系统 rustup 工具链；UniFFI 绑定生成仍用 Cargo。
- [交互回答运行时](../../../crates/moonread-ai-ui/Cargo.toml) 独立锁定依赖和优化配置。Xcode 用 Cargo 按当前 SDK 为它生成绑定并编译 release 静态库，只有主 App 链接。CI 单独执行 Clippy、测试与许可清单核对。
- 构建阶段每次编译当前 Rust 库与 host bindgen 工具，再运行生成器；三段分别输出耗时。target、Debug/Release、链接路径声明在 [Rust.xcconfig](../../../ios/Rust.xcconfig)。
- 主 App 的 `Prune unused math fonts` 阶段依赖 SwiftPM 已复制的资源 bundle，在 Release 签名前只保留 Latin Modern Math 的 OTF、metrics plist 与三份许可证；上游依赖不变。该阶段每次构建执行，防止增量复制恢复未用字体，缺少必需资源时构建失败。Debug 的 SwiftPM 资源 bundle 有独立临时签名，不做裁剪。
- UniFFI 绑定由本地 Swift 包 `ios/Packages/MoonreadCoreBindings` 编译。包内提交 Swift 接口、C 头和 module map。Xcode 构建使用锁定生成器和 [uniffi.toml](../../../crates/moonread-core/uniffi.toml)，对当前 SDK 的 Rust 静态库用 `--no-format` 重新生成到临时目录，逐文件比对。接口缺失或内容不一致会使构建失败。只有符合[缓存复用条件](repository.md#单份-macos-缓存)的 PR CI 跳过重新生成。
- 链接明确指定 `libmoonread_core.a`，避免同目录动态库被优先选中或把 Mac 路径带进 iPhone。
- 主 App 另外链接 `libmoonread_ai_cover.a`，由同一个 Nix 构建阶段编译。封面 crate 含网页解析，C 接口不参与正文 UniFFI 生成。Swift 包通过 App 注入的封面适配调用该接口。
- `ios/Packages/MoonreadAI` 是 iOS 18 / Swift 6 本地包。Swift AI SDK、Litext、MarkdownView 版本在其清单声明，由 Xcode workspace 同一 `Package.resolved` 锁定。模型快照和品牌资源随包资源复制。对话列表、聊天布局、输入框、原生消息滚动与 Markdown、AI 设置列表和附件/原文预览界面也在此包，宿主注入路由、许可、实际授权读取和提案执行。测试继续由 Moonread scheme 运行。
- `MoonreadStatistics` 是 iOS 18 / Swift 6 本地包。主 App 注入统计读取与观察、书籍导航和展示附件。统计图表使用 `MoonreadDesign` 的共用样式，日界和格式由 `MoonreadDataTypes` 中的 `StatisticsDates` 提供。统计仍查找 App 的 `Localizable.xcstrings`，保留与书籍详情及系统入口共用的翻译。
- `MoonreadData` 拥有当前作用域的 `DataSession`、GRDB 池、`ReaderIndex`、账户和同步引擎 lease，以及 SQL、候选结算和事务。SQL 资源由 SwiftPM 随包复制，使用 `Bundle.module`。轻量 `MoonreadDataTypes` 共享书键、来源和作用域。`MoonreadSearchText` 共享普通搜索和系统实体用的文字匹配，Widget 只需这个轻量产品。
- `MoonreadLibrary` 保存书架首页、列表和网格、目录及最近阅读、文件任务界面、索引呈现、搜索和虚拟书架、书架管理、作者页、书籍资料及交换界面。App 注入具体服务、封面和跨页路由。共用的中文、繁中和英文仍来自 App 的本地化表，书架标签词表由 `MoonreadLibrary` 通过 `Bundle.module` 加载。
- `MoonreadReader` 是 iOS 18 / Swift 6 本地包。它拥有会话、阅读工具和 UIKit 渲染，并向设置提供排版和字体预览。App 继续通过主资源清单提供已有本地化表、封面图库和纸张纹理。App 与 Widget 都能使用 `MoonreadInstalledFonts`，Widget 只链接这份字体检查。
- `MoonreadSettings` 拥有设置首页、引导、云同步设置、外观及配色编辑与选择、数据管理与存储空间各页及其状态、关于和打赏。App 提供场景导航、授权文件、备份读写和系统后台执行、存储维护、主题写入与跨功能目的地。现有本地化表和引导图片仍随 App。StoreKit 交易仍由 App 持有的唯一打赏实例监听。功能包之间的导航由 App 接线。
- Rust 二进制输出位于仓库默认的 `target/`，构建产物不入库。模拟器使用 `aarch64-apple-ios-sim`（arm64）。`ios/Rust.xcconfig` 对模拟器 SDK 排除 x86_64，使 Xcode 在选择通用 iOS Simulator 目的地时也只链接 arm64。
- Xcode 构建缓存只用两份：模拟器构建和测试统一 `-derivedDataPath build/DerivedData`，真机构建统一 `build/DeviceDerivedData`。不按任务另建缓存目录；任务的日志、截图等验证记录可以放在 `build/<任务名>/`，任务合并后删除。
- 不使用 git worktree；在主目录切分支，共用 `target`、`build/DerivedData` 和 `build/DeviceDerivedData`。
- Nix 默认路径为 `/nix/var/nix/profiles/default/bin/nix`；非标准安装可在本地 `LocalSigning.xcconfig` 覆盖 `MOONREAD_NIX`。
- 本机 Nix profile 与 GC root 的维护归[开发环境技能](../../../.agents/skills/moonread-dev-env/SKILL.md)。

首次运行需要下载工具链和 Cargo 依赖，之后复用缓存。

## 签名与安装

工程通过可选 include 读取本机 `LocalSigning.xcconfig`，Xcode 管理签名。签名与安装操作见[开发环境技能](../../../.agents/skills/moonread-dev-env/references/local-build.md)。

### 发布版本与构建号

营销版本和构建号由工程控制。对外上传的构建号单调递增，Debug 与 Release 一致，Cargo crate 版本独立。[发布工作流](release.md#构建来源与递增)定义分支与候选 SHA。

### 内部开发工具

工具位于「开发者 → 清理小说信息」，用正文 SHA 去重已识别的书籍，经确认才清理。默认清理作者、简介、标签与封面引用，手动阅读状态需单独选中。清理保留小说文件、文件名、正文缓存、封面附件及阅读记录，之后可从原数据管理页重试导入。

内测标记由 App 目标控制工具入口和本地化资源。数据包始终提供资料交换快照中的原始阅读状态，工具从 App 接入。工具按当前实际资料库提示范围。本机库只写入本机，账户库沿用原有同步，暂停同步的变更会在恢复后上传。普通 Debug、Release 及提审候选默认关闭工具。

构建条件见[本机构建参考](../../../.agents/skills/moonread-dev-env/references/local-build.md)。

### 官网与商店原图（独立 DEBUG 测试）

`StoreScreenshots` 是独立 scheme。拍摄参数、原创样书和入口使用 DEBUG 隔离夹具，拒绝用户 iCloud／Downloads 路径，不访问真实 AI 服务。场景及输出由 [StoreScreenshots.swift](../../../ios/MoonreadUITests/StoreScreenshots.swift) 和 [export.py](../../../ios/StoreScreenshots/export.py) 定义，批次、单页对照和来源核验见[截图参考](../../../.agents/skills/moonread-release/references/screenshots.md)。

模拟器上的 [UI runner](../../../ios/MoonreadUITests/UITestDataCleanup.swift) 在普通用例保存失败附件后、截图批次完成导出后回收隔离资料、临时书架和系统阅读夹具。同一用例中的 App 重开继续使用同一 UUID。归属记录放在夹具之外，中断后下次测试只补清已登记且已释放会话锁的目录。普通 App 资料、Documents、未登记的旧目录、系统桌面和导出成品保留。

### 云能力与 Personal Team

主 App 的 Info.plist 与默认 entitlements 共用 `MOONREAD_READING_CLOUD_ENVIRONMENT`。本机 Debug 和 Release 默认使用 Development，关系库在 `Data/v3/development`。App Store 工作流归档时指定 Production，审计导出 IPA 中主 App 的 `MoonreadReadingCloudEnvironment` 和实际签名的 CloudKit 环境都为 Production，关系库在 `Data/v3/production`。真机试用包沿用同一环境一致性要求。[旧库来源与数据环境](../data/sync.md)。

默认工程声明 iCloud 能力。没有相应 entitlement 的 Personal Team 仅可使用本地无云试用配置，不能替代可验证云交付的签名包。

## 命令行检查

构建、格式化和安装命令见[开发环境技能](../../../.agents/skills/moonread-dev-env/SKILL.md)，回归范围见[验证技能](../../../.agents/skills/moonread-verification/SKILL.md)。

`Moonread` scheme 与 test plan 包含一个 App 宿主 `MoonreadTests` 和五个无宿主目标：`MoonreadDataTests`、`MoonreadAITests`、`MoonreadReaderTests`、`MoonreadLibraryTests` 和 `MoonreadSettingsTests`。包测试显式链接 Rust 静态库；App 与包测试共享 `MoonreadRust` aggregate 的 Cargo 构建和绑定核对。需要 App 侧 `StatisticsSpan.merge` 转换的时间线用例属于宿主。

## 试用入口

产品入口见[书架](../design/library/library.md)与[阅读交互](../reader/reading.md)。`LaunchEnvironment` 负责选择测试、截图等隔离配置。UI 测试参数仅在 DEBUG 编译，测试 session 使用独立存储，显式重启同一 session 可验证持久化。Release 产物检查拒绝 UI 测试参数。具体试用与夹具见[验证技能](../../../.agents/skills/moonread-verification/SKILL.md)。
