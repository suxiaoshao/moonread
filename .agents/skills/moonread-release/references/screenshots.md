# 商店、官网原图与单页对照

## 原素材目录

- 拍摄前先查本机 `build/Release/media-library/index.html`。按功能、采集版本、设备、语言和明暗找可复用原件。跨版本原件沿用 `build/Release/1.4-screenshots/`，以 `sources.json` 的用途 ID 和 `origin` 确认来源。换版前将原 `library.json` 留作 `media-library/history-<版本>.json`，已有快照不覆盖。
- 原图核对总清单和分批采集回执，原始录屏保留录制回执与摘要。商店、官网及渠道成品记录原件 ID、输出和校验依据。验收资料留在对应任务目录，单独分类。未经审图或缺回执的素材标待核，不能因入库直接发布。
- 成稿后和上架收尾时刷新索引。本机有 #487 工具时从仓库根目录执行 `python3 -B build/Release/media-library/refresh.py`，检查 `report.md`、`audit.tsv` 与 `candidates.tsv`。工具或本机资料缺失时，按上述清单逐项核对并注明范围，不用空索引覆盖既有记录。原件、工作稿和本机索引不提交。
- 按 SHA-256 合并展示相同内容，保留全部路径、用途及回执。逐项核对报告、脚本、软链接和硬链接。单列候选路径、保留副本、逻辑大小及依据。未引用、同名、旧版、提交别名和清单附件都不足以判定可删。删除前重新核验授权范围及副本，删除后重建索引、复查链接并记录实际回收量。

## 批量采集

使用独立的 `StoreScreenshots` scheme，不进入日常关键 UI 测试。拍摄参数、原创样书与处理入口都只存在于 DEBUG（#83）；每次启动使用随机 UUID 的临时书库，拒绝用户 iCloud / Downloads 路径。不能用用户小说或真实 AI 网络请求作夹具。

先对比上一版原图，只拍有变化或旧图里没有的页面。官网和商店共用一份原图，不能按用途重复拍。源码或构建参数变化后先重新编译；同一源码、SDK 和架构下，后续批次复用同一份测试产物。进入一次 Nix shell，在仓库根目录运行：

```sh
nix develop --no-update-lock-file
common=(
  -project ios/Moonread.xcodeproj -scheme StoreScreenshots -configuration Debug
  -destination 'platform=iOS Simulator,id=FFA6F448-E09C-4885-B59C-53C5E07185F5'
  -derivedDataPath build/DerivedData -parallel-testing-enabled NO
  -onlyUsePackageVersionsFromResolvedFile -collect-test-diagnostics never
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES
)
xcodebuild "${common[@]}" build-for-testing
xcodebuild "${common[@]}" STORE_SCREENSHOT_DEVICE=iphone-medium \
  STORE_SCREENSHOT_LANGUAGES=zh-Hans STORE_SCREENSHOT_SCENES=R15 \
  STORE_SCREENSHOT_APPEARANCES=light test-without-building
```

同一个模拟器姿态、系统语言下的多张图放在同一轮 `test-without-building`，用逗号同时传入场景与明暗，例如 `STORE_SCREENSHOT_SCENES=R01,R12,R15` 和 `STORE_SCREENSHOT_APPEARANCES=light,dark`。只启动一次 runner；每张图仍用隔离的 App 会话准备对应数据。App 内页面可在同一轮用 `STORE_SCREENSHOT_LANGUAGES=zh-Hans,zh-Hant,en` 按语言分组；R04 必须按 SpringBoard 系统语言单独分批。iPad 横竖屏、Duo 内外屏按实际姿态分批，使用已有模拟器，一次只开一台。需要矩阵时由当轮已审定清单提供，可用 `STORE_SCREENSHOT_IDS=<完整ID,...>` 筛选；未限定时会处理所选设备组和语言的全部场景，执行前先核对范围。矩阵中的语言、配色、纹理、明暗、方向、店面与输出路径通过同一 `StoreShotCapture` 提交，导出前核对 App 实际应用的 receipt。

不传矩阵时，可用同名 `STORE_SCREENSHOT_SCENES=R01`、`STORE_SCREENSHOT_LANGUAGES=zh-Hans`、`STORE_SCREENSHOT_APPEARANCES=light,dark`、`STORE_SCREENSHOT_ORIENTATION=portrait` 单独拍；可显式指定 `STORE_SCREENSHOT_APP_PALETTE` / `STORE_SCREENSHOT_READER_PALETTE`。店面由 `STORE_SCREENSHOT_STOREFRONT` 独立指定，默认 USA，与语言无关。单页 `PAGE_SHOT_SCENE/APPEARANCE/ORIENTATION` 保留，也走同一配置入口，输出仍在 `build/PageShots/`。旧 kraft/linen 与 01–08 别名不再使用。

| 设备组 | 已有模拟器 | 原生 PNG 尺寸与准备 |
| --- | --- | --- |
| `iphone-medium` | iPhone 18 Pro，`FFA6F448-E09C-4885-B59C-53C5E07185F5` | 1206×2622，20 pt |
| `ipad-portrait` / `ipad-landscape` | iPad Pro 13-inch (M5)，`0F4A5FC1-EA80-4A88-81C2-D1650CFCA791` | 2064×2752 / 2752×2064，24 pt；系统设为全屏 App。`ipad-13` 可一次选中矩阵 P/L 两种方向 |
| `duo-outer` | iPhone Duo，`6E42EBA5-DA26-4E2C-BF50-0CA9DC193893` | 1398×2034，20 pt；DeviceHub Closed |
| `duo-inner` | 同一台 Duo | 2853×2007，20 pt；先在 DeviceHub Open。方向参数不能代替真实展开，不自动折叠 |

Duo 必须在 DeviceHub 选择 Closed / Open，再核对 App 布局。Xcode 27.2、iOS 27.1 实测：Closed 时用 `simctl io … screenConfig` 打开内屏 `primary-1`、关闭外屏 `primary`，DeviceHub 姿态仍是 Closed，内屏只输出 2007×2853 的纯黑画面。恢复两块屏幕供电后仍是黑画面；重启同一台模拟器后，用 DeviceHub Open 才得到 2853×2007 的内屏 App 布局，再选 Closed 恢复 1398×2034 的外屏。因此导出器只读取当前姿态对应的屏幕，不通过电源命令切换姿态。

| 场景 | 实际内容 |
| --- | --- |
| R01 / R12 / R13 | 同书同锚点与排版，分别为纸色 / 薄荷 / 竹绿及各自正式图案；竹绿只有浅色生产预设，不发明深色 ID |
| R02 | 从应用设置进入排版页，保留默认预览状态。手机竖屏预览收起，大屏按实际布局展示 |
| R03 | 隔离本机基线与较后候选触发的生产续读提示，未接受 |
| R04 | 真实 SpringBoard 中号继续阅读组件；百分比与章节通过 Rust 目录查询取得 |
| R05 | 24 本原创样书、两个非空文件夹的网格书架 |
| R06 | 真实笔记列表；保留小说选项入口按钮可见，不展开导出菜单 |
| R07 | 固定 2026-10-25 的七天统计，使用生产时钟写入与查询 |
| R08 / R09 | 点正文高亮打开批注详情 / 原创人物名实际书内搜索，键盘收起 |
| R10 / R11 | 六本有效记录的数据管理总览 / 已审合成 AI 回顾（不发网络请求） |
| R15 | 听书播放条与固定句子高亮（无实际播放） |
| R16 / R17 | 带续读卡、虚拟书架和最近阅读网格的首页 / 已应用筛选的书库搜索列表 |
| R19 | 在隔离书库导出真实备份并改变本机资料后，复用正式导入流程停在预览 |
| R20 | 从书架菜单打开编辑首页，显示与隐藏各有区块 |
| R21 | 存储空间总览，实际统计 Release 模拟器包、隔离书库与正文索引、数据库及实际导出的备份 |
| R22 | 从小说详情点作者名，显示多本作品及实际写入的阅读时长 |

拍摄 R21 时，`build-for-testing` 和 `test-without-building` 都用 `-configuration Release`，将签名参数换成 `CODE_SIGNING_ALLOWED=NO`，并传入 `'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG'` 以启用隔离夹具。App 体积取已安装的 Release 模拟器包，使用发布配置的优化和资源裁剪。

R04 的桌面只需准备一次：倒数第二页是拍摄页，只放月读中号「继续阅读」小组件，退出编辑状态；最后一页保留已安装的开发 App 和 XCTest runner。首次安装后如图标落在拍摄页，把它们移到最后一页，后续不卸载或清理。运行前停在拍摄页或最后一页，测试从 App 回桌面后会检查当前页；找不到组件时向右翻一页，再等待可见组件显示本批书名、章节和进度。若失败，检查桌面分工、组件尺寸和系统语言，从拍摄页重跑。App 的语言参数不改变 SpringBoard；必须在模拟器设置切到本批系统语言。独立的 `StoreScreenshots/catalog.json` 不改正常 `SystemReading/v1`。

pre-action 调用 `ios/StoreScreenshots/export.py` 展开所选批次并启动导出协作器；post-action 只停止协作器，保留 runner、桌面和组件配置。不要求拍完恢复系统语言或明暗。固定系统状态栏 9:41、满电满格，阅读器当前时间仍走真实路径。

R15 使用隔离合成书库，在正文就绪后以生产播放条和高亮显示固定的朗读句，不创建语音合成任务。按版本已登记的用途 ID 选择语言、设备和明暗，官网与商店复用原图。

[导出脚本](../../../../ios/StoreScreenshots/export.py)的 `VERSIONED_GALLERY_SCENES` 表列出各版本直写长期集的场景。命中表的原图写入长期集 `build/Release/1.4-screenshots/raw/<版本>/<语言>/<设备组>/<light|dark>/<场景>.png`，本批凭证写入对应版本的 `capture-manifest.json`。凭证记录来源提交与差异摘要、设备和运行时、像素、方向、App 实际应用的配置及 PNG SHA。逐张核对后再更新长期集的 `sources.json` 和 `raw/manifest.json`，旧图留在原版本目录。其余商店场景写入 `build/Release/<工程MARKETING_VERSION>-screenshots/raw/` 下对应设备、语言和明暗的目录。

只导出原生 PNG，不缩放、不叠标题；按 RGB 排除黑图，去掉误导方向的 EXIF，核对尺寸/姿态。manifest 的像素检查不代替人工审图，默认 `review=pending-visual-review`。错误写入 `build/StoreScreenshots/export.log` 并使当前用例失败。中断后保留已有原图与证据，继续时只补缺项，不要求清理模拟器或重拍已完成且画面未变的页面。

## 单页对照

沿用独立的 `StoreScreenshots` scheme，通过 DEBUG 夹具直接打开指定页面。先对比已有页面图，只补需核对的页面，不增加日常 UI 用例。拍 iPad 浅色横屏详情时，在批量示例的 Nix shell 中把 `common` 的 destination 改为 `platform=iOS Simulator,id=0F4A5FC1-EA80-4A88-81C2-D1650CFCA791`。当前源码还没有测试产物时先执行一次 `xcodebuild "${common[@]}" build-for-testing`，然后：

```sh
xcodebuild "${common[@]}" STORE_SCREENSHOT_DEVICE=ipad-13 \
  STORE_SCREENSHOT_LANGUAGES=zh-Hans PAGE_SHOT_SCENE=book-details \
  PAGE_SHOT_APPEARANCE=light PAGE_SHOT_ORIENTATION=landscape test-without-building
```

`PAGE_SHOT_SCENE` 可选 `book-details`（小说详情）、`reader-settings`（阅读设置）、`settings`（设置，regular 宽度自动两栏）、`library-home`（书架首页）、`reader`（单页阅读器）。每次只运行指定页面；`PAGE_SHOT_APPEARANCE=light|dark` 选择杏桃浅／深，页面模式默认只用简中，也可通过 `STORE_SCREENSHOT_LANGUAGES` 指定一个语言。`PAGE_SHOT_ORIENTATION=portrait|landscape|current` 控制方向，默认 iPad 横屏、iPhone 竖屏、Duo 保持当前姿态。沿用现有四个设备组与 UUID destination；Duo 内屏须先手动在 DeviceHub 展开，再用 `duo-inner`，不自动折叠或创建模拟器。

PNG 保存到 `build/PageShots/<设备组>/<场景>-浅.png` 或 `-深.png`；simctl 按实际 display 导出横屏像素，去掉会让查看器再次旋转的方向元数据，不缩放，不从 XCTest attachment 转图。设备按当轮共享和收尾约定处理，桌面和组件布置保留。商店批量模式的默认场景由 `export.py` 的 `SCENES` 定义，按用途拍摄时应显式选择场景或矩阵。
