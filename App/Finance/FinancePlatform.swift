import SwiftUI

extension ToolbarItemPlacement {
    static var ledgerLeading: ToolbarItemPlacement {
        #if os(macOS)
        .navigation
        #else
        .topBarLeading
        #endif
    }
    static var ledgerTrailing: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }
}

extension View {
    func ledgerInlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    func ledgerDecimalPad() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }

    private func financeSheetSize() -> some View {
        #if os(macOS)
        frame(minWidth: 480, idealWidth: 560, minHeight: 530, idealHeight: 700)
        #else
        self
        #endif
    }

    func financeSheet<V: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                @ViewBuilder content: @escaping () -> V) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) { content().financeSheetSize() }
    }

    func financeSheet<Item: Identifiable, V: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                  @ViewBuilder content: @escaping (Item) -> V) -> some View {
        sheet(item: item, onDismiss: onDismiss) { value in content(value).financeSheetSize() }
    }
}
