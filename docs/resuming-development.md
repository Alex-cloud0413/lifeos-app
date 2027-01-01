# 从 GitHub 恢复开发

Mac 和 iPhone 个人版统一从 `main` 获取源码。下文的签名示例对应 2.0.0（Build 27）。根据本机是否已有仓库，选择下面一种方式，然后运行测试和预览构建。

## 首次获取源码

在准备存放工程的目录中运行以下命令。

```sh
git clone --branch main https://github.com/Alex-cloud0413/lifeos-app.git
cd lifeos-app
```

## 更新已有仓库

在本地仓库中先保存未提交的改动，确认 `origin` 指向 `Alex-cloud0413/lifeos-app`。

```sh
git switch main && git pull --ff-only origin main
```

如果 Git 提示无法快进，先检查本地提交与 `origin/main` 的差异，保留本地工作。

## 验证与构建

安装包含 macOS 和 iOS SDK 的完整 Xcode，在仓库根目录运行以下命令。

```sh
swift test
zsh scripts/build-personal.sh
```

预览版使用独立的本地任务库，不连接 iCloud，无需个人签名。Mac、iPhone 模拟器和 CLI 的产物路径见 [README](../README.md)。

## 恢复真机签名与同步

双端真机开发需恢复原签名和 CloudKit 标识。复制 `Config/Local.xcconfig.example` 为 `Config/Local.xcconfig`，保留末尾两行 Preview 设置。若 Mac 上还装有同一签名的个人版，可在本机核对以下值。

```sh
app='/Applications/Life · OS.app'
codesign -dv "$app" 2>&1 | grep '^TeamIdentifier='
for key in CFBundleIdentifier LifeOSCloudContainer LifeOSAppGroup LifeOSURLScheme LifeOSCloudEnvironment; do
  printf '%s = ' "$key"
  plutil -extract "$key" raw "$app/Contents/Info.plist"
done
```

前五个值依次对应模板中的 Team、Bundle ID、CloudKit 容器、App Group 和 URL Scheme。最后一项是 CloudKit 环境，本次真机安装使用 Development。使用原 Apple 开发者账号重新签名，详见[云端开发与验证](../README.md#云端开发)。本机配置和命令输出请勿提交到公开仓库。

## 源码之外的内容

- 仓库保留源码、图标与纸纹原始资源、测试、配置模板、MIT 许可证和开发文档。
- `Config/Local.xcconfig`、证书、私钥、描述文件及账号登录状态不进入 GitHub。恢复时重新配置 Apple 开发者账号和自己的应用标识。
- 个人任务、iCloud 数据和本地数据库不是源码备份的一部分。继续访问已有数据时须保持原应用标识、CloudKit 容器与环境；Development 和 Production 不共用数据。
- `.build/`、`build/`、导出安装包和日志可重新生成，不作为恢复源码的前提。

## 重新发行前

先在 App Store Connect 核对当前版本、销售范围和审核状态，再决定是否恢复发行。源码存档或重新构建不会自动恢复商店销售；新版本仍需按 Apple 当前要求验证签名、隐私、同步和提交审核。

个人版的验收范围见[开发与验收记录](personal-development.md)。恢复后需使用当前工具链和真实设备重新验证。

## 旧版存档

[1.0.0（Build 17）的源码快照](https://github.com/Alex-cloud0413/lifeos-app/tree/6db3c4e6a1cb8dcb7c71df20a92407ee6ff50a0f)和[旧版验证记录](verification.md)仅供查阅。日常开发继续使用 `main`。
