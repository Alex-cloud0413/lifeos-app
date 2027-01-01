import SwiftUI

extension Color {
    // Flat Google G colors for symbols and fills. Text uses appearance-aware ink.
    static let ocean = Color(red: 66.0 / 255, green: 133.0 / 255, blue: 244.0 / 255)
    static let lifeRed = Color(red: 234.0 / 255, green: 67.0 / 255, blue: 53.0 / 255)
    static let lifeYellow = Color(red: 251.0 / 255, green: 188.0 / 255, blue: 5.0 / 255)
    static let lifeGreen = Color(red: 52.0 / 255, green: 168.0 / 255, blue: 83.0 / 255)
    static let onOcean = Color(red: 6.0 / 255, green: 22.0 / 255, blue: 56.0 / 255)
    #if !LIFEOS_WIDGET
    static let metadataInk = Color("TaskMetadata")
    static let goldSymbol = Color("GoldSymbol")
    static let overdueInk = Color("OverdueInk")
    static let todayInk = Color("TodayInk")
    static let completedInk = Color("CompletedInk")
    #endif
}

/// The four arms meet at a solid center so the add action stays legible at toolbar sizes.
struct TaskAddGlyph: View {
    var body: some View {
        Canvas { context, size in
            let edge = min(size.width, size.height)
            let bar = edge * 0.20
            let x = size.width / 2, y = size.height / 2
            func arm(_ hue: Color, _ rect: CGRect) {
                context.fill(Path(rect), with: .color(hue))
            }
            arm(.lifeRed, CGRect(x: x - bar/2, y: y - edge/2, width: bar, height: edge/2))
            arm(.lifeGreen, CGRect(x: x - bar/2, y: y, width: bar, height: edge/2))
            arm(.lifeYellow, CGRect(x: x - edge/2, y: y - bar/2, width: edge/2, height: bar))
            arm(.ocean, CGRect(x: x - bar/2, y: y - bar/2, width: (edge + bar)/2, height: bar))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
