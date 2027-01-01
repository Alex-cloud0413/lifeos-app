import SwiftUI

extension Color {
    static let ink = Color.primary
    #if os(macOS)
    static let paper = Color(nsColor: .textBackgroundColor)
    static let paperInset = Color(nsColor: .windowBackgroundColor)
    #else
    static let paper = Color(uiColor: .systemBackground)
    static let paperInset = Color(uiColor: .secondarySystemBackground)
    #endif
}

struct PaperSurface: View {
    var body: some View { Color.paper.ignoresSafeArea().allowsHitTesting(false) }
}

private struct PersonalTheme: ViewModifier {
    @AppStorage("appearance") private var appearance = "auto"
    func body(content: Content) -> some View {
        content.tint(Color("AccentColor"))
            .preferredColorScheme(appearance == "auto" ? nil : appearance == "dark" ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh_CN"))
    }
}

struct DaylineMark: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 150
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: center.x + (x - 128.25) * scale,
                        y: center.y + (y - 128.25) * scale)
            }
            var ring = Path()
            ring.addArc(center: center, radius: 62.85 * scale,
                        startAngle: .zero, endAngle: .degrees(270), clockwise: false)
            var clipped = context
            clipped.clip(to: ring.strokedPath(.init(lineWidth: 15.8 * scale, lineCap: .butt)))
            let colors = Gradient(stops: [
                .init(color: .ocean, location: 0), .init(color: .ocean, location: 20.0/360),
                .init(color: .lifeGreen, location: 70.0/360), .init(color: .lifeGreen, location: 130.0/360),
                .init(color: .lifeYellow, location: 180.0/360), .init(color: .lifeYellow, location: 188.0/360),
                .init(color: .lifeRed, location: 232.0/360), .init(color: .lifeRed, location: 1)
            ])
            clipped.fill(Path(CGRect(origin:.zero, size:size)), with: .conicGradient(colors, center:center))
            var check = Path()
            check.move(to: point(101.65, 118.65))
            check.addLine(to: point(129.15, 141.45))
            check.addLine(to: point(179.45, 78.8))
            context.stroke(check, with: .color(.ocean),
                           style: StrokeStyle(lineWidth: 18.8 * scale, lineCap: .butt, lineJoin: .round))
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

struct InkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: minimumTarget, minHeight: minimumTarget)
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.35)
            // Immediate press feedback, including with Reduce Motion; never defer to release.
    }
    private var minimumTarget: CGFloat {
        #if os(iOS)
        44
        #else
        24
        #endif
    }
}
extension ButtonStyle where Self == InkButtonStyle { static var ink: InkButtonStyle { InkButtonStyle() } }

extension View {
    func paperSurface() -> some View { scrollContentBackground(.hidden).background { PaperSurface() } }
    func daylineTheme() -> some View {
        modifier(PersonalTheme())
    }
    func iconTarget() -> some View {
        #if os(iOS)
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #else
        frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
        #endif
    }
}
