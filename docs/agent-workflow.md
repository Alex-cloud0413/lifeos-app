# 用本地 Agent 管理个人版任务

Mac 应用负责保存任务，外部 Agent 通过 [CLI](cli.md) 调用它。应用本身不要求模型密钥。启用连接后，同一 Mac 用户下的本地程序可以读写所有清单和任务。按清单限定操作范围属于你给 Agent 的指令，应用不会按清单隔离权限。

## 安排一次周报核对

假设已明确要把「核对周报数字」安排在 2027 年 1 月 5 日上午 9 点，并放在「工作」清单。

1. **确认目标。** 按 [CLI 说明](cli.md#选择任务库)选择预览版或签名版，先确认连接和已有清单。
2. **查重。** 搜索同名任务，检查清单、日期和完成状态。如果已有目标任务，读取详情后再决定是否更新。
3. **写入并核对。** 只有确认需要新增时才执行写入。取得任务 ID 后用 `get` 回读，核对标题、日期、清单和正文。

以下查询不会创建任务。

```sh
build/lifeos status
build/lifeos lists
build/lifeos tasks --search "核对周报数字"
```

下面的示例会修改目标库。将 `LIST_ID` 替换为清单的完整 ID，同一次写入使用同一请求 ID。新的独立操作需要新的请求 ID。

```sh
build/lifeos add "核对周报数字" --list LIST_ID --due "2027-01-05 09:00" --request-id report-review-20270105
```

## 修改、批量与撤销

- 使用 `build/lifeos get TASK_ID` 获取当前 `revision`，更新时传入 `--revision`。出现版本冲突时重新读取，避免覆盖另一端刚保存的编辑。
- 多条任务可按[批量输入格式](cli.md#批量与冲突处理)运行 `build/lifeos add-many < tasks.json`。按返回的 ID 逐条回读。若要撤销整批，先核对历史，再对这次写入的 `eventID` 执行 `build/lifeos undo EVENT_ID`。
- 响应中断时先查询任务和操作历史。不要改用新请求 ID 反复新增。图片写入后可用 `build/lifeos image TASK_ID 1 NEW_PATH` 将第一张原图读到新文件。
- Mac 写入成功表示本机已保存。要验收同步，在 iPhone 上打开同一任务并核对内容。涉及图片时还要打开原图。
