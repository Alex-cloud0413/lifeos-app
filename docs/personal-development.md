# Life · OS 个人版开发与验收

个人版基于提交 `6db3c4e` 开发，后续开发与[工程恢复](resuming-development.md)统一以 `main` 为准。项目保留原生 SwiftUI、事件存储和 Mac 本地 CLI。新版使用单独的应用标识、数据目录和云容器配置，首次启动为空。没有导入旧任务。

[需求原文](<../Life · OS 需求确认稿.md>) · [TickTick Mac 端 REA 证据](REA-TickTick.md) · [构建和试用](../README.md)

## 本机验证

Mac 与 iPhone 模拟器上的运行截图均来自独立的样例库。Mac 任务列表使用深色，iPhone 使用浅色。年视图另用模拟数据对比浅色和深色。

| 设备 | 截图 |
| --- | --- |
| Mac | [四栏和图文详情](previews/four-mac-tasks.png) · [浅色年视图](previews/four-year-light.png) · [深色年视图](previews/four-year-dark.png) |
| iPhone 17 Pro 模拟器 | [今天](previews/four-phone.png) · [清单侧栏](previews/four-phone-drawer.png) · [图文详情](previews/four-phone-detail.png) · [日](previews/four-phone-day.png) · [周](previews/four-phone-week.png) · [年](previews/four-phone-year.png) |

- Xcode 27.3 编译通过 Mac 和 iOS 模拟器的 Preview。签名 Debug 2.0.0（18）完成在线同步验收。Mac 与 iPhone 17（iOS 27.3）已更新到 2.0.0（27）。
- 86 项 Swift 测试全部通过。另行测试 Mac 编辑器、分享扩展、日历与小组件、真实 CLI、跨端备份。CLI 测试包含分片读写第二张图、拒绝过旧的版本、无效引用拦截和批量撤销。
- iOS 27.3 模拟器使用 XCUITest 打开并取消新增任务、切换清单侧栏、查看任务详情，返回后切换日历。截图逐张核对了日、周和年三个视图。REA 的静态分析仅覆盖 Mac 参考程序，iPhone 依据已确认的交互要求开发。

## 日常计划与双端图标（2027-01-01）

用户已确认切换。日常计划由本机 `lifeos-plan` 通过 `~/.local/bin/lifeos-personal` 连接新版 Mac 应用。指定日期的个人行动写入收集箱或用户指定的清单，按天查重后逐项回读。未迁移旧数据。旧的 TickTick 计划技能已移出可用目录，写入失败时不会回退。新版脚本的批量新增、同名冲突、幂等和回读测试在隔离库及模拟后端完成，用户库只做日程查询。

Mac 与 iPhone 共用 [Icon Composer 图层](../Config/AppIcon.icon/icon.json) 和[矢量图形](../Config/AppIcon.icon/Assets/Check.svg)。关闭勾选图层的玻璃和阴影效果，外框由系统绘制。兼容用 PNG 可用 `swift scripts/make_icon.swift App/Assets.xcassets/AppIcon.appiconset` 重新生成。Build 27 两端版本和图标均已回读，Mac 共享目录读写、任务索引、文件监听及 Agent 连接正常。

[四色图标、年视图和文字同步](foreground-sync.md) · [双图任务的双向测速](image-sync.md)

## 真机结果（2027-01-01）

双端在线同步与 Mac 本地 Agent 读写通过。开发环境的 CloudKit 私有数据库已恢复访问。双端同一账号、两个数据区，复查时未再出现 HTTP 500。未重置容器，未部署生产环境，未导入历史数据。

Build 18 的两轮测试中，Mac 保存至 iPhone 核对两张图并写回，分别用时约 184 秒和 12 秒。手机写回至 Mac 读到分别约 88 秒和 46 秒。期间将 App 切回前台，未重启两端。这些间隔包含处理与轮询时间，未单独测试锁屏后台推送。

Mac 图片分享曾在应用回到前台时反复报共享目录无写入权限。主应用和图片分享扩展的签名描述文件缺少共享组授权。已在 macOS 启用 `REGISTER_APP_GROUPS` 并更新两个签名。安装包实测通过共享目录写入、读回、任务索引和文件监听。后台接收异常会保留待处理文件，显示在「设置 → 图片分享」，可手动重试。

| 需求 | 已实现的范围 | 已有检查与待验项 |
| --- | --- | --- |
| Q01–09、Q45–47 | [双端主界面](../App/RootView.swift)。Mac 四栏，iPhone 侧栏抽屉和底部任务、日历。默认打开「今天」，保留四个智能清单与自定义清单。 | 两端已启动，使用同一份样例核对层级、置顶、顺序、时间和清单颜色。各端与 TickTick 的操作细节仍需实际对照。 |
| Q10–15、Q20、Q33–38 | [日期和重复](../App/PersonalEditorSchedule.swift)、[顺延](../Sources/DaylineCore/PersonalRolloverRules.swift)、[本地提醒](../App/PersonalRollover.swift)。只允许同日时间段、一个提醒和一层子任务。 | 测试覆盖跨日拒绝、逾期顺延、提醒清除、重复次数和范围、子任务限制。通知权限与投递待真机检查。 |
| Q16–19、Q21、Q50 | [正文编辑器](../App/RichTextEditor.swift)、[图片](../App/InlineImages.swift)、[Mac 分享](../MacShare/)、[iPhone 分享](../Share/)。多图随文字保存，支持查看原图。 | AppKit 实测图文顺序、格式、中文输入状态与并发更新。分享扩展已构建。相机、相册、跨应用分享和真机输入法待验。 |
| Q22–24、Q27、Q39–44、Q49 | [列表和快速添加](../App/RootView.swift)、[详情](../App/TaskEditor.swift)、[系统入口](../App/CaptureIntegration.swift)、[设置](../App/SettingsView.swift)。手排、搜索、多选、任务转换、撤销和 30 天删除恢复。 | 核心测试覆盖手动排序、搜索、批量改期与恢复。全局快捷键为 ⌘⇧空格。系统快捷指令和手势仍需验收。 |
| Q25–26、Q28–32 | [日周排期](../App/PersonalCalendarSchedule.swift)、[年度统计](../App/PersonalCalendarYear.swift)。全天区、当前时间线、无日期任务排期、改时长、两种年度统计。 | 已测试改期、时长、移出排期、午夜边界、跨年与顺延去重。内置中国调休表覆盖 2026 和 2027 年。 |
| Q48 | [主屏幕小组件](../Widget/PersonalTasksWidget.swift) 显示今天或所选清单，支持完成、跳转与添加。 | 已检查扩展打包、清单选择、勾选队列与重复提交。iOS 17–26 的扩展勾选先入共享队列，主应用下次激活时按原时间入账。需要签名版 App Group 验证。 |
| Q51–56 | [任务事件和备份](../App/DaylineStore.swift)、[图片存储](../App/InlineImages.swift)。离线本地保存，SwiftData 同步事件，CloudKit 私有库分别处理缩略图和原图。不同字段合并，正文冲突保留两个版本。 | 经 CloudKit 真机回读，iPhone 取得 Mac 任务和两张缩略图，原图按顺序核对 SHA-256 一致。Mac 收到手机改名、从 1 月 1 日改到 1 月 2 日和完成记录，两端完成时间一致。删除状态在 iPhone 回读通过。另有模拟器备份恢复测试，21 条事件和两张原图一致。 |
| Q57–62 | [命令行](../Sources/DaylineCLI/main.swift)、[本地 Agent](../App/PersonalAgent.swift)。通过 Mac App 执行查询、修改、批量创建、读写图片、查询历史、撤销。 | 签名版通过退出唤起、读写、批量撤销、原图回读、历史及删除恢复。iPhone 读到 Mac Agent 批量创建的两条任务。Mac Agent 读回 iPhone 针对第一条的编辑和完成事件，第二条保持原样。 |
| Q63–66 | [专项测试](../Tests/DaylineCoreTests/PersonalRulesTests.swift)。按实际完成日起算下次，父任务完成时联动未来子任务，离线完成补记，原计划日与完成日各计一次。 | 已在本地重放不同到达次序。仍需在实际断网和重新连接条件下验证。 |

## 后续回归用例

1. 为新版设置独立的 Bundle ID、App Group 和 CloudKit 开发容器，用同一 iCloud 账号的 Mac 与 iPhone 安装签名开发包。确认首次打开没有旧数据。
2. Mac 创建正文夹有两张图的任务，iPhone 检查缩略图、顺序与原图。iPhone 离线改期、添加图片并完成，恢复联网后在 Mac 回读。分别测试不同字段和同一正文的并发编辑。
3. 按需求稿末尾场景在两端交叉验证 Q63–66。检查离线完成时间、次数、顺延与两种热力图，尤其检查迟到的历史不会误完成今天的新实例。
4. Mac 开启本地 Agent 后退出应用，通过 CLI 触发唤起。创建、搜索、修改、批量撤销，在 iPhone 回读并核对无关任务不变。导出备份并在隔离空库恢复。
5. 核对相机、分享扩展、快捷指令、主屏幕小组件、通知、列表和日历拖放。分别记录设备、系统、版本和双端结果。
