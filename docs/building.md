# 构建 Life · OS 3.0 与配置 iCloud

从 [`main` 获取源码](resuming-development.md)，在仓库根目录执行命令。项目使用完整 Xcode，部署目标为 macOS 14 和 iOS 17。双端预览使用 Xcode 27.3 验证。GitHub Actions 使用 [macOS 26 工作流](../.github/workflows/ci.yml)运行核心测试、构建 Mac 预览版和 CLI，并检验轻账记 1.5.2 和 2.0.0 数据库升级与重启。默认使用 Intel 运行器。在 Actions 中手动运行时可选 `macos-26` 验证 Apple 芯片。

## 本机预览

```sh
swift test
zsh scripts/build-personal.sh
open build/mac/Build/Products/Preview/Dayline.app
```

| [构建脚本](../scripts/build-personal.sh)的输出 | 路径 |
| --- | --- |
| Mac 预览版 | `build/mac/Build/Products/Preview/Dayline.app` |
| iPhone 模拟器预览版 | `build/ios/Build/Products/Preview-iphonesimulator/Dayline.app` |
| Mac CLI | `build/lifeos` |

Preview 关闭 CloudKit 和共享容器，使用本地 `Preview.store`。Mac 预览库位于 `~/Library/Application Support/LifeOS-Personal/`。可以在 Xcode 中打开 `Dayline.xcodeproj`，选择 `Dayline-Mac` 或 `Dayline-iOS`，在 Run 中选择 Preview 配置。运行 iOS 预览版时选择模拟器。

## 真机签名

首次配置时从[模板](../Config/Local.xcconfig.example)创建本地文件。已有配置请保留，恢复原安装时参照[签名回读步骤](resuming-development.md#恢复真机签名与同步)。

```sh
cp -n Config/Local.xcconfig.example Config/Local.xcconfig
```

在 `Config/Local.xcconfig` 中填写开发团队、主应用 Bundle ID、CloudKit 容器、App Group 和 URL Scheme。保留模板末尾的 Preview 覆盖项，并让本地文件继续受 Git 忽略。

| 签名目标 | 需核对的设置 |
| --- | --- |
| Mac 与 iPhone 主应用 | 相同的 `LIFEOS_BUNDLE_ID`、CloudKit 容器与环境，启用 iCloud 和对应的 App Group |
| Mac 图片分享 | 主应用标识加 `.MacShare`，与 Mac 主应用使用相同 App Group |
| iPhone 图片分享 | 主应用标识加 `.Share`，与 iPhone 主应用使用相同 App Group |
| iPhone 小组件 | 主应用标识加 `.Widget`，与 iPhone 主应用使用相同 App Group |

在 Xcode 中为主应用和扩展选定团队，核对 Signing & Capabilities，再使用 Debug 配置运行。Mac 端保留 [Shared.xcconfig](../Config/Shared.xcconfig) 中的 `REGISTER_APP_GROUPS[sdk=macosx*] = YES`，主应用和分享扩展的签名描述文件都需要授权共享组。安装后可按实际路径检查。

```sh
zsh scripts/verify-mac-share.sh "/Applications/Life · OS.app"
```

## 核对数据环境

[应用配置](../Sources/DaylineCore/AppConfiguration.swift)将 Preview、Development 和 Production 的存储分开。个人版 Debug 默认连接 Development。恢复同一任务库时，两端应使用同一 Apple 账号、容器和环境。切换环境不会迁移数据。

打开两端应用，在「设置 → iCloud 与数据」核对状态。在隔离测试库中添加带图任务，核对另一端的任务、缩略图和原图，再从该端修改任务，回到原设备确认变更。Mac 命令行还需[选择签名版目标](cli.md)。完整检查范围见[验收记录](personal-development.md)，涉及归档时参阅[个人版归档说明](app-store.md)。
