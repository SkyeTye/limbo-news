import ActivityKit
import SwiftUI
import WidgetKit

/// Lock screen and Dynamic Island for a running check (Wrapped design, Mini boards).
struct CheckLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CheckActivityAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Wrap.ink.opacity(0.92))
                .activitySystemActionForegroundColor(Wrap.white)
        } dynamicIsland: { context in
            let s = context.state
            let done = s.stage >= 3
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PaletteOrb(palette: s.palette, size: 44, image: s.orb).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(done ? "DONE" : "\(s.stage + 1) OF 3")
                        .font(.mono(11, .medium)).tracking(1).foregroundStyle(Wrap.purple)
                        .lineLimit(1).fixedSize()
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(done ? "LIMBO · DONE" : "CHECKING · \(CheckStage.name(s.stage).uppercased())")
                            .font(.mono(10.5, .medium)).tracking(1).foregroundStyle(Wrap.purple)
                        Text(s.claim.isEmpty ? "Reading the video" : s.claim)
                            .font(.geist(14, .medium)).foregroundStyle(Wrap.white).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        if done {
                            Text(s.verdict.isEmpty ? s.detail : s.verdict)
                                .font(.archivo(17)).foregroundStyle(accent(s)).lineLimit(2)
                        } else {
                            Text(s.detail).font(.geist(13)).foregroundStyle(Wrap.meta).lineLimit(1)
                            WrapTrack(stage: s.stage, animated: false)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                PaletteOrb(palette: s.palette, size: 22, image: s.orb)
            } compactTrailing: {
                if done {
                    Text(short(s.verdict.isEmpty ? s.detail : s.verdict))
                        .font(.geist(12, .semibold)).foregroundStyle(accent(s)).lineLimit(1).frame(maxWidth: 110)
                } else {
                    Text("\(s.stage + 1)/3").font(.mono(13, .medium)).foregroundStyle(Wrap.purple)
                }
            } minimal: {
                PaletteOrb(palette: s.palette, size: 22, image: s.orb)
            }
            .keylineTint(Wrap.purple)
        }
    }
}

private func accent(_ s: CheckActivityAttributes.ContentState) -> Color {
    s.palette.count > 4 ? (Color(hexString: s.palette[4]) ?? Wrap.purple) : Wrap.purple
}

/// The verdict in short for the compact island: its first sentence.
private func short(_ v: String) -> String {
    let first = v.split(separator: ".", maxSplits: 1).first.map(String.init) ?? v
    return first.trimmingCharacters(in: .whitespaces)
}

private struct LockScreenView: View {
    let context: ActivityViewContext<CheckActivityAttributes>

    var body: some View {
        let s = context.state
        let done = s.stage >= 3
        ZStack {
            LinearGradient(colors: orbColors(s.palette).map { $0.opacity(0.5) }, startPoint: .topTrailing, endPoint: .bottomLeading)
            Wrap.ink.opacity(0.5)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PaletteOrb(palette: s.palette, size: 18, image: s.orb)
                    Text(done ? "LIMBO · DONE" : "LIMBO · CHECKING")
                        .font(.mono(11, .medium)).tracking(1.1).foregroundStyle(Wrap.purple)
                    Spacer()
                    if done {
                        EmptyView()
                    } else {
                        Text("\(s.stage + 1) OF 3").font(.mono(11, .medium)).tracking(1).foregroundStyle(Wrap.meta).lineLimit(1).fixedSize()
                    }
                }
                Text(s.claim.isEmpty ? (context.attributes.topic.isEmpty ? "Reading the video" : context.attributes.topic) : s.claim)
                    .font(.geist(15, .medium)).foregroundStyle(Wrap.white).lineLimit(2)
                if done {
                    Text(s.verdict.isEmpty ? s.detail : s.verdict)
                        .font(.archivo(19)).foregroundStyle(accent(s)).lineLimit(2)
                } else {
                    HStack(spacing: 8) {
                        Circle().fill(Wrap.purple).frame(width: 7, height: 7)
                        Text(s.detail).font(.geist(13)).foregroundStyle(Wrap.meta).lineLimit(1)
                        Spacer()
                        Text(timerInterval: context.attributes.started...Date.distantFuture, countsDown: false)
                            .font(.mono(12)).monospacedDigit().foregroundStyle(Wrap.meta)
                            .frame(width: 50, alignment: .trailing)
                    }
                    WrapTrack(stage: s.stage, labels: true, animated: false)
                }
            }
            .padding(16)
        }
    }
}
