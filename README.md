# Life · OS 个人版

Mac 与 iPhone 上的个人任务、日历和图片记录。默认打开「今天」，通过本地 CLI 连接外部 Agent。个人版 2.0 使用独立的本地目录、URL Scheme、备份格式和云端配置，不读取旧版或 TickTick 的数据。

[从 GitHub 恢复工程](docs/resuming-development.md) · [66 项产品需求](<Life · OS 需求确认稿.md>) · [REA 分析](docs/REA-TickTick.md) · [开发与验收记录](docs/personal-development.md) · [上一版说明](README.v1.md)

## 本机预览

Mac 和 iPhone 统一从 `main` 拉取代码。已有本地仓库请按[更新步骤](docs/resuming-development.md#更新已有仓库)操作。首次获取源码时，在准备存放工程的目录中运行以下命令。

```sh
git clone --branch main https://github.com/Alex-cloud0413/lifeos-app.git
cd lifeos-app
```

使用带 macOS 和 iOS SDK 的完整 Xcode。本次使用 Xcode 27.3，最低部署版本为 macOS 14 和 iOS 17。

```sh
zsh scripts/build-personal.sh
open build/mac/Build/Products/Preview/Dayline.app
```

iPhone 模拟器产物为 `build/ios/Build/Products/Preview-iphonesimulator/Dayline.app`。Preview 默认空白，CloudKit 与共享容器关闭。Mac 数据保存在本机 Application Support 下的 LifeOS-Personal 目录。不要把预览数据作为正式待办的唯一副本。

## 本地 Agent

在 Mac「设置 → 本地 Agent」启用连接后，CLI 可在当前登录用户下访问全部清单、任务及附件。命令通过本地 Unix socket 提交给 App，未开放网络端口。运行 `build/lifeos help` 查看命令。下列命令只读。

```sh
build/lifeos status
build/lifeos lists
build/lifeos tasks --view today
build/lifeos history --limit 10
```

App 退出后，CLI 尝试通过 Launch Services 在后台唤起。自定义签名包设置 `LIFEOS_BUNDLE_ID` 与 `LIFEOS_URL_SCHEME`，也可用 `LIFEOS_APP_PATH` 指定包路径。显式指定 socket 时仅访问指定路径。

批量创建使用 `add-many`，标准输入是任务字段组成的 JSON 数组。通过 `rpc` 发送 task.batch、task.reschedule、task.reorder 或 task.move。按一次写入返回的 eventID 执行 undo，更新已有任务时传入 revision。写入成功仅表示当前设备已保存。图片通过 attach 追加，image 按从 1 开始的序号导出到新文件。

## 云端开发

复制 Config/Local.xcconfig.example 为 Config/Local.xcconfig，填写独立的 Team、Bundle ID、App Group、CloudKit 容器和 URL Scheme。两个主 App 使用同一个新的 CloudKit 私有容器及相同环境。两个分享扩展和 iPhone 小组件需配置共享 App Group。不要沿用旧版 Life · OS 的正式容器。

使用 Dayline-Mac 和 Dayline-iOS 的 Debug 配置开发。SwiftData 与 CloudKit 同步完整任务历史。前台另用私有库里一条可覆盖的 LifeOSRecent 记录传递近期变更，收到推送或回到前台会主动检查。详见[前台同步](docs/foreground-sync.md)与[带图任务实测](docs/image-sync.md)。原图写入私有库 LifeOSImage 记录的 original 字段，缩略图为 preview。前台可先收到随任务携带的小预览，正式缩略图和原图独立传输。请用双端读回与原图核对确认同步。当前签名开发版的[真机结果](docs/personal-development.md)覆盖在线双向同步和 Agent 读写。

Mac 主应用和分享扩展均须在签名描述文件中取得同一共享组授权。修改组标识后保留 macOS 的 `REGISTER_APP_GROUPS = YES`，重新签名并用 `zsh scripts/verify-mac-share.sh "/Applications/Life · OS.app"` 验证安装包。

## 回归检查

```sh
swift test
zsh scripts/verify-inline-images.sh
zsh scripts/verify-mac-share.sh
zsh scripts/verify-calendar-widget.sh build/ios/Build/Products/Preview-iphonesimulator/Dayline.app
python3 scripts/check-personal.py
```

最后一项启动隔离的 Mac 预览进程，在临时任务库上通过真实 CLI 运行。其他旧版脚本及早期商店记录只用于追溯 1.0。

还可用 `python3 scripts/check-personal.py --simulator <UDID>` 复测跨端备份。指定一台已启动且名为 `Life OS Preview` 的专用 iPhone 模拟器。脚本安装默认标识的预览包，使用临时目录恢复 Mac 的合成任务与两张原图，重新导出并逐项比对，结束时退出测试进程。
