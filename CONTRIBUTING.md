# 开发与贡献

月读优先保护真实文件、阅读位置和连续阅读体验。开始前阅读[项目约定](AGENTS.md)和[开发文档](docs/dev/README.md)。反馈或改动说明用户场景、期望行为和实际验证，使用合成或可公开的样本。

## 提议与提交

- 新功能、交互或设置项请先用[「功能与体验建议」issue 模板](https://github.com/suxiaoshao/moonread/issues/new?template=feature.yml)说明要解决的问题，维护者确认方向和目标版本后再实现。明确的 bug、错字及链接修复可直接提交 PR。
- PR 关联对应 issue，以[开发文档](docs/dev/README.md)列出的当前开发分支为目标。已提审的版本分支停止接收新功能。提交、评审和合并规则见[协作指南](.agents/skills/moonread-collaboration/SKILL.md)。

## 构建与验证

需要 macOS、Xcode 27 和启用 flakes 的 Nix。App 最低支持 iOS/iPadOS 18。Linux 可开发 Rust 核心。

```sh
nix develop --no-update-lock-file
open ios/Moonread.xcodeproj
```

在 Xcode 选择 `Moonread` scheme 与一台已有模拟器，再构建运行。命令、设备和签名见[开发环境指南](.agents/skills/moonread-dev-env/SKILL.md)。按改动选择[验证流程](.agents/skills/moonread-verification/SKILL.md)，在 PR 中列明实际检查和未覆盖条件。

实现时先查[业务规则归属](docs/dev/engineering/architecture.md#规则归属表)。界面方案和原型见[界面设计指南](.agents/skills/moonread-ui-design/SKILL.md)，SwiftUI 实现和审阅见 [SwiftUI Expert](.agents/skills/swiftui-expert-skill/SKILL.md)。文案同步简中、繁中和英文。

## 资料索引

[开发文档](docs/dev/README.md)按产品和工程专题列出现行规则。[后续安排](docs/roadmap.md)列出未决事项，[验证历史](docs/history/verification-history.md)保留各次验证的提交、环境和范围。发布材料与打包操作见[发布指南](.agents/skills/moonread-release/SKILL.md)。
