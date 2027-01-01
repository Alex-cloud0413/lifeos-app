import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

struct HistoryView: View {
    @Environment(DaylineStore.self) private var store
    var taskID: String? = nil
    @State private var selected: ChangeEvent?
    private var history: [ChangeEvent] { store.projection.visibleHistory(store.events).filter { taskID == nil || $0.changes.contains { $0.entity == taskID } }.sorted { $0.clock > $1.clock } }
    var body: some View {
        List(history) { event in
            DisclosureGroup {
                ForEach(Array(event.changes.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(store.projection.records[change.entity]?.title ?? "视图设置").font(.headline)
                        ForEach(change.fields.keys.filter { !["priority","progress","tags","itemType","section","status"].contains($0) }.sorted(), id: \.self) { key in
                            Text("\(label(key))：\(describe(change.fields[key]!, key: key))").font(.caption).textSelection(.enabled)
                        }
                    }.padding(.vertical, 6)
                }
                Button("撤回这次修改") { selected = event }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(event.changes.first.flatMap { store.projection.records[$0.entity]?.title } ?? "视图设置").lineLimit(1)
                    Text((event.actor.hasPrefix("agent:") ? "Agent · " : "") + event.createdAt.formatted(date: .abbreviated, time: .shortened) + " · \(event.changes.count) 项变更").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 7)
            }.listRowBackground(Color.clear)
        }.paperSurface().overlay { if history.isEmpty { ContentUnavailableView("暂无修改记录", systemImage: "clock.arrow.circlepath") } }
            .alert("撤回这次修改？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
                Button("取消", role: .cancel) { selected = nil }
                Button("撤回") { if let selected { store.perform("event.undo", id: selected.id) }; selected = nil }
            } message: { Text("原始历史会保留。如果相关内容之后又被修改，系统会拒绝撤回，避免覆盖后续工作。") }
    }
    private func label(_ key: String) -> String { ["title":"标题", "notes":"正文", "richNotes":"正文格式", "due":"日期", "end":"结束时间", "completed":"完成", "trashed":"回收站", "progress":"进度", "pinned":"置顶", "section":"分组", "itemType":"类型", "listID":"清单", "priority":"优先级", "rank":"排序", "tags":"标签"] [key] ?? key }
    private func describe(_ v: Value, key: String) -> String {
        if key == "richNotes" { return "已保存文字格式" }
        if key == "snapshot" { return "已保存模板正文和子任务" }
        if key == "itemType" { return v.string == "note" ? "笔记" : "任务" }
        if key == "listID" { return v.string == "inbox" ? "收集箱" : store.projection.records[v.string ?? ""]?.title ?? "原清单" }
        if key == "priority", let p = v.number { return Labels.priority(p) }
        if key == "progress", let p = v.number { return "\(p)%" }
        if ["due", "end", "reminder", "createdAt", "completedAt"].contains(key), let date = v.date { return date.formatted(date: .abbreviated, time: .shortened) }
        switch v { case .string(let s): return s.count > 250 ? String(s.prefix(250)) + "…" : s; case .number(let n): return "\(n)"; case .flag(let b): return b ? "是" : "否"; case .strings(let a): return a.joined(separator: "、"); case .null: return "清除" } }
}
