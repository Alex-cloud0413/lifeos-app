# Life · OS 2.0 个人版架构

Mac 和 iPhone 共用任务规则。界面和本地 Agent 都通过应用执行命令，操作历史保存在设备上。界面根据变更事件重建清单、任务和日历。

```mermaid
flowchart LR
    UI[Mac / iPhone] --> Commands[命令校验]
    CLI[Mac CLI] --> Socket[同一用户的本地连接]
    Socket --> Commands
    Commands --> Events[变更事件]
    Events --> Projection[清单与任务]
    Projection --> UI
    Events <--> Store[SwiftData]
    Store <--> Cloud[CloudKit 私有库]
    Events <--> Recent[近期变更]
    Recent <--> Cloud
    Images[缩略图与原图] <--> Cloud
```

## 任务和日历

- 任务通过 `listID` 归属清单，收集箱的 ID 是 `inbox`。`parentID` 表示父子关系，最多一层。检查事项随任务保存，子任务有独立的日期、正文和完成状态。见[命令](../Sources/DaylineCore/Commands.swift)与[个人版字段](../Sources/DaylineCore/PersonalFields.swift)。
- [顺延规则](../Sources/DaylineCore/PersonalRolloverRules.swift)区分原计划日、当前计划日和实际完成日。未完成的普通逾期任务顺延至今天。按完成时间重复的任务从实际完成日计算下一次。
- [年度统计](../App/PersonalCalendarYear.swift)按原计划日计算任务密度，按完成日计算完成量。顺延经过的日期不重复计数。

## 同步和备份

[任务库](../App/DaylineStore.swift)用 SwiftData 持久化操作历史，签名版通过 CloudKit 私有数据库同步。前台还通过 [LifeOSRecent](../App/RecentCloudSync.swift) 传递近期事件和小预览。完整记录到达时按事件 ID 去重。不同字段的编辑可以合并，正文冲突保留其他版本。

[图片传输](../App/InlineImages.swift)将缩略图和原图分开处理。任务正文保存图片引用，原图使用 `CKAsset`。查看原图或导出完整备份时会补取本机缺失的原图。任务可见、缩略图可读和原图可读是三个独立的验收点。

个人版 JSON 备份的 `format` 为 `lifeos-personal`，`version` 为 `2`，包含事件和图片。导入时核对事件 ID 和图片引用，合并未出现的事件。相同 ID 对应不同内容时拒绝导入。

## 设备接口

- [Mac 本地 Agent](../App/PersonalAgent.swift) 通过 [Unix socket](../Sources/DaylineCore/LocalTransport.swift) 与 CLI 通信。启用后，授权范围覆盖同一登录用户下的本地程序。详见[安全边界](../SECURITY.md)。
- [Mac 图片分享](../MacShare/)和 [iPhone 图片分享](../Share/)通过 App Group 把用户选择的图片交给主应用。[小组件快照](../Sources/DaylineCore/WidgetData.swift)包含标题、标识、排期与排序信息，不含任务正文或图片。

更多资料见[构建](building.md)、[前台同步](foreground-sync.md)和[图片同步实测](image-sync.md)。
