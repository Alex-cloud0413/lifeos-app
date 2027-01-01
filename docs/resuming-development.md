# 从 GitHub 恢复开发

继续处理轻账记原商店记录时，先读 [iOS 商店版配置和上架检查](app-store.md)。版本 3.0.0 的商店构建为 36，个人版构建为 35。恢复私有安装时请沿用原来的签名、应用标识和容器。

Life · OS 个人版 3.0 的 Mac 和 iPhone 工程都在 `main`。按本机是否已有仓库选择一种方式，然后运行测试并构建预览版。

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

全新安装请按[签名与 iCloud 配置](building.md)设置。继续使用已有任务库时，沿用原开发团队、应用标识、共享组、CloudKit 容器和环境。若配置文件缺失，可复制 `Config/Local.xcconfig.example` 为 `Config/Local.xcconfig`，保留末尾两行 Preview 设置。若 Mac 上仍安装着个人版，可在本机核对以下值。

```sh
app='/Applications/Life · OS.app'
codesign -dv "$app" 2>&1 | grep '^TeamIdentifier='
for key in CFBundleIdentifier LifeOSCloudContainer LifeOSAppGroup LifeOSURLScheme LifeOSCloudEnvironment; do
  printf '%s = ' "$key"
  plutil -extract "$key" raw "$app/Contents/Info.plist"
done
```

前五个值依次对应模板中的 Team、Bundle ID、CloudKit 容器、App Group 和 URL Scheme。最后一项是 CloudKit 环境，3.0.0（Build 35）的真机验收使用 Development。使用原 Apple 开发者账号重新签名，详见[云端开发与验证](../README.md#云端开发)。本机配置和命令输出请勿提交到公开仓库。

## 源码之外的内容

- 仓库保留源码、[界面资源](assets.md)、测试、配置模板、MIT 许可证和开发文档。
- `Config/Local.xcconfig`、证书、私钥、描述文件及账号登录状态不进入 GitHub。恢复时重新配置 Apple 开发者账号和自己的应用标识。
- 个人任务、iCloud 数据和本地数据库不是源码备份的一部分。继续访问已有数据时须保持原应用标识、CloudKit 容器与环境；Development 和 Production 不共用数据。
- `.build/`、`build/`、导出安装包和日志可重新生成，不作为恢复源码的前提。

## 恢复后核对

在 Mac 和 iPhone 上打开应用，分别检查「设置 → iCloud 与数据」。如果之前启用了本地 Agent，先按[命令行说明](cli.md)选择签名版，再在 Mac 运行 `build/lifeos status` 和 `build/lifeos lists`。确认可见的清单、任务和原图符合预期后，再恢复日常写入。

[开发与验收记录](personal-development.md)区分了自动测试、模拟器和真机结果。
