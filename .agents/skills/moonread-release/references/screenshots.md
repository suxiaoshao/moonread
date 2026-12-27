# 商店、官网原图与单页对照

## 原素材目录

- 拍摄前按场景、版本、设备、语言和明暗查找在用原件。跨版本原件入口为 `build/Release/1.4-screenshots/`，按 `sources.json` 中的用途 ID 和 `origin` 核对来源。原图和录屏按采集清单核对摘要及审图状态，成品记录用到的源 ID。
- 在项目 Nix 环境执行 `python3 -B ios/StoreScreenshots/export.py rebuild-library --root .`。打开 `build/Release/1.4-screenshots/index.html` 搜索功能、场景、设备、语言、明暗、版本或用途。相同 SHA-256 归组，路径和各用途见 `library.json`。批量采集结束后自动刷新。成稿和上架后按[任务收尾](../../moonread-collaboration/SKILL.md#任务收尾)清理。
- 用途 ID、原路径与摘要对照总回执和逐版回执。旧版单独采集的原图可在原件库的 `library-selections.json` 下用 `screenshots` 数组登记 `id` 和仓库相对的 `receipt`。单页对照与套框成图不作原图。
- 交付物需复用原始录屏时，指定 `build/` 下的原片及对应的 simctl 完成日志。按版本和 ID 登记到原件库的 `recordings/`，重复登记核对文件及日志摘要。

```sh
python3 -B ios/StoreScreenshots/export.py archive-recording --root . \
  --version "$version" --id "$asset_id" --scene "$scene" --label "$label" \
  --device "$device_group" --file "$video" --receipt "$record_log"
```

## 商店与宣传图

复用本机 `build/Release/<版本>-submission/template/`。沿用 1.15 的 `art.html?card=<相对成品路径>` 与 `layouts.js` 中的 `const layouts = [...]` JSON 数组。每张图列明 `file`、`lang`、序号 `n`、素材 ID 数组 `ids`、像素尺寸 `dims` 和版式文案。按 ID 在 `template/sources.json` 登记 `rawFile`、原图 `sha256` 和套框素材 `assets/<ID>.png` 的 `assetSHA256`。文案、模板资源和交付物放在本地。

商店路径为 `screenshots/<语言>/<iphone|ipad|duo>/01.png` 起顺排。每种语言的 Duo 组内要有外屏和展开内屏，按拍摄回执核对。信息流图用 `post/`，推荐图用 `creative/`。选定本机模板后可逐张出图，默认调用本机 Chrome 独立临时配置，也可用 `--browser` 指定兼容的浏览器程序。

```sh
tool=ios/StoreScreenshots/export.py
python3 -B "$tool" render-card --root . --version "$version" --file post/zh-Hans.png
python3 -B "$tool" draft-delivery --root . --version "$version"
python3 -B "$tool" check-delivery --root . --version "$version"
python3 -B -m unittest discover -s ios/StoreScreenshots
```

1. 从 `build/Work/release-<版本>/delivery/rendered/` 看出图效果。审定后按计划相对路径放进该版本的 `-submission/`。
2. `draft-delivery` 根据已放入的成图和原件生成各渠道的 `manifest.json` 草稿，输出到同一 `delivery/` 下。确认后将清单放入 `-submission/` 各渠道目录。商店用 `slots`，其他渠道用 `items`。
3. `check-delivery` 复核正式清单、排版计划、成图及来源。缺组、缺姿态、顺序或摘要不符时返回非零，查看 `delivery/index.html` 逐组审图。上架前另按[发布流程](../SKILL.md#分发)回读店面。

## 批量采集

使用独立的 `StoreScreenshots` scheme，不进入日常关键 UI 测试。拍摄参数、原创样书与处理入口都只存在于 DEBUG（#83）；每次启动使用随机 UUID 的临时书库，拒绝用户 iCloud / Downloads 路径。不能用用户小说或真实 AI 网络请求作夹具。

按[本版材料清单](../SKILL.md#材料与原图)选择场景，官网和商店共用合适的原图。源码或构建参数变化后先重新编译；同一源码、SDK 和架构下，后续批次复用同一份测试产物。进入一次 Nix shell，在仓库根目录运行：

```sh
nix develop --no-update-lock-file
xcrun simctl list devices available
# 按版本、设备组与拍摄环境选择已有模拟器，将下方占位符换成对应 UDID。
common=(
  -project ios/Moonread.xcodeproj -scheme StoreScreenshots -configuration Debug
  -destination 'platform=iOS Simulator,id=<SIMULATOR_UUID>'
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
| `iphone-medium` | iPhone 18 Pro | 1206×2622，20 pt |
| `ipad-portrait` / `ipad-landscape` | iPad Pro 13-inch (M5) | 2064×2752 / 2752×2064，24 pt；系统设为全屏 App。`ipad-13` 可一次选中矩阵 P/L 两种方向 |
| `duo-outer` | iPhone Duo | 1398×2034，20 pt；DeviceHub Closed |
| `duo-inner` | 同一台 Duo | 2853×2007，20 pt；先在 DeviceHub Open。方向参数不能代替真实展开，不自动折叠 |

用 Device Hub 切换 Duo 开合并核对 App 布局。屏幕供电命令不会切换折叠姿态。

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

M01、M02 和 R29 对应官网资料导出、分享及 TXT 导入；`listening-selection` 和 `jump-history` 对应听书选区与跳转历史。按现有场景 ID 复用各渠道原图。

拍摄 R21 时，`build-for-testing` 和 `test-without-building` 都用 `-configuration Release`，将签名参数换成 `CODE_SIGNING_ALLOWED=NO`，并传入 `'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG'` 以启用隔离夹具。App 体积取已安装的 Release 模拟器包，使用发布配置的优化和资源裁剪。

R04 的桌面只需准备一次：倒数第二页是拍摄页，只放月读中号「继续阅读」小组件，退出编辑状态；最后一页保留已安装的开发 App 和 XCTest runner。首次安装后如图标落在拍摄页，把它们移到最后一页，后续不卸载或清理。运行前停在拍摄页或最后一页，测试从 App 回桌面后会检查当前页；找不到组件时向右翻一页，再等待可见组件显示本批书名、章节和进度。若失败，检查桌面分工、组件尺寸和系统语言，从拍摄页重跑。App 的语言参数不改变 SpringBoard；必须在模拟器设置切到本批系统语言。独立的 `StoreScreenshots/catalog.json` 不改正常 `SystemReading/v1`。

pre-action 调用 `ios/StoreScreenshots/export.py` 展开所选批次并启动导出协作器。协作器写完原图及回执才确认。截图 runner 在批次结束后关闭 App 并回收本批隔离目录。post-action 停止协作器，保留 runner、桌面和组件配置。不要求拍完恢复系统语言或明暗。固定系统状态栏 9:41、满电满格，阅读器当前时间仍走真实路径。

R15 使用隔离合成书库，在正文就绪后以生产播放条和高亮显示固定的朗读句，不创建语音合成任务。按版本已登记的用途 ID 选择语言、设备和明暗，官网与商店复用原图。

从 1.16 起，[导出脚本](../../../../ios/StoreScreenshots/export.py)将批量原图统一写入 `build/Release/1.4-screenshots/raw/<版本>/<语言>/<设备组>/<light|dark>/<场景>.png`，逐版回执为 `raw/<版本>/capture-manifest.json`。旧版按原路径读。回执记录提交、设备、运行时、尺寸、实际配置和摘要，审图后再更新用途索引。

只导出原生 PNG，不缩放、不叠标题；按 RGB 排除黑图，去掉误导方向的 EXIF，核对尺寸/姿态。manifest 的像素检查不代替人工审图，默认 `review=pending-visual-review`。错误写入 `build/StoreScreenshots/export.log` 并使当前用例失败。拍摄中断后按本批清单核对进度，续拍缺失或不合格的画面。

## 单页对照

沿用 `StoreScreenshots` scheme 的 DEBUG 夹具直接打开目标页面。以下以 iPad 横屏为例，用对应 iPad 的 UDID 设置上文 `common` 的 destination。当前源码还没有测试产物时先执行一次 `xcodebuild "${common[@]}" build-for-testing`，然后：

```sh
xcodebuild "${common[@]}" STORE_SCREENSHOT_DEVICE=ipad-13 \
  STORE_SCREENSHOT_LANGUAGES=zh-Hans PAGE_SHOT_SCENE=book-details \
  PAGE_SHOT_APPEARANCE=light PAGE_SHOT_ORIENTATION=landscape test-without-building
```

`PAGE_SHOT_SCENE` 可选 `book-details`（小说详情）、`reader-settings`（阅读设置）、`settings`（设置，regular 宽度自动两栏）、`library-home`（书架首页）、`reader`（单页阅读器）。每次只运行指定页面；`PAGE_SHOT_APPEARANCE=light|dark` 选择杏桃浅／深，页面模式默认只用简中，也可通过 `STORE_SCREENSHOT_LANGUAGES` 指定一个语言。`PAGE_SHOT_ORIENTATION=portrait|landscape|current` 控制方向，默认 iPad 横屏、iPhone 竖屏、Duo 保持当前姿态。沿用现有四个设备组与 UUID destination；Duo 内屏须先手动在 DeviceHub 展开，再用 `duo-inner`，不自动折叠或创建模拟器。

PNG 保存到 `build/PageShots/<设备组>/<场景>-浅.png` 或 `-深.png`；simctl 按实际 display 导出横屏像素，去掉会让查看器再次旋转的方向元数据，不缩放，不从 XCTest attachment 转图。设备按当轮共享和收尾约定处理，桌面和组件布置保留。商店批量模式的默认场景由 `export.py` 的 `SCENES` 定义，按用途拍摄时应显式选择场景或矩阵。
