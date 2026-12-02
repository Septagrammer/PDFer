import Foundation
import PDFerCore

/// Persists reader settings in UserDefaults. UI keeps transient slider values locally and
/// calls `update` only when a gesture ends.
@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var settings: ReaderSettings
    private let defaults: UserDefaults

    private enum Key {
        static let size = "font_size", line = "line_height", serif = "serif", theme = "theme"
        static let quality = "ocr_quality", enhance = "enhance", justify = "justify"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = SettingsStore.load(defaults)
    }

    nonisolated static func load(_ d: UserDefaults) -> ReaderSettings {
        var s = ReaderSettings()
        if d.object(forKey: Key.size) != nil { s.fontSize = d.integer(forKey: Key.size) }
        if d.object(forKey: Key.line) != nil { s.lineHeightMult = d.double(forKey: Key.line) }
        if d.object(forKey: Key.serif) != nil { s.serif = d.bool(forKey: Key.serif) }
        if let t = d.string(forKey: Key.theme), let theme = ReaderTheme(rawValue: t) { s.theme = theme }
        if let q = d.string(forKey: Key.quality), let quality = OcrQuality(rawValue: q) { s.quality = quality }
        if d.object(forKey: Key.enhance) != nil { s.enhance = d.bool(forKey: Key.enhance) }
        if d.object(forKey: Key.justify) != nil { s.justify = d.bool(forKey: Key.justify) }
        return s
    }

    func update(_ s: ReaderSettings) {
        guard s != settings else { return }
        settings = s
        defaults.set(s.fontSize, forKey: Key.size)
        defaults.set(s.lineHeightMult, forKey: Key.line)
        defaults.set(s.serif, forKey: Key.serif)
        defaults.set(s.theme.rawValue, forKey: Key.theme)
        defaults.set(s.quality.rawValue, forKey: Key.quality)
        defaults.set(s.enhance, forKey: Key.enhance)
        defaults.set(s.justify, forKey: Key.justify)
    }
}
