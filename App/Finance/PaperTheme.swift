import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

enum PaperTheme {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }))
        #else
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
        #endif
    }
    static let paper = Color.paper
    static let surface = Color.paperInset
    static let ink = adaptive(0x16223A, 0xFFFFFF)
    static let muted = adaptive(0x58657D, 0xB5B5BA)
    static let rule = adaptive(0xDFE6F0, 0x38383A)
    static let soft = adaptive(0xEAF0FA, 0x2C2C2E)

    // Original hues for marks and charts, contrast-adjusted tones for small type.
    static let blue = adaptive(0x4285F4, 0x74A8FF)
    static let red = adaptive(0xEA4335, 0xFF8178)
    static let green = adaptive(0x34A853, 0x61D389)
    static let yellow = adaptive(0xFBBC05, 0xFFD451)
    static let accent = adaptive(0x185CD5, 0x94BFFF)
    static let onAccent = adaptive(0xFFFFFF, 0x092554)
    static let expense = adaptive(0xBF3329, 0xFF958B)
    static let income = adaptive(0x12723D, 0x69DD97)
    static let amber = adaptive(0x8C5700, 0xFFD265)
    static let warning = expense
    static let indigo = adaptive(0x275AA8, 0xB4D6FF)
    static let teal = adaptive(0x14765B, 0x9CEED6)
    static let orange = adaptive(0xED8921, 0xFFAF65)
    static let rose = adaptive(0xB23952, 0xFFB4C1)
    static let chart = [blue, green, yellow, red, indigo, teal, orange, rose]

    static func tone(_ color: Color) -> Color { color.opacity(0.13) }

    static func categoryTint(_ name: String) -> Color {
        switch name {
        case "餐饮", "吃饭", "饮食", "咖啡": yellow
        case "宠物", "日用", "娱乐": orange
        case "购物", "医疗", "健康": red
        case "人情", "红包", "礼物": rose
        case "工资", "收入", "理财", "奖金", "教育", "学习", "现金": green
        case "兼职", "副业", "退款", "报销", "交通": teal
        case "通讯", "通讯软件", "旅行", "旅游": indigo
        default: blue
        }
    }

    static func readableTint(_ tint: Color) -> Color {
        if tint == yellow || tint == orange { return amber }
        if tint == red { return expense }
        if tint == green { return income }
        if tint == blue { return accent }
        return tint
    }

    static func glyphSymbol(icon: String, name: String) -> String? {
        #if os(macOS)
        if !icon.isEmpty, NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil { return icon }
        #else
        if !icon.isEmpty, UIImage(systemName: icon) != nil { return icon }
        #endif
        let legacy = ["🍜": "fork.knife", "🛍️": "bag", "🚗": "tram", "🏠": "house",
                      "🎮": "headphones", "💊": "cross.case", "📚": "book", "📱": "phone",
                      "✈️": "airplane", "🎁": "gift", "🐾": "pawprint", "💸": "banknote",
                      "💰": "briefcase", "🏆": "trophy", "💼": "briefcase", "📈": "chart.line.uptrend.xyaxis",
                      "🧧": "gift", "↩️": "arrow.uturn.backward", "🪙": "banknote", "💵": "banknote",
                      "🏦": "creditcard", "💳": "creditcard", "👛": "wallet.bifold", "🏷️": "tag", "🔁": "arrow.triangle.2.circlepath"]
        if let mapped = legacy[icon] { return mapped }
        return icon.isEmpty ? symbol(name) : nil
    }

    static func symbol(_ name: String) -> String {
        switch name {
        case "餐饮", "饮食", "吃饭": return "fork.knife"
        case "交通": return "tram"
        case "购物": return "bag"
        case "居家", "住房", "生活", "居住": return "house"
        case "通讯", "通讯软件": return "phone"
        case "日用": return "basket"
        case "兼职", "副业": return "laptopcomputer"
        case "报销": return "receipt"
        case "娱乐": return "headphones"
        case "医疗", "健康": return "cross.case"
        case "教育", "学习": return "book"
        case "旅行", "旅游": return "airplane"
        case "人情", "红包", "礼物": return "gift"
        case "宠物": return "pawprint"
        case "工资", "奖金", "事业": return "briefcase"
        case "理财": return "chart.line.uptrend.xyaxis"
        case "退款": return "arrow.uturn.backward"
        case "现金": return "banknote"
        case "银行卡", "信用卡": return "creditcard"
        default: return "square.grid.2x2"
        }
    }
}

struct CategoryGlyph: View {
    let name: String
    var icon: String = ""
    var size: CGFloat = 42
    var tint: Color? = nil
    var body: some View {
        let color = tint ?? PaperTheme.categoryTint(name)
        Group {
            if let symbol = PaperTheme.glyphSymbol(icon: icon, name: name) {
                Image(systemName: symbol)
            } else { Text(icon) }
        }
        .font(.system(size: size * 0.44, weight: .medium))
        .foregroundStyle(PaperTheme.readableTint(color))
        .frame(width: size, height: size)
        .background(PaperTheme.tone(color), in: Circle())
        .accessibilityHidden(true)
    }
}

extension View {
    func ledgerPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return self.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PaperTheme.surface, in: shape)
            .overlay { shape.strokeBorder(PaperTheme.rule.opacity(0.65), lineWidth: 0.65).allowsHitTesting(false) }
    }

    func paperScreen() -> some View {
        self.paperSurface()
            .listRowBackground(PaperTheme.surface)
            .foregroundStyle(PaperTheme.ink)
            .tint(PaperTheme.accent)
    }
}

struct MonthPicker: View {
    @Binding var month: Date
    var body: some View {
        HStack(spacing: 4) {
            Button { change(-1) } label: {
                Image(systemName: "chevron.left").font(.subheadline.weight(.semibold))
                    .foregroundStyle(PaperTheme.accent)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
                .accessibilityLabel("上个月")
            Spacer()
            Text(month.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN"))))
                .font(.headline).monospacedDigit()
            Spacer()
            Button { change(1) } label: {
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                    .foregroundStyle(PaperTheme.accent)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
                .accessibilityLabel("下个月")
        }
        // Form rows must keep the two arrow actions independent.
        .buttonStyle(.plain)
    }
    private func change(_ value: Int) {
        month = Calendar.current.date(byAdding: .month, value: value, to: month) ?? month
    }
}
