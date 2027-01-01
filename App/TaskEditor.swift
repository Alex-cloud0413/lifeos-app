import SwiftUI

struct TaskEditor: View {
    @Environment(DaylineStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let id: String
    @State private var title = ""
    @State private var notes = ""
    @State private var rich = ""
    @State private var originalTitle = ""
    @State private var originalNotes = ""
    @State private var originalRich = ""
    @State private var bodyHead = ""
    @State private var waitingForInput = false
    @State private var loaded = false
    @State private var saveTask: Task<Void, Never>?
    @State private var scheduleOpen = false
    @State private var currentOnly = false
    @State private var checksOpen = false
    @State private var newCheck = ""
    @State private var childTitle = ""
    @State private var controller = RichEditorController()
    @State private var focusController = RichEditorController()
    @State private var focused = false
    @State private var selectedVersion: BodyVersion?
    @FocusState private var checkFocus: Bool

    private var task: Record? { store.projection.records[id] }
    private var bodyDirty: Bool { notes != originalNotes || rich != originalRich }
    private var titleDirty: Bool { title != originalTitle }

    var body: some View {
        Group {
            if let task, !store.projection.isHidden(task) {
                VStack(spacing: 0) {
                    topBar(task)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            if let parentID = task.parentID, let parent = store.projection.records[parentID] {
                                Button { open(parent.id) } label: {
                                    Label(parent.title, systemImage: "arrow.turn.up.left")
                                        .lineLimit(1).font(.callout).foregroundStyle(.secondary)
                                }.buttonStyle(.plain)
                            }
                            TextField("任务标题", text: $title, axis: .vertical)
                                .font(.title2.weight(.semibold)).textFieldStyle(.plain).lineLimit(1...8)
                                .strikethrough(task.completed)
                                .onSubmit { save() }
                            if loaded && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("标题不能为空").font(.caption).foregroundStyle(.red)
                            }
                            if task.recurrence != "none" { repeatScope(task) }
                            if !task.bodyConflicts.isEmpty { versions(task.bodyConflicts) }
                            RichTextEditor(text: $notes, rich: $rich, controller: controller, settled: inputSettled).id(id)
                            if checksOpen || !task.checklist.isEmpty { checks(task) }
                            if task.parentID == nil { children(task) }
                        }.padding(.horizontal, 20).padding(.vertical, 18)
                    }
                    Divider()
                    footer(task)
                }
                .background(Color.paper)
                .sheet(isPresented: $scheduleOpen) {
                    PersonalEditorSchedule(task: task, currentOnly: currentOnly) { fields in
                        let ok = store.perform("task.update", id: id, fields: fields) != nil
                        if ok { currentOnly = fields["repeatScope"]?.string == "this" }
                        return ok
                    }
                }
                .onAppear { load(task) }
                .onChange(of: task.revision) { _, _ in load(task) }
                .onChange(of: title) { _, _ in edited() }
                .onChange(of: notes) { _, _ in edited() }
                .onChange(of: rich) { _, _ in edited() }
                .onChange(of: phase) { _, state in if state != .active { finish() } }
                .onDisappear { finish() }
            } else {
                ContentUnavailableView("任务已移除", systemImage: "trash")
            }
        }
        .sheet(item: $selectedVersion) { version in
            NavigationStack {
                VStack(alignment: .leading) {
                    ScrollView { Text(version.notes).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    Button("复制这版正文") { Clipboard.copy(version.notes); selectedVersion = nil }
                }.padding().navigationTitle("保留的正文版本")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { selectedVersion = nil } } }
            }
            #if os(macOS)
            .frame(width: 480, height: 430)
            #endif
        }
        #if os(macOS)
        .background {
            NotesFocusWindow(isPresented: $focused, content: AnyView(expandedEditor), close: closeExpanded)
                .frame(width: 0, height: 0)
        }
        #else
        .fullScreenCover(isPresented: $focused) { expandedEditor.interactiveDismissDisabled() }
        #endif
    }
    private func topBar(_ task: Record) -> some View {
        HStack(spacing: 12) {
            completion(task)
            Button {
                finish()
                scheduleOpen = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    Text(scheduleLabel(task)).lineLimit(1)
                    if task.reminder != nil { Image(systemName: "bell") }
                    if task.recurrence != "none" { Image(systemName: "repeat") }
                }
                .foregroundStyle(task.scheduleInk)
            }.buttonStyle(.plain).accessibilityLabel("日期与提醒，" + scheduleLabel(task))
            Spacer(minLength: 0)
            Menu {
                Button(task.pinned ? "取消置顶" : "置顶") { update(["pinned": .flag(!task.pinned)]) }
                Button("复制任务") {
                    finish()
                    if let copy = store.perform("task.duplicate", id: id)?.records.first { open(copy.id) }
                }
                Button("复制任务链接") { Clipboard.copy(TaskLink.url(id).absoluteString) }
                if task.parentID != nil { Button("转为主任务") { update(["parentID": .null]) } }
                Divider()
                Button("删除任务", role: .destructive) {
                    finish()
                    #if os(iOS)
                    dismiss()
                    #endif
                    NotificationCenter.default.post(name: Notification.Name("LifeOS.editorDelete"), object: id)
                }
            } label: { Image(systemName: "ellipsis").iconTarget() }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("任务操作")
        }.font(.callout).padding(.horizontal, 18).frame(minHeight: 50)
    }
    private func completion(_ task: Record) -> some View {
        Button { finish(); store.toggle(task) } label: {
            Image(systemName: task.completed ? "checkmark.square.fill" : "square")
                .font(.system(size: 18)).foregroundStyle(task.completed ? Color.completedInk : .secondary)
                .frame(minWidth: 24, minHeight: 30).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel((task.completed ? "恢复" : "完成") + task.title)
    }
    private func scheduleLabel(_ task: Record) -> String {
        guard let date = task.due else {
            if let reminder = task.reminder { return Labels.date(reminder, allDay: false) }
            return "日期与提醒"
        }
        let start = Labels.date(date, allDay: task.allDay)
        guard let end = task.end else { return start }
        return start + "–" + end.formatted(date: .omitted, time: .shortened)
    }
    private func repeatScope(_ task: Record) -> some View {
        HStack {
            Label(Labels.repeatRule(task.recurrence), systemImage: "repeat")
            Spacer()
            Picker("更改范围", selection: Binding(get: { currentOnly }, set: { value in finish(); currentOnly = value })) {
                Text("仅本次").tag(true)
                Text("本次及以后").tag(false)
            }.labelsHidden().fixedSize()
        }.font(.callout).foregroundStyle(.secondary)
    }
    private func versions(_ history: [BodyVersion]) -> some View {
        Menu {
            ForEach(Array(history.enumerated()), id: \.offset) { index, version in
                Button("版本 \(index + 1) · " + String(version.notes.prefix(24))) { selectedVersion = version }
            }
        } label: { Label("另有 \(history.count) 版正文", systemImage: "doc.on.doc") }
        .fixedSize().font(.callout)
    }
    private func checks(_ task: Record) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            HStack {
                Text("检查事项").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if task.checklist.isEmpty {
                    Button { checksOpen = false; newCheck = "" } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("收起检查事项")
                }
            }.padding(.top, 6)
            ForEach(task.checklist.indices, id: \.self) { index in
                let done = task.checkedItems.contains(String(index))
                HStack {
                    Button { toggleCheck(task, at: index) } label: {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? Color.completedInk : .secondary)
                    }.accessibilityLabel((done ? "取消完成" : "完成") + task.checklist[index])
                    ChecklistLine(value: task.checklist[index], checked: done) { newValue in
                        guard let record = self.task, record.checklist.indices.contains(index) else { return }
                        var items = record.checklist
                        items[index] = newValue
                        update(["checklist": .strings(items)])
                    }
                    Button { deleteCheck(task, at: index) } label: {
                        Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    }.accessibilityLabel("删除检查事项")
                }.frame(minHeight: 26)
            }
            HStack {
                Image(systemName: "plus").foregroundStyle(.secondary)
                TextField("添加检查事项", text: $newCheck)
                    .textFieldStyle(.plain).focused($checkFocus).onSubmit { addCheck(task) }
                if !newCheck.isEmpty {
                    Button { addCheck(task) } label: { Image(systemName: "arrow.up.circle.fill").foregroundStyle(Color.accentColor) }
                        .accessibilityLabel("保存检查事项")
                }
            }.frame(minHeight: 30)
        }.buttonStyle(.plain)
    }
    private func addCheck(_ task: Record) {
        let value = newCheck.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if update(["checklist": .strings(task.checklist + [value])]) {
            newCheck = ""; checkFocus = true
        }
    }
    private func toggleCheck(_ task: Record, at index: Int) {
        var values = Set(task.checkedItems)
        if !values.insert(String(index)).inserted { values.remove(String(index)) }
        update(["checkedItems": .strings(values.sorted())])
    }
    private func deleteCheck(_ task: Record, at index: Int) {
        let checked = task.checkedItems.compactMap { value -> String? in
            guard let i = Int(value), i != index else { return nil }
            return String(i > index ? i - 1 : i)
        }
        var items = task.checklist
        items.remove(at: index)
        update(["checklist": .strings(items), "checkedItems": .strings(checked)])
    }
    private func children(_ task: Record) -> some View {
        let children = TaskOrdering.sorted(store.projection.children(of: id), by: "manual")
        return VStack(spacing: 8) {
            Divider()
            ForEach(children) { child in
                HStack(spacing: 6) {
                    completion(child)
                    Button { open(child.id) } label: {
                        HStack {
                            Text(child.title).strikethrough(child.completed).lineLimit(2)
                            Spacer()
                            if let due = child.due { Text(Labels.date(due)).font(.caption).foregroundStyle(.secondary) }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "plus").frame(width: 24).foregroundStyle(.secondary)
                TextField("添加子任务", text: $childTitle).textFieldStyle(.plain).onSubmit { addChild(task) }
                if !childTitle.isEmpty {
                    Button { addChild(task) } label: { Image(systemName: "arrow.up.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel("保存子任务")
                }
            }.frame(minHeight: 32)
        }
    }
    private func footer(_ task: Record) -> some View {
        HStack {
            Menu {
                Button("收集箱") { update(["listID": .string("inbox")]) }
                ForEach(store.projection.lists.filter { !$0.archived && !$0.isNote }) { list in
                    Button(list.title) { update(["listID": .string(list.id)]) }
                }
            } label: {
                Label(store.projection.records[task.listID]?.title ?? "收集箱", systemImage: task.listID == "inbox" ? "tray" : "list.bullet")
                    .lineLimit(1)
            }.menuStyle(.borderlessButton).fixedSize().disabled(task.parentID != nil)
            Spacer()
            Button {
                checksOpen = true
                checkFocus = true
            } label: { Image(systemName: "checklist").iconTarget() }
                .accessibilityLabel("添加检查事项").help("添加检查事项")
            Button {
                finish()
                focused = true
            } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").iconTarget() }
                .accessibilityLabel("全屏编辑正文").help("全屏编辑正文")
        }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 18).frame(minHeight: 46)
    }
    private func addChild(_ task: Record) {
        guard task.parentID == nil, !childTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        finish()
        if store.addQuick(childTitle, listID: task.listID, parentID: id) != nil { childTitle = "" }
    }
    private func open(_ id: String) {
        finish()
        NotificationCenter.default.post(name: .daylineOpenTask, object: id)
    }
    private func load(_ task: Record) {
        if !loaded || !titleDirty { originalTitle = task.title; title = task.title }
        let canAdopt = !loaded || !bodyDirty
        loaded = true
        guard canAdopt else { return }
        let formatted = task["richNotes"].string ?? ""
        let active = focused ? focusController : controller
        // Advance the optimistic-write base only after the native editor has
        // accepted these exact contents. A composed edit must retain its base.
        guard active.acceptBody?(task.notes, formatted) != false else {
            waitingForInput = true
            return
        }
        waitingForInput = false
        originalNotes = task.notes
        originalRich = formatted
        notes = originalNotes
        rich = originalRich
        bodyHead = task["bodyHead"].string ?? ""
    }
    private func inputSettled() {
        guard waitingForInput, let task else { return }
        waitingForInput = false
        load(task)
    }
    @discardableResult private func update(_ fields: [String: Value]) -> Bool {
        var values = fields
        if currentOnly && task?.recurrence != "none" { values["repeatScope"] = .string("this") }
        return store.perform("task.update", id: id, fields: values) != nil
    }
    private func edited() {
        guard loaded, titleDirty || bodyDirty else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)); save() } catch {}
        }
    }
    private func save() {
        guard loaded, let task, !store.projection.isHidden(task) else { return }
        var fields: [String: Value] = [:]
        if titleDirty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fields["title"] = .string(title) }
        if bodyDirty {
            fields["notes"] = .string(notes)
            fields["richNotes"] = .string(rich)
            fields["expectedBodyHead"] = .string(bodyHead)
        }
        guard !fields.isEmpty, update(fields) else { return }
        if fields["title"] != nil { originalTitle = title }
        if fields["notes"] != nil {
            originalNotes = notes
            originalRich = rich
            bodyHead = self.task?["bodyHead"].string ?? ""
        }
    }
    private var expandedEditor: some View {
        FocusedNotesView(title: title, text: $notes, rich: $rich, controller: focusController, close: closeExpanded, settled: inputSettled)
    }
    private func closeExpanded() { finish(); focused = false }
    private func finish() {
        if focused { focusController.finishEditing?() } else { controller.finishEditing?() }
        saveTask?.cancel()
        save()
    }
}

private struct ChecklistLine: View {
    let value: String
    let checked: Bool
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var editing: Bool
    var body: some View {
        TextField("检查事项", text: $draft)
            .textFieldStyle(.plain).strikethrough(checked).foregroundStyle(checked ? Color.secondary : .primary)
            .focused($editing)
            .onAppear { draft = value }
            .onChange(of: value) { _, new in if !editing { draft = new } }
            .onChange(of: editing) { _, active in if !active { submit() } }
            .onSubmit { submit() }
    }
    private func submit() {
        let new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.isEmpty { draft = value }
        else if new != value { commit(new) }
    }
}

struct SubtaskComposer: View {
    @Environment(DaylineStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let parent: Record
    let onCreated: (String) -> Void
    @State private var title = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("上级任务 · " + parent.title).font(.subheadline).foregroundStyle(.secondary)
                TextField("子任务标题", text: $title, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(2...5).focused($focused)
                    .onSubmit(create)
                Spacer(minLength: 0)
            }.padding(24).paperSurface().navigationTitle("添加子任务")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加并打开", action: create).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }.daylineTheme()
        #if os(macOS)
        .frame(width: 440, height: 260)
        #else
        .presentationDetents([.medium])
        #endif
        .onAppear { focused = true }
    }
    private func create() {
        guard let id = store.addQuick(title, listID: parent.listID, parentID: parent.id) else { return }
        dismiss(); onCreated(id)
    }
}
