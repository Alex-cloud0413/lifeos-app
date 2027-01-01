import SwiftUI

/// Keys are never read back into editable fields. Switching the destination clears
/// unsaved input so a pasted key cannot accidentally follow a new provider.
private struct ReviewModelDraft: Equatable {
    var endpoint = ReviewEndpoint()
    var key = ""

    func resolve(replacing old: ReviewCredential?) throws -> ReviewCredential {
        try ReviewCredential(endpoint, key: key, replacing: old)
    }
}

struct ReviewModelSettings: View {
    @EnvironmentObject private var store: ReviewStore
    @Environment(\.dismiss) private var dismiss
    @State private var daily = ReviewModelDraft()
    @State private var monthly = ReviewModelDraft()
    @State private var separate = false
    @State private var savedDaily: ReviewEndpoint?
    @State private var savedMonthly: ReviewEndpoint?
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var confirmingRemoval = false
    @State private var testing = false

    var body: some View {
        PaperForm {
            Section {
                ReviewModelFields(draft: $daily, saved: savedDaily, busy: $testing, deep: false)
            } header: {
                Text("单笔、周报与对话")
            } footer: {
                Text("测试请求不含账单，可能收费。")
            }
            Section {
                Toggle("单独选择模型", isOn: $separate)
                    .accessibilityIdentifier("separateMonthlyModel")
                    .onChange(of: separate) { _, enabled in
                        if enabled, savedMonthly == nil { monthly = ReviewModelDraft(endpoint: daily.endpoint) }
                        if !enabled { monthly.key = "" }
                    }
                if separate {
                    ReviewModelFields(draft: $monthly, saved: savedMonthly, busy: $testing, deep: true,
                                      daily: daily, savedDaily: savedDaily)
                }
            } header: {
                Text("月报与自定义复盘")
            }
            Section {
                Label("API Key 通过 iCloud 钥匙串同步", systemImage: "lock")
                Text("授权后，两端按需向服务商发送行动、账目、个人资料及相关对话，可能收费。")
                    .font(.footnote).foregroundStyle(.secondary)
                if savedDaily != nil {
                    Button("删除同步的模型配置", role: .destructive) { confirmingRemoval = true }
                }
            }
        }
        .paperScreen()
        .navigationTitle("模型设置")
        .ledgerInlineTitle()
        .disabled(testing)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(!loaded || testing)
                    .accessibilityIdentifier("saveReviewModels")
            }
        }
        .onAppear { if !loaded { load() } }
        .alert("模型设置", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog("删除同步的模型配置和密钥？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("删除配置", role: .destructive) {
                do {
                    try ReviewClient.save(nil)
                    if store.enabled { store.disable() }
                    dismiss()
                } catch { errorMessage = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("同步后，两台设备都将停止发送新请求。历史复盘会保留。")
        }
    }

    private func load() {
        do {
            if let config = try ReviewClient.configuration() {
                savedDaily = config.daily.endpoint
                savedMonthly = config.monthly?.endpoint
                daily.endpoint = config.daily.endpoint
                monthly.endpoint = config.credential(deep: true).endpoint
                separate = config.monthly != nil
            }
            loaded = true
        } catch { errorMessage = error.localizedDescription }
    }

    private func save() {
        do {
            let saved = try ReviewClient.configuration()
            let main = try daily.resolve(replacing: saved?.daily)
            let second = try separate ? monthly.resolve(replacing: saved?.monthly ?? main) : nil
            try ReviewClient.save(ReviewConfiguration(daily: main, monthly: second))
            if store.enabled && !store.approved { store.disable() }
            daily.key = ""
            monthly.key = ""
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct ReviewModelFields: View {
    @Binding var draft: ReviewModelDraft
    let saved: ReviewEndpoint?
    @Binding var busy: Bool
    let deep: Bool
    var daily: ReviewModelDraft?
    var savedDaily: ReviewEndpoint?
    @State private var result: String?
    @State private var testingHere = false

    private var provider: Binding<ReviewProvider> {
        Binding(get: { draft.endpoint.provider }, set: { selected in
            guard selected != draft.endpoint.provider else { return }
            draft = ReviewModelDraft(endpoint: ReviewEndpoint(selected))
        })
    }

    private var keyHint: String {
        if let saved, draft.endpoint.matches(saved) { return "已保存，留空保留" }
        if saved == nil, let daily, draft.endpoint.matches(daily.endpoint) { return "留空沿用日常密钥" }
        return "输入 API Key"
    }

    var body: some View {
        Picker("服务商", selection: provider) {
            ForEach(ReviewProvider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .accessibilityIdentifier(deep ? "monthlyReviewProvider" : "dailyReviewProvider")
        if draft.endpoint.provider == .custom {
            TextField("服务地址", text: $draft.endpoint.customURL, prompt: Text("https://example.com/v1"))
                .reviewTextInput()
                .onChange(of: draft.endpoint.customURL) { _, _ in draft.key = "" }
        }
        LabeledContent("模型") {
            TextField("模型名称或接入点 ID", text: $draft.endpoint.model)
                .reviewTextInput().multilineTextAlignment(.trailing)
        }
        LabeledContent("API Key") {
            SecureField(keyHint, text: $draft.key)
                .reviewTextInput().multilineTextAlignment(.trailing)
                .accessibilityIdentifier(deep ? "monthlyReviewKey" : "dailyReviewKey")
        }
        Button {
            busy = true
            testingHere = true
            result = nil
            Task {
                defer { busy = false; testingHere = false }
                do {
                    let config = try ReviewClient.configuration()
                    var old = deep ? config?.monthly : config?.daily
                    if old == nil, let daily, draft.key.isEmpty, draft.endpoint.matches(daily.endpoint) {
                        old = try daily.resolve(replacing: config?.daily)
                    }
                    try await ReviewClient.test(draft.resolve(replacing: old))
                    result = "连接成功"
                } catch { result = error.localizedDescription }
            }
        } label: {
            HStack {
                Text("测试连接")
                Spacer()
                if testingHere { ProgressView() }
            }
        }
        .onChange(of: draft) { _, _ in result = nil }
        .onChange(of: daily) { _, _ in result = nil }
        if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
        if let host = try? draft.endpoint.url().host() {
            Text("接收方  \(host)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private extension View {
    func reviewTextInput() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }
}
