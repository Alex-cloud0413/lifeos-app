# Life · OS 2.0 个人版归档说明

[归档脚本](../scripts/archive-app-store.sh)在缺少签名配置时会指向本页。双端日常开发和真机同步使用 [Debug 签名配置](building.md#真机签名)。本仓库的[真机验收](personal-development.md)覆盖 Development 环境。

## 归档前核对

1. 使用 [本地配置模板](../Config/Local.xcconfig.example)填写 `Config/Local.xcconfig`，保留主应用和扩展的标识与授权。不要提交本地配置、描述文件、证书或密钥。
2. [归档配置](../Config/AppStore.xcconfig)将 CloudKit 环境设为 Production。它与 Development 的数据分开，归档不会把个人任务迁入另一个环境。
3. 逐项核对 Mac 主应用及图片分享扩展、iPhone 主应用及图片分享扩展和小组件的签名、版本、App Group 与隐私清单。

## 验证范围

[归档检查脚本](../scripts/verify-app-store-archive.py)目前要求 iOS 包只有一个扩展。个人版同时包含图片分享和小组件，两个扩展都存在时会触发这一断言。请分别核对两个扩展，保留它们的功能。当前脚本无法完整验证个人版的 iOS 归档。

本地归档不会上传构建或提交审核。开发环境的同步结果不能证明 Production 环境已经通过验收。
