---
name: moonread-dev-env
description: 在月读中进入 Nix 环境、构建或格式化、选现有模拟器、安装真机包或管理版本设计预览时使用。
---

# 月读开发环境

- 从仓库根使用 `nix develop --no-update-lock-file`。Rust 工具链与目标由 flake 提供，Xcode 提供 Apple SDK、签名与运行。Cargo 使用 `--locked`；锁文件只在依赖更新任务中显式更新并检查差异。新增 flake 输入文件须纳入 Git，避免用 `path:.` 把本地私密文件送入 Nix。
- 用现有检出目录，模拟器共用 `build/DerivedData`，真机共用 `build/DeviceDerivedData`。Nix GC 前确认 `build/nix-dev-profile` 仍指向有效 devShell profile；需要建立时在仓库根运行 `nix develop --no-update-lock-file --profile build/nix-dev-profile -c true`。工程接线见[开发环境](../../../docs/dev/engineering/development.md)。
- [本机构建参考](references/local-build.md)包含格式化、构建、签名准备、真机安装和内部工具。安装已授权且同网络等连接条件已知时，直接执行 `devicectl device install app`，按实际安装错误诊断。开发签名的 Development 包也可能承载日常阅读资料，重置须有当轮授权。[数据环境规则](../../../docs/dev/data/sync.md#当前阅读数据同步)
- 验收选用现有 iPhone 18 Pro、iPhone Duo 或 iPad Pro 13。先 `xcrun simctl list devices` 获取当次 UUID 和状态，按当轮共享约定接手。同一时间只开一台。默认用完关机，共用或保持运行的要求按当轮约定。Xcode 27 使用 Device Hub 管理设备；Duo 用 Device Hub 设 Open 或 Closed。优先用 XCUITest 驱动，手动操作留给它覆盖不到的系统状态。保留测试／截图机的桌面、语言与组件布置。
- 同版设计稿共用一个预览端口。已分配 1.12 用 8722，1.13 用 8723。使用前查看占用，复用本版已有预览，评审完成且无人使用时关闭自己启动的进程。官网 Zola 预览另见[发布指南](../moonread-release/SKILL.md#官网)。
