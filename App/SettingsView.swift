import SwiftUI
import UniformTypeIdentifiers

struct ArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SettingsView: View {
    @AppStorage("appearance") private var appearance = "auto"
    @AppStorage("taskFont") private var taskFont = 15.0
    @AppStorage("compact") private var compact = false
    @AppStorage("hide.today") private var hideToday = false
    @AppStorage("hide.all") private var hideAll = false
    @AppStorage("hide.completed") private var hideDone = false
    @AppStorage("hide.inbox") private var hideInbox = false
    @State private var preparing = false
    @Environment(DaylineStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var exporting = false
    @State private var importing = false
    @State private var showingPrivacy = false
    @State private var confirmingAgent = false
    @State private var document = ArchiveDocument()
    @State private var message: String?
    private var shareIssue: String? {
        #if os(macOS)
        store.sharedInboxIssue ?? store.shareIndexIssue
        #else
        store.sharedInboxIssue
        #endif
    }
    private func visible(_ hidden: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { !hidden.wrappedValue }, set: { hidden.wrappedValue = !$0 })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Picker("模式", selection: $appearance) {
                        Text("跟随系统").tag("auto"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                    Toggle("紧凑列表", isOn: $compact)
                    Stepper("任务字号 · \(Int(taskFont))", value: $taskFont, in: 12...24, step: 1)
                }
                Section("显示智能清单") {
                    Toggle("今天", isOn: visible($hideToday))
                    Toggle("收集箱", isOn: visible($hideInbox))
                    Toggle("全部任务", isOn: visible($hideAll))
                    Toggle("已完成", isOn: visible($hideDone))
                }
                Section {
                    NavigationLink("最近删除 · 30 天") { RecentlyDeleted().environment(store) }
                    NavigationLink("修改历史与撤销") { HistoryView().environment(store).navigationTitle("修改历史") }
                }
                if let shareIssue {
                    Section("图片分享") {
                        Text(shareIssue)
                        Button("重试") {
                            #if os(macOS)
                            MacImageInbox.shared.start(store: store)
                            #else
                            store.consumeSharedInbox()
                            #endif
                        }
                    }
                }
                Section("iCloud 与数据") {
                    Label(store.syncStatus, systemImage: store.cloudAvailable ? "icloud" : "icloud.slash")
                    if store.pendingImages > 0 { LabeledContent("待上传原图", value: "\(store.pendingImages) 张") }
                    if let date = store.lastImport { LabeledContent("最近下载", value: Labels.date(date, allDay: false)) }
                    if let date = store.lastExport { LabeledContent("最近上传", value: Labels.date(date, allDay: false)) }
                    if store.cloudEnabled {
                        Text("任务储存在你自己的 iCloud 私有数据库中。每台设备保留离线副本，联网后由系统同步。新安装的设备首次打开 App 后才开始接收数据。").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("这是本机预览版本，当前任务只在这台设备上保存。iCloud 版本使用独立任务库，可通过下方备份导入。").font(.caption).foregroundStyle(Color.ink)
                    }
                    Button("检查 iCloud 状态") {
                        store.requestCloudChanges()
                        Task { await store.refreshCloudStatus() }
                    }
                }
                #if os(macOS)
                Section("快速添加") { Text(QuickCaptureController.shared.status); Button("打开快速添加") { QuickCaptureController.shared.show() } }
                Section("本地 Agent") {
                    Text(store.agentStatus)
                    HStack { Button("启用连接") { confirmingAgent = true }; Button("关闭连接") { store.stopAgent() } }
                    Text("本地 Agent 可读取和修改全部 Life · OS 任务。连接仅供这台 Mac 的当前用户使用。再次使用 CLI 时可自动唤起 App。").font(.caption).foregroundStyle(.secondary)
                    Text("你选择的 Agent 可能把读取的内容发送给它的 AI 服务。仅在信任该工具时启用连接。").font(.caption).foregroundStyle(.secondary)
                    Text("lifeos-personal status\nlifeos-personal tasks --view today").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                #endif
                Section("备份与恢复") {
                    LabeledContent("任务数", value: "\(store.projection.tasks.count)")
                    LabeledContent("操作记录", value: "\(store.projection.eventIDs.count)")
                    Button(preparing ? "正在准备原图…" : "导出完整备份…") {
                        preparing = true
                        Task {
                            defer { preparing = false }
                            do { document = ArchiveDocument(data: try await store.exportArchive()); exporting = true }
                            catch { message = error.localizedDescription }
                        }
                    }.disabled(preparing)
                    Button("合并导入备份…") { importing = true }
                    Text("备份包含清单、任务、原图和完整操作记录，可能包含已删除内容。导入会合并并去重，不会清空现有资料。可以将备份保存在 iCloud 云盘。").font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("隐私与数据") { showingPrivacy = true }
                    Link("支持与反馈", destination: ProductLinks.support)
                    Text("Life · OS \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.caption)
                    Text("免费使用 · 无广告 · 无内购").font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).paperSurface().navigationTitle("设置")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "Life-OS-\(Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { result in if case .failure(let error) = result { message = error.localizedDescription } }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                    do {
                        let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let count = try store.importArchive(Data(contentsOf: url)); message = "已合并 \(count) 条新操作记录。"
                    } catch { message = error.localizedDescription }
                }
                .alert("备份与恢复", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("好") { message = nil } } message: { Text(message ?? "") }
                .sheet(isPresented: $showingPrivacy) { PrivacyView() }
                #if os(macOS)
                .alert("启用本地 Agent 连接？", isPresented: $confirmingAgent) {
                    Button("取消", role: .cancel) { }
                    Button("启用连接") { store.startAgent() }
                } message: {
                    Text("这台 Mac 当前用户下的本地程序将能读取和修改全部任务与备注。你选择的 Agent 可能把内容传给它的 AI 服务；可以随时在设置中关闭连接。")
                }
                #endif
        }.frame(idealWidth: 560, idealHeight: 680)
    }
}

private struct RecentlyDeleted: View {
    @Environment(DaylineStore.self) private var store
    var body: some View {
        let items = store.projection.trashRecords.filter { $0.trashed && ($0.kind == "task" || $0.kind == "list") }
        List(items) { item in
            HStack {
                Text(item.title)
                Spacer()
                Button("恢复") {
                    if item.kind == "list" { store.perform("list.update", id: item.id, fields: ["trashed":.flag(false)]) }
                    else { store.perform("task.restore", id: item.id) }
                }.buttonStyle(.bordered)
            }
        }.overlay { if items.isEmpty { ContentUnavailableView("最近没有删除记录", systemImage: "trash") } }
        .navigationTitle("最近删除")
    }
}
