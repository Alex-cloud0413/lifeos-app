# TickTick 交互分析与 Life · OS 实现

参考应用为本机 Mac 上的 TickTick 8.2.60（927），标识为 `com.TickTick.task.mac`。REA 读取已安装应用的 Info.plist、Mach-O、Objective-C 分派元数据和编译后的 Interface Builder 文件。没有读取用户任务库、捕获网络流量或修改 TickTick。

## 对实现有用的观察

| 需求 | REA 直接观察 | Life · OS 的决定与实现 |
| --- | --- | --- |
| Q02、Q46 | `TTMainSplitView` 存在 leftView、centerView、lastView、左右显隐状态和 rememberedLeftWidthBeforeCollapse 字段（R3）。 | Mac 用固定模块栏加 HSplitView。清单和详情分别可折叠，分隔线可调整。见 App/RootView.swift。 |
| Q39、Q41 | `TTAddTaskBarViewController.nib` 中可读到 textField、addButton、dateButton、listButton 和 priorityButton 连接（R4）。 | 任务标题直接回车保存，编辑时可选清单或日期。按 Q13 移除优先级。全局快捷键使用独立的快速添加窗。 |
| Q23、Q27 | `TTTaskListOutlineView` 有 draggingPlaceholderIndentWidth、draggingUpdated: 和 performDragOperation:。子任务控制器有 tasklistDidFoldTasks:（R3）。 | 只显示命中的任务。父子都命中时可以折叠。不同视图的手动次序分别保存。见 TaskReordering.swift、Structure.swift。 |
| Q06、Q15、Q20 | `TTSingleTaskDetailViewController` 同时出现 isChecklistKind、addNewSubtask、containsCollapsedSubtasks 和 taskDetailTextView:didPaste:（R3）。 | 检查事项写在任务内。子任务有独立 ID、时间和正文，限制一层。完成父任务同时完成所有子任务。 |
| Q17–19、Q53 | 附件图片单元有 displayImageView 和 downloadIndicator 连接，图片视图有 menuButtonClicked:（R4）。附件基类含 requestAttachmentDownload（R3）。 | 按用户要求只做正文图片。正文保存稳定标记，缩略图与原图分离。原图通过独立的私有 CKAsset 传输，预览版仅使用本地文件。 |
| Q25、Q29 | 排期控制器有 outlineView、dropOverlayView 和 calendarZoomLevelChanged。周全天拖动视图含 dayViewDragHandler，另有周时间轴布局类（R3）。 | 日周视图保留待安排区、拖拽排期、取消排期与改时长。年视图根据 Q66 分开计算原始计划日和实际完成日。 |

## 证据索引

| 引用 | REA 操作 | Evidence ID |
| --- | --- | --- |
| R1 | inspect_plist | `ev_aa5e134be4a0281051657cfa50a50c7e38957d62b6d6cb1a1531be9e16503fc3` |
| R2 | inspect_macho | `ev_bb4b82ccf5ccc4ce4d6bc3faf398c450f1085053f32b0a8ec263008690b2714c` |
| R3 | inspect_native_dispatch_metadata | `ev_8148efc24fbb86051d385b5a7747b206e8159f2c460b9b5919acc0a4d2b8d76e` |
| R4 | decode_interface_builder | `ev_70c70c4958c95717c71aee85347670a7c31879a386631145817ff801df505a9a` |

本机分析包在 `build/TickTick-REA.json` 与 `build/TickTick-IB.json`，均排除在 Git 与产品构建之外。R2 的主程序 SHA-256 为 `9c5746ca8867d1016c12f1533f07ff030d34f2a27d5faa8105319685dbea3f00`，选择 arm64 切片。

## 证据边界

本次采用静态分析。深度分析提供程序未能直接加载通用 Mach-O，原生元数据读取器的类信息为部分覆盖，Interface Builder 读取上限为 64 份文档。类名和连接只能说明组件与可能的操作，无法证明运行时行为、完整视觉参数或云端协议。未取得 iPhone 版 TickTick 安装包。iPhone 导航、双端同步、离线补记、重复规则与 Agent 写入遵循需求确认稿。两端界面、逻辑和图标均来自 Life · OS 项目或新增实现。
