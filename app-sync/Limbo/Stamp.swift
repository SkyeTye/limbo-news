import SwiftUI
import UIKit

/// Video frames load with the device token, and stay in memory while the app runs.
@MainActor
final class FrameStore {
    static let shared = FrameStore()
    private let cache = NSCache<NSString, UIImage>()

    func image(check: String, name: String) async -> UIImage? {
        let key = "\(check)/\(name)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = try? await LimboAPI.data("/api/check/\(check)/frames/\(name)"),
              let img = UIImage(data: data) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}

struct FrameImage: View {
    let checkID: String
    let name: String?
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .background(Ink.card)
            .clipped()
        .task(id: "\(checkID)/\(name ?? "")") {
            guard let name else { return }
            image = await FrameStore.shared.image(check: checkID, name: name)
        }
    }
}

/// Perforated stamp edge: half circles cut along every side, like the prototype.
struct StampEdge: Shape {
    var period: CGFloat
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        func hole(_ x: CGFloat, _ y: CGFloat) {
            p.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        var x: CGFloat = 0
        while x <= rect.width + 0.5 {
            hole(x, 0); hole(x, rect.height)
            x += period
        }
        var y = period
        while y < rect.height - 0.5 {
            hole(0, y); hole(rect.width, y)
            y += period
        }
        return p
    }
}

/// A video as a stamp: its frame in grayscale with a soft color wash, the platform and creator underneath.
struct Stamp: View {
    let checkID: String
    let frame: String?
    let platform: String
    let creator: String
    var width: CGFloat = 46
    var shadow = true

    var body: some View {
        let s = width / 228
        let height = 288 * s
        ZStack(alignment: .topLeading) {
            StampEdge(period: 12 * s, radius: 4.75 * s)
                .fill(Ink.stamp, style: FillStyle(eoFill: true))
                .clipShape(Rectangle())
                .shadow(color: .black.opacity(shadow ? 0.55 : 0), radius: 10 * s, y: 16 * s)
            ZStack {
                FrameImage(checkID: checkID, name: frame)
                    .grayscale(1)
                    .contrast(1.25)
                    .brightness(-0.08)
                    .opacity(0.6)
                LinearGradient(colors: [Ink.lilacSoft, Ink.sky], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .blendMode(.colorDodge)
                    .opacity(0.5)
            }
            .frame(width: width - 32 * s, height: height - 78 * s)
            .clipped()
            .offset(x: 16 * s, y: 16 * s)
            if width >= 70 {
                HStack(spacing: 6 * s) {
                    Text(Platform.name(platform).uppercased())
                        .font(.mono(10 * s * 2.2))
                        .foregroundStyle(Ink.lilac)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(creator)
                        .font(.geist(11 * s * 2.2))
                        .foregroundStyle(Color(hex: 0xE4E4E7))
                        .lineLimit(1)
                }
                .frame(width: width - 32 * s)
                .offset(x: 16 * s, y: height - 48 * s)
            }
        }
        .frame(width: width, height: height)
    }
}

/// The Limbo mark: a small perforated stamp with a line and a dot.
struct LimboMark: View {
    var size: CGFloat = 22

    var body: some View {
        let u = size / 24
        ZStack(alignment: .topLeading) {
            MarkEdge()
                .fill(Ink.text, style: FillStyle(eoFill: true))
                .mask(RoundedRectangle(cornerRadius: 1.5 * u).padding(u))
            Capsule()
                .fill(Ink.page)
                .frame(width: 13.1 * u, height: 2.1 * u)
                .offset(x: 5.45 * u, y: 8.45 * u)
            Circle()
                .fill(Ink.page)
                .frame(width: 4.6 * u, height: 4.6 * u)
                .offset(x: 9.7 * u, y: 12.9 * u)
        }
        .frame(width: size, height: size)
    }
}

private struct MarkEdge: Shape {
    func path(in rect: CGRect) -> Path {
        let u = rect.width / 24
        var p = Path(roundedRect: CGRect(x: u, y: u, width: 22 * u, height: 22 * u), cornerRadius: 1.5 * u)
        let r = 1.35 * u
        for v in [3.0, 7, 11, 15, 19] {
            for (x, y) in [(v, 1.0), (v, 23), (1, v), (23, v)] {
                p.addEllipse(in: CGRect(x: x * u - r, y: y * u - r, width: r * 2, height: r * 2))
            }
        }
        return p
    }
}
