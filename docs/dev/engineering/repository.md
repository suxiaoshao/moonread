# 仓库与持续集成

本项目使用公开 GitHub 仓库。分支约定见[仓库设置](#仓库设置)；CI 和模板放在 [`.github/`](../../../.github)。

## 版本收尾

长期有效的设计取舍和验证结论写入 Git 管理的 `docs/dev` 对应专题。`build/` 是本机工作目录，每版按[任务收尾](../../../.agents/skills/moonread-collaboration/SKILL.md#任务收尾)清理。留下的文件须能指出当前依赖它的任务、脚本或交付物。

## 工具链分工

保留 `flake.nix` 和 `flake.lock`：前者声明 Rust、iOS targets、Clippy、rustfmt、swift-format、nixfmt、actionlint、gitleaks 与 Zola，后者锁定实际版本。本机与 CI 都通过 `nix develop --no-update-lock-file` 进入同一环境，Cargo 命令使用 `--locked`。不再维护第二份 Rust 工具链配置，也不新增安装或构建脚本。Linux 上的密钥、工作流与站点检查使用同一 flake 的 `.#checks`，省去冷启动时编译 Swift 格式工具的开销。

Nix 不替代 Xcode。Apple SDK、Swift 编译器、模拟器和签名由 Xcode 管理；iOS 全量单元测试在 GitHub 托管 macOS CI 运行，UI 与真机试用仍由本地按范围验证。

## 全面升级

直接依赖和工具链以验收日上游最新正式稳定版为目标，覆盖补丁、小版本和跨大版本更新。间接依赖升级到上级依赖允许的最新兼容稳定版。排除预发布和已撤回版本。没有正式版本的滚动输入按所选渠道最新可用修订核对。

| 范围 | 逐项核对 |
| --- | --- |
| Apple 与托管环境 | 分别查本机、CI、TestFlight 的执行机镜像、Xcode 构建号、SDK、实际可用及选中的模拟器运行时。切换 Xcode 不会更新工作流中的设备筛选条件。最低部署目标按 [iOS 支持策略](ios-support.md)单独管理。 |
| 开发与构建 | 查 Nix 本身、两个 flake 输入、Rust 工具链和目标、格式化、检查、安全扫描及官网工具。核对进入开发环境后的实际版本。 |
| 依赖 | 查 Cargo 工作区、独立示例、Swift 包及工程的直接、开发、构建和传递依赖。对照声明、锁文件和上游稳定版，逐条检查重复版本和精确锁定。 |
| 自维护库与 fork | 从消费端的清单、镜像配置和锁文件追到实际提交。独立库查正式发布和所用分支，fork 另查原上游稳定版、补丁基线及上游是否已吸收补丁。需要迁移时先验证库，再更新月读引用并核对最终包中的资源与隐私清单。 |
| Git 引入的源码 | 递归查子模块的固定提交，核对 subtree 和直接复制源码的来源、版本与本地改动。区分实际参与构建的代码、可选模块和仅供调研的副本。 |
| 技能 | 清点开发技能、官网分发技能和共享入口。外部技能核对正式标签、仓内副本、脚本、引用和本地补丁。自维护技能核对当前产品、示例、工具命令和发布内容。 |
| 自动化和随仓内容 | 查全部工作流的 Actions 标签与提交、执行机和安装器实际提供的版本，以及官网、随包资源和生成物。同步核对许可与隐私声明。 |

核对间接依赖时先升级上级依赖。已达到兼容范围内最新稳定版的，记录约束即可。遇到安全漏洞、停止维护或实际故障时，评估上游修正、迁移或必要的补丁。

升级事项逐项记录当前值、目标值、上游依据和实测结果。未达目标或尚未验证的项目列为未完成，写清影响和解除条件。合入前复核最终差异、实际构建与受影响场景，保留已发布数据、正文身份和最低系统兼容性。

## 自动检查

[CI](../../../.github/workflows/ci.yml) 在发往 `main`、`release/**` 或 `hotfix/**` 的 PR、这些分支的 push 及手动触发时启动，不使用工作流级 paths 过滤。`changes` job 用完整 PR diff 决定后续 job 是否运行：

| 改动范围 | PR 检查 |
| --- | --- |
| `crates/**`、`.cargo/**`、根目录 `Cargo.*`、`flake.*`、`rust-toolchain*`、`.gitattributes` | 同一 macOS 作业中的 fmt／Clippy／Rust 测试及 iOS 单测 |
| `ios/**`、`assets/icon/**` | iOS 单测 |
| `ios/**/*.swift`、`.swift-format`、`flake.nix`、`flake.lock` | `Swift format`，检查受版本控制的非生成 Swift 源码 |
| `docs/site/**`、`flake.nix`、`flake.lock` | `Website checks`：Nix 环境 `zola build`，不设为必需检查 |
| `.github/workflows/**`、`.github/scripts/**`、`.github/actionlint.yaml` | 全部检查，包括 actionlint |
| Issue 模板、PR 模板、`.github/dependabot.yml`、其他与构建无关的文档等 | 密钥扫描 |
| push 到 `main`／`release/**`／`hotfix/**`，或手动触发 | 全部检查 |

`Detect changes` 同时检查[架构文档](architecture.md)的本地链接目标是否存在。`Secret scan` 对任何改动都运行：gitleaks 扫描当前 HEAD 可达的已提交历史并遮盖密钥。已确认的误报写在根目录 `.gitleaks.toml`，按规则、文件和匹配内容限定范围，不按提交 SHA 忽略，因此格式化或改动同一行不会再次误报。`Workflow syntax`、`Swift format` 和网站生成检查均在 Linux 运行。这些轻量作业不保存 Actions 缓存。

`Rust and iOS tests` 是唯一 macOS 执行作业，使用 `xcode-27` arm64 镜像，固定 Xcode 27.3（27C47）与 27.3 SDK，优先选镜像已有的 iOS 27.3 iPhone 18 Pro。镜像缺少该设备时显式记录 27.2 为临时降档，这种运行未达到全面升级的运行时基准。两个版本均缺设备时失败。先要求密钥及适用的工作流检查成功，再恢复缓存、实现当前 Nix 环境、按 Rust 范围串行运行 fmt/nixfmt、工作区全 target/feature Clippy 和 Rust 测试，随后 build-for-testing 并运行六个单元测试 target（App 宿主和 Data、AI、Reader、Library、Settings）。纯 Swift PR 跳过 Rust 规则检查，Xcode 仍调用 Cargo 构建静态库。Cargo 使用 `--locked`，测试关闭并行、固定简中、ad-hoc 签名以保留真实 Keychain 接线，每项最多五分钟。

范围判断失败回退全检查。PR 无相关改动时，`Rust and iOS tests` 可按范围跳过。分支 push 的 [TestFlight 来源检查](release.md)仍要求该作业明确成功。同一 PR 的新提交取消旧运行。

### 单份 macOS 缓存

唯一写入 ref 在 workflow 的 `CI_CACHE_WRITE_REF` 显式声明，当前为 `refs/heads/release/1.16`；升级 release 时更新它。只有该 ref 的 push 在完整 Rust 检查和当前 iOS 构建成功后保存；精确命中不重存。PR、main、旧 release、hotfix 和手动运行只按 GitHub 正常作用域恢复，PR 不向基线回写。不使用 `pull_request_target`、PAT 或额外缓存后端。

Cargo 只缓存 registry 与 Git 对象库（`~/.cargo/git/db`），排除 Askama 检出时附带的模糊测试语料。单包还保存 `target` 的 host/simulator 产物、DerivedData 及实际 Nix 用户输入缓存。CI 的 Xcode 构建启用原生编译缓存及命中诊断，CAS 路径显式设为 `build/DerivedData/CompilationCache.noindex`，随同一包恢复/保存；不另建缓存或改变本机工程设置。环境前缀包含实际 macOS/架构、Xcode build、SDK、Nix 版本和工具链/依赖锁指纹；源码、工程、scheme、xcconfig、资源和 CI 配置属于精确 key 后缀，工程小改不再隔断环境前缀恢复。Nix 输入尊重 `NIX_CACHE_HOME` / `XDG_CACHE_HOME`，不包含整个 `/nix/store`。新输入的展开体积先限 1.5 GiB，超过时不发布该代，记录证据后调整；这不冒充压缩存储量。

SwiftPM 的共享仓库缓存放在 `build/DerivedData/SwiftPMPackageCache`，同样随单包恢复与保存。每轮在缓存包外的 `build/SwiftPM/SourcePackages` 按当前提交的 `Package.resolved` 重新解析并检出；不复用上轮的工作副本或解析状态。旧缓存恢复出的 `build/DerivedData/SourcePackages` 会在解析前移除。解析和构建均要求使用锁定版本，且检查锁文件未被改写。本地 `ios/Packages/MoonreadAI` 的传递依赖继续共用此锁，封面 crate 同样沿用 workspace Cargo 锁和现有按路径触发的检查。

每个新包（含编译缓存）API 存储量预算为 4 GiB。独立清理作业先确认成功 key 在精确 writer ref 唯一可见且在预算内，再删除同命名空间更旧 ID 及明确列出的旧 Cargo/DerivedData 前缀；保留当前和更晚并发代，保存失败或 API 不可确认时不删旧。新代超预算只移除该新代，保留旧种子并报告容量未通过；不提高额度。迁移清理仅作用于 Actions cache ID，不删除日志、xcresult 或 TestFlight artifact。

可信 release 的 CI 在 Cargo 和 Xcode 构建检查通过后，把 Rust 输入的内容散列、权限与实际 mtime 记录在同一缓存包内。恢复时只给同一路径、内容和权限一致的工作区文件还原 mtime，变化的文件使用恢复后的当前时间。没有可用记录时沿用 checkout 时间。

只有范围判断成功且没有 Rust 改动的 PR 可以复用 UniFFI 核对结果，并要求当前 Rust 输入、绑定文件和构建配置与同一环境下已核对的缓存记录匹配。其余情况仍构建生成器、在临时目录生成并逐文件比对 Swift 接口、C 头与 module map，缺失或不一致时失败。本机、分支 push、手动 CI 和 TestFlight 都保留完整核对。

每次 iOS 检查均运行当前 Cargo 和 Xcode build-for-testing。先移除缓存中的旧 xctestrun，再用 `generic/platform=iOS Simulator` 和 `ARCHS=arm64` 预编译并生成唯一的当前 manifest。预编译完成后用 `simctl bootstatus -b` 启动选定设备并等待就绪。启动限时 5 分钟，单测限时 20 分钟。保留设备、启动日志、测试前系统负载和单测退出记录，供排查[托管镜像的模拟器故障](https://github.com/actions/runner-images/issues/15553)。`test-without-building` 接收本次生成的 manifest 和该设备的 UDID。

阶段耗时、源码与环境身份、展开尺寸（CAS 与 SwiftPM 单列但不重复计入 DerivedData）、缓存命中、SwiftPM 解析日志、编译缓存诊断、Xcode build timing、Rust/Swift 测试日志和 xcresult 保留七天；restore/save 耗时以 Actions 步骤为准，压缩包大小以 API 为准。冷缓存 PR 只读，热缓存及 Swift/Rust 源码负向对照等待 release push 生成首个种子后执行。本工作流没有打包上传逻辑，不能将性能检查当发布或真实环境验收。

构建作业只读仓库，checkout 不保留凭据；只有受信任的当前 release push 的独立缓存清理作业具有 `actions: write`，不 checkout 或执行 PR 代码，引用的 Actions 固定到完整提交 SHA。不使用 `pull_request_target`，也不让工作流自动批准或合并 PR。

## 仓库设置

- 仓库公开，默认分支 `main`；使用 Issues，关闭 Wiki、Projects 和 Discussions，避免与开发文档形成重复入口。
- 开启 squash 与 merge commit，关闭 rebase merge。功能 PR 对当前 `release/x.y` 使用 squash；发布后的 `release/x.y` → `main` 使用普通 merge。线上 hotfix 从 `main` 开 `hotfix/x.y.z`，在分支上修复、打包和提审，上线后才普通 merge 回 `main` 并打 tag，再把 `main` 合进当前 release。合并后自动删除普通开发分支。合并方式由维护者选择，仓库开关不会按 PR 来源自动限制。
- PR 合入 `release/x.y` 或 `hotfix` 时，GitHub 不会根据 `Closes` 自动关闭 issue；收尾见[协作技能](../../../.agents/skills/moonread-collaboration/SKILL.md)。
- Actions 允许范围设为全部允许；仍强制引用固定到完整 SHA，默认 token 只读，不允许其创建或批准 PR。当前工作流只使用 GitHub 官方 Actions 和 Nix 安装 action。
- 启用 Dependabot 漏洞提醒与安全更新；Cargo 和 Actions 的常规版本更新每周向当前 `release/x.y` 提出 PR，同类兼容更新分组，不自动合并（当前两个 `target-branch` 为 `release/1.16`）。Dependabot 安全更新 PR 总是开到默认分支 `main`，不受 `target-branch` 控制。紧急漏洞走上述 hotfix 流程，在补丁上线后再普通 merge 回 main 并同步当前 release。Nix 输入由维护者显式更新锁文件并验证。

`main` 的 App 代码始终对应 App Store 最新发布版本。开发改动（含官网和文档）进入[当前开发版本分支](../README.md)，正式发布后普通 merge 到 `main` 并打 tag（如 `v1.1`），线上 hotfix 按上述发布流程处理。[TestFlight 工作流](release.md)从待打包的受保护版本分支运行，工作流改动通过 PR 合入该分支。完整流程见[维护者协作流程](../../../.agents/skills/moonread-collaboration/SKILL.md)。

仓库规则集[「版本分支保护」](https://github.com/suxiaoshao/moonread/rulesets/27823660)作用于 `main`、`release/*` 和 `hotfix/*`。合入须走 PR 并满足 `Rust and iOS tests` 必需检查，禁止强推和删除。管理员保留绕过权限。旧的单独分支保护规则已移除。

## 源码与公开边界

自有代码使用根 MIT 许可，第三方许可与源码取得方式见 [THIRD_PARTY_NOTICES.md](../../../THIRD_PARTY_NOTICES.md)。App 包含完整许可文本。

公开回归使用原创或程序生成样本，不携带私人书库名称、阅读记录、聊天快照或第三方封面。历史性能数据采用匿名样本描述，保留实测结果与局限，不改称为原创样本测量。`build/`、签名文件及审计原始材料不随源码分发。

## 提交与反馈

PR 模板记录改动、实际验证和必要限制；问题模板记录设备/版本、复现步骤及实际表现，建议模板从使用场景开始。简单事项允许空白 Issue。不添加需要个人开发者批准自己 PR 的 CODEOWNERS 规则。

参考 [Actions 安全配置](https://docs.github.com/en/actions/reference/security/secure-use)与[仓库规则集](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets)。

## 政策与支持网站

网站源码位于 `docs/site/`（Zola 配置、content、templates、static），与应用一起审阅。正式根地址为 `https://suxiaoshao.github.io/moonread/`，提供中英文隐私政策与支持页。

网站使用项目 devShell 的 Zola，`docs/site/public/` 为生成目录。本地预览、构建与浏览器检查见[发布技能](../../../.agents/skills/moonread-release/SKILL.md#官网)。

[Pages 工作流](../../../.github/workflows/pages.yml) 在 main 的网站源码、工作流或 Nix 配置变化时构建，也支持手动触发。两种触发方式均照常构建并上传 Pages artifact，仅在事件中的 `repository.private == false` 时执行 deploy，私有仓库跳过部署。仅 deploy job 授予 `pages:write` 与 `id-token:write`；checkout 不保留凭据，Actions 使用完整 SHA。不发布其余开发文档。

`docs/site/**` 与其他改动一样进入当前 `release/x.y`，发布后随版本分支合并到 `main`，再由 Pages 部署。

当前仓库已公开，Pages 来源已设为 GitHub Actions（`build_type=workflow`）。网站部署与 App 发布分别验证，不把构建通过等同于线上页面已验收。旧 `suxiaoshao/moonread-site` 仓库已于 2026-10-17 删除。

## 测试边界

各层覆盖与证据边界见[验证记录](verification.md#测试原则)。

MoonreadUITests 保留少量独立小样本主路径，具体清单以测试源码为准；U04 真实重启，其余不叠加重启、外观矩阵或系统选择器/菜单验证。U15 从已选文件接收边界导入；U19 经 NSItemProvider 测试适配器发布真实 ShareInbox 清单再由主 App 消费，不声称覆盖第三方宿主的分享面板。默认只附失败截图。原 008、009、105 删除，不另设每 PR 性能通道。

商店截图由独立的 opt-in StoreScreenshots 流程生成，不计入日常关键 UI 流程；入口见[商店截图](development.md#官网与商店原图独立-debug-测试)。Rust 与 iOS 单测以同一提交的 CI 结果为准。

### 网站维护边界

官网提供中英两版，使用系统字体，App Store 与 GitHub 链接在同页打开。页面为静态 HTML，无外部脚本或访问统计，动效响应 `prefers-reduced-motion`。阅读预览展示原创正文，配色与纹理和 App 共用同一数据源。公开政策的现行文本位于 `docs/site/content/`。
