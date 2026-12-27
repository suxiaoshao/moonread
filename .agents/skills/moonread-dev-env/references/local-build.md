# 本机构建、签名与安装

## 命令行检查

Rust 核心定向检查可用 `nix develop --no-update-lock-file -c cargo test --locked -p moonread-core`。

### 提交前本地格式检查

Swift、Rust 和 Nix 的格式只在本地检查。按改动选择对应命令，在仓库根目录执行。Swift [脚本](../scripts/swift-format.sh) 按 [规则](../../../../.swift-format) 检查已跟踪的 Swift 源码，排除生成的 UniFFI 绑定。Rust 工作区与独立的交互运行时分别检查。

```sh
nix develop --no-update-lock-file -c bash .agents/skills/moonread-dev-env/scripts/swift-format.sh lint --strict
nix develop --no-update-lock-file -c cargo fmt --all -- --check
nix develop --no-update-lock-file -c cargo fmt --manifest-path crates/moonread-ai-ui/Cargo.toml -- --check
nix develop --no-update-lock-file -c nixfmt --check flake.nix
```

需要写回时，Swift 将 `lint --strict` 换为 `format --in-place`，Rust 去掉末尾 `-- --check`，Nix 去掉 `--check`。先确认不会覆盖他人的在途修改，写回后核对差异。

### 模拟器构建与测试

在 `nix develop` 中执行。`<SIMULATOR_UUID>` 取自 `/usr/bin/xcrun simctl list devices available`：

```sh
/usr/bin/xcodebuild -project ios/Moonread.xcodeproj -scheme Moonread \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UUID>' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
/usr/bin/xcodebuild -project ios/Moonread.xcodeproj -scheme Moonread \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UUID>' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES test
```

定向运行可用 `-only-testing:MoonreadDataTests` 或指定 App 宿主的类／方法。无宿主测试与 App 宿主的组合见工程文档。

## 工程文件、锁文件与绑定

- 在依赖更新任务中显式更新需要变更的 flake lock 输入，审阅 diff。日常仍用 `nix develop --no-update-lock-file`。
- 移动应用源文件时保留原 file reference、Sources UUID 和 target membership。拆分文件单独加入相应 target，保持资源路径、签名、类型、状态 owner 和 actor 隔离。目录子视图只接收 Binding 与回调；UIKit 跨文件扩展仅把需要的成员提升到模块内，保留其余 private 及原有 public 边界。设置和统计按完整 View 或 model 移动。
- Rust ABI 变动时，用 Xcode 构建阶段同一 UniFFI 生成命令（含 `--no-format`），更新 `MoonreadCoreBindings` 包中提交的 Swift 接口、C 头和 module map，核对三份 diff。[工程接线](../../../../docs/dev/engineering/development.md#xcode-与-rust-集成)

## 图片资源

新增或调整 SVG 后，把源图放入既有图片资源，用目标 SDK 编译 asset catalog，打开实际显示检查形状和缩放。图标与启动图还要核对各自的资源层和各系统尺寸。[图标资源分工](../../../../docs/dev/design/foundations/app-icon.md#资源分工)

## 签名与安装

在 Xcode 登录 Apple 账户，在设备开启开发者模式。将 [LocalSigning.example.xcconfig](../../../../ios/LocalSigning.example.xcconfig) 复制为 `ios/LocalSigning.xcconfig` 并填写自己的团队 ID；公共配置通过可选 include 读取它，本地文件已被 Git 忽略。项目不写入个人团队，证书和描述文件由 Xcode 管理。首次安装若要求信任个人开发者，在设备上完成确认。

安装、自动启动、真机交互或性能采集以当轮任务授权为准；安装成功不等于已启动、已运行测试或真机体验已验收。

发布后数据演进须保留旧数据并执行版本迁移，规则见[持久化演进](../../../../docs/dev/engineering/architecture.md#持久化演进与发布兼容)，不能通过要求用户删除重装解决格式升级。开发重置仅按当轮授权执行，不影响外部及 iCloud 小说原件；普通更新覆盖安装。

### 当前真机云能力构建

签名团队支持 iCloud 时，使用默认云配置和自动签名。

```sh
xcodebuild -project ios/Moonread.xcodeproj -scheme Moonread \
  -destination 'generic/platform=iOS' -derivedDataPath build/DeviceDerivedData \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

主 App 的 Info.plist 与默认 entitlements 共用 `MOONREAD_READING_CLOUD_ENVIRONMENT`。本机 Debug 和 Release 默认使用 Development，关系库在 `Data/v3/development`。App Store 工作流归档时指定 Production，审计导出 IPA 中主 App 的 `MoonreadReadingCloudEnvironment` 和实际签名的 CloudKit 环境都为 Production，关系库在 `Data/v3/production`。真机试用包也要核对两处环境一致。混装历史的设备先按[阅读数据环境升级](../../../../docs/dev/data/sync.md)确认旧库来源。

需要让本机真机试用包读取用户现有的正式 iCloud 数据时，按当轮已确认的验收顺序使用 Release 配置，指定 `MOONREAD_READING_CLOUD_ENVIRONMENT=Production`。覆盖安装前用 `codesign -d --entitlements :-` 检查实际签名的环境确为 Production、容器为 `iCloud.dev.moonread.Moonread`，并确认 `get-task-allow` 与本次使用的开发/分发描述文件一致（本机开发调试签名为 true，分发签名为 false）。自动签名如不允许该组合，停止报告，不改用 Development 云数据。核验后用 `devicectl` 覆盖安装并启动，保留 App 和数据，不卸载；连接、解锁或人工授权由用户处理。试用安装不等于发版或合并。

### Personal Team 本地试用包

默认工程声明 iCloud 能力，Personal Team 无法为其自动签名。本地试用沿用 `MOONREAD_CLOUD_ENABLED=NO`、`CODE_SIGN_ENTITLEMENTS=`、`CODE_SIGNING_ALLOWED=NO` 构建，再使用本机已有有效证书、描述文件及匹配的本地应用权限签名；不修改公共工程的云能力声明。

无签名构建包含 `Moonread.debug.dylib` 和 `__preview.dylib`。必须先签内部动态库，再签应用，最后逐个校验签名和 TeamIdentifier；动态库不套用主应用的 entitlements。只签 `.app` 或只运行 `codesign --verify --deep` 不足以覆盖应用根目录中的这两个库，会出现安装成功但启动时被 dyld 拒绝的情况。签名修复使用覆盖安装，不因签名错误卸载或重置数据库。

当前产物的签名顺序如下；证书、描述文件和应用权限文件均留在本机，不提交。`MOONREAD_SIGNING_IDENTITY` 使用本机有效 Apple Development 证书标识，`MOONREAD_LOCAL_ENTITLEMENTS` 指向与描述文件匹配的本地权限文件；描述文件须先复制到包内 `embedded.mobileprovision`。

```sh
moonread_app=build/DeviceDerivedData/Build/Products/Debug-iphoneos/Moonread.app
for moonread_binary in "$moonread_app"/*.dylib; do
  /usr/bin/codesign --force --sign "$MOONREAD_SIGNING_IDENTITY" --timestamp=none "$moonread_binary" || exit
done
/usr/bin/codesign --force --sign "$MOONREAD_SIGNING_IDENTITY" \
  --entitlements "$MOONREAD_LOCAL_ENTITLEMENTS" --generate-entitlement-der \
  --timestamp=none "$moonread_app"
for moonread_binary in "$moonread_app"/*.dylib "$moonread_app"; do
  /usr/bin/codesign --verify --strict "$moonread_binary" || exit
  /usr/bin/codesign -dvv "$moonread_binary"
done
```

已有 Release 真机包且安装已获授权时，可直接执行。Debug 包使用对应的产品路径。

```sh
xcrun devicectl device install app --device "<设备标识>" build/DeviceDerivedData/Build/Products/Release-iphoneos/Moonread.app
```

试用包安装前核对 Info.plist 和实际签名的 CloudKit 环境一致；混装历史的设备按[数据环境升级](../../../../docs/dev/data/sync.md)确认旧库来源。若只授权安装，记录安装回执。启动权限另按当轮任务。


### 内部开发工具

已授权清理资料时，打开「开发者 → 清理小说资料」，选择已识别的小说及字段，核对当前资料库范围后点「清理」确认。需要反复验证小说信息导入时，在现有 Moonread scheme 的本机构建命令中增加 `MOONREAD_TOOLS_CONDITION=MOONREAD_INTERNAL_TOOLS`。真机试用仍使用 `-configuration Release` 保留 Swift 与 Rust 优化，并核对 Development 的签名与资料环境。需要运行开发工具的资料回归测试时，可对 Debug 测试传入同一设置。

## 本地化操作

以[本地化契约](../../../../docs/dev/design/foundations/localization.md)为准。简中作为源键，繁中可用 OpenCC `s2twp` 起稿，人工核对台湾用语。同文不同义时使用语义键和明确默认文案，为歧义短标签和插值参数写 catalog 注释。普通 Swift String 先本地化，带参数和无障碍文案使用完整插值，多个独立数量用 substitutions。保持占位符、用户内容与协议标识。编译提取及实际系统语言检查见[语言与夹具](../../moonread-verification/references/system-ai-ui.md#单页画面语言与夹具)。
