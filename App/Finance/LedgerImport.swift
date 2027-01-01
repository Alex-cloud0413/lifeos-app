import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum LedgerImportIssue: LocalizedError {
    case unavailable, analysisEnabled, invalidPackage, reviewRetry
    var errorDescription: String? {
        switch self {
        case .unavailable: "账本尚未打开，请稍后重试。"
        case .analysisEnabled: "请先在复盘设置中关闭智能复盘，以免迁移时分析历史流水。"
        case .invalidPackage: "无法读取轻账记迁移文件，账目未写入。"
        case .reviewRetry: "账目已导入，复盘资料尚未写入。请再导入同一文件，账目不会重复。"
        }
    }
}

extension FinanceRuntime {
    /// No database file is swapped in place. Validate the review archive before
    /// the atomic ledger write. A failed review merge can be resumed separately.
    @discardableResult
    func importLedger(from url: URL) throws -> Bool {
        guard let container else { throw LedgerImportIssue.unavailable }
        guard !reviews.enabled else { throw LedgerImportIssue.analysisEnabled }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "lifeledger",
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let package = try? JSONDecoder().decode(FinanceArchive.self, from: data) else {
            throw LedgerImportIssue.invalidPackage
        }
        var archive: ReviewArchive?
        if let raw = package.reviews {
            guard let decoded = try? JSONDecoder().decode(ReviewArchive.self, from: raw) else {
                throw LedgerImportIssue.invalidPackage
            }
            archive = decoded
        }
        reviews.setImporting(true)
        defer { reviews.setImporting(false) }
        let inserted = try package.restore(into: container, digest: FinanceArchive.digest(data))
        if let archive {
            do { try reviews.mergeLegacy(archive) }
            catch { throw LedgerImportIssue.reviewRetry }
        }
        maintain()
        return inserted
    }

    #if DEBUG || DAYLINE_LOCAL
    /// Only an explicit launch argument in a developer build initiates a transfer.
    /// Relative paths resolve under Application Support inside the signed sandbox.
    func developerImportIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--import-money-note"), args.indices.contains(i + 1) else { return }
        let path = args[i + 1]
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL.applicationSupportDirectory.appending(path: path)
        do {
            let added = try importLedger(from: url)
            print(added ? "LIFEOS_FINANCE_IMPORT_OK" : "LIFEOS_FINANCE_IMPORT_ALREADY_DONE")
        } catch {
            print("LIFEOS_FINANCE_IMPORT_FAILED")
            session.failed((error as? LocalizedError)?.errorDescription ?? "未能完成导入，请保留迁移文件。")
        }
    }
    #endif
}

struct LedgerImportSection: View {
    @State private var selecting = false
    @State private var outcome: String?
    @State private var selected: URL?

    var body: some View {
        Section {
            Button("导入轻账记迁移文件") { selecting = true }
                .accessibilityIdentifier("finance.import")
                .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
                    switch result {
                    case .success(let file): selected = file
                    case .failure: outcome = "无法读取所选文件。"
                    }
                }
                .confirmationDialog("合并轻账记的账目与复盘资料？", isPresented: Binding(
                    get: { selected != nil }, set: { if !$0 { selected = nil } }
                ), titleVisibility: .visible, presenting: selected) { file in
                    Button("合并导入") {
                        do {
                            let added = try FinanceRuntime.shared.importLedger(from: file)
                            outcome = added ? "本机已导入，请在另一台设备核对同步结果。" : "文件已导入，未重复写入账目。"
                        } catch {
                            outcome = (error as? LocalizedError)?.errorDescription ?? "合并未完成，请保留原始文件并重试。"
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: { _ in Text("保留现有数据，不发送模型请求。请只在一台设备导入。") }
            if let outcome { Text(outcome).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("使用轻账记完整备份生成的 .lifeledger 文件。两端核对前请保留原应用。")
        }
    }
}

extension FinanceRuntime {
    func verifyLedger(from url: URL) throws -> LedgerVerification {
        guard let container else { throw LedgerImportIssue.unavailable }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let package = try JSONDecoder().decode(FinanceArchive.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        let readOnly = ModelContext(container)
        readOnly.autosaveEnabled = false
        return try LedgerVerification(source: package, current: FinanceArchive(readOnly), reviews: reviews.archive)
    }

    #if DEBUG || DAYLINE_LOCAL
    func developerVerifyIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--verify-money-note"), args.indices.contains(i + 1) else { return }
        let path = args[i + 1]
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL.applicationSupportDirectory.appending(path: path)
        let result = URL.applicationSupportDirectory.appending(path: "LifeOS-Ledger-Verification.json")
        let stop = Date.now.addingTimeInterval(120)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try Data(#"{"passed":false,"pending":true}"#.utf8).write(to: result, options: .atomic)
            repeat {
                try await Task.sleep(for: .seconds(5))
                let report = try verifyLedger(from: url)
                try encoder.encode(report).write(to: result, options: .atomic)
                if report.passed {
                    print("LIFEOS_FINANCE_VERIFICATION_OK")
                    return
                }
            } while Date.now < stop
            print("LIFEOS_FINANCE_VERIFICATION_MISMATCH")
        } catch {
            try? Data(#"{"passed":false,"readError":true}"#.utf8).write(to: result, options: .atomic)
            print("LIFEOS_FINANCE_VERIFICATION_FAILED")
        }
    }
    #endif
}
