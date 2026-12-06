import SwiftUI
import UIKit

/// A check's look: its background image and palette, from the checker (check.data.background, .palette).
struct CheckLook: Equatable {
    var checkID: String
    var background: String?
    var cover: String?
    var palette: [String]

    /// The fifth palette color is the accent (headline, send button). Without a palette, Limbo purple.
    var accent: Color { palette.count > 4 ? (Color(hexString: palette[4]) ?? Wrap.purple) : Wrap.purple }
    var accentHex: String { palette.count > 4 ? palette[4] : "#d9a2ff" }

    init(checkID: String, data: JSON) {
        self.checkID = checkID
        background = data["background"].string.isEmpty ? nil : data["background"].string
        cover = data["cover"].string.isEmpty ? nil : data["cover"].string
        palette = data["palette"].array.map { $0[1].string }.filter { !$0.isEmpty }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var shown = false
    @State private var breathe = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                InkGlow()
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(breathe ? 1.045 : 1.0)
                        .opacity(shown ? 1 : 0)
                        .clipped()
                }
                if dim > 0 { Wrap.ink.opacity(dim) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipped()
        .ignoresSafeArea()
        .task(id: look.background) {
            guard let name = look.background, image == nil else { return }
            guard let im = await ImageCache.shared.image(look.checkID, name) else { return }
            image = im
            if reduceMotion { shown = true; return }
            withAnimation(.easeInOut(duration: 1.2)) { shown = true }
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true).delay(1.2)) { breathe = true }
        }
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
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .task(id: name) {
            guard let name, image == nil else { return }
            image = await ImageCache.shared.image(checkID, name)
        }
        .accessibilityHidden(true)
    }
}
