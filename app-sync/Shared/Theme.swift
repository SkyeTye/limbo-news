import CoreText
import SwiftUI
import UIKit

/// Colors from Prototype v3.
enum Ink {
    static let page = Color(hex: 0x08080A)
    static let card = Color(hex: 0x0E0E12)
    static let stamp = Color(hex: 0x1E1E24)
    static let line = Color(hex: 0x1E1E24)
    static let gray = Color(hex: 0x2C2C33)
    static let text = Color(hex: 0xF4F4F5)
    static let soft = Color(hex: 0xD4D4D8)
    static let dim = Color(hex: 0xC9C9D1)
    static let muted = Color(hex: 0xA1A1AA)
    static let lilac = Color(hex: 0xC9C2FF)
    static let lilacSoft = Color(hex: 0xCFC6FF)
    static let sky = Color(hex: 0xB8E8FF)
    static let mint = Color(hex: 0xC9FFE6)
    static let amber = Color(hex: 0xFFE2B8)
    static let rose = Color(hex: 0xFFB4B4)
    static let paper = Color(hex: 0xF5F4EF)
    static let paperInk = Color(hex: 0x17161A)

    /// Source labels, as in the prototype's "How we know".
    static func label(_ kind: String) -> Color {
        switch kind {
        case "document": return Color(hex: 0x5B4FB0)
        case "own_words": return Color(hex: 0x2E7D4F)
        case "reporting": return Color(hex: 0x1F5FA8)
        case "claim": return Color(hex: 0xB26A00)
        default: return Color(hex: 0x6E6E73)
        }
    }
}

/// The Wrapped-style check design (Dec 2026, Rounds 5 and 6).
enum Wrap {
    static let ink = Color(hex: 0x0A090D)
    static let card = Color(red: 14 / 255, green: 13 / 255, blue: 18 / 255).opacity(0.84)
    static let label = Color(hex: 0xA5A1B8)
    static let meta = Color(hex: 0xCFCBD9)
    static let quote = Color(hex: 0xDCD8E6)
    static let body = Color(hex: 0xC9C6D6)
    static let white = Color(hex: 0xF4F1FA)
    static let off = Color(hex: 0x5F5B6E)
    static let toggle = Color(red: 36 / 255, green: 34 / 255, blue: 44 / 255).opacity(0.9)
    static let purple = Color(hex: 0xD9A2FF)

    /// A part's result: the word and its chip color.
    static func result(_ r: String) -> (String, Color) {
        switch r {
        case "documented": return ("Confirmed", Color(hex: 0xA6F0B4))
        case "contradicted": return ("Not true", Color(hex: 0xFFAAA5))
        case "reported_only": return ("Only reported", Color(hex: 0xBCD6FF))
        case "unsettled": return ("Not settled", Color(hex: 0xFFD59A))
        case "nothing_found": return ("Nothing found", Color(hex: 0xB5B1C6))
        default: return ("Checking", Color(hex: 0xB5B1C6))
        }
    }

    /// A settling document's status.
    static func docStatus(_ s: String) -> (String, Color) {
        switch s {
        case "found": return ("Found", Color(hex: 0xA6F0B4))
        case "out_of_reach": return ("Out of reach", Color(hex: 0xFFD59A))
        case "doesnt_exist": return ("Doesn't exist", Color(hex: 0xB5B1C6))
        case "not_found": return ("Not found", Color(hex: 0xB5B1C6))
        default: return ("Looking", Color(hex: 0xB5B1C6))
        }
    }

    /// A source's label color on the Evidence side.
    static func source(_ kind: String) -> Color {
        switch kind {
        case "document": return Color(hex: 0xC9C2FF)
        case "own_words": return Color(hex: 0xA6F0B4)
        case "reporting": return Color(hex: 0xBCD6FF)
        default: return Color(hex: 0xB5B1C6)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

/// Geist and Geist Mono ship inside each target (Shared/Fonts) and are registered on first use.
enum Fonts {
    static let ready: Bool = {
        for name in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "Geist-Bold", "GeistMono-Regular", "GeistMono-Medium",
                     "Archivo-SemiExpandedExtraBold", "Archivo-ExpandedExtraBold"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        return UIFont(name: "Geist-Regular", size: 12) != nil
    }()
}

extension Font {
    static func geist(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard Fonts.ready else { return .system(size: size, weight: weight) }
        let name: String
        switch weight {
        case .medium: name = "Geist-Medium"
        case .semibold: name = "Geist-SemiBold"
        case .bold, .heavy, .black: name = "Geist-Bold"
        default: name = "Geist-Regular"
        }
        return .custom(name, size: size)
    }

    /// Archivo ExtraBold for headlines: semi-expanded (112) for verdicts, expanded (125) for page titles and the logo.
    static func archivo(_ size: CGFloat, wide: Bool = false) -> Font {
        let name = wide ? "Archivo-ExpandedExtraBold" : "Archivo-SemiExpandedExtraBold"
        guard Fonts.ready, UIFont(name: name, size: size) != nil else { return .system(size: size, weight: .heavy, design: .default).width(wide ? .expanded : .standard) }
        return .custom(name, size: size)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        guard Fonts.ready else { return .system(size: size, weight: weight, design: .monospaced) }
        return .custom(weight == .regular ? "GeistMono-Regular" : "GeistMono-Medium", size: size)
    }
}

/// The small all-caps mono label used across the prototype ("WHO SAID IT", "TODAY").
struct MonoLabel: View {
    var text: String
    var color: Color = Ink.muted

    init(_ text: String, color: Color = Ink.muted) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.mono(11))
            .tracking(1.1)
            .foregroundStyle(color)
    }
}

/// The prototype's glass card: a light top-down sheen over dark, a bright inner top edge, a soft shadow.
struct Glass: ViewModifier {
    var radius: CGFloat = 24

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .background(
                ZStack {
                    shape.fill(Color(red: 14 / 255, green: 14 / 255, blue: 18 / 255).opacity(0.55))
                    shape.fill(LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                }
            )
            .background(.ultraThinMaterial.opacity(0.35), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.6))
            .clipShape(shape)
            .shadow(color: .black.opacity(0.35), radius: 16, y: 12)
    }
}

extension View {
    func glass(_ radius: CGFloat = 24) -> some View { modifier(Glass(radius: radius)) }
}

/// The small all-caps mono label on the Wrapped cards ("IS IT TRUE").
struct WrapLabel: View {
    var text: String
    var color: Color = Wrap.label

    init(_ text: String, color: Color = Wrap.label) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.mono(11, .medium))
            .tracking(1.2)
            .foregroundStyle(color)
    }
}

/// The Wrapped card: near-black glass with a faint edge.
struct WrapCard: ViewModifier {
    var padding: CGFloat = 18

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Wrap.card, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.07), lineWidth: 1))
    }
}

extension View {
    func wrapCard(_ padding: CGFloat = 18) -> some View { modifier(WrapCard(padding: padding)) }
}

/// A result chip: the word on a 14% wash of its color.
struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.geist(12, .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}
