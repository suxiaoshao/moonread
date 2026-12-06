# Moonread 开发约定

- 查看默认只读。当前请求决定工作阶段和授权范围，计划与 skill 不构成实施或外部操作的授权。
- 阅读不改写小说原文。用户明确发起的改名、移动、建目录和删除作用于真实文件系统。开发重置须当轮授权，不得触碰外部或 iCloud 小说原件。书名和小说路径不写进报告或仓库，含正文的截图和录屏只留本地。小说原文、密钥、令牌和个人签名配置不提交。排查编码只记录编码。
- 使用项目 Nix 工具链，不新增独立安装或构建脚本。不建 git worktree，只复用已有模拟器，同一时间只开一台。Nix GC 前保留开发环境 GC root。
- 保持已发布或已提审且会先上架的构建数据可读。生产 CloudKit schema 只增不删，正文 `content_sha256`（normalization-v1）和已支持的解码结果保持稳定，必须变更时保留旧键映射。详见[持久化演进](docs/dev/engineering/architecture.md#持久化演进与发布兼容)。
- 每条业务规则只在其[归属方](docs/dev/engineering/architecture.md#规则归属表)实现，当前账户的 GRDB 用户库是阅读事实权威。独立扩展的更严格入站校验用共同样例核对共享契约。归属或契约变化须更新归属表。最低系统与 API 可用性遵守[iOS 支持策略](docs/dev/engineering/ios-support.md)。

产品以舒服、连续的个人阅读为目标。保留真实文件夹书架、固定的内置本机与 iCloud 根，以及原件与按正文身份保存的阅读数据分离。实施前按[开发文档](docs/dev/README.md)阅读[产品方向](docs/dev/product.md)和相关专题。以真实受影响场景及画面验收，测试保护重要规则。少见且可由用户自行恢复的问题优先采用简单处理。

## 按任务查阅

| 任务 | 入口 |
| --- | --- |
| Issue、分支、PR 或评审 | [协作](.agents/skills/moonread-collaboration/SKILL.md) |
| Nix、构建、设备或设计预览 | [开发环境](.agents/skills/moonread-dev-env/SKILL.md) |
| 测试、回归、性能或设备验收 | [验证](.agents/skills/moonread-verification/SKILL.md) |
| 界面方案、交互原型或宽屏评审 | [界面设计](.agents/skills/moonread-ui-design/SKILL.md) |
| 版本材料、截图、分发或生产 schema | [发布](.agents/skills/moonread-release/SKILL.md) |
| 编写、修改或审阅 SwiftUI | [SwiftUI Expert](.agents/skills/swiftui-expert-skill/SKILL.md) |
