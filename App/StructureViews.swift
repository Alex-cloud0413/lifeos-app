import SwiftUI

struct ListDraft: Identifiable {
    var id = UUID()
    var record: Record?
}

struct ListComposer: View {
    @Environment(DaylineStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let draft: ListDraft
    let onSave: (String) -> Void
    @State private var name = ""
    @State private var color = "blue"
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(draft.record == nil ? "新建清单" : "编辑清单").font(.title3.bold())
            TextField("清单名称", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(save)
            HStack(spacing: 16) {
                ForEach(["blue", "red", "orange", "green", "teal", "purple"], id: \.self) { key in
                    Button { color = key } label: {
                        Circle().fill(Color.dayline(key)).frame(width: 27, height: 27)
                            .overlay { if color == key { Image(systemName: "checkmark").foregroundStyle(key == "blue" ? Color.onOcean : .white) } }
                    }.buttonStyle(.plain).accessibilityLabel(key)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(idealWidth: 370)
        .presentationDetents([.height(270)])
        .onAppear { name = draft.record?.title ?? ""; color = draft.record?.color ?? "blue"; focused = true }
    }
    private func save() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let id = store.perform(draft.record == nil ? "list.add" : "list.update", id: draft.record?.id,
            fields: ["title":.string(title),"color":.string(color)])?.records.first?.id else { return }
        dismiss(); onSave(id)
    }
}

struct CaptureSheet: View {
    @Environment(DaylineStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var destination = "inbox"
    @State private var scheduled = false
    @State private var when = Date()
    @State private var allDay = true
    @FocusState private var focus: Bool
    let listID: String
    let date: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TextField("添加任务", text: $title).focused($focus).font(.title3).textFieldStyle(.plain).onSubmit(add)
            HStack {
                Picker("清单", selection: $destination) {
                    Text("收集箱").tag("inbox")
                    ForEach(store.projection.lists.filter { !$0.archived }) { Text($0.title).tag($0.id) }
                }.labelsHidden()
                Spacer()
                Toggle("日期", isOn: $scheduled).fixedSize()
            }
            if scheduled {
                Toggle("全天", isOn: $allDay)
                DatePicker("时间", selection: $when, displayedComponents: allDay ? [.date] : [.date,.hourAndMinute])
            }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("添加", action: add).buttonStyle(.borderedProminent).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(idealWidth: 420).presentationDetents([.medium])
        .onAppear { destination = listID; scheduled = date != nil; when = date ?? Date(); focus = true }
    }
    private func add() {
        var fields: [String: Value] = ["listID": .string(destination), "title": .string(title), "allDay": .flag(allDay)]
        if scheduled { fields["due"] = .date(allDay ? Calendar.current.startOfDay(for: when) : when) }
        if store.perform("task.add", fields: fields) != nil { dismiss() }
    }
}

struct ChangeDateSheet: View {
    @Environment(DaylineStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let ids: [String]
    var onSave: () -> Void
    @State private var day = Date()
    var body: some View {
        VStack(spacing: 12) {
            DatePicker("改期", selection: $day, displayedComponents: .date).datePickerStyle(.graphical)
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("改为所选日期") {
                    if store.perform("task.reschedule", fields: ["ids": .strings(ids), "day": .date(day)]) != nil { onSave(); dismiss() }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(idealWidth: 365).presentationDetents([.medium,.large])
    }
}
