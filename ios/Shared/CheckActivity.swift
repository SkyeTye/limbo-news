import ActivityKit
import SwiftUI

/// The Live Activity for one check. The server will drive it by push later.
struct CheckActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 0 Claim, 1 Who said it, 2 Is it true, 3 done
        var stage: Int
        var detail: String
    }

    var checkID: String
    var topic: String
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
