import ActivityKit
import SwiftUI
import UIKit

/// The Live Activity for one check. The app starts and updates it while it runs; the server will drive it by push later.
struct CheckActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 0 Claim, 1 Who said it, 2 Is it true, 3 done
        var stage: Int
        var detail: String
        var claim: String = ""
        /// The headline, once the check is done.
        var verdict: String = ""
        /// The check's palette (hex), once its cover arrives.
        var palette: [String] = []
        /// A tiny JPEG of the check's own glow for the orb (about 1 KB; Live Activities can't load images themselves).
        var orb: Data? = nil
    }

    var checkID: String
    var topic: String
    var started: Date = .now
}

enum CheckStage {
    static let names = ["Claim", "Who said it", "Is it true"]

    static func name(_ stage: Int) -> String {
        stage >= names.count ? "Done" : names[max(0, stage)]
    }
}

/// Three segments sized 1 : 1.7 : 1 like the prototype. Finished ones solid,
/// the current one softer (the app animates it), upcoming ones gray.
struct StageTrack: View {
    var stage: Int
    var height: CGFloat = 5
    var labels = false
    var pulse: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let gap: CGFloat = 4
                let unit = (geo.size.width - gap * 2) / 3.7
                HStack(spacing: gap) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule()
                            .fill(fill(i))
                            .frame(width: unit * (i == 1 ? 1.7 : 1), height: height)
                    }
                }
            }
            .frame(height: height)
            if labels {
                GeometryReader { geo in
                    let gap: CGFloat = 4
                    let unit = (geo.size.width - gap * 2) / 3.7
                    HStack(spacing: gap) {
                        ForEach(0..<3, id: \.self) { i in
                            Text(CheckStage.names[i])
                                .font(.geist(11, i == stage ? .medium : .regular))
                                .foregroundStyle(i <= stage ? Ink.text : Ink.muted)
                                .lineLimit(1)
                                .frame(width: unit * (i == 1 ? 1.7 : 1), alignment: .leading)
                        }
                    }
                }
                .frame(height: 14)
            }
        }
    }

    private func fill(_ i: Int) -> AnyShapeStyle {
        if i < stage { return AnyShapeStyle(LinearGradient(colors: [Ink.lilacSoft, Ink.sky], startPoint: .leading, endPoint: .trailing)) }
        if i == stage { return AnyShapeStyle(Ink.lilac.opacity(0.35 + 0.4 * pulse)) }
        return AnyShapeStyle(Color.white.opacity(0.12))
    }
}

/// The small glowing orb a check shows in the Dynamic Island and live rows: its palette as a soft sphere.
struct PaletteOrb: View {
    let palette: [String]
    var size: CGFloat = 22
    var image: Data? = nil

    var body: some View {
        if let image, let ui = UIImage(data: image) {
            Image(uiImage: ui)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        } else {
            sphere
        }
    }

    private var sphere: some View {
        let colors = orbColors(palette)
        return Circle()
            .fill(RadialGradient(colors: colors, center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.75))
            .frame(width: size, height: size)
            .shadow(color: colors.first?.opacity(0.6) ?? .clear, radius: size * 0.2)
    }
}

func orbColors(_ palette: [String]) -> [Color] {
    let picked = [7, 5, 3, 1].compactMap { palette.indices.contains($0) ? Color(hexString: palette[$0]) : nil }
    return picked.count >= 2 ? picked : [Color(hex: 0xF0D8FF), Wrap.purple, Color(hex: 0x5B3A8A), Color(hex: 0x1A1524)]
}

extension Color {
    /// "#ffc04d" -> a color, or nil.
    init?(hexString: String) {
        let t = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// The thin three-part bar of the Wrapped design: Claim, Who said it, Is it true.
/// Done parts solid, the current one breathing, the rest faint.
struct WrapTrack: View {
    var stage: Int
    var labels = false
    var height: CGFloat = 3
    var color: Color = Wrap.purple
    var animated = true

    var body: some View {
        if animated {
            TimelineView(.animation) { t in
                track(pulse: (sin(t.date.timeIntervalSinceReferenceDate * 2.4) + 1) / 2)
            }
        } else {
            track(pulse: 1)
        }
    }

    private func track(pulse: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .fill(i < stage ? color : (i == stage ? color.opacity(0.3 + 0.5 * pulse) : Color.white.opacity(0.14)))
                        .frame(height: height)
                }
            }
            if labels {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        Text(CheckStage.names[i])
                            .font(.geist(11, i == stage ? .semibold : .regular))
                            .foregroundStyle(i <= stage ? Wrap.white : Wrap.label)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage >= 3 ? "Done" : "Step \(stage + 1) of 3: \(CheckStage.name(stage))")
    }
}
