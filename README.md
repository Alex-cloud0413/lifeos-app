# Life · OS 个人版 3.0

[English](README.en.md) · [恢复开发](docs/resuming-development.md) · [使用帮助](docs/support.md) · [隐私与数据](docs/privacy.md)

在 Mac 和 iPhone 上管理任务、日历、记账和复盘。打开「今天」就能看到当天安排和顺延的待办。离线时可以继续编辑，联网后通过同一 Apple 账号的 CloudKit 私有数据库同步。

- **任务**　收集箱、自定义清单、一层子任务、检查事项、重复与提醒。富文本正文可以一次插入多张图片。
- **日历**　在日、周视图中拖动排期。年视图用蓝色显示原计划日的任务密度，用绿色显示实际完成日的完成量。
- **快速录入**　Mac 支持全局快捷键 ⌘⇧空格，iPhone 支持主屏幕小组件和快捷指令。两端均可通过系统分享接收图片。
- **本地 Agent**　Mac 提供可选的命令行接口。支持任务与账目读写、操作记录、确认和撤销。
- **记账**　「今天」点「记一笔」直接记录。账本的「明细」「统计」保留成本与实际支付两种口径。
- **复盘**　开启后单笔记账异步分析，周报和月报综合行动与花费。可选择专项与日期，查看依据、纠正关联并把建议转为待办。
- **AI 对话**　在「复盘 → 关于我」管理偏好、原则和模型。明确指令可直接执行，批量修改、删除及变更付款状态先预览。详见[3.0 使用与迁移](docs/3.0.md)。

[Mac 任务列表](docs/previews/four-mac-tasks.png) · [iPhone「今天」](docs/previews/four-phone.png) · [年视图](docs/previews/four-year-light.png) · [3.0 需求与验收](docs/requirements-3.0.md) · [原 66 项需求](<Life · OS 需求确认稿.md>)

## iOS 商店版

[3.0.0 构建 36](docs/app-store.md)沿用轻账记的 App Store 记录和账本。个人版仍使用独立的开发容器。安装商店版不会自动合并个人版数据。

## 本机预览

`main` 包含 3.0.0（构建 35）的双端源码、命令行工具和测试。已有本地仓库请按[更新步骤](docs/resuming-development.md#更新已有仓库)操作。首次获取源码时，在准备存放工程的目录运行以下命令。

```sh
git clone --branch main https://github.com/Alex-cloud0413/lifeos-app.git
cd lifeos-app
```

使用带 macOS 和 iOS SDK 的完整 Xcode。双端预览已在 Xcode 27.3 上验证，最低部署版本为 macOS 14 和 iOS 17。

```sh
zsh scripts/build-personal.sh
open build/mac/Build/Products/Preview/Dayline.app
```

脚本同时生成 iPhone 模拟器应用 `build/ios/Build/Products/Preview-iphonesimulator/Dayline.app` 和 Mac 命令行工具 `build/lifeos`。Preview 使用独立的本地任务库，关闭 CloudKit 和共享容器。预览数据不会自动转入签名版。

## 云端开发

首次签名时，按[构建与 iCloud 配置](docs/building.md)填写 `Config/Local.xcconfig`。恢复已有安装时，沿用该安装的标识和云端环境。使用 `Dayline-Mac` 和 `Dayline-iOS` 的 Debug 配置，两台设备登录同一 Apple 账号。两端主应用需要相同的 CloudKit 容器和环境，分享扩展与小组件需要对应的 App Group 授权。

SwiftData 同步完整操作历史，前台通过 `LifeOSRecent` 加快近期变更传递。`LifeOSImage` 分开保存缩略图与原图。任务出现后，原图可能仍在传输。见[同步机制与实测](docs/foreground-sync.md)和[双图任务测速](docs/image-sync.md)。

## 本地 Agent

在 Mac 的「设置 → 本地 Agent → 启用连接」中确认授权后，当前登录用户下的本地程序可以通过 Unix socket 读写全部任务、附件和账目。请只连接可信工具。以下命令用于只读检查，签名版请先按 [CLI 说明](docs/cli.md)设置 `LIFEOS_BUNDLE_ID` 和 `LIFEOS_URL_SCHEME`，核对目标应用。

```sh
build/lifeos status
build/lifeos lists
build/lifeos tasks --view today
build/lifeos history --limit 10
```

使用 `build/lifeos help` 查看命令。写入成功表示本机已保存，跨设备验收需在另一端回读。批量创建、图片操作与撤销见 [Agent 协作](docs/agent-workflow.md)。

## 回归检查

构建预览版后，在仓库根目录运行以下命令。

```sh
swift test
zsh scripts/verify-inline-images.sh
zsh scripts/verify-mac-share.sh
zsh scripts/verify-calendar-widget.sh build/ios/Build/Products/Preview-iphonesimulator/Dayline.app
python3 scripts/check-personal.py
```

最后一项通过真实 CLI 验证独立的 Mac 预览库。跨端备份复测需先启动名为 `Life OS Preview` 的专用 iPhone 模拟器。运行 `python3 scripts/check-personal.py --simulator <UDID>`，将占位符替换为模拟器 ID。脚本会安装预览版，导入合成任务与两张原图，再导出比对。

GitHub Actions 运行核心测试并构建 Mac 预览版和 CLI。双端交互、图片同步及设备测试范围见[开发与验收记录](docs/personal-development.md)。

[架构](docs/architecture.md) · [交互分析](docs/REA-TickTick.md) · [素材来源](docs/assets.md) · [参与贡献](CONTRIBUTING.md) · [安全说明](SECURITY.md) · [MIT](LICENSE)
