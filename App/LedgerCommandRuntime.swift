import Foundation
import SwiftData

extension LedgerCommands {
    /// Shared entry point for in-app instructions and the local Mac socket.
    static func run(_ request: AgentRequest) -> AgentResponse {
        let runtime = FinanceRuntime.shared
        guard let context = runtime.container?.mainContext else {
            return AgentResponse(ok: false, message: "账本尚未就绪。", errorCode: "ledger_unavailable")
        }
        return run(request, in: context) {
            runtime.session.transactionSaveRevision += 1
        }
    }
}
