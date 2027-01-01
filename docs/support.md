# Life · OS 3.0 支持 / Support

[English](#english) · [隐私政策](privacy.md) · [工程与安装](../README.md)

## 从轻账记更新

iPhone 和 iPad 用户在原轻账记的 App Store 页面直接更新即可。原账本位于「记账」，预算和订阅可从账本设置进入。无需重复导入。暂时看不到以前的记录时，请先保留应用及原始数据，检查当前账本、月份、Apple 账户和 iCloud 同步状态，避免卸载或重复录入。

「复盘」中的智能功能可选。进入「关于我 → 模型设置」配置服务，再核对授权范围。旧版授权不会自动覆盖新增的任务和对话。服务商可能收费，关闭智能复盘不影响任务、日历和记账。

商店版与独立开发版使用不同的存储环境。只有使用同一应用标识、同一 iCloud 容器和环境的设备才能直接同步。

## 快速上手

打开「今天」即可新增当天任务，默认归入收集箱。也可以先进入某个清单再添加任务。每项任务可以包含一层子任务、检查事项和多张正文图片。日历提供日、周、年视图。可在「设置 → 显示智能清单」调整常用入口。

## 常见问题

| 情况 | 先检查什么 |
| --- | --- |
| 另一台设备没看到任务 | 确认两端使用同一 Apple 账号、已开启 iCloud 并且网络与空间可用。在两台设备打开「设置 → iCloud 与数据 → 检查 iCloud 状态」，查看最近上传与下载时间。预览版只在本机保存。 |
| 能看到任务，图片尚未打开 | 在发送端检查「待上传原图」。缩略图和原图分开传输，在接收端联网后打开图片查看原图。 |
| 系统分享的图片没有出现 | 打开主应用。若「设置」出现「图片分享」错误，选择「重试」。自行构建时请核对[共享组签名](building.md#真机签名)。 |
| 误删或误改任务 | 在「设置 → 最近删除 · 30 天」恢复任务，或从「设置 → 修改历史与撤销」核对具体操作。 |
| Mac 上的 Agent 无法连接 | 在「设置 → 本地 Agent」确认已启用连接，按 [CLI 说明](cli.md)核对目标应用，再运行 `build/lifeos status`。 |

## 任务备份与恢复

在「设置 → 任务备份与恢复」选择「导出任务备份…」。备份包括原图和完整历史。若本机尚缺原图，请保持联网，等应用准备完成后再保存文件。备份可能包含已删除内容，请妥善保管。

「合并导入任务备份…」会合并并去重，不清空现有记录。导入前建议先导出一份当前备份。应用同步也会传递删除操作，请单独保留备份。

## 联系维护者

通过 [GitHub Issues](https://github.com/Alex-cloud0413/lifeos-app/issues) 联系 [Alex-cloud0413](https://github.com/Alex-cloud0413)。请提供应用版本、系统版本、操作步骤和预期结果。截图需遮挡私人信息。不要上传真实任务、图片、完整备份、账号或签名文件。涉及安全问题时参照[安全说明](../SECURITY.md)。

## English

Updating from MoneyNote on the App Store keeps the existing ledger in 「记账」. Avoid uninstalling the app or reimporting the same records. Check the selected month, ledger, Apple Account and iCloud settings first. The Store and development versions use separate environments. AI features require an API key and explicit authorization. Provider charges may apply.

Open Today (「今天」) to add a task due today in the inbox, or add it from a specific list. Tasks support one level of subtasks, checklists and inline images. The calendar has day, week and year views.

- **Sync.** Preview is local only. On signed builds, use the same Apple Account with iCloud enabled. Open both apps and check 「设置 → iCloud 与数据 → 检查 iCloud 状态」. Check the sending device for pending originals. Full images can arrive after thumbnails.
- **Image sharing.** Open the app. If an image-sharing error appears in Settings, select 「图片分享 → 重试」.
- **Recovery.** Use 「设置 → 最近删除 · 30 天」 to restore recently deleted tasks. Export a task backup under 「任务备份与恢复」 before importing. The import merges and deduplicates events. Backups include original images and history.
- **Agents.** Enable access under 「设置 → 本地 Agent」 on Mac, select the correct app and run `build/lifeos status`. See the [English README](../README.en.md#local-agents).

For help, use [GitHub Issues](https://github.com/Alex-cloud0413/lifeos-app/issues). Include app and OS versions, steps to reproduce and the expected result. Redact screenshots and keep private tasks, backups and credentials out of reports. See [Privacy](privacy.md#english) and [Security](../SECURITY.md).
