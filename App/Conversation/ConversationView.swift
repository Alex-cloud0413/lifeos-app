import SwiftUI
import SwiftData

struct ConversationView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var reviews: ReviewStore
    @Query(sort: \DialogueThread.updated, order: .reverse) private var allThreads: [DialogueThread]
    @State private var current: String?
    @State private var title = ""
    @State private var text = ""
    @State private var renaming = false
    @State private var deleting = false
    @State private var history = false
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmation: DialogueReply?
    @FocusState private var focus: Bool

    private var threads: [DialogueThread] { allThreads.filter { $0.removed == nil && !$0.key.hasPrefix("v3-probe-") } }
    private var selected: DialogueThread? { threads.first { $0.key == current } }

    var body: some View {
        NavigationStack {
            #if os(macOS)
            HSplitView {
                sidebar.frame(minWidth: 165, idealWidth: 200, maxWidth: 280)
                workspace.frame(minWidth: 450, minHeight: 460)
            }
            #else
            workspace.sheet(isPresented: $history) {
                NavigationStack {
                    sidebar.navigationTitle("历史对话")
                        .toolbar { ToolbarItem(placement:.cancellationAction) { Button("返回") { history = false } } }
                }
            }
            #endif
        }
        .alert("重命名对话", isPresented:$renaming) {
            TextField("名称",text:$title)
            Button("取消",role:.cancel) {}
            Button("保存") {
                if let selected, !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    selected.name = String(title.prefix(100)); selected.updated = .now; save()
                }
            }
        }
        .alert("删除这段对话？", isPresented:$deleting) {
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) {
                do {
                    if let selected { try DialogueArchive.discard(selected, in:context) }
                    choose(nil)
                } catch { failed(error) }
            }
        } message: { Text("所有设备同步删除对话，长期记忆保留在「关于我」。") }
        .alert("操作未完成", isPresented: Binding(get:{problem != nil}, set:{ if !$0 {problem = nil} })) {
            Button("好") { problem = nil }
        } message: { Text(problem ?? "") }
        .task(id: allThreads.filter { $0.removed != nil }.count) {
            do { try DialogueArchive.cleanLateArrivals(in:context) } catch { failed(error) }
        }
    }

    private func choose(_ id: String?) {
        current = id; confirmation = nil; text = ""; history = false
    }
    private var sidebar: some View {
        List {
            Button { choose(nil) } label: { Label("新对话",systemImage:"square.and.pencil") }
            Section("最近") {
                ForEach(threads, id:\.key) { item in
                    Button { choose(item.key) } label: {
                        Text(item.name).lineLimit(2).foregroundStyle(.primary)
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }
                    .listRowBackground(item.key == current ? Color.accentColor.opacity(0.12) : .clear)
                }
            }
        }.listStyle(.sidebar).paperSurface()
    }
    private var workspace: some View {
        VStack(spacing: 0) {
            HStack {
                #if os(iOS)
                Button { history = true } label: { Image(systemName:"sidebar.left") }.accessibilityLabel("历史对话")
                #endif
                Text(selected?.name ?? "新对话").font(.headline).lineLimit(1)
                Spacer()
                if selected != nil {
                    Menu {
                        Button("重命名") { title = selected?.name ?? ""; renaming = true }
                        Button("删除对话",role:.destructive) { deleting = true }
                    } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                #if os(iOS)
                Button { choose(nil) } label: { Image(systemName:"square.and.pencil") }.accessibilityLabel("新建对话")
                #endif
                Button("完成") { dismiss() }.disabled(busy)
            }.buttonStyle(.plain).padding()
            Divider()
            if let selected {
                DialogueTranscript(thread:selected.key, undo:undo)
                    .id(selected.key)
            } else {
                Spacer()
                VStack(alignment:.leading,spacing:16) {
                    ForEach(["上月生活账本实际付了多少钱？","这周还有哪些待办？","我的个人原则有哪些？"],id:\.self) { line in
                        Button { text = line; focus = true } label: {
                            HStack(spacing: 12) {
                                Text(line).multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.left").foregroundStyle(.secondary).accessibilityHidden(true)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,24)
                Spacer()
            }
            if busy { ProgressView().controlSize(.small).padding() }
            if let confirmation, let request = confirmation.pending {
                VStack(alignment:.leading,spacing:8) {
                    Text(confirmation.text).font(.headline)
                    ScrollView { Text(confirmation.sources.joined(separator:"\n")).frame(maxWidth:.infinity,alignment:.leading) }
                        .frame(maxHeight:100)
                    HStack {
                        Button("取消", role:.cancel) { self.confirmation = nil }
                        Spacer()
                        Button("确认执行") { confirm(request) }.buttonStyle(.borderedProminent)
                    }
                }.padding().background(.regularMaterial)
            }
            HStack(alignment:.bottom) {
                TextField("提问或输入指令", text:$text,axis:.vertical)
                    .textFieldStyle(.plain).lineLimit(1...6).focused($focus).onSubmit { send() }
                    .padding(10)
                Button(action:send) {
                    Image(systemName:"arrow.up.circle.fill").font(.title).foregroundStyle(Color.accentColor)
                }.buttonStyle(.plain).accessibilityLabel("发送").padding(5)
                    .disabled(busy || confirmation != nil || text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }.background(Color.secondary.opacity(0.09),in:RoundedRectangle(cornerRadius:19)).padding()
        }.interactiveDismissDisabled(busy).paperSurface()
    }

    @discardableResult private func save() -> Bool {
        do { try context.save(); return true } catch { failed(error); return false }
    }
    private func failed(_ error: Error) {
        context.rollback()
        problem = error.localizedDescription
    }
    private func send() {
        let line = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !line.isEmpty, !busy, confirmation == nil else { return }
        let thread = selected ?? DialogueThread(name:String(line.prefix(26)))
        let key = thread.key
        let prior: [DialogueMessage]
        do {
            var fetch = FetchDescriptor<DialogueMessage>(predicate:#Predicate { $0.thread == key },
                                                         sortBy:[SortDescriptor(\.sent,order:.reverse)])
            fetch.fetchLimit = 30
            prior = Array(try context.fetch(fetch).reversed())
        } catch { failed(error); return }
        let question = DialogueMessage(thread:key, body:line, mine:true)
        if selected == nil { context.insert(thread) }
        context.insert(question); thread.updated = .now
        guard save() else { return }
        current = key; text = ""; busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let response = try await DialogueEngine.answer(line,id:question.key,history:prior,reviews:reviews,context:context)
                guard thread.removed == nil else { return }
                if response.pending != nil {
                    if current == key { confirmation = response }
                } else { append(response, to:thread) }
            } catch { if thread.removed == nil { append(.init(text:error.localizedDescription), to:thread) } }
        }
    }
    private func append(_ response: DialogueReply, to thread: DialogueThread) {
        let row = DialogueMessage(thread:thread.key,body:response.text)
        row.evidence = response.sources; row.event = response.event; row.target = response.target
        row.financial = response.ledger
        context.insert(row); thread.updated = .now
        save()
    }
    private func confirm(_ request: AgentRequest) {
        guard let selected else { return }
        confirmation = nil
        do {
            let result = try DialogueEngine.execute(request)
            if result.pending != nil { confirmation = result; return }
            if request.command == "ledger.undo" { append(.init(text: result.text), to:selected) }
            else { append(result, to:selected) }
        }
        catch { problem = error.localizedDescription }
    }
    private func undo(_ row: DialogueMessage) {
        guard let event = row.event, let selected else { return }
        do {
            let result = try DialogueEngine.execute(.init(command:row.financial ? "ledger.undo" : "event.undo",id:event))
            if result.pending != nil { confirmation = result; return }
            if !row.financial || result.ledger { row.event = nil }
            append(.init(text:result.text),to:selected)
        } catch { problem = error.localizedDescription }
    }
}

struct DialogueTranscript: View {
    @Query private var rows: [DialogueMessage]
    let undo: (DialogueMessage) -> Void
    init(thread: String, undo: @escaping (DialogueMessage) -> Void) {
        _rows = Query(filter: #Predicate<DialogueMessage> { $0.thread == thread },sort:\.sent)
        self.undo = undo
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:18) {
                    ForEach(rows, id:\.key) { row in
                        VStack(alignment:.leading,spacing:8) {
                            Text(row.body).textSelection(.enabled)
                                .padding(row.mine ? 11 : 0)
                                .background(row.mine ? Color.accentColor.opacity(0.10) : Color.clear,
                                            in:RoundedRectangle(cornerRadius:16))
                            if !row.evidence.isEmpty {
                                DisclosureGroup("依据 · \(row.evidence.count)") {
                                    ForEach(row.evidence.indices,id:\.self) { i in
                                        Text(row.evidence[i]).frame(maxWidth:.infinity, alignment:.leading)
                                    }
                                }.font(.callout).foregroundStyle(.secondary)
                            }
                            if row.event != nil { Button("撤销此操作") { undo(row) }.buttonStyle(.borderless) }
                        }.frame(maxWidth:.infinity,alignment:row.mine ? .trailing : .leading).id(row.key)
                    }
                }.padding()
            }.onChange(of:rows.count,initial:true) { _,_ in
                if let id = rows.last?.key { proxy.scrollTo(id,anchor:.bottom) }
            }
        }
    }
}
