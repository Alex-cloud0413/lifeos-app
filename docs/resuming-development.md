# 从 GitHub 恢复开发

## 个人版 2.0.0（Build 27）

Mac 和 iPhone 个人版在 `codex/lifeos-personal` 分支。安装完整 Xcode 后，在空目录的上一级运行以下命令。

```sh
git clone --branch codex/lifeos-personal https://github.com/Alex-cloud0413/lifeos-app.git
cd lifeos-app
swift test
zsh scripts/build-personal.sh
```

以上步骤构建 Mac、iPhone 模拟器和 CLI 的本地预览，无需个人签名。双端真机开发需恢复原签名和 CloudKit 标识。复制 `Config/Local.xcconfig.example` 为 `Config/Local.xcconfig`，保留末尾两行 Preview 设置。若 Mac 上还装有同一签名的个人版，可在本机核对以下值。

```sh
app='/Applications/Life · OS.app'
codesign -dv "$app" 2>&1 | grep '^TeamIdentifier='
for key in CFBundleIdentifier LifeOSCloudContainer LifeOSAppGroup LifeOSURLScheme LifeOSCloudEnvironment; do
  printf '%s = ' "$key"
  plutil -extract "$key" raw "$app/Contents/Info.plist"
done
```

前五个值依次对应模板中的 Team、Bundle ID、CloudKit 容器、App Group 和 URL Scheme。最后一项是 CloudKit 环境，本次真机安装使用 Development。使用原 Apple 开发者账号重新签名，详见[云端开发与验证](../README.md#云端开发)。本机配置和命令输出请勿提交到公开仓库。

## 旧版 1.0.0（Build 17）

2026-11-08 暂停开发的旧版位于 `main` 分支，使用以下命令恢复。

```sh
git clone https://github.com/Alex-cloud0413/lifeos-app.git
cd lifeos-app
swift test
zsh scripts/build.sh preview
```

需要完整 Xcode。Preview 使用独立本地任务库，不连接个人 iCloud。正式签名和同步配置见 [构建与 iCloud](building.md)。

## 源码之外的内容

- 仓库保留源码、图标与纸纹原始资源、测试、配置模板、MIT 许可证和开发文档。
- `Config/Local.xcconfig`、证书、私钥、描述文件及账号登录状态不进入 GitHub。恢复时重新配置 Apple 开发者账号和自己的应用标识。
- 个人任务、iCloud 数据和本地数据库不是源码备份的一部分。继续访问已有数据时须保持原应用标识、CloudKit 容器与环境；Development 和 Production 不共用数据。
- `.build/`、`build/`、导出安装包和日志可重新生成，不作为恢复源码的前提。

## 重新发行前

先在 App Store Connect 核对当前版本、销售范围和审核状态，再决定是否恢复发行。源码存档或重新构建不会自动恢复商店销售；新版本仍需按 Apple 当前要求验证签名、隐私、同步和提交审核。

历史上已执行的检查见 [验证记录](verification.md)。这些记录不能替代恢复后使用当前工具链和真实设备重新验收。
