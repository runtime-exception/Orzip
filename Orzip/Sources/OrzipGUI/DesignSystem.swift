import SwiftUI
import AppKit

enum OrzipDesign {
    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }
    enum Size {
        static let row: CGFloat = 44
        static let icon: CGFloat = 28
        static let gridIcon: CGFloat = 64
        static let gridItem: CGFloat = 132
        static let corner: CGFloat = 8
        static let panelCorner: CGFloat = 12
        static let inspector: CGFloat = 260
        static let defaultWindow = CGSize(width: 980, height: 640)
        static let minimumWindow = CGSize(width: 720, height: 480)
    }
    enum TypeStyle {
        static let title = Font.system(size: 20, weight: .semibold)
        static let body = Font.system(size: 13)
        static let control = Font.system(size: 12, weight: .medium)
        static let caption = Font.system(size: 11)
    }
    enum Palette {
        static let canvas = Color(nsColor: .textBackgroundColor)
        static let chrome = Color(nsColor: .windowBackgroundColor)
        static let secondary = Color(nsColor: .controlBackgroundColor)
        static let separator = Color(nsColor: .separatorColor)
        private static func adaptive(_ light: Int, _ dark: Int) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                               green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            })
        }
        static let browser = adaptive(0xF7F6FB, 0x1F1D24)
        static let text = adaptive(0x202027, 0xF4F2F9)
        static let detail = adaptive(0x777383, 0xBAB5C9)
        static let rule = adaptive(0xE5E2EC, 0x403C4A)
        static let selection = adaptive(0xEBE3FF, 0x493668)
        static let inactiveSelection = adaptive(0xEBE9F0, 0x393640)
        static let hover = adaptive(0xF0ECF8, 0x332E40)
        static let accent = adaptive(0x7928E8, 0xC4A2FF)
        static let success = Color(nsColor: .systemGreen)
        static let violet = Color(red: 121 / 255, green: 40 / 255, blue: 232 / 255)
        static let violetText = Color(nsColor: NSColor(name: "OrzipViolet") { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.78, green: 0.64, blue: 1, alpha: 1)
                : NSColor(srgbRed: 0.36, green: 0.08, blue: 0.79, alpha: 1)
        })
        static let brand = Color(nsColor: NSColor(name: "OrzipBrand") { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.67, green: 0.55, blue: 0.88, alpha: 1)
                : NSColor(srgbRed: 0.53, green: 0.39, blue: 0.81, alpha: 1)
        })
    }
}

enum L10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, bundle: .main, value: key, comment: "Orzip UI")
    }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: arguments)
    }
}
