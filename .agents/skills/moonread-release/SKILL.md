---
name: moonread-release
description: 在月读中准备版本亮点、商店和官网素材、TestFlight 归档上传、App Store 提审或 CloudKit 生产核对时使用。
---

# 月读发布

## 材料与原图

- 先列本版用户可见亮点、实际变化与排序，确认后作为商店、官网和其他公开渠道的同一份事实依据。面向新用户先写主要阅读价值，顺序可随渠道调整。每版复核商店描述；简体中文图文不宣传 AI，繁中、英文按实际能力写。三语新增内容取当版 CHANGELOG，商店描述定稿留仓库外。公开文案只写读者需要的事实，政策及商店表单按实际情况披露。
- 只重拍改动影响的场景。批量使用 [StoreScreenshots](../../../ios/MoonreadUITests/StoreScreenshots.swift) 与 [导出脚本](../../../ios/StoreScreenshots/export.py)，官网与商店共用原图。[截图参考](references/screenshots.md)包含构建、语言、姿态、凭证及验图。画面以功能清楚、文字可读、裁切合适为准；系统 sheet 的正常遮暗、合理稀疏结果和设备比例可保留。

## 官网

App 配色或纹理改动影响官网预览时，按[官网说明](../../../docs/site/README.md#阅读预览)用 `site-theme-data` 从共享来源生成资源，再用 `--check` 核对。在项目 Nix 环境运行 `zola --root docs/site build`，用 `zola --root docs/site serve` 本地预览。按[官网说明](../../../docs/site/README.md)派生截图、维护来源索引，并在浏览器核对实际加载的语言、设备和明暗。上线后另核对线上目标页。审核前提前更新政策／支持页须有用户授权，部署规则见[仓库文档](../../../docs/dev/engineering/repository.md#政策与支持网站)。

## 分发

- 从目标受保护分支选定完整 HEAD SHA。发版分支建立时在工程 PR 中统一更新营销版本与构建号，保证 Debug、Release 和各 target 一致；同期按[协作流程](../moonread-collaboration/SKILL.md)更新 Dependabot 的目标分支。候选号比 ASC 已上传最大构建号高。
- 查同 SHA 的必需 push 检查与分发先决条件。只核验用 `verify`；提审已获授权时可直接 `upload`，该模式会先核验同一份产物。分发状态与签名合同见[发布工作流](../../../docs/dev/engineering/release.md)。触发、归档、ASC 阶段和故障取证见[分发参考](references/distribution.md)。
- CloudKit 生产变更按[生产 schema 核对](references/cloudkit.md)执行。真实跨设备证据通过[验证入口](../moonread-verification/SKILL.md)另行取得。
