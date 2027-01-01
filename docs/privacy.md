# Life · OS 3.0 隐私政策 / Privacy Policy

2027-01-02 更新 · 维护者 [Alex-cloud0413](https://github.com/Alex-cloud0413) · [English](#english)

## 设备与 iCloud

Life · OS 在设备上保存账目、付款记录、复盘、对话、记忆、清单、任务、子任务、检查事项、正文、图片、排期和操作历史。预览版使用本地任务库。启用 iCloud 的版本通过 Apple CloudKit 同步到当前 Apple 账号的私有数据库。多台设备需登录同一账号，并为应用开启 iCloud。Apple 提供 iCloud 服务，适用其条款和隐私政策，数据占用用户的 iCloud 空间。

开发者不接收这些任务内容，也不运营任务存储服务器。应用没有自建账号、广告、行为分析 SDK 或广告跟踪。界面偏好和 Agent 开关保存在设备上。用于合并操作的随机设备标识随操作历史同步，不用于跟踪。

## 从轻账记升级

通过原轻账记的 App Store 页面更新时，Life · OS 继续使用原应用的账本和私有 iCloud 容器。任务、日历与账本分别保存。开发版本使用的其他容器和环境不会自动与商店版合并。旧版复盘的授权不自动扩展到任务和对话。

## 外币汇率

查询外币汇率时，应用按币种向 fxapi.app 请求当前汇率，或向 api.frankfurter.dev 请求指定日期的历史汇率。请求中不包含账目金额、分类和备注。服务商可以接收到网络请求的 IP 地址。

## 图片、提醒与小组件

- 通过相机、相册、粘贴或系统分享加入任务的图片可随任务同步。缩略图和原图分开传输。图片分享扩展通过本机共享容器把所选图片交给主应用。
- 启用提醒后，应用在设备上安排本地通知。通知和主屏幕小组件可能显示任务标题，请按需要调整系统显示设置。
- iPhone 小组件读取包含清单与任务标题、标识、日期和排序信息的共享快照。快照不含正文与图片。

## 同步、备份与删除

离线修改保留在设备上，联网后继续同步。同步会传递修改和删除，可能有延迟。用户可以在「设置 → 任务备份与恢复」导出独立备份并选择保存位置。备份含原图和完整操作历史，可能包含已删除的内容。应用不会自行把备份发送给其他备份服务。

任务删除后可在「最近删除 · 30 天」中恢复。**恢复期限不代表历史和备份中的内容已被永久清除。** 如需删除云端数据，可在系统的 iCloud 储存管理中操作。各设备的副本和已导出的备份需分别处理，保有副本的设备可能再次上传数据。卸载应用不会自动删除 iCloud 数据。开发者无法代为读取或删除用户私有库中的任务。

## 模型服务与记忆

记账和管理任务无需提供密钥。开启智能复盘后，新账按笔异步分析，周报和月报按周期生成。输入对话或主动选择复盘也可能触发模型请求。选定的服务商可能收费。启用前会展示服务商和数据范围。相关任务文字、清单、排期、完成记录、账目备注、预算、分期、付款、财务资料、对话、偏好和历史报告可按需发送。任务原图和截图默认不发送。

模型配置和密钥通过 iCloud 钥匙串同步，授权和复盘档案通过私人 iCloud 同步。换服务商需重新授权。撤回授权后不再发起新的模型请求，已发出的数据由接收方处理。关闭功能和删除密钥分别操作。删除对话会同步移除原文，长期记忆在「复盘 → 关于我」中另行管理。任务备份不包含账本、模型密钥或聊天记录。轻账记迁移包含财务和复盘信息，请妥善保管。

## 本地 Agent 与主动分享

Mac 本地 Agent 接口默认关闭。启用后，同一 Mac 登录用户下的本地程序可通过接口读写全部任务、附件和账目。该连接独立于模型授权。

外部 Agent 可能依其设置将内容传给服务提供方。关闭连接可以阻止后续接口访问，无法撤回工具已经读取的数据。用户主动分享、导出或反馈的内容由所选服务按各自政策处理。

源代码和支持页面托管在 GitHub。请勿在公开 Issue 中提交私人任务、备份、账号或设备凭据。用户可以在 GitHub 管理自己提交的内容，并通过[支持页面](support.md)联系维护者。

## English

Life · OS 3.0 stores lists, tasks, images, schedules, transaction records, budgets, payments, subscriptions, reports, conversations, preferences and change history on your devices. Preview uses local storage. With iCloud enabled, the app syncs through the current Apple Account’s private CloudKit database. Use the same account on each device. Apple provides iCloud under its own terms and privacy policy. Your data uses your iCloud storage.

The developer does not receive this content or operate a task storage server. The app has no separate account service, ads, analytics SDKs or ad tracking. Interface preferences and the agent setting stay on the device. A random device identifier travels with change history to merge edits.

Images you add can sync with tasks. Thumbnails and originals transfer separately. Share extensions pass selected images to the app through a local shared container. Local reminders and Home Screen widgets may display task titles. Widget snapshots contain list and task titles, identifiers, dates and ordering information. They exclude task descriptions and images.

Offline changes sync when connectivity returns. Edits and deletions propagate across devices, sometimes with a delay. You choose where to save exported backups. **Originals and full change history can preserve deleted content beyond the 30-day task recovery window.** Manage cloud data in iCloud storage settings and handle local copies and backups separately. Devices with local copies may upload them again. Uninstalling the app does not remove iCloud data. The developer cannot access or delete your private tasks for you.

Updates from the MoneyNote App Store listing use the existing ledger and private iCloud container. Development installations in other containers or environments do not merge automatically. Authorization for the old review feature does not authorize task or chat analysis. Currency rate requests send currency codes to fxapi.app or currency codes and a historical date to api.frankfurter.dev. The services receive the network address, without entry amounts, categories or notes.

The Mac agent interface is off by default. Enabling it allows processes running as your Mac user to read and modify tasks, attachments and ledger data. Optional AI features can share relevant task text, schedules, financial information, reports, preferences and chat text with the provider you approve. Task images are excluded by default. Credentials sync via iCloud Keychain. Reports, conversations and memory sync via private iCloud. Deleting a chat retains separately saved preferences and principles until you remove them. External agents process data under their own policies. Disabling access cannot recall data already read.

GitHub hosts the source and support pages. Its policies apply to visits and submissions. Keep personal content, backups and credentials out of public issues. See [Support](support.md#english) to contact the maintainer.
