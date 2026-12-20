import SwiftUI
import UIKit

/// A check's look: its background image and palette, from the checker (check.data.background, .palette).
struct CheckLook: Equatable {
    var checkID: String
    var background: String?
    var cover: String?
    var palette: [String]
    /// The moving ripple: the shape field (a small grayscale picture) and the settings the still background used.
    var field: String?
    var ripple: RippleSpec?

    /// The fifth palette color is the accent (headline, send button). Without a palette, Limbo purple.
    var accent: Color { palette.count > 4 ? (Color(hexString: palette[4]) ?? Wrap.purple) : Wrap.purple }
    var accentHex: String { palette.count > 4 ? palette[4] : "#d9a2ff" }

    /// The verdict's color: the background's main hue, made bright and close to white, so the answer
    /// belongs to this video's glow but always reads. The main hue is the most colorful stop in the
    /// body of the gradient (the background's own colors), else the palette.
    var verdict: Color {
        guard let h = mainHue else { return Color(hex: 0xF0E2FF) }
        return Color(hue: h, saturation: 0.30, brightness: 1.0)
    }

    /// The live track's color (claim, who said it, is it true): the same hue, fuller.
    var track: Color {
        guard let h = mainHue else { return Wrap.purple }
        return Color(hue: h, saturation: 0.55, brightness: 0.98)
    }

    /// The background's main hue, 0 to 1: the most colorful stop in the body of its gradient, else the palette.
    var mainHue: Double? {
        var hexes: [String] = ripple?.stops.filter { $0.0 >= 0.25 && $0.0 <= 0.85 }.map(\.1) ?? []
        if hexes.isEmpty { hexes = palette }
        var best: (h: CGFloat, s: CGFloat)? = nil
        for hex in hexes {
            guard let c = Color(hexString: hex) else { continue }
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            let score = sat * b
            if score > (best?.s ?? 0.08) { best = (h, score) }
        }
        return best.map { Double($0.h) }
    }

    init(checkID: String, data: JSON) {
        self.checkID = checkID
        background = data["background"].string.isEmpty ? nil : data["background"].string
        cover = data["cover"].string.isEmpty ? nil : data["cover"].string
        palette = data["palette"].array.map { $0[1].string }.filter { !$0.isEmpty }
        field = data["field"].string.isEmpty ? nil : data["field"].string
        ripple = RippleSpec(data["ripple"])
    }

    static let none = CheckLook(checkID: "", data: .null)
}

/// Images loaded once per run of the app.
@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private var images: [String: UIImage] = [:]

    func image(_ checkID: String, _ name: String) async -> UIImage? {
        let key = "\(checkID)/\(name)"
        if let im = images[key] { return im }
        guard let data = try? await LimboAPI.data("/api/check/\(checkID)/frames/\(name)"), let im = UIImage(data: data) else { return nil }
        images[key] = im
        return im
    }
}

/// The neutral ink glow every check starts from, before its own background arrives.
struct InkGlow: View {
    var body: some View {
        ZStack {
            Wrap.ink
            RadialGradient(colors: [Color(hex: 0x3A2A55).opacity(0.55), Color(hex: 0x1A1524).opacity(0.3), .clear],
                           center: UnitPoint(x: 0.5, y: 0.32), startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Color(hex: 0x24304A).opacity(0.35), .clear],
                           center: UnitPoint(x: 0.2, y: 0.85), startRadius: 0, endRadius: 300)
        }
    }
}

/// A check's background: the ink glow, crossfading over 1.2 s to the check's own image when it loads,
/// breathing slowly (6 s). Still under Reduce Motion. Text never sits on it bare: callers add a scrim or cards.
struct CheckBackground: View {
    let look: CheckLook
    var dim: Double = 0
    /// Each change sets the rings rolling outward fast for a moment (a phase just finished).
    var pulse: Int = 0
    /// 0 = full color (verdict), 1 = drained (evidence). Follows the finger while you swipe.
    var mono: Double = 0
    /// The check stopped: the rings slow to a stop and the color sinks to grey. No celebration.
    var faltered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var field: UIImage?
    @State private var shown = false
    @State private var breathe = false
    @State private var excitedAt: Date = .distantPast
    @State private var stoppedAt: Date?

    /// Breathes slowly while working (one breath every 8 s, never a full ring), and on a pulse rolls
    /// two full rings outward over about 2.4 s. Two full rings land exactly where they started, so it never jumps.
    private func phase(_ now: Date) -> Double {
        let t = (stoppedAt ?? now).timeIntervalSinceReferenceDate
        let breath = 0.75 * sin(2 * .pi * t / 8)
        let since = now.timeIntervalSince(excitedAt)
        guard since >= 0, since < 2.4 else { return breath }
        let x = since / 2.4
        let eased = x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
        return breath + 4 * .pi * eased
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                InkGlow()
                Group {
                    if let field, let spec = look.ripple {
                        // aspect-fill the 585 x 1266 design frame, like the still picture
                        let a = 585.0 / 1266.0
                        let w = max(geo.size.width, geo.size.height * a), h = w / a
                        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { tl in
                            Rectangle()
                                .frame(width: w, height: h)
                                .colorEffect(ShaderLibrary.limboWrap(.float2(CGSize(width: w, height: h)), .image(Image(uiImage: field)),
                                                                     .floatArray(spec.packed), .float(Float(phase(tl.date))),
                                                                     .float(spec.exposure), .float(spec.calm), .float(spec.ceiling),
                                                                     .float(spec.rings), .float(spec.grain), .float(0)))
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    } else if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(breathe ? 1.045 : 1.0)
                    }
                }
                .saturation(faltered ? 0.25 : 1 - mono)
                .opacity(shown ? (faltered ? 0.5 : 1 - 0.45 * mono) : 0)
                .clipped()
                if dim > 0 { Wrap.ink.opacity(dim) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 1.6), value: faltered)
        .onChange(of: pulse) { _, _ in
            guard !reduceMotion, !faltered else { return }
            excitedAt = Date()
        }
        .onChange(of: faltered) { _, f in stoppedAt = f ? Date() : nil }
        .task(id: look.background) {
            if let name = look.field, field == nil { field = await ImageCache.shared.image(look.checkID, name) }
            if field == nil, let name = look.background, image == nil { image = await ImageCache.shared.image(look.checkID, name) }
            guard field != nil || image != nil else { return }
            if reduceMotion { shown = true; return }
            withAnimation(.easeInOut(duration: 1.2)) { shown = true }
            withAnimation(.easeInOut(duration: 8).repeatForever(autoreverses: true).delay(1.2)) { breathe = true }
        }
    }
}

/// The settings the checker used for a check's still background, so the phone draws the same picture, moving.
struct RippleSpec: Equatable {
    var stops: [(Double, String)]
    var exposure: Float, calm: Float, ceiling: Float, rings: Float, grain: Float

    init?(_ j: JSON) {
        let st = j["stops"].array.map { ($0[0].double, $0[1].string) }.filter { !$0.1.isEmpty }
        guard st.count >= 2 else { return nil }
        stops = st
        exposure = Float(j["exposure"].double)
        calm = Float(j["calm"].double)
        ceiling = Float(j["ceiling"].double == 0 ? 0.76 : j["ceiling"].double)
        rings = Float(j["rings"].double == 0 ? 2.6 : j["rings"].double)
        grain = Float(j["grain"].double)
    }

    /// [position, r, g, b] per stop, 0..1, for the shader.
    var packed: [Float] {
        stops.flatMap { p, hex -> [Float] in
            let rgb = RippleSpec.rgb(hex)
            return [Float(p), rgb.0, rgb.1, rgb.2]
        }
    }

    static func rgb(_ hex: String) -> (Float, Float, Float) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = Int(h, radix: 16) else { return (0, 0, 0) }
        return (Float((v >> 16) & 255) / 255, Float((v >> 8) & 255) / 255, Float(v & 255) / 255)
    }

    static func == (a: RippleSpec, b: RippleSpec) -> Bool {
        a.packed == b.packed && a.exposure == b.exposure && a.calm == b.calm
    }
}

/// The top scrim from the boards: ink at .62, .42 at 45%, clear by 360 pt.
struct TopScrim: View {
    var height: CGFloat = 360

    var body: some View {
        LinearGradient(stops: [.init(color: Wrap.ink.opacity(0.62), location: 0),
                               .init(color: Wrap.ink.opacity(0.42), location: 0.45),
                               .init(color: Wrap.ink.opacity(0), location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// A check's cover (or first frame) as a small picture, with a platform-colored fallback.
struct CoverThumb: View {
    let checkID: String
    let name: String?
    var width: CGFloat = 30
    var height: CGFloat = 38
    var radius: CGFloat = 5
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let image {
                Image(uiImage: image).resizable().scaledToFill().frame(width: width, height: height).clipped()
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .task(id: name) {
            guard let name, image == nil else { return }
            image = await ImageCache.shared.image(checkID, name)
        }
        .accessibilityHidden(true)
    }
}


/// A faint ruled grid: the evidence side reads as a file of papers, not an answer.
struct LedgerGrid: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            let step: CGFloat = 22
            var y: CGFloat = 0
            while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            var x: CGFloat = 0
            while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            ctx.stroke(p, with: .color(.white.opacity(0.035)), lineWidth: 0.5)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
