# TestFlight、归档与商店交付

## TestFlight 与 App Store

1. 经用户同意提审后运行 upload；记录 run、完整 SHA、版本/构建号及结果。上传成功后等待 ASC Processing，确认出口合规及内部群组可测试状态，不凭 CI 日志认定测试员已收到。
2. 按[商店版本说明](#商店版本说明)填写三语新增内容。截图使用合成或自有样例，按[商店截图流程](screenshots.md)核对尺寸、语言和顺序。每次明确构建、发布方式和地区；保存不等于提交。
3. 出口合规、内容版权等答案只能在事实未变且已有明确答案时沿用；拿不准先报告。审核、发布、撤回和销售范围变动需要对应授权。
4. 地区开放与版本上线分开。中国大陆店面禁用 AI 已实现，但不推断备案豁免或国区可供应；ICP 阻塞时保留原文并报告，不自行改地区、填写号码或提交申诉。
5. 公开隐私/支持文案以 `docs/site/content/privacy*.md`、`support*.md` 为正本，不在发布文档保留首发草稿。隐私政策披露主动 AI 发送，不能把 Apple 云同步与 IAP 描述成完全离线。
6. 打赏为[四个消耗型项目](../../../../docs/dev/design/settings/tip-jar.md)，不解锁功能。用户核对商品 ID、本地化、价格、地区、可售状态和协议；新增商品的审核/沙盒联调单独确认，不假定旧配置永久有效。

发布后由负责人核对实际上线版本，再按分支规则更新 main/tag。GitHub CI、PR 合并或本机安装不替代 App Store 上线证据。

### 商店版本说明

每版提审前在对应的 `release/x.y` 分支更新三份版本日志。仓库中的对应日志是 App Store Connect「此版本的新增内容」的唯一来源，填写时取该语言的当前版本条目。

- 简体中文（zh-Hans）采用 [CHANGELOG.md](../../../../CHANGELOG.md)，不写 AI 功能。
- 繁體中文（zh-Hant）采用 [CHANGELOG.zh-Hant.md](../../../../CHANGELOG.zh-Hant.md)，英文采用 [CHANGELOG.en.md](../../../../CHANGELOG.en.md)。AI 内容沿用既有店面规则。

商店「描述」继续在仓库外维护。

## 本机归档与导出

使用干净提交和本机 `LocalSigning.xcconfig`，在 Nix 环境执行 Release archive，真机缓存统一为 `build/DeviceDerivedData`。自动签名的原始归档通常使用开发签名，导出时由 Xcode 重签为 App Store Connect 分发包，这是正常流程；不要给自动开发签名的归档强行指定 Apple Distribution 身份。

```sh
nix develop --no-update-lock-file -c xcodebuild \
  -project ios/Moonread.xcodeproj -scheme Moonread -configuration Release \
  -xcconfig ios/LocalSigning.xcconfig -destination 'generic/platform=iOS' \
  -derivedDataPath build/DeviceDerivedData \
  -archivePath build/TestFlight/Moonread.xcarchive -allowProvisioningUpdates archive
```

先用 `xcodebuild -exportArchive` 本地导出并核对分发包。ExportOptions 使用 `method=app-store-connect`、`signingStyle=automatic`、`iCloudContainerEnvironment=Production`、`manageAppVersionAndBuildNumber=false`；本地导出用 `destination=export`，上传时用 `destination=upload`，两次均允许自动签名更新，并使用同一归档。每次新上传先按构建号规则递增；遇账号登录或钥匙串授权，由用户本人处理。

## 触发与失败处理

- 在 GitHub Actions 选择目标受保护分支，填写完整 `expected_sha` 和 `mode`。同一份 SHA 的 push CI 必需检查须成功。工作流在签名前与上传前都会重新检查来源。
- 首次开通时先配置 `testflight` Environment 的部署分支（`main`、`release/*`、`hotfix/*`）与所需凭据，再用 `verify` 核对接线。日常按授权选模式，只核验用 `verify`，同意提审后直接 `upload`，后者已内含相同核验。分支 HEAD 变化时重新核对目标，等当前请求结束再触发下一份。凭据由用户配置，按[工作流声明](../../../../.github/workflows/testflight.yml)核对名称和结果。
- 用户在该 Environment 配置 `ASC_API_KEY_BASE64`、`ASC_KEY_ID`、`ASC_ISSUER_ID`、`IOS_DEVELOPMENT_CERTIFICATE_P12_BASE64`、`IOS_DEVELOPMENT_CERTIFICATE_PASSWORD` 和非敏感变量 `APPLE_TEAM_ID`。使用已获准的 ASC Team API Key 和有效 Apple Development 签名身份。核对齐备与签名结果，凭据原值仅由用户处理。API Key 由用户创建和下载，账号登录、验证、协议、银行与税务由用户处理。证书链、团队或权限不合格时报告原因，保留现有证书和信任配置。
- 上传命令失败时，保留经过脱敏的阶段、退出码与 Apple 错误类别。用 `truncated`、`readFailures`、`collector-failed` 判断摘要采集是否完整，`exit 70` 不能单独定位原因。未知日志格式补摘要规则，使用脱敏输出。发生权限、协议、证书额度或上传结果不明时，先报告并在 ASC 核实，再决定重试。归档产物、签名、部署、线上读回分别取证。
- 商店填报按 ASC 当次问卷、已实现功能和语言资源。分别对照构建中的隐私清单和实际调用、公开隐私政策以及 ASC 隐私标签。提交、发布方式、地区调整、撤回各按当轮授权。
