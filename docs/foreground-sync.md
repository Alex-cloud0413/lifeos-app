# Life · OS 双端实测 · 2027-01-01

Mac 与 iPhone 17 均已安装签名开发版 2.0.0（27）。CloudKit 使用同一账号的私有开发库。

## 配色（Build 27）

白底蓝勾的开口圆环和新增按钮使用红 `#EA4335`、黄 `#FBBC05`、蓝 `#4285F4`、绿 `#34A853`。[经典 Google G 配色参考](https://commons.wikimedia.org/wiki/File:Google_%22G%22_logo.svg)

| Mac 系统回读 | iPhone 真机回读 |
| --- | --- |
| ![Mac](previews/four-mac-icon.png) | ![iPhone](previews/four-iphone-icon.png) |

蓝色用于常规操作，黄色标记今天和置顶，红色提示逾期，绿色表示完成。文字和图钉根据浅深色外观调整明度。自定义清单保留原有选色。年视图按原计划日统计任务密度（蓝），按实际完成日统计完成量（绿）。

以下界面使用独立样例数据。手机界面来自模拟器。

[Mac 任务](previews/four-mac-tasks.png) · [iPhone 任务](previews/four-phone.png) · [清单侧栏](previews/four-phone-drawer.png) · [浅色年视图](previews/four-year-light.png) · [深色年视图](previews/four-year-dark.png)

## 带图任务（Build 24 与 Build 26）

见[双图任务的真机对照结果](image-sync.md)，分别记录任务、预览、原图和上传时间。

## 文字任务（Build 23）

Mac 新建带中文描述的任务，iPhone 核对后改名并完成，Mac 确认标题、描述、完成状态及完成时间。手机在本组测试中进入后台 0 次。每轮三个事件，双端各核对九个事件。下表单位为秒。

| 轮次 | Mac → iPhone | iPhone → Mac | 往返 |
| --- | ---: | ---: | ---: |
| 1 | 3.616 | 0.572 | 4.203 |
| 2 | 2.071 | 1.345 | 3.417 |
| 3 | 1.552 | 1.840 | 3.435 |
| 中位数 | 2.071 | 1.345 | 3.435 |

单向耗时取发送事件时间和另一台设备收到事件的时间差，受设备时钟偏差影响。往返只看 Mac 时钟，包含手机校验和生成两次变更的时间。

本次使用[真机测速代码](../App/PersonalLatencyProbe.swift)调用正式任务命令和前台同步逻辑。任务存放在独立内存索引，每组使用随机命名的私有记录。连接线只用于部署和读回执。没有向个人清单写入测试任务。三轮均未包含图片、界面绘制或 SwiftData 完整落盘等待。此前的[双图同步验收](personal-development.md)与本组计时口径不同。

此前三组调试也已完成并清理。其中 Build 22 的 iPhone 曾进入后台一次，第一轮 Mac 到手机用时 38.301 秒。后台、锁屏、网络不稳或大图上传仍可能更久。

## 同步机制与复测

- [前台同步](../App/RecentCloudSync.swift)在激活、接收变更或收到推送时加快检查。活跃期约每 2.2 秒检查一次，安静时逐步降到 10 秒和 60 秒。连续编辑先合并约 180 毫秒，遇到云端限流会延后重试。
- [近期记录](../Sources/DaylineCore/RecentChanges.swift)最多容纳 48 个事件或 192 KiB，正常读取时只接收最近约 10 分钟的变更。后续写入覆盖旧内容。完整历史继续走 SwiftData，原图独立上传。
- [本地任务库](../App/DaylineStore.swift)先展示提前到达的事件，完整记录到达后按事件 ID 去重。断网期间仍在本机保存。

复测需两端安装同一签名 Debug 个人版并解锁手机。先开启 Mac 本地 Agent，再退出 Mac 应用。[测速脚本](../scripts/verify-foreground-sync.py)将重新启动 iPhone 上的 Life · OS，并启动 Mac 应用。测试期间让两端保持前台。

```sh
python3 scripts/verify-foreground-sync.py --device "<iPhone 设备 ID>"
```

回执在 `build/device/latency-<UUID>/`。仅回读已有结果时在原命令末尾加 `--collect <UUID>`，Mac 应用需仍在运行。
