import SwiftUI

struct RootView: View {
    @Environment(DaylineStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @State private var route = "today"
    @State private var calendarOpen = false
    @State private var sidebarOpen = true
    @State private var drawer = false
    @State private var details = true
    @State private var selected: String?
    @State private var phonePath = [String]()
    @State private var showSettings = false
    @State private var adding = false
    @State private var searchOpen = false
    @State private var query = ""
    @State private var text = ""
    @State private var draftList: ListDraft?
    @State private var quickList: String?
    @State private var quickDay: Date?
    @State private var noDay = false
    @State private var choosingDay = false
    @State private var draftParent: Record?
    @State private var collapsed = Set<String>()
    @State private var showDone = false
    @State private var batch = false
    @State private var picked = Set<String>()
    @State private var dateIDs = [String]()
    @State private var undoDeletion: String?
    @State private var drag = TaskDragSession()
    @State private var today = Date()
    @FocusState private var writing: Bool
    @FocusState private var searching: Bool
    @AppStorage("hide.today") private var hideToday = false
    @AppStorage("hide.inbox") private var hideInbox = false
    @AppStorage("hide.all") private var hideAll = false
    @AppStorage("hide.completed") private var hideDone = false
    @AppStorage("compact") private var compact = false

    private var title: String {
        if calendarOpen { return "日历" }
        if searchOpen { return "搜索" }
        return ["today":"今天","inbox":"收集箱","all":"全部任务","completed":"已完成"][route]
            ?? store.projection.records[route]?.title ?? "今天"
    }
    private var lists: [Record] { store.projection.lists.filter { !$0.archived && $0["listType"].string != "note" } }
    private var listID: String { route.hasPrefix("list:") ? route : "inbox" }
    private var viewID: String { "view:" + route }
    private var sortMode: String { store.projection.records[viewID]?["sort"].string ?? "manual" }
    private var defaultDate: Date? { route == "today" || calendarOpen ? Calendar.current.startOfDay(for: today) : nil }

    var body: some View {
        workspace
            .sheet(isPresented: $showSettings) {
                SettingsView().environment(store).daylineTheme()
                #if os(macOS)
                    .frame(width: 570, height: 660)
                #endif
            }
            .sheet(item: $draftList) { draft in
                ListComposer(draft: draft) { id in go(id) }.environment(store)
            }
            .sheet(item: $draftParent) { parent in
                SubtaskComposer(parent: parent, onCreated: open).environment(store)
            }
            .sheet(isPresented: $adding) {
                CaptureSheet(listID: calendarOpen ? "inbox" : listID, date: defaultDate).environment(store)
            }
            .sheet(isPresented: Binding(get: { !dateIDs.isEmpty }, set: { if !$0 { dateIDs = [] } })) {
                ChangeDateSheet(ids: dateIDs) { finishBatch() }.environment(store)
            }
            .alert("操作未完成", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
                Button("好") { store.errorMessage = nil }
            } message: { Text(store.errorMessage ?? "") }
            .onReceive(NotificationCenter.default.publisher(for: .daylineQuickAdd)) { _ in beginAdding() }
            .onReceive(NotificationCenter.default.publisher(for: .daylineSearch)) { _ in startSearch() }
            .onReceive(NotificationCenter.default.publisher(for: .daylineOpenTask)) { if let id = $0.object as? String { open(id) } }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("LifeOS.editorDelete"))) { if let id = $0.object as? String { trash([id]) } }
            .onReceive(NotificationCenter.default.publisher(for: .daylineRevealTask)) { notification in
                if let id = notification.object as? String, let parent = store.projection.records[id]?.parentID { collapsed.remove(parent) }
            }
            .onOpenURL { url in
                if let id = TaskLink.id(from: url) { open(id) }
                else if url.scheme == AppConfiguration.urlScheme && url.host == "add" { phonePath = []; go("today"); beginAdding() }
                else if url.scheme == AppConfiguration.urlScheme && url.host == "calendar" { phonePath = []; chooseCalendar(true) }
            }
            .onChange(of: phase, initial: true) { _, value in
                #if os(macOS)
                store.foregroundSync(value != .background)
                #else
                store.foregroundSync(value == .active)
                #endif
                if value == .active { refresh() }
            }
            .onDisappear { store.foregroundSync(false) }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh() }
    }

    private func refresh() {
        today = Date()
        do { try store.reload(); store.consumeWidgetActions(); store.rolloverIfNeeded(); store.consumeSharedInbox() }
        catch { store.errorMessage = error.localizedDescription }
    }
    private func go(_ id: String) {
        route = id; selected = nil; calendarOpen = false; searchOpen = false
        query = ""; drawer = false; collapsed = []; showDone = false; finishBatch()
        quickDay = nil; noDay = false; quickList = nil
    }
    private func chooseCalendar(_ value: Bool) {
        calendarOpen = value; selected = nil; drawer = false; searchOpen = false; query = ""; finishBatch()
    }
    private func open(_ id: String) {
        guard let item = store.projection.records[id], !store.projection.isHidden(item) else {
            store.errorMessage = "这条任务尚未同步到本机或已删除。"; return
        }
        if batch { togglePick(id); return }
        #if os(iOS)
        phonePath.append(id)
        #else
        selected = id; details = true
        #endif
    }
    private func beginAdding() {
        #if os(macOS)
        if !calendarOpen && route != "completed" && !searchOpen { writing = true; return }
        #endif
        adding = true
    }
    private func startSearch() {
        chooseCalendar(false); searchOpen = true; showDone = true
        DispatchQueue.main.async { searching = true }
    }
    private func finishBatch() { batch = false; picked.removeAll() }
    private func togglePick(_ id: String) { if !picked.insert(id).inserted { picked.remove(id) } }
    private func trash(_ ids: [String]) {
        guard !ids.isEmpty, let event = store.perform("task.batch", fields: ["ids": .strings(ids), "action": .string("trash")])?.eventID else { return }
        if let selected, ids.contains(selected) { self.selected = nil }
        finishBatch()
        undoDeletion = event
    }

    @ViewBuilder private var workspace: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            rail
            Divider()
            HSplitView {
                if sidebarOpen { sidebar.frame(minWidth: 170, idealWidth: 215, maxWidth: 280) }
                center.frame(minWidth: 345, idealWidth: 530, maxWidth: .infinity)
                if details && (!calendarOpen || selected != nil) {
                    inspector.frame(minWidth: 350, idealWidth: 385, maxWidth: 680)
                }
            }
        }
        #else
        NavigationStack(path: $phonePath) {
            ZStack(alignment: .leading) {
                VStack(spacing: 0) {
                    center.overlay(alignment: .bottomTrailing) {
                        if !calendarOpen && !searchOpen && !batch && route != "completed" {
                            Button(action: beginAdding) {
                                TaskAddGlyph().frame(width: 25, height: 25)
                                    .frame(width: 54, height: 54).background(colorScheme == .dark ? Color.paperInset : .white, in: Circle())
                                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.09)) }
                                    .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
                            }.buttonStyle(.plain).accessibilityLabel("添加任务").padding(20)
                        }
                    }
                    Divider()
                    HStack {
                        tab("任务", "checkmark.square.fill", active: !calendarOpen) { chooseCalendar(false) }
                        tab("日历", "calendar", active: calendarOpen) { chooseCalendar(true) }
                    }.padding(.top, 6).background(.bar)
                }
                if drawer {
                    Color.black.opacity(0.22).ignoresSafeArea().onTapGesture { drawer = false }
                    sidebar.frame(maxWidth: 305).background(Color.paper.ignoresSafeArea())
                        .transition(.move(edge: .leading))
                        .gesture(DragGesture().onEnded { if $0.translation.width < -45 { drawer = false } })
                }
            }
            .animation(.easeOut(duration: 0.2), value: drawer)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                TaskEditor(id: id).id(id).navigationTitle("任务详情")
                    .toolbar(.visible, for: .navigationBar).navigationBarTitleDisplayMode(.inline)
            }
        }
        #endif
    }
    #if os(macOS)
    private var rail: some View {
        VStack(spacing: 14) {
            DaylineMark().frame(width: 27, height: 27).padding(.bottom, 12).accessibilityLabel("Life · OS")
            railButton("任务", "checkmark.square", !calendarOpen && !searchOpen) { chooseCalendar(false) }
            railButton("日历", "calendar", calendarOpen) { chooseCalendar(true) }
            railButton("搜索", "magnifyingglass", searchOpen, startSearch)
            Spacer()
            railButton("设置", "gearshape", false) { showSettings = true }
        }.padding(.vertical, 20).frame(width: 58).background(Color.paperInset)
    }
    private func railButton(_ name: String, _ icon: String, _ active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : .secondary)
                .frame(width: 38, height: 38)
                .background(active ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
    @ViewBuilder private var inspector: some View {
        if let id = selected, let task = store.projection.records[id], !store.projection.isHidden(task) {
            TaskEditor(id: id).id(id)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "text.alignleft").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                Text("选择任务查看详情").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper)
        }
    }
    #else
    private func tab(_ name: String, _ icon: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.title3)
                Text(name).font(.caption2)
            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.foregroundStyle(active ? Color.accentColor : .secondary)
    }
    #endif

    private var sidebar: some View {
        let counts = taskCounts
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                #if os(iOS)
                DaylineMark().frame(width: 24, height: 24)
                #endif
                Text("Life · OS").font(.title3.weight(.semibold))
                Spacer()
                #if os(iOS)
                Button { drawer = false; showSettings = true } label: { Image(systemName: "gearshape").iconTarget() }.accessibilityLabel("设置")
                #endif
            }.padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if !hideToday { navRow(counts, "今天", "sun.max.fill", "today", .lifeYellow) }
                    if !hideInbox { navRow(counts, "收集箱", "tray.fill", "inbox", .ocean) }
                    if !hideAll { navRow(counts, "全部任务", "square.stack.3d.up.fill", "all", .lifeRed) }
                    if !hideDone { navRow(counts, "已完成", "checkmark.circle.fill", "completed", .lifeGreen) }
                    Divider().padding(.vertical, 9).padding(.horizontal, 10)
                    HStack {
                        Text("清单").font(.headline).foregroundStyle(.secondary)
                        Spacer()
                        Button { draftList = ListDraft() } label: { Image(systemName: "plus").iconTarget() }.accessibilityLabel("新建清单")
                    }.padding(.horizontal, 10)
                    ForEach(lists) { list in
                        navRow(counts, list.title, "list.bullet", list.id, .dayline(list.color))
                            .contextMenu {
                                Button("编辑清单") { draftList = ListDraft(record: list) }
                                Button("删除空清单", role: .destructive) {
                                    if store.perform("list.update", id: list.id, fields: ["trashed":.flag(true)]) != nil && route == list.id { go("today") }
                                }
                            }
                    }
                }
            }
        }.padding(.horizontal, 10).padding(.top, 20).frame(maxHeight: .infinity).buttonStyle(.plain).background(Color.paperInset.opacity(0.52))
    }
    private var taskCounts: [String: Int] {
        let active = store.projection.query(TaskFilter(), now: today)
        var counts = Dictionary(grouping: active, by: \.listID).mapValues(\.count)
        counts["all"] = active.count
        counts["today"] = store.projection.query(TaskFilter(view: "today"), now: today).count
        counts["completed"] = store.projection.query(TaskFilter(view: "completed"), now: today).count
        return counts
    }
    private func navRow(_ counts: [String:Int], _ label: String, _ icon: String, _ target: String, _ color: Color) -> some View {
        let isActive = !calendarOpen && !searchOpen && route == target
        let count = counts[target, default: 0]
        return Button { go(target) } label: {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.body).foregroundStyle(target == "today" ? Color.goldSymbol : color).frame(width: 19)
                Text(label).fontWeight(isActive ? .semibold : .regular).lineLimit(1)
                Spacer()
                if count > 0 { Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }.padding(.horizontal, 10).frame(minHeight: compact ? 31 : 39)
                .background(isActive ? color.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
    }
    private func filter(for target: String) -> TaskFilter {
        let custom = target == "inbox" || target.hasPrefix("list:")
        return TaskFilter(view: custom ? "all" : target, listID: custom ? target : nil)
    }
    private var center: some View {
        VStack(spacing: 0) {
            header
            if calendarOpen {
                CalendarPlanner(selectedTask: Binding(get: { selected }, set: { id in
                    if let id { open(id) } else { selected = nil }
                }), tasks: store.projection.query(TaskFilter(includeCompleted: true)))
            } else {
                inputBar
                if batch { batchToolbar }
                taskList
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper)
        .overlay(alignment: .bottom) {
            if let event = undoDeletion {
                HStack(spacing: 18) {
                    Text("已删除")
                    Button("撤销") { store.perform("event.undo", id: event); undoDeletion = nil }
                }.padding(12).background(.regularMaterial, in: Capsule()).padding(.bottom, 16)
                    .task(id: event) {
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled && event == undoDeletion { undoDeletion = nil }
                    }
            }
        }
    }
    private var header: some View {
        HStack(spacing: 12) {
            Button {
                #if os(macOS)
                sidebarOpen.toggle()
                #else
                drawer.toggle()
                #endif
            } label: { Image(systemName: "sidebar.left").iconTarget() }.accessibilityLabel("清单侧栏")
            Text(title).font(.title2.bold()).lineLimit(1)
            Spacer()
            if !calendarOpen {
                if searchOpen {
                    Button("取消") { searchOpen = false; query = ""; showDone = false }
                } else {
                    #if os(iOS)
                    Button(action: startSearch) { Image(systemName: "magnifyingglass").iconTarget() }.accessibilityLabel("搜索")
                    #endif
                    Menu {
                        Picker("排序", selection: Binding(get: { sortMode }, set: { mode in store.perform("view.update", id: viewID, fields: ["sort": .string(mode)]) })) {
                            Text("手动排序").tag("manual"); Text("按时间").tag("date"); Text("按标题").tag("title")
                        }
                        if route != "completed" { Button(batch ? "结束多选" : "多选") { if batch { finishBatch() } else { batch = true } } }
                    } label: { Image(systemName: "ellipsis").iconTarget() }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize().accessibilityLabel("排序与多选")
                }
            }
            #if os(macOS)
            Button { details.toggle() } label: { Image(systemName: "sidebar.right").iconTarget() }
                .help("显示或隐藏详情").disabled(calendarOpen && selected == nil)
            #endif
        }.buttonStyle(.plain).padding(.horizontal, 18).frame(minHeight: 60)
    }
    @ViewBuilder private var inputBar: some View {
        if searchOpen {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索全部任务和正文", text: $query).focused($searching)
            }.fieldBar()
        }
        #if os(macOS)
        if !searchOpen && route != "completed" {
            HStack {
                Button { if text.isEmpty { writing = true } else { add() } } label: {
                    TaskAddGlyph().frame(width: 15, height: 15).frame(width: 18, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("添加任务")
                TextField("添加任务", text: $text).focused($writing).onSubmit(add)
                if writing || !text.isEmpty {
                    quickControls
                }
            }.fieldBar()
        }
        #endif
    }
    #if os(macOS)
    private var quickControls: some View {
        HStack(spacing: 10) {
            Menu {
                Button("收集箱") { quickList = "inbox" }
                ForEach(lists) { list in Button(list.title) { quickList = list.id } }
            } label: {
                Image(systemName: "tray")
                if let list = quickList { Text(store.projection.records[list]?.title ?? "收集箱").lineLimit(1) }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("选择清单")
            Button { choosingDay = true } label: {
                if let day = quickDay { Text(day.formatted(.dateTime.month().day())) }
                else { Image(systemName: noDay ? "calendar.badge.minus" : "calendar") }
            }.buttonStyle(.plain).help("设置日期").popover(isPresented: $choosingDay) {
                VStack {
                    DatePicker("日期", selection: Binding(get: { quickDay ?? defaultDate ?? Date() }, set: { day in
                        quickDay = Calendar.current.startOfDay(for: day); noDay = false; choosingDay = false
                    }), displayedComponents: .date).datePickerStyle(.graphical)
                    HStack {
                        Button("无日期") { noDay = true; quickDay = nil; choosingDay = false }
                        Spacer()
                        Button("今天") { noDay = false; quickDay = Calendar.current.startOfDay(for: Date()); choosingDay = false }
                    }
                }.padding().frame(width: 265)
            }
            Button(action: add) { Image(systemName: "return") }.buttonStyle(.plain).accessibilityLabel("保存任务").disabled(text.isEmpty)
        }
    }
    #endif
    private func add() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if store.addQuick(text, listID: quickList ?? listID, due: noDay ? nil : (quickDay ?? defaultDate)) != nil {
            text = ""; quickList = nil; noDay = false; quickDay = nil
        }
    }

    private var taskList: some View {
        let projection = store.projection
        var f = searchOpen ? TaskFilter(search: query) : filter(for: route)
        f.includeCompleted = true
        let matches = projection.query(f, now: today).filter {
            route != "today" || searchOpen || !$0.completed || Calendar.current.isDate($0.completedAt ?? $0.due ?? .distantPast, inSameDayAs: today)
        }
        let outline = TaskOutline(matching: matches.filter { !$0.completed }, records: projection.records,
                                  sort: sortMode, includeAncestors: false, viewID: viewID)
        let rows = outline.rows(collapsed: collapsed)
        let ordered = rows.map(\.task)
        let finished = matches.filter(\.completed)
        let done = sortMode == "manual" ? finished.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
                                        : TaskOrdering.sorted(finished, by: sortMode)
        return List {
            ForEach(rows) { row in
                taskLine(row.task, depth: row.depth, children: row.hasChildren, rows: ordered)
            }
            if !done.isEmpty {
                if route != "completed" || searchOpen {
                    Button { showDone.toggle() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: showDone ? "chevron.down" : "chevron.right").font(.caption)
                            Text("已完成").fontWeight(.medium).foregroundStyle(Color.completedInk)
                            Text(String(done.count)).monospacedDigit().foregroundStyle(Color.completedInk)
                        }.foregroundStyle(.secondary).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowSeparator(.hidden)
                }
                if showDone || route == "completed" {
                    ForEach(done) { item in taskLine(item, depth: 0, children: false, rows: []) }
                }
            }
            #if os(iOS)
            Color.clear.frame(height: 62).listRowSeparator(.hidden).accessibilityHidden(true)
            #endif
        }.listStyle(.plain).scrollContentBackground(.hidden)
        .overlay {
            if matches.isEmpty {
                VStack(spacing: 13) {
                    Image(systemName: searchOpen ? "magnifyingglass" : route == "today" ? "sun.max.fill" : route == "completed" ? "checkmark.circle" : "tray")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(searchOpen ? Color.ocean : route == "today" ? .lifeYellow : route == "completed" ? .lifeGreen : .ocean)
                    Text(searchOpen ? "没有匹配的任务" : route == "today" ? "今天没有待办" : route == "completed" ? "暂无已完成的任务" : "清单为空")
                        .font(.body).foregroundStyle(.secondary)
                }.allowsHitTesting(false)
            }
        }
    }
    private func taskLine(_ task: Record, depth: Int, children: Bool, rows: [Record]) -> some View {
        HStack(spacing: 4) {
            if batch && !task.completed {
                Button { togglePick(task.id) } label: {
                    Image(systemName: picked.contains(task.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor).iconTarget()
                }.accessibilityLabel("选择任务")
            }
            if children {
                Button { if !collapsed.insert(task.id).inserted { collapsed.remove(task.id) } } label: {
                    Image(systemName: collapsed.contains(task.id) ? "chevron.right" : "chevron.down")
                        .font(.caption).foregroundStyle(.secondary).frame(width: 18, height: 30).contentShape(Rectangle())
                }.accessibilityLabel("展开或折叠子任务")
            }
            TaskRow(task: task, todayView: route == "today" && !searchOpen, select: { open(task.id) }, dragSession: !task.completed && sortMode == "manual" ? drag : nil)
            #if os(iOS)
            if !task.completed && !batch && sortMode == "manual" { TaskDragHandle(task: task, session: drag) }
            #endif
        }
        .padding(.leading, CGFloat(depth) * 27 + (children ? 0 : 22))
        .padding(.trailing, 7)
        .buttonStyle(.plain)
        .modifier(TaskReorderTarget(task: task, session: drag, rows: rows, viewID: viewID))
        .contextMenu { taskMenu(task) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", role: .destructive) { trash([task.id]) }
            Button("改期") { dateIDs = [task.id] }.tint(Color.accentColor)
        }
        .swipeActions(edge: .leading) {
            Button(task.completed ? "恢复" : "完成") { store.toggle(task) }.tint(Color.completedInk)
            Button(task.pinned ? "取消置顶" : "置顶") { store.update(task.id, ["pinned": .flag(!task.pinned)]) }.tint(Color.todayInk)
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 7, bottom: 2, trailing: 11))
        .listRowBackground((selected == task.id || picked.contains(task.id)) ? Color.accentColor.opacity(0.09) : Color.clear)
    }
    @ViewBuilder private func taskMenu(_ task: Record) -> some View {
        Button(task.pinned ? "取消置顶" : "置顶") { store.update(task.id, ["pinned": .flag(!task.pinned)]) }
        Button("复制任务") { if let id = store.perform("task.duplicate", id: task.id)?.records.first?.id { open(id) } }
        Button("复制任务链接") { Clipboard.copy(TaskLink.url(task.id).absoluteString) }
        Button("修改日期") { dateIDs = [task.id] }
        if task.parentID == nil {
            moveMenu([task.id])
            Button("添加子任务") { draftParent = task }
            if store.projection.children(of: task.id).isEmpty {
                Menu("转换为子任务") {
                    ForEach(store.projection.query(TaskFilter()).filter { $0.parentID == nil && $0.id != task.id }) { parent in
                        Button(parent.title) { store.update(task.id, ["parentID": .string(parent.id), "listID": .string(parent.listID)]) }
                    }
                }
            }
        } else {
            Button("转换为主任务") { store.update(task.id, ["parentID": .null]) }
        }
        Divider()
        Button("删除", role: .destructive) { trash([task.id]) }
    }
    private func moveMenu(_ ids: [String]) -> some View {
        Menu {
            Button("收集箱") { move(ids, to: "inbox") }
            ForEach(lists) { item in Button(item.title) { move(ids, to: item.id) } }
        } label: { Label("移动到清单", systemImage: "folder") }
    }
    private func move(_ ids: [String], to target: String) {
        let top = ids.filter { id in !ids.contains(store.projection.records[id]?.parentID ?? "") }
        store.batch(top, fields: ["listID": .string(target)])
        finishBatch()
    }
    private var batchToolbar: some View {
        HStack(spacing: 15) {
            Text("已选 \(picked.count)").foregroundStyle(.secondary)
            Group {
                Button { store.batch(Array(picked), action: "complete"); finishBatch() } label: { Label("完成", systemImage: "checkmark") }
                Button { dateIDs = Array(picked) } label: { Label("改期", systemImage: "calendar") }
                moveMenu(Array(picked))
                Button(role: .destructive) { trash(Array(picked)) } label: { Label("删除", systemImage: "trash") }
            }.disabled(picked.isEmpty).labelStyle(.iconOnly)
            Spacer()
            Button("取消") { finishBatch() }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }
}

private extension View {
    func fieldBar() -> some View {
        textFieldStyle(.plain).padding(.horizontal, 12).frame(minHeight: 38)
            .background(Color.secondary.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 16).padding(.bottom, 8)
    }
}

struct TaskRow: View {
    @Environment(DaylineStore.self) private var store
    @AppStorage("compact") private var compact = false
    @AppStorage("taskFont") private var taskFont = 15.0
    let task: Record
    var todayView = false
    var select: (() -> Void)? = nil
    var dragSession: TaskDragSession? = nil
    private func dateLabel(_ due: Date) -> String {
        let style = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "zh_CN"))
        let start = todayView && Calendar.current.isDateInToday(due) ? due.formatted(style) : Labels.date(due, allDay: task.allDay)
        guard let end = task.end else { return start }
        return start + "–" + end.formatted(style)
    }
    var body: some View {
        HStack(spacing: 9) {
            Button { store.toggle(task) } label: {
                Image(systemName: task.completed ? "checkmark.square.fill" : "square")
                    .font(.system(size: 18, weight: .regular)).foregroundStyle(task.completed ? Color.completedInk : .secondary)
                    .frame(minWidth: 24, minHeight: 30).contentShape(Rectangle())
            }.accessibilityLabel((task.completed ? "恢复 " : "完成 ") + task.title)
            Button { select?() } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title).font(.system(size: taskFont)).strikethrough(task.completed)
                            .foregroundStyle(task.completed ? .secondary : .primary).lineLimit(2).multilineTextAlignment(.leading)
                        if !compact {
                            HStack(spacing: 5) {
                                if let due = task.due, !todayView || !task.allDay || !Calendar.current.isDateInToday(due) {
                                    Text(dateLabel(due)).foregroundStyle(task.scheduleInk)
                                }
                                if task.recurrence != "none" { Image(systemName: "repeat") }
                                if task.reminder != nil || task.remindAtDue { Image(systemName: "bell") }
                                if task.notes.contains("lifeos-image://") { Image(systemName: "photo") }
                                if let list = store.projection.records[task.listID] {
                                    Circle().fill(Color.dayline(list.color)).frame(width: 6, height: 6)
                                    Text(list.title).lineLimit(1)
                                }
                            }.font(.caption).foregroundStyle(Color.metadataInk)
                        }
                    }
                    Spacer(minLength: 1)
                    if task.pinned { Image(systemName: "pin.fill").font(.callout).foregroundStyle(Color.goldSymbol).accessibilityLabel("已置顶") }
                }.contentShape(Rectangle())
            }
            #if os(macOS)
            .onDrag { dragSession?.begin(task.id) ?? NSItemProvider(object: task.id as NSString) }
            #endif
        }.buttonStyle(.plain).padding(.vertical, compact ? 1 : 6)
    }
}
