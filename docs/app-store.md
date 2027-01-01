# Life · OS 3.0 归档与发行检查

从仓库根目录运行下列命令。归档、导出、上传、提交审核、公开发布各自独立。以下命令只生成和检查本地文件。

## 沿用轻账记的 iOS 商店记录

使用 [MoneyNoteStore.xcconfig](../Config/MoneyNoteStore.xcconfig)。手工归档时传入 `-xcconfig Config/MoneyNoteStore.xcconfig`，确认 `Release` 配置、`Dayline-iOS` 方案和 `generic/platform=iOS` 目标。签名团队可在 Git 忽略的 `Config/Local.xcconfig` 中填写，也可以通过环境变量 `LIFEOS_TEAM_ID` 指定。

| 核对项 | 商店版 |
| --- | --- |
| 应用名称 | Life · OS |
| 主应用 | `com.gaoyiming.MoneyNote` |
| 分享扩展 | `com.gaoyiming.MoneyNote.Share` |
| 小组件 | `com.gaoyiming.MoneyNote.Widget` |
| 三个目标共用的 App Group | `group.com.gaoyiming.MoneyNote` |
| 主应用的 CloudKit 容器 | `iCloud.com.gaoyiming.MoneyNote`，Production |
| 应用跳转 | `lifeos-moneynote` |

先确认 Apple 开发者团队已注册扩展并给三个目标授予相同的 App Group。运行[归档脚本](../scripts/archive-app-store.sh)时，签名流程允许 Xcode 更新描述文件。若只检查编译和打包，可加 `--unsigned`，无需团队配置。

```sh
zsh scripts/archive-app-store.sh ios --money-note
xcodebuild -exportArchive \
  -archivePath build/AppStore-ios-MoneyNote.xcarchive \
  -exportOptionsPlist Config/AppStore-Export.plist \
  -exportPath build/MoneyNoteExport \
  -allowProvisioningUpdates
python3 scripts/verify-app-store-archive.py build/MoneyNoteExport/Dayline.ipa ios \
  --expected-bundle-id com.gaoyiming.MoneyNote
```

按导出目录中的实际 IPA 文件名调整最后一条命令。脚本用临时 xcconfig 覆盖签名团队和推送环境，保留原始配置。开发签名归档使用 development 推送，CloudKit 使用 Production。导出后检查 distribution 签名、生产推送、CloudKit 容器、App Group 和扩展权限。重复归档时先移走同名候选包。

## 个人版与单独验证

个人版按[构建说明](building.md)保留自己的标识和容器。生成个人版归档时省略 `--money-note`。日常开发仍使用 Debug 签名和自己的云端环境。

```sh
zsh scripts/archive-app-store.sh ios
zsh scripts/archive-app-store.sh macos
```

[校验脚本](../scripts/verify-app-store-archive.py)接受 `.app`、`.xcarchive` 或 iOS 的 `.ipa`。第二个参数为 `ios` 或 `macos`。默认检查发行包，签名归档阶段传 `--development-signature`，无签名编译检查传 `--unsigned`。可用 `--expected-bundle-id` 明确指定目标记录。iOS 逐个核对图片分享和小组件的扩展类型、版本、标识、环境和隐私清单。macOS 核对图片分享扩展和沙盒权限。

## 页面与审核资料

[轻账记原商店记录](https://apps.apple.com/app/id6777727163)对应 Apple ID `6777727163`。在 App Store Connect 的同一条记录中更新名称、分类、版本说明、截图和构建。核实该记录实际启用的语言，保留现有销售地区和定价。

- [简体中文商店资料](../AppStore/Metadata/zh-Hans/3.0.0.json)
- [审核说明](../AppStore/ReviewNotes.txt)
- [iPhone 6.9 英寸](../AppStore/Screenshots/3.0.0/iPhone-6.9) 和 [iPad 13 英寸](../AppStore/Screenshots/3.0.0/iPad-13)截图各六张，按文件名上传。示例来自模拟器隔离数据。
- [商店图标源文件](../App/Assets.xcassets/AppIcon.appiconset/ios-1024.png)

## 上架前验收

- 运行 `bash Tests/FinanceChecks/test-store-upgrade.sh` 和 `bash scripts/test-lifeos-reviews.sh`，在临时目录检查账本、复盘与授权。
- 在保留旧库的测试设备上覆盖升级，核对旧流水、分期、预算、订阅、付款、历史报告和个人原则。避免向模型重新提交历史记录。
- 通过正式容器核对任务、图片、账目、对话与复盘的 CloudKit 生产结构和跨端读写。个人版 Development 与商店版 Production 的数据彼此独立。
- 在 App Store Connect 选中原轻账记的记录，核对版本和构建号、实际图标、商店介绍、截图、支持和隐私网址、可选模型服务的数据说明及审核信息。以后台回读确认处理、审核和发布状态。

## 生产同步核对

在 CloudKit Console 选择 `iCloud.com.gaoyiming.MoneyNote`。比对 Development 和 Production，保留已有类型与字段。SwiftData 在系统生成的字段之外需要同步任务操作、对话、导入收据与账本操作等新增模型。核对 `CD_SyncEvent`、`CD_DialogueThread`、`CD_DialogueMessage`、`CD_FinanceImportReceipt`、`CD_LedgerOperation` 和 `CD_BudgetModel.CD_importOrder`，以实际生成的完整模型为准。

应用另有 `LifeOSImage` 的 `preview` (Bytes) 和 `original` (Asset)、`LifeOSRecent.events` (Bytes) 以及 `LifeOSReview.payload` (String)。旧版 `PersonalReviews.v1` 私有区域只读，保留 `CD_TxRecord.CD_note`。核对完整差异及环境，再部署增量结构。在新旧版本间用测试账号检查升级，在两台安装 TestFlight 构建的设备上验证生产端同步。
