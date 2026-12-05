# 发布与 TestFlight

此页描述发布工作流、签名和分发状态，不代表某次构建、审核、地区开放或生产同步已完成。分支规则见[开发协作](development.md#分支与协作)，历史证据见[验证记录](verification.md)。当前已发布版本与开发分支见[开发首页](../README.md)。地区供应与审核状态以当次 ASC 核对为准。

## 构建来源与递增

- `main` 对应线上版本；发布后才打 `v*` tag，因此不能用发布 tag 触发候选 TestFlight 构建。
- 从**本次打包的受保护分支**（`release/x.y` 或 `hotfix/x.y.z`）手动触发 TestFlight，填写该分支 HEAD 的完整 `expected_sha` 和 `mode`。工作流、App 源码与成功的 push CI 对应同一提交。工作流需存在于 GitHub 默认分支以供发现，运行时使用所选分支的版本。
- 版本号/构建号先经 PR 修改工程并合入目标分支，使用那个完整 SHA；不由 CI 临时改号或自动回写。新上传的构建号不能复用已上传号。
- 默认 `verify`：归档、导出和核验，不上传。CI verify 会记录构建号冲突但不因此阻止核验；upload 才强制递增门槛，verify 不是 ASC 上传唯一性保证。用户明确同意本次提审后，直接运行 `upload`：它在上传前完成与 verify 相同的归档、导出和核验，任一步失败即停止、不上传，因此无需先单独跑一遍 verify。只想确认能否打包、尚未决定提审时，才单独运行 `verify`。两种模式都固定同一分支/SHA；源分支变化时重新确认目标。
- Rust 由仓库 Nix 环境编译，Xcode 构建继续调用该环境；不另安装 Rust、复制独立构建脚本或绕过锁定工具链。

### CI 来源门禁

不接触签名凭据的 prepare job 检查同一个可信 `ci.yml` 中该来源分支与 SHA 的最新 push run。该运行必须成功，且 `Secret scan` 和 `Workflow syntax` 必须成功；如果该运行包含 `Rust and iOS tests`，也必须要求它成功；只有不存在该作业时才要求旧版的 `Linux checks` 和 `iOS unit tests` 都成功。每项必需作业必须恰好出现一次，且结果为 `success`；skipped、pending 等状态均不放行。签名 job 进入 `testflight` Environment 后再次检查分支 HEAD，检出固定 SHA；上传前再检查一次。所有版本共用 `moonread-testflight` 串行组，不取消正在运行的任务；不要连续排多个发版请求。

## 自动签名与凭据

工作流使用 App Store Connect API Key 自动签名，`xcodebuild -allowProvisioningUpdates` 配合 `-authenticationKeyPath`、`-authenticationKeyID`、`-authenticationKeyIssuerID`。`testflight` Environment 隔离签名凭据。工作流在一次性 runner 的临时文件与钥匙串中使用 p8 和开发证书，清理时恢复钥匙串。不读取本机签名配置，也不复用 PR 构建或签名产物。

用户本人创建具有所需权限的 API Key、下载私钥并填写 Secrets；代理只核对名称和运行结果，不读取、打印、复制或记录私钥、密码、token 或个人签名配置。不把旧手动签名七项方案当作当前必填项。账号登录、验证、协议、银行与税务由用户本人完成。

## 归档与导出核验

自动签名归档与导出使用同一份 Release 产物。两份 ExportOptions 均为 automatic、Production 且关闭自动管理版本号，以 destination 区分本地导出与上传。

TestFlight 运行汇总记录现有 Release 归档的 App 逻辑字节数、导出 IPA 字节数，以及各部分相对最近一次有大小记录且提交不同的成功运行的变化。同一提交的 verify 和 upload 共用比较口径，首次记录建立基线。数据仅供观察，普通 PR 不增加归档，大小变化不阻断打包。设备分型下载与安装预计值仍以 App Store Connect 构建元数据为准。

本机补充构建沿用[归档参考](../../../.agents/skills/moonread-release/references/distribution.md#本机归档与导出)和开发环境的 Nix 接线，归档产物放 build。CI 和本机都检查最终分发产物，而不只检查工程设置：

- 主 App、分享扩展和嵌套组件签名有效，Bundle ID、版本/构建号、Team 和 provision 匹配；分发包 `get-task-allow=false`。
- 推送、iCloud Documents、CloudKit 使用预期生产授权与容器。导出 IPA 的主 App 中，`MoonreadReadingCloudEnvironment` 与签名的 CloudKit 环境均须为 Production。
- App 及实际链接 SDK 的隐私清单已随包打入；required-reason API 用途与实际调用一致。清单、公开政策与 ASC 隐私标签分别核对，不能以 plist 合法代替用途准确。
- 无 DEBUG/UI 测试开关、测试夹具、`.storekit` 或凭据；Release 条件编译审计与产物检查一起完成。
- 面向提审的 TestFlight 构建显式关闭开发工具。核验编译条件与 IPA 中的开发工具入口标识及专用本地化资源。启用工具的本机 Development 试用包用于单独验证。
- 检查 IPA/归档导出、架构和日志；workflow 的失败分类区分构建/签名/核验与上传服务失败，不把失败当成上传成功。

分发包包含主 App、Share 与 Widget 扩展。产物核验覆盖各 bundle 的版本、签名、profile、App Group、arm64、隐私清单和 Release 测试入口，且要求 `CFBundleDisplayName` 非空。缺失或未知扩展会被拒绝。

### 上传失败的诊断

先读失败阶段、退出码及脱敏 Apple/NSError 描述，再决定修复还是重试。`exit 70` 本身不能区分网络偶发与包元数据错误。1.3 的一次本机上传明确被 Apple 以 Widget 缺少 `CFBundleDisplayName` 拒绝；补齐基础名称并复用既有三语 `InfoPlist.xcstrings` 后，再走固定提交的 verify/upload。此前 CI 私有日志已清理的失败不能据此倒推为同一根因。

工作流清理私有材料前，从本阶段明确引用的 `.xcdistributionlogs` 提取有界脱敏摘要；不公开原始分发日志、凭据或 profile。查看 `truncated`、`readFailures`、`collector-failed` 等标记，区分“没有错误”和“没有完整采集到”。未知格式补充摘要规则，不以公开原日志兜底。实现及审查依据：[诊断修复 #158](https://github.com/suxiaoshao/moonread/pull/158)、[Widget 修复 #159](https://github.com/suxiaoshao/moonread/pull/159)。

CloudKit 模型变更使用[生产 schema 核对](../data/cloudkit-release-checklist.md)，只增不删。签名、schema 部署、上传成功和跨设备交付是四种不同证据。

## TestFlight 与 App Store

上传、Processing、可选构建、提审与上线是独立状态。官网部署、地区供应与云端交付另行取证。App Store Connect 的三语「此版本的新增内容」分别以 [简中](../../../CHANGELOG.md)、[繁中](../../../CHANGELOG.zh-Hant.md) 和 [英文](../../../CHANGELOG.en.md) CHANGELOG 的对应版本为正本，商店描述定稿留在仓库外。操作入口见[发布技能](../../../.agents/skills/moonread-release/SKILL.md)。

## 商店资料的核对口径

2026-10-17 的产品页调查曾发现 App Store 展示的新年龄档与 Lookup 返回的旧档不同；`languageCodesISO2A` 的 `ZH` 也不能区分简繁。这里只保留数据源差异的经验，不维护会过期的竞品分级/语言数量榜。实际填报见[分发参考](../../../.agents/skills/moonread-release/references/distribution.md)。
