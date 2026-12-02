import SwiftUI
import PDFerCore
import UIKit

/// Builds attributed text for the reader (super/subscripts, highlights, justification).
/// UIKit text is used because SwiftUI `Text` cannot justify paragraphs.
enum ReaderText {
    enum Kind { case body, heading, formula }

    static func font(size: CGFloat, serif: Bool, bold: Bool = false, mono: Bool = false) -> UIFont {
        let weight: UIFont.Weight = bold ? .bold : .regular
        if mono { return UIFont.monospacedSystemFont(ofSize: size, weight: weight) }
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if serif, let d = base.fontDescriptor.withDesign(.serif) { return UIFont(descriptor: d, size: size) }
        return base
    }

    static let highlightBackground = UIColor(red: 1, green: 0.878, blue: 0.51, alpha: 1)   // #FFE082
    static let highlightText = UIColor(red: 0.102, green: 0.102, blue: 0.102, alpha: 1)

    /// True when the first strong directional character is right-to-left (Arabic, Hebrew, ...).
    static func isRTL(_ text: String) -> Bool {
        for u in text.unicodeScalars {
            switch u.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                let v = u.value
                return (0x590...0x8FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v)
            default: continue
            }
        }
        return false
    }

    static func attributed(_ text: String, kind: Kind, settings: ReaderSettings,
                           palette: ReaderPalette, highlight: String?) -> NSAttributedString {
        let size = CGFloat(settings.fontSize) * (kind == .heading ? 1.5 : 1)
        let lineMult = kind == .heading ? 1.7 / 1.5 : settings.lineHeightMult
        let f = font(size: size, serif: settings.serif, bold: kind == .heading, mono: kind == .formula)
        let lineHeight = size * CGFloat(lineMult)

        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        // RTL paragraphs (Arabic) get an RTL base direction; natural alignment then means right-aligned.
        if kind != .formula && isRTL(text) { para.baseWritingDirection = .rightToLeft }
        para.alignment = (kind == .body && settings.justify) ? .justified : .natural
        para.lineBreakMode = .byWordWrapping
        para.hyphenationFactor = (kind == .body && settings.justify) ? 1.0 : 0
        let center = max((lineHeight - f.lineHeight) / 2, 0)
        let base: [NSAttributedString.Key: Any] = [
            .font: f, .foregroundColor: palette.text, .paragraphStyle: para, .baselineOffset: center,
        ]

        // An active search highlight takes precedence; otherwise raise powers.
        if let q = highlight, !q.trimmingCharacters(in: .whitespaces).isEmpty, kind != .formula {
            return highlighted(text, query: q, base: base)
        }
        let pretty = MathText.withMultiplicationDots(text)
        let out = NSMutableAttributedString()
        let small = font(size: size * 0.72, serif: settings.serif, bold: kind == .heading, mono: kind == .formula)
        for seg in MathText.toSegments(pretty, primeAsSuper: kind == .formula) {
            var attrs = base
            switch seg.script {
            case .normal: break
            case .sup:
                attrs[.font] = small; attrs[.baselineOffset] = center + size * 0.35
            case .sub:
                attrs[.font] = small; attrs[.baselineOffset] = center - size * 0.15
            }
            out.append(NSAttributedString(string: seg.text, attributes: attrs))
        }
        return out
    }

    /// Case-insensitive match highlighting over plain text.
    static func highlighted(_ text: String, query: String,
                            base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: base)
        var search = text.startIndex..<text.endIndex
        while let r = text.range(of: query, options: searchOptions, range: search) {
            // Snap to whole grapheme clusters so a combining mark is never split from its base.
            let whole = text.rangeOfComposedCharacterSequences(for: r)
            out.addAttributes([.backgroundColor: highlightBackground, .foregroundColor: highlightText],
                              range: NSRange(whole, in: text))
            search = whole.upperBound..<text.endIndex
        }
        return out
    }

    /// Highlighted snippet for the search result list.
    static func snippet(_ text: String, query: String, palette: ReaderPalette) -> AttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .subheadline),
                                                   .foregroundColor: palette.text]
        let ns = highlighted(text, query: query, base: base)
        return (try? AttributedString(ns, including: \.uiKit)) ?? AttributedString(text)
    }
}

/// Read-only UITextView wrapper that sizes to the proposed width. A UITextView (TextKit) is
/// used rather than a UILabel because UILabel's justification spreads the slack between
/// letters when word gaps get wide; TextKit widens word gaps only, and hyphenation (set in
/// the paragraph style) keeps the gaps small.
struct RichLabel: UIViewRepresentable {
    let text: NSAttributedString
    var identifier: String? = nil

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isScrollEnabled = false
        v.isSelectable = true
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.textContainer.lineBreakMode = .byWordWrapping
        v.isAccessibilityElement = true
        v.accessibilityTraits = .staticText
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.attributedText = text
        view.accessibilityLabel = text.string
        view.accessibilityIdentifier = identifier
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let w = proposal.width ?? 320
        let s = uiView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
        return CGSize(width: w, height: ceil(s.height))
    }
}
