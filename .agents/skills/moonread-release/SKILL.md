---
name: moonread-release
description: 在月读中准备版本亮点、商店和官网素材、TestFlight 归档上传、App Store 提审、上架收尾、素材归档去重或 CloudKit 生产核对时使用。
---

# 月读发布

## 每版发布议题

初始化每个版本时查重，确保有独立的「<版本号> 发布与收尾」Issue，已有则沿用。与全面升级、文档整理与代码清理、官网及商店资料议题互相衔接。加入月读路线图，回读目标版本、分组、优先级和状态。可参考 [1.15 示例](https://github.com/suxiaoshao/moonread/issues/575)，替换版本号和关联议题。

- 发布准备核对本版交付与遗留、分支和构建、兼容与隐私、三语材料和 TestFlight 实测结果。
- 提审后记录回执，持续监听审核及上架状态，中断后回读并恢复。按安排核对下一版分支、工程版本、Dependabot、CI 目标及固定议题。
- 按[上架后](#上架后)逐项记录结果。注明不适用原因及遗留事项去向，核对看板后再按授权关闭。公开议题只留脱敏结论，私人回执留本机。建单不代替操作授权。

## 材料与原图

- 先列本版用户可见亮点、实际变化与排序，确认后作为商店、官网和其他公开渠道的同一份事实依据。面向新用户先写主要阅读价值，顺序可随渠道调整。每版复核商店描述；简体中文图文不宣传 AI，繁中、英文按实际能力写。三语新增内容取当版 CHANGELOG，商店描述定稿留仓库外。公开文案只写读者需要的事实，政策及商店表单按实际情况披露。
- 只重拍改动影响的场景。批量使用 [StoreScreenshots](../../../ios/MoonreadUITests/StoreScreenshots.swift) 与 [导出脚本](../../../ios/StoreScreenshots/export.py)，官网与商店共用原图。[截图参考](references/screenshots.md)包含构建、语言、姿态、凭证及验图。画面以功能清楚、文字可读、裁切合适为准；系统 sheet 的正常遮暗、合理稀疏结果和设备比例可保留。
- 在本版「官网、商店截图与 GitHub 文档」议题中对照[原素材目录](references/screenshots.md#原素材目录)，列清复用、补拍和替换项。提审前从成品回查来源、版本、语言、设备及复核结果。

## 官网

App 配色或纹理改动影响官网预览时，按[官网说明](../../../docs/site/README.md#阅读预览)用 `site-theme-data` 从共享来源生成资源，再用 `--check` 核对。在项目 Nix 环境运行 `zola --root docs/site build`，用 `zola --root docs/site serve` 本地预览。按[官网说明](../../../docs/site/README.md)派生截图、维护来源索引，并在浏览器核对实际加载的语言、设备和明暗。上线后另核对线上目标页。审核前提前更新政策／支持页须有用户授权，部署规则见[仓库文档](../../../docs/dev/engineering/repository.md#政策与支持网站)。

## 分发

- 从目标受保护分支选定完整 HEAD SHA。发版分支建立时在工程 PR 中统一更新营销版本与构建号，保证 Debug、Release 和各 target 一致；同期按[协作流程](../moonread-collaboration/SKILL.md)更新 Dependabot 的目标分支。候选号比 ASC 已上传最大构建号高。
- 查同 SHA 的必需 push 检查与分发先决条件。只核验用 `verify`；提审已获授权时可直接 `upload`，该模式会先核验同一份产物。分发状态与签名合同见[发布工作流](../../../docs/dev/engineering/release.md)。触发、归档、ASC 阶段和故障取证见[分发参考](references/distribution.md)。
- CloudKit 生产变更按[生产 schema 核对](references/cloudkit.md)执行。真实跨设备证据通过[验证入口](../moonread-verification/SKILL.md)另行取得。

## 上架后

1. 监听审核与发布状态，回读 ASC 和目标店面，分别记录版本、构建号、地区和时间。确认实际上线后，按[分支规则](../../../docs/dev/engineering/repository.md#仓库设置)普通合并回 main、核对版本标签、官网部署和后续分支同步。渠道发帖先核对授权与既有发布记录，完成后留回执。
2. 按[原素材目录](references/screenshots.md#原素材目录)更新本地索引，抽查原件、成品与验收报告能打开。将归档结果、差异和清理候选纳入本版「文档整理与代码清理」收尾记录。只在用户确认具体范围后清理，随后复查保留项和链接。
