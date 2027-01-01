# Life · OS 2.0 命令行参考

[构建预览版](building.md)会生成 `build/lifeos`。在 Mac「设置 → 本地 Agent → 启用连接」确认授权。运行 `build/lifeos help` 可查看参数，查询和写入命令返回 JSON。

## 选择任务库

- **预览版**　打开 Mac 预览版，使用默认连接。在终端中已有签名版的环境变量时，先确认目标。
- **签名版**　将 `LIFEOS_BUNDLE_ID` 与 `LIFEOS_URL_SCHEME` 设置为自己 `Config/Local.xcconfig` 中的值。指定 Bundle ID 后，CLI 只连接相应的沙盒路径。`LIFEOS_APP_PATH` 可指定后台唤起的应用路径。
- **指定 socket**　使用 `--socket PATH` 或 `LIFEOS_SOCKET` 时，CLI 只访问指定的路径，应用需要已在运行。未指定路径时，CLI 在应用不可用时会尝试后台唤起它。

## 只读查询

```sh
build/lifeos status
build/lifeos lists
build/lifeos tasks --view today
build/lifeos tasks --view inbox
build/lifeos tasks --search "周报"
build/lifeos history --limit 10
```

`tasks --view` 接受 `all`、`inbox`、`today`、`completed`、`trash`。使用 `--list ID` 指定清单。用 `get ID` 读取一个任务的当前版本，用 `link ID` 生成任务链接。`history ID` 查询单项历史，支持 `--limit` 和 `--offset`。

## 写入命令

下表是 `build/lifeos` 后的参数。使用返回的完整标识替换占位符，写入前核对目标库和任务版本。

| 操作 | 参数 |
| --- | --- |
| 创建或改名清单 | `new-list NAME`、`update-list ID --title NAME` |
| 添加任务 | `add "写周报" --list LIST_ID --due "2027-01-05 09:00"` |
| 创建一层子任务 | `add "核对数字" --parent TASK_ID` |
| 改期 | `update ID --due "2027-01-06" --revision REVISION` |
| 置顶或取消置顶 | `update ID --pinned true`、`update ID --pinned false` |
| 复制、完成、重新打开 | `duplicate ID`、`complete ID`、`reopen ID` |
| 删除和恢复 | `trash ID`、`restore ID` |
| 追加图片 | `attach ID IMAGE_PATH` |
| 导出第 1 张原图 | `image ID 1 OUTPUT_PATH`，目标文件必须尚未存在 |
| 撤销一个事件 | `undo EVENT_ID`，保留原始历史 |

仅日期表示全天，日期和时间可用本机时区或带时区的 ISO 8601。`--end` 设定同日结束时间，`--reminder due` 在到点时提醒，`--reminder none` 清除提醒。编辑重复任务时，`--scope this` 只影响本次，`--scope future` 影响本次及以后。

## 批量与冲突处理

`add-many` 从标准输入读取任务字段对象组成的 JSON 数组，每批 1 到 300 条。编码后的批量请求最多 800,000 字节，请求 ID 最多 196 字节。以下是输入格式示例。

```json
[
  {"title": "写周报", "listID": "inbox", "checklist": ["汇总数据", "核对引用"]},
  {"title": "整理会议记录", "listID": "inbox"}
]
```

`rpc` 从标准输入读取一条 JSON 请求。可用 `task.batch`、`task.reschedule`、`task.reorder` 和 `task.move` 操作现有任务。参数与校验见[命令行入口](../Sources/DaylineCLI/main.swift)、[个人版允许的命令](../App/PersonalAgent.swift)和[批量命令实现](../Sources/DaylineCore/AdvancedCommands.swift)。

成功时检查 `ok`、`records` 和写入返回的 `eventID`。失败时检查 `errorCode` 与 `message`。遇到 `revision_conflict`，先重新读取任务。若连接中断或响应不明确，按[回读流程](agent-workflow.md)核实结果。
