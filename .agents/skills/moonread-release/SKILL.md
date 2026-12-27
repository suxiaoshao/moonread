---
name: moonread-release
description: 在月读中准备版本亮点、商店和官网素材、TestFlight 归档上传、App Store 提审、上架收尾、素材归档去重或 CloudKit 生产核对时使用。
---

# 月读发布

## 材料与原图

- 先列本版用户可见亮点、实际变化与排序，确认后作为商店、官网和其他公开渠道的同一份事实依据。面向新用户先写主要阅读价值，顺序可随渠道调整。每版复核商店描述；简体中文图文不宣传 AI，繁中、英文按实际能力写。三语新增内容取当版 CHANGELOG，商店描述定稿留仓库外。公开文案只写读者需要的事实，政策及商店表单按实际情况披露。
- 按本版目标审视整组截图，复用合适的原图，补拍缺失、过时或表达不清的场景。批量使用 [StoreScreenshots](../../../ios/MoonreadUITests/StoreScreenshots.swift) 与 [导出脚本](../../../ios/StoreScreenshots/export.py)，官网与商店共用原图。[截图参考](references/screenshots.md)包含构建、语言、姿态、凭证及验图。画面以功能清楚、文字可读、裁切合适为准；系统 sheet 的正常遮暗、合理稀疏结果和设备比例可保留。
- 每版创建材料更新议题时列明普通 iPhone、iPad、iPhone Duo 三组商店截图，简中、繁中、英文逐组核对。Duo 每种语言的一组内同时展示外屏和展开内屏。
- 对照[原素材目录](references/screenshots.md#原素材目录)列出复用、补拍与替换项。评审页展示各组完整商店成品，按[交付核对](references/screenshots.md#商店与宣传图)检查缺图、来源、版本和顺序。原图和官网配图单独核对。

## 官网

App 配色或纹理改动影响官网预览时，按[官网说明](../../../docs/site/README.md#阅读预览)用 `site-theme-data` 从共享来源生成资源，再用 `--check` 核对。在项目 Nix 环境运行 `zola --root docs/site build`，用 `zola --root docs/site serve` 本地预览。按[官网说明](../../../docs/site/README.md)派生截图、维护来源索引，并在浏览器核对实际加载的语言、设备和明暗。上线后另核对线上目标页。审核前提前更新政策／支持页须有用户授权，部署规则见[仓库文档](../../../docs/dev/engineering/repository.md#政策与支持网站)。

## 分发

- 从目标受保护分支选定完整 HEAD SHA。发版分支建立时在工程 PR 中统一更新营销版本与构建号，保证 Debug、Release 和各 target 一致；同期按[协作流程](../moonread-collaboration/SKILL.md)更新 Dependabot 的目标分支。候选号比 ASC 已上传最大构建号高。
- 查同 SHA 的必需 push 检查与分发先决条件。只核验用 `verify`；提审已获授权时可直接 `upload`，该模式会先核验同一份产物。分发状态与签名合同见[发布工作流](../../../docs/dev/engineering/release.md)。触发、归档、ASC 阶段和故障取证见[分发参考](references/distribution.md)。
- CloudKit 生产变更按[生产 schema 核对](references/cloudkit.md)执行。真实跨设备证据通过[验证入口](../moonread-verification/SKILL.md)另行取得。
- 提审前在 App Store Connect 按语言和设备组回读截图，对照评审成品核对画面与顺序，包括 Duo 内外屏。
- 提审后监听审核和上架状态，中断后回读并恢复。按安排核对下一版分支、工程版本、Dependabot、CI 目标及三个固定议题。

## 上架后

1. 回读 ASC 和目标店面，核对版本、构建号、地区和时间。确认上线后按[分支规则](../../../docs/dev/engineering/repository.md#仓库设置)普通合并回 main，核对标签、官网部署和后续分支同步。渠道发帖先核对授权和发布记录。
2. 按[任务收尾](../moonread-collaboration/SKILL.md#任务收尾)清理本版工作目录。刷新[原素材目录](references/screenshots.md#原素材目录)，核对在用原件、成品和发布回执，更新本版议题及路线图。
