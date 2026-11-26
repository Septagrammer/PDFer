import SwiftUI
import UIKit

/// Background + text colors for the reading surface, independent of the system appearance.
struct ReaderPalette {
    let background: UIColor
    let text: UIColor
    let faint: UIColor

    var backgroundColor: Color { Color(background) }
    var textColor: Color { Color(text) }
    var faintColor: Color { Color(faint) }
}

extension ReaderTheme {
    var palette: ReaderPalette {
        func c(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        switch self {
        case .light: return ReaderPalette(background: c(0xFFFFFF), text: c(0x1A1A1A), faint: c(0x888888))
        case .sepia: return ReaderPalette(background: c(0xF4ECD8), text: c(0x3B3024), faint: c(0x9C8C72))
        case .dark: return ReaderPalette(background: c(0x121212), text: c(0xD8D8D8), faint: c(0x777777))
        }
    }

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}
