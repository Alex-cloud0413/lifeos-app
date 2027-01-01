import SwiftUI
import SwiftData
import Combine
import CoreData
import CloudKit

/// The task log and finance data live in separate SQLite stores.
@MainActor final class FinanceRuntime: ObservableObject {
    static let shared = FinanceRuntime()
    let session = AppSession()
    let reviews = ReviewStore()
    @Published private(set) var container: ModelContainer?
    private var pending: Task<Void, Never>?

    private init() { load() }

    func load() {
        do {
            var folder = URL.applicationSupportDirectory.appendingPathComponent("LifeOS-Personal", isDirectory: true)
            #if DAYLINE_LOCAL
            if let path = ProcessInfo.processInfo.environment["LIFEOS_PREVIEW_DATA_DIR"], !path.isEmpty {
                folder = URL(fileURLWithPath: path, isDirectory: true)
            }
            let file = "Finance-Preview.store"
            let database = ModelConfiguration.CloudKitDatabase.none
            session.cloud.message = "本地预览"
            #else
            let file = "Finance-" + AppConfiguration.storeFilename(cloudEnabled: true, environment: AppConfiguration.cloudEnvironment)
            let database = ModelConfiguration.CloudKitDatabase.private(AppConfiguration.cloudContainer)
            #endif
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let schema = Schema([TxRecord.self, LedgerModel.self, CategoryModel.self, AccountModel.self,
                                 BudgetModel.self, SubscriptionModel.self, LedgerOperation.self, DialogueThread.self, DialogueMessage.self, FinanceImportReceipt.self])
            let config: ModelConfiguration
            if MoneyNoteUpgrade.active {
                config = MoneyNoteUpgrade.configuration(schema: schema, support: .applicationSupportDirectory,
                                                        database: database)
            } else {
                config = ModelConfiguration("Finance", schema: schema, url: folder.appendingPathComponent(file),
                                            cloudKitDatabase: database)
            }
            let loaded = try ModelContainer(for: schema, configurations: [config])
            loaded.mainContext.autosaveEnabled = false
            #if (os(macOS) || targetEnvironment(simulator)) && DAYLINE_LOCAL
            try MacSwitchFixture.populateIfRequested(loaded.mainContext)
            #endif
            #if DEBUG && DAYLINE_LOCAL
            if ProcessInfo.processInfo.arguments.contains("--preview-data"),
               try loaded.mainContext.fetchCount(FetchDescriptor<TxRecord>()) == 0 {
                DemoData.populate(loaded.mainContext, transactionCount: 10)
            }
            #endif
            #if os(iOS)
            try session.pages.refresh(loaded.mainContext, month: session.month, today: session.localDay)
            #endif
            container = loaded
        } catch {
            session.failed("账本暂时无法打开，原文件已保留。")
        }
    }

    func refreshPages() {
        #if os(iOS)
        guard let context = container?.mainContext else { return }
        do {
            try session.pages.refresh(context, month: session.month, today: session.localDay)
        } catch {
            session.failed("账目刷新失败，请稍后重试。")
        }
        #endif
    }

    func maintain() {
        let day = Calendar.current.startOfDay(for: .now)
        if session.localDay != day { session.localDay = day; refreshPages() }
        guard let context = container?.mainContext else { return }
        do {
            try CategoryModel.seedDefaultsIfNeeded(context)
            try DataMaintenance.deduplicate(context)
            try SubscriptionEngine.sync(context, upTo: max(.now, session.month))
        } catch {
            context.rollback()
            session.failed("账目整理尚未完成，稍后将重试。")
        }
    }

    #if os(iOS)
    private var hasBeenActive = false
    func sceneChanged(_ phase: ScenePhase) {
        if phase == .active {
            // Initial attachment already maintains subscriptions and loads both pages.
            if hasBeenActive { afterRemoteChange(coalesce: false) }
            hasBeenActive = true
        } else if phase == .background {
            reviews.extendBackgroundTime()
            reviews.schedule()
        }
    }
    #endif

    func afterRemoteChange(coalesce: Bool = true) {
        pending?.cancel()
        pending = Task { @MainActor in
            if coalesce { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            self.maintain()
            self.reviews.refresh()
            #if os(iOS)
            guard let context = self.container?.mainContext else { return }
            do {
                try await self.session.pages.mergeRemote(context, month: self.session.month, today: self.session.localDay)
            } catch {
                if !Task.isCancelled { self.refreshPages() }
            }
            #endif
        }
    }
}

private struct FinanceEnvironment: ViewModifier {
    @ObservedObject private var finance = FinanceRuntime.shared
    #if os(macOS)
    @Environment(\.scenePhase) private var phase
    #endif
    private var reviews: ReviewStore { finance.reviews }

    @ViewBuilder func body(content: Content) -> some View {
        if let container = finance.container {
            content
                .modelContainer(container)
                .overlay(alignment: .bottom) { SessionNotice().padding(.bottom, 56) }
                .environmentObject(finance.session)
                .environmentObject(reviews)
                .task {
                    reviews.attach(container.mainContext)
                    #if DEBUG || DAYLINE_LOCAL
                    finance.developerImportIfRequested()
                    #endif
                    finance.maintain()
                    #if DEBUG || DAYLINE_LOCAL
                    await finance.developerVerifyIfRequested()
                    #endif
                }
                .onReceive(finance.session.$month.dropFirst().receive(on: RunLoop.main)) { _ in finance.maintain(); finance.refreshPages() }
                .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave, object: container.mainContext)
                    .receive(on: RunLoop.main)) { _ in finance.refreshPages(); reviews.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
                    .receive(on: RunLoop.main)) { _ in finance.afterRemoteChange() }
                .onReceive(NotificationCenter.default.publisher(for: .reviewConfigurationChanged)
                    .receive(on: RunLoop.main)) { _ in reviews.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)
                    .receive(on: RunLoop.main)) { _ in reviews.accountChanged() }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                    .receive(on: RunLoop.main)) { _ in finance.maintain(); reviews.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
                    .receive(on: RunLoop.main)) { _ in finance.maintain(); reviews.refresh() }
                #if os(iOS)
                .modifier(SceneActivity { finance.sceneChanged($0) })
                #else
                .onChange(of: phase) { _, newPhase in
                    if newPhase == .active { finance.maintain(); reviews.refresh() }
                }
                #endif
                .onReceive(NotificationCenter.default.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
                    .receive(on: RunLoop.main)) { finance.session.cloud.cloudEvent($0) }
        } else {
            // Tasks, calendar and existing local Agent workflows remain reachable on failure.
            content
                .environmentObject(finance.session)
                .environmentObject(reviews)
                .safeAreaInset(edge: .top) {
                    HStack {
                        Text("账本暂时无法打开，原文件已保留。")
                        Button("重试") { finance.load() }
                    }.padding(8)
                }
        }
    }
}

extension View {
    func financeEnvironment() -> some View { modifier(FinanceEnvironment()) }
}

struct FinanceView: View {
    @EnvironmentObject private var session: AppSession
    var statsPath: Binding<NavigationPath>? = nil

    var body: some View {
        if FinanceRuntime.shared.container != nil {
            FinanceTabs(selection: session.tabs, statsPath: statsPath)
                .environment(\.locale, Locale(identifier: "zh_CN"))
        } else {
            ContentUnavailableView("账本暂时无法打开", systemImage: "externaldrive.badge.exclamationmark")
        }
    }
}

private struct FinanceTabs: View {
    @ObservedObject var selection: AppTabSelection
    let statsPath: Binding<NavigationPath>?
    @EnvironmentObject private var session: AppSession
    @State private var showingSettings = false

    private var picker: some View {
        Picker("账本视图", selection: $selection.value) {
            Text("明细").tag(0)
            Text("统计").tag(1)
        }
        .labelsHidden().pickerStyle(.segmented)
        .frame(maxWidth: 260)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            // A window toolbar here would change the content inset of the whole rail.
            MacModuleHeader(title: "记账") {
                Button { showingSettings = true } label: {
                    Label("账本设置", systemImage: "gearshape")
                        .frame(minHeight: 32).contentShape(Rectangle())
                }
                .accessibilityIdentifier("ledger.settings")
            }
            .overlay { picker }
            .financeSheet(isPresented: $showingSettings) { LedgerSettingsView() }
            #else
            picker
                .padding(.horizontal, 56)
                .frame(maxWidth: .infinity, minHeight: 52)
                .overlay(alignment: .leading) {
                    Button { showingSettings = true } label: {
                        Image(systemName: "gearshape")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("账本设置")
                    .accessibilityIdentifier("ledger.settings")
                    .padding(.leading, 8)
                }
                .financeSheet(isPresented: $showingSettings) { LedgerSettingsView() }
            #endif
            if selection.value == 1 {
                StatsView(statsPath: statsPath)
            } else {
                #if os(iOS)
                LedgerDetailsView()
                #else
                LedgerDetailsView(month: session.month, today: session.localDay)
                #endif
            }
        }
        .background(PaperTheme.paper)
        .onChange(of: selection.value) { _, tab in
            if tab != 1, let statsPath, !statsPath.wrappedValue.isEmpty {
                statsPath.wrappedValue = NavigationPath()
            }
        }
    }
}

struct FinanceTodayBar: View {
    @EnvironmentObject private var session: AppSession
    let openLedger: () -> Void
    var body: some View {
        if FinanceRuntime.shared.container != nil {
            #if os(iOS)
            FinanceTodaySummary(openLedger: openLedger)
            #else
            FinanceTodaySummary(today: session.localDay, openLedger: openLedger)
            #endif
        }
    }
}

private struct FinanceTodaySummary: View {
    let openLedger: () -> Void
    @EnvironmentObject private var session: AppSession
    @State private var adding = false
    #if os(macOS)
    @Query private var records: [TxRecord]
    @Query private var budgets: [BudgetModel]

    init(today: Date, openLedger: @escaping () -> Void) {
        self.openLedger = openLedger
        _records = Query(filter: LedgerAnalytics.pageRecords(month: today, today: today))
    }

    #endif
    var body: some View {
        #if os(iOS)
        let amount = session.pages.todayExpense
        let remaining = session.pages.remaining
        #else
        let month = LedgerAnalytics.timeline(records, month: .now)
        let amount = LedgerAnalytics.detailExpenseTotal(month.filter {
            Calendar.current.isDateInToday(LedgerSnapshot.recognitionDate($0))
        })
        let budget = BudgetRules.effective(budgets, month: .now).first { $0.isTotal && $0.amount > 0 }
        let remaining = budget.map { $0.amount - LedgerAnalytics.detailExpenseTotal(month) }
        #endif
        HStack(spacing: 8) {
            Button {
                session.month = .now
                session.selection = 0
                openLedger()
            } label: {
                let expense = Text("今日支出 \(amount.asCurrency)")
                ViewThatFits(in: .horizontal) {
                    if let left = remaining {
                        let both = HStack(spacing: 12) {
                            expense
                            Text("剩余预算 \(left.asCurrency)").foregroundStyle(left < 0 ? Color.red : Color.secondary)
                        }
                        both.fixedSize()
                        both.font(.caption).fixedSize()
                    }
                    // Keep the exact expense readable before adding a second amount.
                    expense.minimumScaleFactor(0.65)
                }.monospacedDigit().lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("finance.today.summary")
            Button { adding = true } label: {
                Label("记一笔", systemImage: "plus").labelStyle(.titleAndIcon)
                    .fontWeight(.medium).foregroundStyle(Color.accentColor)
                    .fixedSize().frame(minHeight: 42).contentShape(Rectangle())
            }.accessibilityIdentifier("finance.today.add")
        }
        .font(.subheadline).buttonStyle(.plain)
        .padding(.horizontal, 16)
        .financeSheet(isPresented: $adding) { TransactionEditor(initialDate: .now) }
    }
}
